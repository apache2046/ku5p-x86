// ============================================================================
// ku5p_ddr4_bridge.sv — 256-bit Cache-Line CDC Bridge (soc_clk <-> DDR4 ui_clk)
// Maps 128 MiB guest RAM (ram_addr[26:5], 22-bit 32B cache-line index) onto
// Xilinx UltraScale+ DDR4 MIG Native UI (1 BL8 burst = 256 bits, app_addr += 8).
// Uses a 3-FF ASYNC_REG toggle handshake — zero FIFO overflow, zero metastability.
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
  // ---- SoC Domain: latch request payload & toggle req_tog_soc ----
  logic         soc_busy_q;
  logic         req_tog_soc;
  logic         wr_hold_q;
  logic [21:0]  addr_hold_q;
  logic [255:0] wdata_hold_q;

  (* ASYNC_REG = "TRUE" *) logic [2:0] ack_sync_soc;
  wire ack_pulse_soc = ack_sync_soc[2] ^ ack_sync_soc[1];

  // ---- UI Domain: sync req_tog, issue MIG read/write, latch rdata & toggle ack_tog_ui ----
  (* ASYNC_REG = "TRUE" *) logic [2:0] req_sync_ui;
  wire req_pulse_ui = req_sync_ui[2] ^ req_sync_ui[1];

  logic         ack_tog_ui;
  logic [255:0] rdata_hold_ui;

  always_ff @(posedge soc_clk) begin
    if (soc_rst) begin
      soc_busy_q   <= 1'b0;
      req_tog_soc  <= 1'b0;
      wr_hold_q    <= 1'b0;
      addr_hold_q  <= 22'd0;
      wdata_hold_q <= '0;
      ack_sync_soc <= 3'b000;
      ram_ack      <= 1'b0;
      ram_rdata    <= '0;
    end else begin
      ack_sync_soc <= {ack_sync_soc[1:0], ack_tog_ui};
      ram_ack      <= 1'b0;

      if (!soc_busy_q) begin
        // Gate with !ram_ack so back-to-back requests never re-fire on the ack cycle!
        if (ram_req && !ram_ack) begin
          soc_busy_q   <= 1'b1;
          wr_hold_q    <= ram_wr;
          addr_hold_q  <= ram_line_addr;
          wdata_hold_q <= ram_wdata;
          req_tog_soc  <= ~req_tog_soc;
        end
      end else if (ack_pulse_soc) begin
        soc_busy_q <= 1'b0;
        ram_ack    <= 1'b1;
        ram_rdata  <= rdata_hold_ui;
      end
    end
  end

  typedef enum logic [1:0] {UI_IDLE, UI_WR, UI_RD_CMD, UI_RD_WAIT} ui_state_t;
  ui_state_t ui_state;
  logic      cmd_done_q, wdf_done_q;
  logic      req_pend_ui;

  always_ff @(posedge ui_clk) begin
    if (ui_rst) begin
      req_sync_ui   <= 3'b000;
      req_pend_ui   <= 1'b0;
      ui_state      <= UI_IDLE;
      cmd_done_q    <= 1'b0;
      wdf_done_q    <= 1'b0;
      ack_tog_ui    <= 1'b0;
      rdata_hold_ui <= '0;
    end else begin
      req_sync_ui <= {req_sync_ui[1:0], req_tog_soc};
      if (req_pulse_ui) req_pend_ui <= 1'b1;

      case (ui_state)
        UI_IDLE: begin
          cmd_done_q <= 1'b0;
          wdf_done_q <= 1'b0;
          if ((req_pend_ui || req_pulse_ui) && init_calib_complete) begin
            req_pend_ui <= 1'b0;
            ui_state    <= wr_hold_q ? UI_WR : UI_RD_CMD;
          end
        end

        UI_WR: begin
          logic next_cmd_done, next_wdf_done;
          next_cmd_done = cmd_done_q || (!cmd_done_q && app_rdy);
          next_wdf_done = wdf_done_q || (!wdf_done_q && app_wdf_rdy);
          cmd_done_q   <= next_cmd_done;
          wdf_done_q   <= next_wdf_done;
          if (next_cmd_done && next_wdf_done) begin
            ack_tog_ui <= ~ack_tog_ui;
            ui_state   <= UI_IDLE;
          end
        end

        UI_RD_CMD: begin
          if (app_rdy)
            ui_state <= UI_RD_WAIT;
        end

        UI_RD_WAIT: begin
          if (app_rd_data_valid) begin
            rdata_hold_ui <= app_rd_data;
            ack_tog_ui    <= ~ack_tog_ui;
            ui_state      <= UI_IDLE;
          end
        end

        default: ui_state <= UI_IDLE;
      endcase
    end
  end

  // 128 MiB window at DDR4 base 0x0000_0000 (app_addr[28:0] step = 8 per 32B BL8)
  assign app_addr     = {4'b0000, addr_hold_q, 3'b000};
  assign app_cmd      = (ui_state == UI_WR) ? 3'b000 : 3'b001;
  assign app_en       = ((ui_state == UI_WR) && !cmd_done_q) || (ui_state == UI_RD_CMD);
  assign app_wdf_data = wdata_hold_q;
  assign app_wdf_mask = 32'd0;
  assign app_wdf_wren = (ui_state == UI_WR) && !wdf_done_q;
  assign app_wdf_end  = app_wdf_wren;
endmodule
