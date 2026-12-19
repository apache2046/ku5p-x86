// ============================================================================
// ku5p_ddr4_bridge.sv — High-Throughput Posted-Write Async-CDC DDR4 Bridge (v6.1)
// Maps 128 MiB guest RAM (ram_addr[26:5], 22-bit 32B cache-line index) onto
// Xilinx UltraScale+ DDR4 MIG Native UI (1 BL8 burst = 256 bits, app_addr += 8).
// - 4-Entry Gray-Coded Posted-Write Async FIFO: 1-cycle write ram_ack in soc_clk!
// - Exact soc_clk RAW hazard guard (non-aliasing reads bypass posted writes with
//   read priority in ui_clk; aliasing RAW reads wait cleanly until MIG commits!).
// - Low-latency Read CDC (cuts redundant launch/settle stages -> -3 soc_clk/read!).
// - Strict Xilinx PG150 UI_WR_WDF -> UI_WR_CMD sequencing & safe mid-op soc_rst.
// ============================================================================
module ku5p_ddr4_bridge (
  // ---- SoC Clock Domain (pc_soc_top) ----
  input  logic         soc_clk,
  input  logic         soc_rst,
  input  logic         ram_req,
  input  logic         ram_wr,
  input  logic [21:0]  ram_line_addr, // 128 MiB = 4M x 32B lines
  input  logic [255:0] ram_wdata,
  output logic         ram_ack,
  output logic [255:0] ram_rdata,

  // ---- DDR4 MIG Native UI Clock Domain (ui_clk) ----
  input  logic         ui_clk,
  input  logic         ui_rst,        // c0_ddr4_ui_clk_sync_rst (active-high)
  input  logic         init_calib_complete,
  output logic [28:0]  app_addr,
  output logic [2:0]   app_cmd,
  output logic         app_en,
  output logic [255:0] app_wdf_data,
  output logic         app_wdf_end,
  output logic [31:0]  app_wdf_mask,
  output logic         app_wdf_wren,
  input  logic [255:0] app_rd_data,
  input  logic         app_rd_data_valid,
  input  logic         app_rdy,
  input  logic         app_wdf_rdy
);
  function automatic logic [2:0] bin2gray(input logic [2:0] b);
    return b ^ (b >> 1);
  endfunction

  function automatic logic [2:0] gray2bin(input logic [2:0] g);
    return {g[2], g[2] ^ g[1], g[2] ^ g[1] ^ g[0]};
  endfunction

  // ---- 4-Entry Posted-Write Async FIFO Storage (soc_clk write, ui_clk read) ----
  logic [21:0]  wf_addr [0:3];
  logic [255:0] wf_data [0:3];

  // SoC-domain write pointers & synced read pointer
  logic [2:0]   wf_wptr_soc, wf_wptr_gray_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_rptr_g_s1_soc;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_rptr_g_s2_soc;

  // UI-domain read pointers & synced write pointer
  logic [2:0]   wf_rptr_ui, wf_rptr_gray_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_wptr_g_s1_ui;
  (* ASYNC_REG = "TRUE" *) logic [2:0] wf_wptr_g_s2_ui;

  wire [2:0] wf_rptr_bin_soc = gray2bin(wf_rptr_g_s2_soc);
  wire [2:0] wf_cnt_soc      = wf_wptr_soc - wf_rptr_bin_soc;
  wire       wf_full_soc     = (wf_wptr_gray_soc == {~wf_rptr_g_s2_soc[2:1], wf_rptr_g_s2_soc[0]});
  wire       wf_empty_ui     = (wf_rptr_gray_ui == wf_wptr_g_s2_ui);

  // Exact RAW hazard check in soc_clk: block launching a read ONLY while a matching address is in wf!
  logic         rd_busy_q, rd_wait_raw_q;
  logic         wr_pend_q;
  logic [21:0]  wr_pend_addr_q;
  logic [255:0] wr_pend_data_q;
  logic         rd_req_tog_soc;
  logic [21:0]  rd_addr_hold_q;
  wire  [21:0]  raw_chk_addr = rd_wait_raw_q ? rd_addr_hold_q : ram_line_addr;
  logic raw_haz_soc;
  always_comb begin
    raw_haz_soc = 1'b0;
    for (int i = 0; i < 4; i++) begin
      logic [2:0] age;
      age = {1'b0, i[1:0]} - {1'b0, wf_rptr_bin_soc[1:0]};
      if ((age[1:0] < wf_cnt_soc[1:0] || wf_cnt_soc[2]) && (wf_addr[i] == raw_chk_addr))
        raw_haz_soc = 1'b1;
    end
  end

  // ---- Demand Read Toggle-Handshake CDC ----
  (* ASYNC_REG = "TRUE" *) logic [2:0] rd_ack_sync_soc;
  wire          rd_ack_pulse_soc = rd_ack_sync_soc[2] ^ rd_ack_sync_soc[1];

  (* ASYNC_REG = "TRUE" *) logic [2:0] rd_req_sync_ui;
  (* ASYNC_REG = "TRUE" *) logic [1:0] soc_rst_ui_sync;
  wire          rd_req_pulse_ui = rd_req_sync_ui[2] ^ rd_req_sync_ui[1];

  logic         rd_ack_tog_ui;
  logic [255:0] rdata_hold_ui;

  always_ff @(posedge soc_clk) begin
    if (soc_rst) begin
      wf_wptr_soc      <= 3'd0;
      wf_wptr_gray_soc <= 3'd0;
      wf_rptr_g_s1_soc <= 3'd0;
      wf_rptr_g_s2_soc <= 3'd0;
      rd_busy_q        <= 1'b0;
      rd_wait_raw_q    <= 1'b0;
      wr_pend_q        <= 1'b0;
      wr_pend_addr_q   <= 22'd0;
      wr_pend_data_q   <= '0;
      rd_req_tog_soc   <= 1'b0;
      rd_addr_hold_q   <= 22'd0;
      rd_ack_sync_soc  <= 3'b000;
      ram_ack          <= 1'b0;
      ram_rdata        <= '0;
    end else begin
      wf_rptr_g_s1_soc <= wf_rptr_gray_ui;
      wf_rptr_g_s2_soc <= wf_rptr_g_s1_soc;
      rd_ack_sync_soc  <= {rd_ack_sync_soc[1:0], rd_ack_tog_ui};
      ram_ack          <= 1'b0;

      if (wr_pend_q) begin
        if (!wf_full_soc) begin
          logic [2:0] nw;
          nw = wf_wptr_soc + 3'd1;
          wf_addr[wf_wptr_soc[1:0]] <= wr_pend_addr_q;
          wf_data[wf_wptr_soc[1:0]] <= wr_pend_data_q;
          wf_wptr_soc               <= nw;
          wf_wptr_gray_soc          <= bin2gray(nw);
          wr_pend_q                 <= 1'b0;
          ram_ack                   <= 1'b1;
        end
      end else if (rd_wait_raw_q) begin
        if (!raw_haz_soc) begin
          rd_wait_raw_q  <= 1'b0;
          rd_req_tog_soc <= ~rd_req_tog_soc;
        end
      end else if (!rd_busy_q) begin
        if (ram_req && !ram_ack) begin
          if (ram_wr) begin
            // 1-cycle Posted Write accept into 4-entry async FIFO (or latch if momentarily full!)
            if (!wf_full_soc) begin
              logic [2:0] nw;
              nw = wf_wptr_soc + 3'd1;
              wf_addr[wf_wptr_soc[1:0]] <= ram_line_addr;
              wf_data[wf_wptr_soc[1:0]] <= ram_wdata;
              wf_wptr_soc               <= nw;
              wf_wptr_gray_soc          <= bin2gray(nw);
              ram_ack                   <= 1'b1;
            end else begin
              wr_pend_q      <= 1'b1;
              wr_pend_addr_q <= ram_line_addr;
              wr_pend_data_q <= ram_wdata;
            end
          end else begin
            // Always accept read (supports both held and 1-cycle pulse ram_req); wait only if RAW!
            rd_busy_q      <= 1'b1;
            rd_addr_hold_q <= ram_line_addr;
            if (!raw_haz_soc) rd_req_tog_soc <= ~rd_req_tog_soc;
            else              rd_wait_raw_q  <= 1'b1;
          end
        end
      end else if (rd_ack_pulse_soc) begin
        rd_busy_q <= 1'b0;
        ram_ack   <= 1'b1;
        ram_rdata <= rdata_hold_ui;
      end
    end
  end

  // Strict Xilinx PG150 Sequential Write FSM + Read-Priority Scheduler
  typedef enum logic [2:0] {
    UI_IDLE    = 3'd0,
    UI_WR_WDF  = 3'd1,
    UI_WR_CMD  = 3'd2,
    UI_RD_CMD  = 3'd3,
    UI_RD_WAIT = 3'd4
  } ui_state_t;
  ui_state_t    ui_state;
  logic         rd_req_pend_ui;
  logic         tx_aborted_ui;
  logic [21:0]  ui_cur_addr_q;
  logic [255:0] ui_cur_wdata_q;

  always_ff @(posedge ui_clk) begin
    if (ui_rst) begin
      soc_rst_ui_sync <= 2'b11;
      wf_wptr_g_s1_ui <= 3'd0;
      wf_wptr_g_s2_ui <= 3'd0;
      wf_rptr_ui      <= 3'd0;
      wf_rptr_gray_ui <= 3'd0;
      rd_req_sync_ui  <= 3'b000;
      rd_req_pend_ui  <= 1'b0;
      tx_aborted_ui   <= 1'b0;
      ui_state        <= UI_IDLE;
      ui_cur_addr_q   <= 22'd0;
      ui_cur_wdata_q  <= '0;
      rd_ack_tog_ui   <= 1'b0;
      rdata_hold_ui   <= '0;
    end else begin
      soc_rst_ui_sync <= {soc_rst_ui_sync[0], soc_rst};

      if (soc_rst_ui_sync[1]) begin
        // Soft reset active in soc_clk: resync pointers/toggles & drop unstarted work,
        // NEVER abort an active MIG write/read mid-flight!
        wf_wptr_g_s1_ui <= 3'd0;
        wf_wptr_g_s2_ui <= 3'd0;
        rd_req_sync_ui  <= 3'b000;
        rd_req_pend_ui  <= 1'b0;
        if (ui_state == UI_IDLE) begin
          wf_rptr_ui      <= 3'd0;
          wf_rptr_gray_ui <= 3'd0;
          rd_ack_tog_ui   <= 1'b0;
          tx_aborted_ui   <= 1'b0;
        end else begin
          tx_aborted_ui   <= 1'b1;
        end
      end else begin
        wf_wptr_g_s1_ui <= wf_wptr_gray_soc;
        wf_wptr_g_s2_ui <= wf_wptr_g_s1_ui;
        rd_req_sync_ui  <= {rd_req_sync_ui[1:0], rd_req_tog_soc};
        if (rd_req_pulse_ui) rd_req_pend_ui <= 1'b1;
      end

      case (ui_state)
        UI_IDLE: begin
          if (!soc_rst_ui_sync[1] && init_calib_complete) begin
            // Demand reads have priority over background posted writes (soc_clk already guaranteed 0 RAW!)
            if (rd_req_pend_ui || rd_req_pulse_ui) begin
              rd_req_pend_ui <= 1'b0;
              tx_aborted_ui  <= 1'b0;
              ui_cur_addr_q  <= rd_addr_hold_q;
              ui_state       <= UI_RD_CMD;
            end else if (!wf_empty_ui) begin
              tx_aborted_ui  <= 1'b0;
              ui_cur_addr_q  <= wf_addr[wf_rptr_ui[1:0]];
              ui_cur_wdata_q <= wf_data[wf_rptr_ui[1:0]];
              ui_state       <= UI_WR_WDF;
            end
          end
        end

        UI_WR_WDF: begin
          if (app_wdf_rdy)
            ui_state <= UI_WR_CMD;
        end

        UI_WR_CMD: begin
          if (app_rdy) begin
            if (!tx_aborted_ui && !soc_rst_ui_sync[1]) begin
              logic [2:0] nr;
              nr = wf_rptr_ui + 3'd1;
              wf_rptr_ui      <= nr;
              wf_rptr_gray_ui <= bin2gray(nr);
            end else begin
              wf_rptr_ui      <= 3'd0;
              wf_rptr_gray_ui <= 3'd0;
            end
            tx_aborted_ui <= 1'b0;
            ui_state      <= UI_IDLE;
          end
        end

        UI_RD_CMD: begin
          if (app_rdy)
            ui_state <= UI_RD_WAIT;
        end

        UI_RD_WAIT: begin
          if (app_rd_data_valid) begin
            rdata_hold_ui <= app_rd_data;
            if (!tx_aborted_ui && !soc_rst_ui_sync[1])
              rd_ack_tog_ui <= ~rd_ack_tog_ui;
            tx_aborted_ui <= 1'b0;
            ui_state      <= UI_IDLE;
          end
        end

        default: ui_state <= UI_IDLE;
      endcase
    end
  end

  // 128 MiB window at DDR4 base 0x0000_0000 (app_addr[28:0] step = 8 per 32B BL8)
  assign app_addr     = {4'b0000, ui_cur_addr_q, 3'b000};
  assign app_cmd      = (ui_state == UI_WR_CMD) ? 3'b000 : 3'b001;
  assign app_en       = (ui_state == UI_WR_CMD) || (ui_state == UI_RD_CMD);
  assign app_wdf_data = ui_cur_wdata_q;
  assign app_wdf_mask = 32'd0;
  assign app_wdf_wren = (ui_state == UI_WR_WDF);
  assign app_wdf_end  = app_wdf_wren;
endmodule
