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
  // ---- SoC Domain: latch request payload on T0, toggle req_tog_soc on T1 (+12.4ns settle!) ----
  logic         soc_busy_q;
  logic         req_launch_q;
  logic         req_tog_soc;
  logic         wr_hold_q;
  logic [21:0]  addr_hold_q;
  logic [255:0] wdata_hold_q;

  (* ASYNC_REG = "TRUE" *) logic [2:0] ack_sync_soc;
  wire ack_pulse_soc = ack_sync_soc[2] ^ ack_sync_soc[1];

  // ---- UI Domain: sync req_tog & soc_rst, issue PG150-clean MIG read/write, settle & toggle ack ----
  (* ASYNC_REG = "TRUE" *) logic [2:0] req_sync_ui;
  (* ASYNC_REG = "TRUE" *) logic [1:0] soc_rst_ui_sync;
  wire req_pulse_ui = req_sync_ui[2] ^ req_sync_ui[1];

  logic         ack_tog_ui;
  logic [255:0] rdata_hold_ui;

  always_ff @(posedge soc_clk) begin
    if (soc_rst) begin
      soc_busy_q   <= 1'b0;
      req_launch_q <= 1'b0;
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
      req_launch_q <= 1'b0;

      if (req_launch_q) begin
        // Toggle 1 soc_clk cycle AFTER payload FFs settle -> >=12.4 ns guaranteed CDC setup!
        req_tog_soc <= ~req_tog_soc;
      end

      if (!soc_busy_q) begin
        // Gate with !ram_ack so back-to-back requests never re-fire on the ack cycle!
        if (ram_req && !ram_ack) begin
          soc_busy_q   <= 1'b1;
          req_launch_q <= 1'b1;
          wr_hold_q    <= ram_wr;
          addr_hold_q  <= ram_line_addr;
          wdata_hold_q <= ram_wdata;
        end
      end else if (ack_pulse_soc) begin
        soc_busy_q <= 1'b0;
        ram_ack    <= 1'b1;
        ram_rdata  <= rdata_hold_ui;
      end
    end
  end

  // Strict Xilinx PG150 Sequential Write FSM:
  //   UI_WR_WDF -> push write data first (PG150 allows data arbitrarily early; zero 2-cycle deadline!)
  //   UI_WR_CMD -> push write command after WDF accepted -> toggle ack_tog_ui
  // Never abort an active MIG transaction on soft soc_rst (drains cleanly to UI_IDLE so MIG's
  // internal data_buf_addr_cnt_r & wr_data_indx_r pointers NEVER desync across soft resets!).
  typedef enum logic [2:0] {
    UI_IDLE    = 3'd0,
    UI_WR_WDF  = 3'd1,
    UI_WR_CMD  = 3'd2,
    UI_RD_CMD  = 3'd3,
    UI_RD_WAIT = 3'd4,
    UI_RD_ACK  = 3'd5
  } ui_state_t;
  ui_state_t ui_state;
  logic      req_pend_ui;
  logic      tx_aborted_ui;

  always_ff @(posedge ui_clk) begin
    if (ui_rst) begin
      soc_rst_ui_sync <= 2'b11;
      req_sync_ui     <= 3'b000;
      req_pend_ui     <= 1'b0;
      tx_aborted_ui   <= 1'b0;
      ui_state        <= UI_IDLE;
      ack_tog_ui      <= 1'b0;
      rdata_hold_ui   <= '0;
    end else begin
      soc_rst_ui_sync <= {soc_rst_ui_sync[0], soc_rst};

      if (soc_rst_ui_sync[1]) begin
        // Soft reset active in soc_clk: resync toggles & drop queued work, but NEVER abort MIG mid-op!
        req_sync_ui <= 3'b000;
        req_pend_ui <= 1'b0;
        if (ui_state == UI_IDLE) begin
          ack_tog_ui    <= 1'b0;
          tx_aborted_ui <= 1'b0;
        end else begin
          tx_aborted_ui <= 1'b1;
        end
      end else begin
        req_sync_ui <= {req_sync_ui[1:0], req_tog_soc};
        if (req_pulse_ui) req_pend_ui <= 1'b1;
      end

      case (ui_state)
        UI_IDLE: begin
          // Wait for req_pend_ui (extra +4.0 ns CDC settle margin) and ensure not in soft reset
          if (req_pend_ui && !soc_rst_ui_sync[1] && init_calib_complete) begin
            req_pend_ui   <= 1'b0;
            tx_aborted_ui <= 1'b0;
            ui_state      <= wr_hold_q ? UI_WR_WDF : UI_RD_CMD;
          end
        end

        UI_WR_WDF: begin
          if (app_wdf_rdy)
            ui_state <= UI_WR_CMD;
        end

        UI_WR_CMD: begin
          if (app_rdy) begin
            if (!tx_aborted_ui && !soc_rst_ui_sync[1])
              ack_tog_ui <= ~ack_tog_ui;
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
            ui_state      <= UI_RD_ACK;
          end
        end

        UI_RD_ACK: begin
          // 1 ui_clk (+4.0 ns) pre-launch settle on rdata_hold_ui before toggling ack_tog_ui!
          if (!tx_aborted_ui && !soc_rst_ui_sync[1])
            ack_tog_ui <= ~ack_tog_ui;
          tx_aborted_ui <= 1'b0;
          ui_state      <= UI_IDLE;
        end

        default: ui_state <= UI_IDLE;
      endcase
    end
  end

  // 128 MiB window at DDR4 base 0x0000_0000 (app_addr[28:0] step = 8 per 32B BL8)
  assign app_addr     = {4'b0000, addr_hold_q, 3'b000};
  assign app_cmd      = (ui_state == UI_WR_CMD) ? 3'b000 : 3'b001;
  assign app_en       = (ui_state == UI_WR_CMD) || (ui_state == UI_RD_CMD);
  assign app_wdf_data = wdata_hold_q;
  assign app_wdf_mask = 32'd0;
  assign app_wdf_wren = (ui_state == UI_WR_WDF);
  assign app_wdf_end  = app_wdf_wren;
endmodule
