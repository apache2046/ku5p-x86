// ============================================================================
// udp_disk_hid_client.sv — Pure-RTL Gigabit Ethernet ARP/IPv4/UDP Disk + HID
//                          + Console Client for Standalone ku5p-x86 PC SoC
//
// Zero Linux / Zero TCP / Zero soft CPU!
// Features:
//   - Full IEEE 802.3 Ethernet MAC RX/TX with hardware CRC-32 verification/gen
//   - Automatic ARP Responder (10.86.0.2) + Host MAC Learner (10.86.0.1)
//   - 4 KiB (8-sector) True Dual-Port BRAM Read-Ahead Cache (1 RAMB36E2):
//       * Cache Hit:  128 soc_clk cycles (~1 us), zero network traffic!
//       * Cache Miss: 1 UDP RD_REQ -> 4 x 1024B UDP RD_DATA bursts (~40 us!)
//   - Write-Through 512B Sector Write (UDP WR_REQ -> WR_ACK w/ retry timer)
//   - Low-latency UDP Keyboard (PS/2 Set-2) & Mouse (3-byte PS/2) Injection
//   - Batched UDP Boot Console Telemetry (0xE9/COM1 -> Mac host terminal)
//   - Clean 3-FF ASYNC_REG CDC between soc_clk and gmii_clk (125 MHz / 25 MHz)
// ============================================================================
module udp_disk_hid_client #(
  parameter logic [47:0] FPGA_MAC        = 48'h02_4B_55_35_50_86,
  parameter logic [31:0] FPGA_IP         = 32'h0A_0A_17_F6, // 10.10.23.246 (same /22 LAN as Mac)
  parameter logic [31:0] HOST_IP         = 32'h0A_0A_15_63, // 192.0.2.1  (default, auto-learned on INFO)
  parameter logic [15:0] UDP_PORT        = 16'd8650,
  parameter logic [27:0] DEFAULT_SECTORS = 28'd4194304,     // 2 GiB fallback
  parameter logic [23:0] RETRY_TICKS     = 24'd3_125_000    // ~25 ms @ 125 MHz (absorbs host USB/SSD jitter!)
) (
  // ---- SoC Clock Domain (pc_soc_top) ----
  input  logic        soc_clk,
  input  logic        soc_rst,

  // Unified Block Disk Backend <-> pc_ata_ide
  output logic [27:0] disk_sectors,
  input  logic        blk_rd_req,
  input  logic        blk_wr_req,
  input  logic [27:0] blk_lba,
  output logic        blk_buf_we,
  output logic [6:0]  blk_buf_waddr,
  output logic [31:0] blk_buf_wdata,
  output logic [6:0]  blk_buf_raddr,
  input  logic [31:0] blk_buf_rdata,
  output logic        blk_done,
  output logic        blk_err,

  // Virtual HID Injection -> pc_soc_top
  output logic        kbd_inj_we,
  output logic [7:0]  kbd_inj_data,
  input  logic        kbd_inj_ready,
  output logic        mouse_inj_we,
  output logic [7:0]  mouse_inj_data,
  input  logic        mouse_inj_ready,

  // Boot Console Telemetry <- pc_soc_top
  input  logic        dbg_char_we,
  input  logic [7:0]  dbg_char_data,

  // Live Video & 48 kHz Audio Capture Tap <- pc_soc_top (soc_clk domain, 0 CPU stall!)
  input  logic        vid_ce,
  input  logic        vid_de,
  input  logic        vid_vs,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic [23:0] vid_rgb,
  input  logic        vid_ilace = 1'b0,   // interlaced: this field has the rows 2n + vid_field, a picture is two fields
  input  logic        vid_field = 1'b0,
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic        aud_sample_valid,
  input  logic signed [23:0] aud_sample_l,
  input  logic signed [23:0] aud_sample_r,

  // ---- GMII Clock Domain (125 MHz @ 1G or 25 MHz @ 100M from rgmii_phy_ku5p) ----
  input  logic        gmii_clk,
  input  logic        gmii_rst,
  input  logic        gmii_rx_dv,
  input  logic        gmii_rx_valid,
  input  logic        gmii_rx_er,
  input  logic [7:0]  gmii_rxd,
  input  logic        gmii_tx_step,
  output logic        gmii_tx_en,
  output logic [7:0]  gmii_txd,

  // Status LEDs / Telemetry (gmii_clk domain)
  output logic        net_link_seen,
  output logic        net_disk_busy,
  output logic [7:0]  dbg_rx_ok_cnt,
  output logic [7:0]  dbg_tx_cnt,
  output logic [7:0]  dbg_udp_retry_cnt,
  output logic [7:0]  dbg_rx_crc_err_cnt,
  output logic [7:0]  dbg_rx_bad_seq_cnt
);
  // --------------------------------------------------------------------------
  // IEEE 802.3 Reflected CRC-32 Step Function (poly = 0xEDB88320)
  // --------------------------------------------------------------------------
  function automatic logic [31:0] crc32_byte(input logic [31:0] c, input logic [7:0] d);
    logic [31:0] r;
    r = c ^ {24'd0, d};
    for (int i = 0; i < 8; i++) begin
      r = r[0] ? ((r >> 1) ^ 32'hEDB8_8320) : (r >> 1);
    end
    return r;
  endfunction

  // --------------------------------------------------------------------------
  // Shared Dual-Port BRAMs across soc_clk <-> gmii_clk
  //   1. cache_ram: 1024 x 32-bit (4 KiB = 8 sectors) — gmii writes, soc reads/updates
  //   2. wr_ram:    128  x 32-bit (512 B = 1 sector)  — soc writes, gmii reads
  //   3. fb_buf:    2048 x 16-bit (2 x 1024px RGB565) — soc writes, gmii streams UDP!
  // --------------------------------------------------------------------------
  (* ram_style = "block" *) logic [31:0] cache_ram [0:1023];
  (* ram_style = "distributed" *) logic [31:0] wr_ram [0:127];
  (* ram_style = "block" *) logic [15:0] fb_buf [0:2047];

  // Shared cross-domain request registers (stable >=1 soc_clk cycle before toggle fires!)
  logic        req_launch_soc_q;
  logic        req_tog_soc_q;
  logic        req_is_wr_q;
  logic [27:0] req_lba_q;
  logic [15:0] req_seq_q;

  logic        done_tog_gmii_q;
  logic [27:0] info_sectors_gmii_q;
  logic        info_tog_gmii_q;

  // ==========================================================================
  // 1. SoC Clock Domain: 4 KiB Cache Hit/Miss + IDE Sector Transfer FSM
  // ==========================================================================
  typedef enum logic [2:0] {
    S_IDLE     = 3'd0,
    S_RD_HIT   = 3'd1,
    S_RD_MISS  = 3'd2,
    S_WR_COPY  = 3'd3,
    S_WR_WAIT  = 3'd4
  } soc_st_t;

  soc_st_t     soc_st_q;
  logic        cache_valid_q;
  logic [24:0] cache_tag_q;     // blk_lba[27:3]
  logic [27:0] cur_lba_q;
  logic        req_aborted_q;   // 1 if IDE dropped req (SRST) while GMII transaction was in flight!
  logic [7:0]  copy_idx_q;      // 0..128 (pipeline stage for 1-cycle BRAM read)
  logic        rd_pipe_v_q;
  logic [6:0]  rd_pipe_addr_q;
  logic [31:0] cache_rd_q;

  (* ASYNC_REG = "TRUE" *) logic [2:0] done_sync_soc_q;
  wire done_pulse_soc = done_sync_soc_q[2] ^ done_sync_soc_q[1];

  (* ASYNC_REG = "TRUE" *) logic [2:0] info_sync_soc_q;
  wire info_pulse_soc = info_sync_soc_q[2] ^ info_sync_soc_q[1];

  // Port B of cache_ram (soc_clk domain): pure read-only SDP BRAM port, gated to S_RD_HIT
  // so Port B never reads concurrently with async gmii_clk Port A writes during S_RD_MISS!
  wire [9:0] soc_cache_raddr = {cur_lba_q[2:0], copy_idx_q[6:0]};
  always_ff @(posedge soc_clk) begin
    if (soc_st_q == S_RD_HIT && copy_idx_q < 8'd128)
      cache_rd_q <= cache_ram[soc_cache_raddr];
  end

  assign blk_buf_raddr = copy_idx_q[6:0];
  assign blk_buf_we    = rd_pipe_v_q && blk_rd_req;
  assign blk_buf_waddr = rd_pipe_addr_q;
  assign blk_buf_wdata = cache_rd_q;
  assign blk_err       = 1'b0;

  always_ff @(posedge soc_clk) begin
    blk_done         <= 1'b0;
    rd_pipe_v_q      <= 1'b0;
    req_launch_soc_q <= 1'b0;

    if (soc_rst) begin
      soc_st_q         <= S_IDLE;
      cache_valid_q    <= 1'b0;
      cache_tag_q      <= 25'd0;
      cur_lba_q        <= 28'd0;
      req_aborted_q    <= 1'b0;
      copy_idx_q       <= 8'd0;
      rd_pipe_addr_q   <= 7'd0;
      req_launch_soc_q <= 1'b0;
      req_tog_soc_q    <= 1'b0;
      req_is_wr_q      <= 1'b0;
      req_lba_q        <= 28'd0;
      req_seq_q        <= 16'd1;
      done_sync_soc_q  <= 3'd0;
      info_sync_soc_q  <= 3'd0;
      disk_sectors     <= DEFAULT_SECTORS;
    end else begin
      done_sync_soc_q <= {done_sync_soc_q[1:0], done_tog_gmii_q};
      info_sync_soc_q <= {info_sync_soc_q[1:0], info_tog_gmii_q};
      if (info_pulse_soc && info_sectors_gmii_q != 28'd0)
        disk_sectors <= info_sectors_gmii_q;
      if (req_launch_soc_q)
        req_tog_soc_q <= ~req_tog_soc_q;

      case (soc_st_q)
        S_IDLE: begin
          if (blk_rd_req && !blk_done) begin
            cur_lba_q  <= blk_lba;
            copy_idx_q <= 8'd0;
            if (cache_valid_q && (blk_lba[27:3] == cache_tag_q)) begin
              soc_st_q <= S_RD_HIT;
            end else begin
              req_is_wr_q      <= 1'b0;
              req_lba_q        <= {blk_lba[27:3], 3'b000}; // 8-sector aligned 4 KiB fetch!
              req_seq_q        <= req_seq_q + 16'd1;
              req_launch_soc_q <= 1'b1;
              req_aborted_q    <= 1'b0;
              soc_st_q         <= S_RD_MISS;
            end
          end else if (blk_wr_req && !blk_done) begin
            cur_lba_q     <= blk_lba;
            copy_idx_q    <= 8'd0;
            req_aborted_q <= 1'b0;
            if (cache_valid_q && (blk_lba[27:3] == cache_tag_q))
              cache_valid_q <= 1'b0;
            soc_st_q   <= S_WR_COPY;
          end
        end

        S_RD_MISS: begin
          if (!blk_rd_req)
            req_aborted_q <= 1'b1;
          if (done_pulse_soc) begin
            cache_valid_q <= 1'b1;
            cache_tag_q   <= cur_lba_q[27:3];
            copy_idx_q    <= 8'd0;
            req_aborted_q <= 1'b0;
            // If IDE asserted SRST mid-flight (!blk_rd_req or LBA changed), keep cache warm & return to S_IDLE!
            soc_st_q      <= (!req_aborted_q && blk_rd_req && (blk_lba == cur_lba_q)) ? S_RD_HIT : S_IDLE;
          end
        end

        S_RD_HIT: begin
          if (!blk_rd_req) begin
            soc_st_q <= S_IDLE;
          end else if (copy_idx_q < 8'd128) begin
            // Stream 128 dwords from cache_ram into pc_ata_ide's 512B sector buffer
            rd_pipe_v_q    <= 1'b1;
            rd_pipe_addr_q <= copy_idx_q[6:0];
            copy_idx_q     <= copy_idx_q + 8'd1;
          end else begin
            // Last dword was pushed on previous cycle via rd_pipe_v_q
            blk_done <= 1'b1;
            soc_st_q <= S_IDLE;
          end
        end

        S_WR_COPY: begin
          if (!blk_wr_req) begin
            soc_st_q <= S_IDLE;
          end else begin
            // Copy 128 dwords from pc_ata_ide's sector buffer into wr_ram (combinational rdata)
            wr_ram[copy_idx_q[6:0]] <= blk_buf_rdata;
            if (copy_idx_q == 8'd127) begin
              req_is_wr_q      <= 1'b1;
              req_lba_q        <= cur_lba_q;
              req_seq_q        <= req_seq_q + 16'd1;
              req_launch_soc_q <= 1'b1;
              soc_st_q         <= S_WR_WAIT;
            end else begin
              copy_idx_q <= copy_idx_q + 8'd1;
            end
          end
        end

        S_WR_WAIT: begin
          if (!blk_wr_req)
            req_aborted_q <= 1'b1;
          if (done_pulse_soc) begin
            if (!req_aborted_q && blk_wr_req && (blk_lba == cur_lba_q)) blk_done <= 1'b1;
            req_aborted_q <= 1'b0;
            soc_st_q      <= S_IDLE;
          end
        end

        default: soc_st_q <= S_IDLE;
      endcase
    end
  end

  // ==========================================================================
  // 2. HID CDC (gmii_clk -> soc_clk): Keyboard & Mouse 32-byte FIFOs + Toggle
  // ==========================================================================
  logic [7:0] kbd_fifo_gmii [0:31];
  logic [4:0] kbd_wptr_g, kbd_rptr_g;
  logic       kbd_tog_g_q;
  logic [7:0] kbd_hold_g_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] kbd_ack_sync_g_q;
  logic       kbd_ack_soc_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] kbd_tog_sync_s_q;
  logic       kbd_pend_s_q;
  logic [7:0] kbd_byte_s_q;

  logic [7:0] mse_fifo_gmii [0:31];
  logic [4:0] mse_wptr_g, mse_rptr_g;
  logic       mse_tog_g_q;
  logic [7:0] mse_hold_g_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] mse_ack_sync_g_q;
  logic       mse_ack_soc_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] mse_tog_sync_s_q;
  logic       mse_pend_s_q;
  logic [7:0] mse_byte_s_q;

  always_ff @(posedge soc_clk) begin
    kbd_inj_we   <= 1'b0;
    mouse_inj_we <= 1'b0;
    if (soc_rst) begin
      kbd_tog_sync_s_q <= 3'd0; kbd_ack_soc_q <= 1'b0; kbd_pend_s_q <= 1'b0; kbd_byte_s_q <= 8'd0;
      mse_tog_sync_s_q <= 3'd0; mse_ack_soc_q <= 1'b0; mse_pend_s_q <= 1'b0; mse_byte_s_q <= 8'd0;
      kbd_inj_data     <= 8'd0; mouse_inj_data <= 8'd0;
    end else begin
      kbd_tog_sync_s_q <= {kbd_tog_sync_s_q[1:0], kbd_tog_g_q};
      if (kbd_tog_sync_s_q[2] ^ kbd_tog_sync_s_q[1]) begin
        kbd_pend_s_q <= 1'b1;
        kbd_byte_s_q <= kbd_hold_g_q;
      end else if (kbd_pend_s_q && kbd_inj_ready) begin
        kbd_inj_we    <= 1'b1;
        kbd_inj_data  <= kbd_byte_s_q;
        kbd_pend_s_q  <= 1'b0;
        kbd_ack_soc_q <= ~kbd_ack_soc_q;
      end

      mse_tog_sync_s_q <= {mse_tog_sync_s_q[1:0], mse_tog_g_q};
      if (mse_tog_sync_s_q[2] ^ mse_tog_sync_s_q[1]) begin
        mse_pend_s_q <= 1'b1;
        mse_byte_s_q <= mse_hold_g_q;
      end else if (mse_pend_s_q && mouse_inj_ready) begin
        mouse_inj_we   <= 1'b1;
        mouse_inj_data <= mse_byte_s_q;
        mse_pend_s_q   <= 1'b0;
        mse_ack_soc_q  <= ~mse_ack_soc_q;
      end
    end
  end

  // Console Telemetry CDC (soc_clk -> gmii_clk): 64-byte FIFO on soc_clk + toggle
  logic [7:0] con_fifo_s [0:63];
  logic [5:0] con_wptr_s, con_rptr_s;
  logic       con_tog_s_q, con_busy_s_q;
  logic [7:0] con_hold_s_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] con_ack_sync_s_q;
  logic       con_ack_g_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] con_tog_sync_g_q;

  // Live Framebuffer RGB565 Scanline Capture + 48 kHz Audio Peak Meter (soc_clk -> gmii_clk)
  logic        fb_req_tog_g_q;
  logic [15:0] fb_req_seq_g_q;
  logic [10:0] fb_req_ystart_g_q, fb_req_yend_g_q;
  (* ASYNC_REG = "TRUE" *) logic [2:0] fb_req_sync_s_q;
  wire fb_req_pulse_s = fb_req_sync_s_q[2] ^ fb_req_sync_s_q[1];

  typedef enum logic [1:0] { FB_IDLE = 2'd0, FB_WAIT_VS = 2'd1, FB_ACTIVE = 2'd2 } fb_st_t;
  fb_st_t      fb_st_q;
  logic        fb_bank_q, fb_vid_de_prev_q, fb_vid_vs_prev_q;
  logic [10:0] fb_cur_x_q, fb_cur_y_q, fb_frame_w_q, fb_frame_h_q;
  logic [15:0] fb_cap_seq_q;
  logic [10:0] fb_cap_ystart_q, fb_cap_yend_q;
  logic [15:0] aud_peak_acc_q, aud_nz_acc_q;

  // Cross-domain scanline/done handoff registers (stable before fb_line_tog_s_q toggles!)
  logic        fb_line_tog_s_q;
  logic        fb_tx_is_done_s_q;
  logic        fb_tx_bank_s_q;
  logic [15:0] fb_tx_seq_s_q;
  logic [10:0] fb_tx_y_s_q, fb_tx_w_s_q, fb_tx_h_s_q;
  logic [15:0] fb_tx_aud_peak_s_q, fb_tx_aud_nz_s_q;

  wire [15:0] vid_rgb565_w = {vid_rgb[23:19], vid_rgb[15:10], vid_rgb[7:3]};
  logic       fb_2nd_q;                   // the second field of the picture
  wire [10:0] fb_row_w = vid_ilace ? {fb_cur_y_q[9:0], vid_field} : fb_cur_y_q;
  wire        fb_in_window_w = (fb_st_q == FB_ACTIVE) &&
                               (fb_row_w >= fb_cap_ystart_q) &&
                               ((fb_cap_yend_q == 11'd0) || (fb_row_w <= fb_cap_yend_q));
  wire        fb_wr_en_w = vid_ce && vid_de && fb_in_window_w && (fb_cur_x_q < 11'd1024);

  always_ff @(posedge soc_clk) begin
    if (fb_wr_en_w)
      fb_buf[{fb_bank_q, fb_cur_x_q[9:0]}] <= vid_rgb565_w;
  end

  always_ff @(posedge soc_clk) begin
    if (soc_rst) begin
      fb_req_sync_s_q  <= 3'd0;
      fb_st_q          <= FB_IDLE;
      fb_2nd_q         <= 1'b0;
      fb_bank_q        <= 1'b0;
      fb_vid_de_prev_q <= 1'b0;
      fb_vid_vs_prev_q <= 1'b0;
      fb_cur_x_q       <= 11'd0;
      fb_cur_y_q       <= 11'd0;
      fb_frame_w_q     <= 11'd640;
      fb_frame_h_q     <= 11'd480;
      fb_cap_seq_q     <= 16'd0;
      fb_cap_ystart_q  <= 11'd0;
      fb_cap_yend_q    <= 11'd0;
      aud_peak_acc_q   <= 16'd0;
      aud_nz_acc_q     <= 16'd0;
      fb_line_tog_s_q  <= 1'b0;
      fb_tx_is_done_s_q <= 1'b0;
      fb_tx_bank_s_q   <= 1'b0;
      fb_tx_seq_s_q    <= 16'd0;
      fb_tx_y_s_q      <= 11'd0;
      fb_tx_w_s_q      <= 11'd0;
      fb_tx_h_s_q      <= 11'd0;
      fb_tx_aud_peak_s_q <= 16'd0;
      fb_tx_aud_nz_s_q <= 16'd0;
    end else begin
      fb_req_sync_s_q <= {fb_req_sync_s_q[1:0], fb_req_tog_g_q};

      // Audio Peak & Activity Accumulator (reset each video frame!)
      if (aud_sample_valid) begin
        logic [15:0] abs_l, abs_r, pk;
        abs_l = aud_sample_l[23] ? (16'd0 - aud_sample_l[23:8]) : aud_sample_l[23:8];
        abs_r = aud_sample_r[23] ? (16'd0 - aud_sample_r[23:8]) : aud_sample_r[23:8];
        pk    = (abs_l >= abs_r) ? abs_l : abs_r;
        if (pk > aud_peak_acc_q) aud_peak_acc_q <= pk;
        if ((aud_sample_l != 24'sd0 || aud_sample_r != 24'sd0) && (aud_nz_acc_q != 16'hFFFF))
          aud_nz_acc_q <= aud_nz_acc_q + 16'd1;
      end

      // Arm new snapshot from host UDP FB_SNAP_REQ
      if (fb_req_pulse_s) begin
        fb_cap_seq_q    <= fb_req_seq_g_q;
        fb_cap_ystart_q <= fb_req_ystart_g_q;
        fb_cap_yend_q   <= fb_req_yend_g_q;
        fb_st_q         <= FB_WAIT_VS;
      end

      // Live S3 Video Raster Tracker & Scanline Ping-Pong Handoff
      if (vid_ce) begin
        fb_vid_de_prev_q <= vid_de;
        fb_vid_vs_prev_q <= vid_vs;

        if (vid_vs && !fb_vid_vs_prev_q) begin
          // Rising edge of VSYNC = frame boundary!
          if (fb_cur_y_q != 11'd0) fb_frame_h_q <= fb_cur_y_q;
          fb_cur_x_q       <= 11'd0;
          fb_cur_y_q       <= 11'd0;
          aud_peak_acc_q   <= 16'd0;
          aud_nz_acc_q     <= 16'd0;
          if (fb_st_q == FB_WAIT_VS) begin
            fb_bank_q <= 1'b0;
            fb_2nd_q  <= 1'b0;
            fb_st_q   <= FB_ACTIVE;
          end else if ((fb_st_q == FB_ACTIVE) && vid_ilace && !fb_2nd_q) begin
            fb_2nd_q  <= 1'b1;
          end else if (fb_st_q == FB_ACTIVE) begin
            fb_tx_is_done_s_q  <= 1'b1;
            fb_tx_seq_s_q      <= fb_cap_seq_q;
            fb_tx_w_s_q        <= (fb_frame_w_q > 11'd1024) ? 11'd1024 : fb_frame_w_q;
            fb_tx_h_s_q        <= vid_ilace ? {fb_cur_y_q[9:0], 1'b0} : fb_cur_y_q;
            fb_tx_aud_peak_s_q <= aud_peak_acc_q;
            fb_tx_aud_nz_s_q   <= aud_nz_acc_q;
            fb_line_tog_s_q    <= ~fb_line_tog_s_q;
            fb_st_q            <= FB_IDLE;
          end
        end else if (vid_de) begin
          if (fb_cur_x_q != 11'h7FF) fb_cur_x_q <= fb_cur_x_q + 11'd1;
        end else if (fb_vid_de_prev_q) begin
          // Falling edge of DE = end of active scanline!
          if (fb_cur_x_q != 11'd0) begin
            fb_frame_w_q <= (fb_cur_x_q > 11'd1024) ? 11'd1024 : fb_cur_x_q;
            if (fb_in_window_w) begin
              fb_tx_is_done_s_q <= 1'b0;
              fb_tx_bank_s_q    <= fb_bank_q;
              fb_tx_seq_s_q     <= fb_cap_seq_q;
              fb_tx_y_s_q       <= fb_row_w;
              fb_tx_w_s_q       <= (fb_cur_x_q > 11'd1024) ? 11'd1024 : fb_cur_x_q;
              fb_tx_h_s_q       <= vid_ilace ? {fb_frame_h_q[9:0], 1'b0} : fb_frame_h_q;
              fb_line_tog_s_q   <= ~fb_line_tog_s_q;
              fb_bank_q         <= ~fb_bank_q;
            end
            if (fb_cur_y_q != 11'h7FF) fb_cur_y_q <= fb_cur_y_q + 11'd1;
          end
          fb_cur_x_q <= 11'd0;
        end else begin
          fb_cur_x_q <= 11'd0;
        end
      end
    end
  end

  always_ff @(posedge soc_clk) begin
    if (soc_rst) begin
      con_wptr_s       <= 6'd0;
      con_rptr_s       <= 6'd0;
      con_tog_s_q      <= 1'b0;
      con_busy_s_q     <= 1'b0;
      con_hold_s_q     <= 8'd0;
      con_ack_sync_s_q <= 3'd0;
    end else begin
      con_ack_sync_s_q <= {con_ack_sync_s_q[1:0], con_ack_g_q};
      if (dbg_char_we && ((con_wptr_s + 6'd1) != con_rptr_s)) begin
        con_fifo_s[con_wptr_s] <= dbg_char_data;
        con_wptr_s             <= con_wptr_s + 6'd1;
      end
      if (!con_busy_s_q && (con_wptr_s != con_rptr_s)) begin
        con_hold_s_q <= con_fifo_s[con_rptr_s];
        con_rptr_s   <= con_rptr_s + 6'd1;
        con_busy_s_q <= 1'b1;
        con_tog_s_q  <= ~con_tog_s_q;
      end else if (con_busy_s_q && (con_ack_sync_s_q[2] ^ con_ack_sync_s_q[1])) begin
        con_busy_s_q <= 1'b0;
      end
    end
  end

  // ==========================================================================
  // 3. GMII Clock Domain: Ethernet RX Parser + ARP + UDP Disk/HID/Console TX
  // ==========================================================================
  (* ASYNC_REG = "TRUE" *) logic [2:0] req_sync_g_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0] soc_rst_g_sync;
  wire req_pulse_g = !soc_rst_g_sync[1] && (req_sync_g_q[2] ^ req_sync_g_q[1]);

  logic [47:0] host_mac_q;
  logic [31:0] host_ip_q;
  logic        host_mac_valid_q;
  assign net_link_seen = host_mac_valid_q;

  // Disk Transaction State (gmii_clk domain)
  logic        disk_active_q;
  logic        disk_is_wr_q;
  logic [27:0] disk_lba_q;
  logic [15:0] disk_seq_q;
  logic [3:0]  rd_chunk_mask_q;  // 4 chunks (bits 0..3) received for 4 KiB read!
  logic [23:0] retry_cnt_q;
  logic        need_disk_tx_q;
  logic        need_arp_rep_q;
  logic [47:0] arp_rep_mac_q;
  logic [31:0] arp_rep_ip_q;
  logic        need_arp_req_q;

  assign net_disk_busy = disk_active_q;

  // Console batch buffer in gmii_clk (up to 32 bytes per UDP CONSOLE packet)
  logic [7:0]  con_buf_g [0:31];
  logic [5:0]  con_len_g_q;
  logic [18:0] con_flush_cnt_q;
  logic        need_con_tx_q;

  // ---- Ethernet RX Parser (gmii_clk) ----
  typedef enum logic [1:0] {
    RX_IDLE = 2'd0,
    RX_PRE  = 2'd1,
    RX_BODY = 2'd2
  } rx_st_t;

  rx_st_t      rx_st_q;
  logic [11:0] rx_pos_q;      // byte index starting at Eth Dst MAC (0)
  logic [31:0] rx_crc_q;
  logic [47:0] rx_dst_mac_q, rx_src_mac_q;
  logic [7:0]  rx_eth_type_hi_q;
  logic        rx_is_arp_q, rx_is_udp_q, rx_ip_ihl_ok_q;
  logic [15:0] rx_arp_op_q;
  logic [47:0] rx_arp_sha_q;
  logic [31:0] rx_arp_spa_q, rx_arp_tpa_q;
  logic [7:0]  rx_ip_proto_q;
  logic [31:0] rx_ip_src_q, rx_ip_dst_q;
  logic [15:0] rx_udp_dport_q;
  // KU5P App Header (bytes 42..57 of Eth frame)
  logic [31:0] rx_magic_q;
  logic [7:0]  rx_app_type_q, rx_app_sub_q;
  logic [15:0] rx_app_seq_q;
  logic [27:0] rx_app_lba_q;
  logic [23:0] rx_dw_acc_q;

  // Pending RX-to-commit staging (applied ONLY when CRC-32 passes at end of frame!)
  logic        rx_rd_chunk_ok_q;
  logic [1:0]  rx_rd_chunk_idx_q;
  logic        rx_wr_ack_ok_q;
  logic        rx_info_ok_q;
  logic [27:0] rx_info_secs_q;
  logic        rx_kbd_ok_q, rx_mse_ok_q, rx_fb_req_ok_q;
  logic [5:0]  rx_hid_len_q;
  logic [7:0]  rx_hid_tmp [0:31];

  // GMII-side Framebuffer TX Handoff State
  (* ASYNC_REG = "TRUE" *) logic [2:0] fb_line_sync_g_q;
  wire fb_line_pulse_g = !soc_rst_g_sync[1] && (fb_line_sync_g_q[2] ^ fb_line_sync_g_q[1]);
  logic        need_fb_line_q, need_fb_done_q;
  logic        g_fb_bank_q, g_fb_chunk_q;
  logic [15:0] g_fb_seq_q, g_fb_aud_peak_q, g_fb_aud_nz_q;
  logic [10:0] g_fb_y_q, g_fb_w_q, g_fb_h_q;

  // Port A of cache_ram (gmii_clk write during RD_DATA payload, bytes 58..1081)
  logic        gmii_cache_we;
  logic [9:0]  gmii_cache_waddr;
  logic [31:0] gmii_cache_wdata;
  always_ff @(posedge gmii_clk) begin
    if (gmii_cache_we)
      cache_ram[gmii_cache_waddr] <= gmii_cache_wdata;
  end

  wire rx_mac_ok = (rx_dst_mac_q == FPGA_MAC) || (rx_dst_mac_q == 48'hFFFF_FFFF_FFFF);
  wire rx_udp_ok = rx_is_udp_q && rx_ip_ihl_ok_q && rx_mac_ok && (rx_ip_proto_q == 8'd17) &&
                   (rx_ip_dst_q == FPGA_IP) && (rx_udp_dport_q == UDP_PORT) &&
                   (rx_magic_q == 32'h5035_554B); // "KU5P" LE

  // HID dequeue from gmii_clk FIFO -> soc_clk toggle + 1-byte/cycle RX burst drainer
  // (avoids 32x32 barrel-shifted parallel FIFO write muxes -> saves ~18,000 LUTs!)
  logic       kbd_inflight_g_q, mse_inflight_g_q;
  logic [1:0] hid_drain_kind_q; // 0=idle, 1=kbd, 2=mse
  logic [4:0] hid_drain_idx_q;
  logic [5:0] hid_drain_rem_q;
  logic       wr_ack_pend_g_q;
  logic       con_pend_g_q;

  always_ff @(posedge gmii_clk) begin
    gmii_cache_we <= 1'b0;

    if (gmii_rst) begin
      rx_st_q            <= RX_IDLE;
      rx_pos_q           <= 12'd0;
      rx_crc_q           <= 32'hFFFF_FFFF;
      rx_dst_mac_q       <= 48'd0;
      rx_src_mac_q       <= 48'd0;
      rx_eth_type_hi_q   <= 8'd0;
      rx_is_arp_q        <= 1'b0;
      rx_is_udp_q        <= 1'b0;
      rx_ip_ihl_ok_q     <= 1'b0;
      rx_arp_op_q        <= 16'd0;
      rx_arp_sha_q       <= 48'd0;
      rx_arp_spa_q       <= 32'd0;
      rx_arp_tpa_q       <= 32'd0;
      rx_ip_proto_q      <= 8'd0;
      rx_ip_src_q        <= 32'd0;
      rx_ip_dst_q        <= 32'd0;
      rx_udp_dport_q     <= 16'd0;
      rx_magic_q         <= 32'd0;
      rx_app_type_q      <= 8'd0;
      rx_app_sub_q       <= 8'd0;
      rx_app_seq_q       <= 16'd0;
      rx_app_lba_q       <= 28'd0;
      rx_dw_acc_q        <= 24'd0;
      rx_rd_chunk_ok_q   <= 1'b0;
      rx_rd_chunk_idx_q  <= 2'd0;
      rx_wr_ack_ok_q     <= 1'b0;
      rx_info_ok_q       <= 1'b0;
      rx_info_secs_q     <= 28'd0;
      rx_kbd_ok_q        <= 1'b0;
      rx_mse_ok_q        <= 1'b0;
      rx_fb_req_ok_q     <= 1'b0;
      rx_hid_len_q       <= 6'd0;
      fb_req_tog_g_q     <= 1'b0;
      fb_req_seq_g_q     <= 16'd0;
      fb_req_ystart_g_q  <= 11'd0;
      fb_req_yend_g_q    <= 11'd0;
      fb_line_sync_g_q   <= 3'd0;
      need_fb_line_q     <= 1'b0;
      need_fb_done_q     <= 1'b0;
      g_fb_bank_q        <= 1'b0;
      g_fb_chunk_q       <= 1'b0;
      g_fb_seq_q         <= 16'd0;
      g_fb_y_q           <= 11'd0;
      g_fb_w_q           <= 11'd0;
      g_fb_h_q           <= 11'd0;
      g_fb_aud_peak_q    <= 16'd0;
      g_fb_aud_nz_q      <= 16'd0;

      req_sync_g_q       <= 3'd0;
      soc_rst_g_sync     <= 2'b11;
      host_mac_q         <= 48'hFFFF_FFFF_FFFF;
      host_ip_q          <= HOST_IP;
      host_mac_valid_q   <= 1'b0;
      disk_active_q      <= 1'b0;
      disk_is_wr_q       <= 1'b0;
      disk_lba_q         <= 28'd0;
      disk_seq_q         <= 16'd0;
      rd_chunk_mask_q    <= 4'd0;
      retry_cnt_q        <= 24'd0;
      need_disk_tx_q     <= 1'b0;
      need_arp_rep_q     <= 1'b0;
      arp_rep_mac_q      <= 48'd0;
      arp_rep_ip_q       <= 32'd0;
      need_arp_req_q     <= 1'b0;
      done_tog_gmii_q    <= 1'b0;
      info_sectors_gmii_q<= DEFAULT_SECTORS;
      info_tog_gmii_q    <= 1'b0;

      kbd_wptr_g         <= 5'd0; kbd_rptr_g <= 5'd0;
      kbd_tog_g_q        <= 1'b0; kbd_hold_g_q <= 8'd0;
      kbd_ack_sync_g_q   <= 3'd0; kbd_inflight_g_q <= 1'b0;
      mse_wptr_g         <= 5'd0; mse_rptr_g <= 5'd0;
      mse_tog_g_q        <= 1'b0; mse_hold_g_q <= 8'd0;
      mse_ack_sync_g_q   <= 3'd0; mse_inflight_g_q <= 1'b0;
      hid_drain_kind_q   <= 2'd0;
      hid_drain_idx_q    <= 5'd0;
      hid_drain_rem_q    <= 6'd0;

      con_tog_sync_g_q   <= 3'd0; con_ack_g_q <= 1'b0;
      con_len_g_q        <= 6'd0; con_flush_cnt_q <= 19'd0;
      need_con_tx_q      <= 1'b0;
      wr_ack_pend_g_q    <= 1'b0;
      con_pend_g_q       <= 1'b0;
      dbg_rx_ok_cnt      <= 8'd0;
      dbg_udp_retry_cnt  <= 8'd0;
      dbg_rx_crc_err_cnt <= 8'd0;
      dbg_rx_bad_seq_cnt <= 8'd0;
    end else begin
      soc_rst_g_sync   <= {soc_rst_g_sync[0], soc_rst};
      req_sync_g_q     <= soc_rst_g_sync[1] ? 3'd0 : {req_sync_g_q[1:0], req_tog_soc_q};
      fb_line_sync_g_q <= soc_rst_g_sync[1] ? 3'd0 : {fb_line_sync_g_q[1:0], fb_line_tog_s_q};
      kbd_ack_sync_g_q <= soc_rst_g_sync[1] ? 3'd0 : {kbd_ack_sync_g_q[1:0], kbd_ack_soc_q};
      mse_ack_sync_g_q <= soc_rst_g_sync[1] ? 3'd0 : {mse_ack_sync_g_q[1:0], mse_ack_soc_q};
      con_tog_sync_g_q <= soc_rst_g_sync[1] ? 3'd0 : {con_tog_sync_g_q[1:0], con_tog_s_q};

      // Clear TX trigger flags once TX FSM accepts them
      if (tx_accept_arp_rep) need_arp_rep_q <= 1'b0;
      if (tx_accept_arp_req) need_arp_req_q <= 1'b0;
      if (tx_accept_disk)    need_disk_tx_q <= 1'b0;
      if (tx_accept_fb_line) begin
        if (!g_fb_chunk_q && (g_fb_w_q > 11'd512)) begin
          g_fb_chunk_q <= 1'b1;
        end else begin
          need_fb_line_q <= 1'b0;
          g_fb_chunk_q   <= 1'b0;
        end
      end
      if (tx_accept_fb_done) need_fb_done_q <= 1'b0;
      if (tx_accept_con) begin
        need_con_tx_q   <= 1'b0;
        con_len_g_q     <= 6'd0;
        con_flush_cnt_q <= 19'd0;
      end

      // Framebuffer scanline / frame-done arrival from soc_clk
      if (soc_rst_g_sync[1]) begin
        need_fb_line_q <= 1'b0;
        need_fb_done_q <= 1'b0;
        g_fb_chunk_q   <= 1'b0;
      end else if (fb_line_pulse_g && host_mac_valid_q) begin
        g_fb_seq_q <= fb_tx_seq_s_q;
        g_fb_w_q   <= fb_tx_w_s_q;
        g_fb_h_q   <= fb_tx_h_s_q;
        if (fb_tx_is_done_s_q) begin
          g_fb_aud_peak_q <= fb_tx_aud_peak_s_q;
          g_fb_aud_nz_q   <= fb_tx_aud_nz_s_q;
          need_fb_done_q  <= 1'b1;
        end else begin
          g_fb_bank_q    <= fb_tx_bank_s_q;
          g_fb_y_q       <= fb_tx_y_s_q;
          g_fb_chunk_q   <= 1'b0;
          need_fb_line_q <= 1'b1;
        end
      end

      // Console byte arrival from soc_clk (latch con_pend_g_q; wait until PKT_CONSOLE finishes reading con_buf_g!)
      if (soc_rst_g_sync[1]) begin
        con_ack_g_q     <= 1'b0;
        con_pend_g_q    <= 1'b0;
        need_con_tx_q   <= 1'b0;
        con_len_g_q     <= 6'd0;
        con_flush_cnt_q <= 19'd0;
      end else begin
        logic con_tx_busy_g;
        con_tx_busy_g = need_con_tx_q || ((tx_st_q != TX_IDLE) && (tx_pkt_q == PKT_CONSOLE));
        if (con_tog_sync_g_q[2] ^ con_tog_sync_g_q[1])
          con_pend_g_q <= 1'b1;
        if ((con_pend_g_q || (con_tog_sync_g_q[2] ^ con_tog_sync_g_q[1])) && !con_tx_busy_g) begin
          con_pend_g_q <= 1'b0;
          con_ack_g_q  <= ~con_ack_g_q;
          if (con_len_g_q < 6'd32) begin
            con_buf_g[con_len_g_q[4:0]] <= con_hold_s_q;
            con_len_g_q                 <= con_len_g_q + 6'd1;
            con_flush_cnt_q             <= 19'd0;
            if ((con_len_g_q == 6'd31) || (con_hold_s_q == 8'h0A)) begin
              if (host_mac_valid_q) need_con_tx_q <= 1'b1;
            end
          end
        end else if (con_len_g_q != 6'd0 && !con_tx_busy_g) begin
          if (con_flush_cnt_q == 19'd250_000) begin // ~2 ms idle flush @ 125 MHz
            if (host_mac_valid_q) need_con_tx_q <= 1'b1;
            else                  con_len_g_q   <= 6'd0;
            con_flush_cnt_q <= 19'd0;
          end else begin
            con_flush_cnt_q <= con_flush_cnt_q + 19'd1;
          end
        end
      end

      // HID FIFOs -> soc_clk toggle handshake (resync cleanly on soft soc_rst!)
      if (soc_rst_g_sync[1]) begin
        kbd_wptr_g       <= 5'd0; kbd_rptr_g       <= 5'd0;
        kbd_tog_g_q      <= 1'b0; kbd_inflight_g_q <= 1'b0;
        mse_wptr_g       <= 5'd0; mse_rptr_g       <= 5'd0;
        mse_tog_g_q      <= 1'b0; mse_inflight_g_q <= 1'b0;
        hid_drain_kind_q <= 2'd0; hid_drain_rem_q  <= 6'd0;
        fb_req_tog_g_q   <= 1'b0;
      end else begin
        if (kbd_inflight_g_q && (kbd_ack_sync_g_q[2] ^ kbd_ack_sync_g_q[1]))
          kbd_inflight_g_q <= 1'b0;
        else if (!kbd_inflight_g_q && (kbd_wptr_g != kbd_rptr_g)) begin
          kbd_hold_g_q     <= kbd_fifo_gmii[kbd_rptr_g];
          kbd_rptr_g       <= kbd_rptr_g + 5'd1;
          kbd_inflight_g_q <= 1'b1;
          kbd_tog_g_q      <= ~kbd_tog_g_q;
        end

        if (mse_inflight_g_q && (mse_ack_sync_g_q[2] ^ mse_ack_sync_g_q[1]))
          mse_inflight_g_q <= 1'b0;
        else if (!mse_inflight_g_q && (mse_wptr_g != mse_rptr_g)) begin
          mse_hold_g_q     <= mse_fifo_gmii[mse_rptr_g];
          mse_rptr_g       <= mse_rptr_g + 5'd1;
          mse_inflight_g_q <= 1'b1;
          mse_tog_g_q      <= ~mse_tog_g_q;
        end

        // 1-byte/cycle drain from rx_hid_tmp into kbd/mse FIFO (<=32 cycles = 256 ns)
        if (hid_drain_rem_q != 6'd0) begin
          if (hid_drain_kind_q == 2'd1) begin
            kbd_fifo_gmii[kbd_wptr_g] <= rx_hid_tmp[hid_drain_idx_q];
            kbd_wptr_g                <= kbd_wptr_g + 5'd1;
          end else if (hid_drain_kind_q == 2'd2) begin
            mse_fifo_gmii[mse_wptr_g] <= rx_hid_tmp[hid_drain_idx_q];
            mse_wptr_g                <= mse_wptr_g + 5'd1;
          end
          hid_drain_idx_q <= hid_drain_idx_q + 5'd1;
          hid_drain_rem_q <= hid_drain_rem_q - 6'd1;
          if (hid_drain_rem_q == 6'd1)
            hid_drain_kind_q <= 2'd0;
        end
      end

      // New Disk Request from soc_clk (cleanly aborts in-flight disk op on soft soc_rst while keeping host IP/MAC!)
      if (soc_rst_g_sync[1]) begin
        disk_active_q   <= 1'b0;
        need_disk_tx_q  <= 1'b0;
        wr_ack_pend_g_q <= 1'b0;
        rd_chunk_mask_q <= 4'd0;
        retry_cnt_q     <= 24'd0;
        done_tog_gmii_q <= 1'b0;
      end else begin
        // Complete deferred WR_ACK once any retried PKT_WR_REQ finishes reading wr_ram!
        if (wr_ack_pend_g_q && !(tx_st_q != TX_IDLE && tx_pkt_q == PKT_WR_REQ)) begin
          wr_ack_pend_g_q <= 1'b0;
          done_tog_gmii_q <= ~done_tog_gmii_q;
        end
        if (req_pulse_g) begin
          disk_active_q   <= 1'b1;
          disk_is_wr_q    <= req_is_wr_q;
          disk_lba_q      <= req_lba_q;
          disk_seq_q      <= req_seq_q;
          rd_chunk_mask_q <= 4'd0;
          retry_cnt_q     <= 24'd0;
          if (host_mac_valid_q)
            need_disk_tx_q <= 1'b1;
          else
            need_arp_req_q <= 1'b1;
        end else if (disk_active_q && (tx_st_q == TX_IDLE)) begin
          if (retry_cnt_q >= RETRY_TICKS) begin
            retry_cnt_q       <= 24'd0;
            dbg_udp_retry_cnt <= dbg_udp_retry_cnt + 8'd1;
            if (host_mac_valid_q)
              need_disk_tx_q <= 1'b1;
            else
              need_arp_req_q <= 1'b1;
          end else begin
            retry_cnt_q <= retry_cnt_q + 24'd1;
          end
        end
      end

      // ---- RX Ethernet Frame State Machine ----
      if (!gmii_rx_dv) begin
        if (rx_st_q == RX_BODY) begin
          // End of frame! Verify IEEE 802.3 CRC-32 residue (0xDEBB20E3)
          if (rx_crc_q == 32'hDEBB_20E3 && rx_pos_q >= 12'd64) begin
            // 1. ARP Request/Reply
            if (rx_is_arp_q && rx_mac_ok && (rx_arp_tpa_q == FPGA_IP)) begin
              dbg_rx_ok_cnt <= dbg_rx_ok_cnt + 8'd1;
              if (rx_arp_spa_q == host_ip_q) begin
                host_mac_q       <= rx_arp_sha_q;
                host_mac_valid_q <= 1'b1;
                if (disk_active_q && !host_mac_valid_q)
                  need_disk_tx_q <= 1'b1;
              end
              if (rx_arp_op_q == 16'h0001) begin
                need_arp_rep_q <= 1'b1;
                arp_rep_mac_q  <= rx_arp_sha_q;
                arp_rep_ip_q   <= rx_arp_spa_q;
              end
            end
            // 2. KU5P UDP Application Packet (also auto-learns dynamic host IP + MAC!)
            if (rx_udp_ok) begin
              dbg_rx_ok_cnt    <= dbg_rx_ok_cnt + 8'd1;
              host_ip_q        <= rx_ip_src_q;
              host_mac_q       <= rx_src_mac_q;
              host_mac_valid_q <= 1'b1;
              if (disk_active_q && (!host_mac_valid_q || (host_ip_q != rx_ip_src_q)))
                need_disk_tx_q <= 1'b1;
              // RD_DATA chunk (4 x 1024B chunks complete the 4 KiB read; enforce full 1086B length!)
              if (rx_rd_chunk_ok_q && (rx_pos_q >= 12'd1086) && disk_active_q && !disk_is_wr_q) begin
                logic [3:0] new_mask;
                new_mask = rd_chunk_mask_q | (4'b0001 << rx_rd_chunk_idx_q);
                rd_chunk_mask_q <= new_mask;
                retry_cnt_q     <= 24'd0;
                if (new_mask == 4'b1111) begin
                  disk_active_q   <= 1'b0;
                  need_disk_tx_q  <= 1'b0;
                  done_tog_gmii_q <= ~done_tog_gmii_q;
                end
              end
              // Track mismatched-seq disk packets for JTAG link diagnostics
              if (disk_active_q &&
                  ((!disk_is_wr_q && rx_app_type_q == 8'h02) || (disk_is_wr_q && rx_app_type_q == 8'h04)) &&
                  (rx_app_seq_q != disk_seq_q)) begin
                dbg_rx_bad_seq_cnt <= dbg_rx_bad_seq_cnt + 8'd1;
              end
              // WR_ACK (defer done_tog if a retried PKT_WR_REQ is in flight OR accepted on this exact cycle!)
              if (rx_wr_ack_ok_q && disk_active_q && disk_is_wr_q) begin
                disk_active_q  <= 1'b0;
                need_disk_tx_q <= 1'b0;
                if ((tx_st_q != TX_IDLE && tx_pkt_q == PKT_WR_REQ) || (tx_accept_disk && disk_is_wr_q))
                  wr_ack_pend_g_q <= 1'b1;
                else
                  done_tog_gmii_q <= ~done_tog_gmii_q;
              end
              // INFO (disk geometry)
              if (rx_info_ok_q) begin
                info_sectors_gmii_q <= rx_info_secs_q;
                info_tog_gmii_q     <= ~info_tog_gmii_q;
              end
              // KBD_HID / MSE_HID byte burst (kick 1-byte/cycle drain into 32B FIFO)
              if (rx_kbd_ok_q && rx_hid_len_q != 6'd0) begin
                hid_drain_kind_q <= 2'd1;
                hid_drain_idx_q  <= 5'd0;
                hid_drain_rem_q  <= rx_hid_len_q;
              end else if (rx_mse_ok_q && rx_hid_len_q != 6'd0) begin
                hid_drain_kind_q <= 2'd2;
                hid_drain_idx_q  <= 5'd0;
                hid_drain_rem_q  <= rx_hid_len_q;
              end
              // FB_SNAP_REQ (0x30): request live HDMI RGB565 scanline dump + 48 kHz audio stats!
              if (rx_fb_req_ok_q) begin
                fb_req_seq_g_q    <= rx_app_seq_q;
                fb_req_ystart_g_q <= rx_app_lba_q[10:0];
                fb_req_yend_g_q   <= rx_app_lba_q[22:12];
                fb_req_tog_g_q    <= ~fb_req_tog_g_q;
              end
            end
          end else if (rx_pos_q >= 12'd14) begin
            dbg_rx_crc_err_cnt <= dbg_rx_crc_err_cnt + 8'd1;
          end
        end
        rx_st_q <= RX_IDLE;
      end else if (gmii_rx_valid) begin
        if (gmii_rx_er) begin
          rx_st_q <= RX_IDLE;
        end else begin
          case (rx_st_q)
            RX_IDLE: begin
              if (gmii_rxd == 8'h55) rx_st_q <= RX_PRE;
            end
            RX_PRE: begin
              if (gmii_rxd == 8'hD5) begin
                rx_st_q          <= RX_BODY;
                rx_pos_q         <= 12'd0;
                rx_crc_q         <= 32'hFFFF_FFFF;
                rx_is_arp_q      <= 1'b0;
                rx_is_udp_q      <= 1'b0;
                rx_ip_ihl_ok_q   <= 1'b0;
                rx_rd_chunk_ok_q <= 1'b0;
                rx_wr_ack_ok_q   <= 1'b0;
                rx_info_ok_q     <= 1'b0;
                rx_kbd_ok_q      <= 1'b0;
                rx_mse_ok_q      <= 1'b0;
                rx_fb_req_ok_q   <= 1'b0;
                rx_hid_len_q     <= 6'd0;
              end else if (gmii_rxd != 8'h55) begin
                rx_st_q <= RX_IDLE;
              end
            end
            RX_BODY: begin
              rx_crc_q <= crc32_byte(rx_crc_q, gmii_rxd);
              if (rx_pos_q != 12'hFFF) rx_pos_q <= rx_pos_q + 12'd1;

              // Ethernet Header (0..13)
              case (rx_pos_q)
                12'd0:  rx_dst_mac_q[47:40] <= gmii_rxd;
                12'd1:  rx_dst_mac_q[39:32] <= gmii_rxd;
                12'd2:  rx_dst_mac_q[31:24] <= gmii_rxd;
                12'd3:  rx_dst_mac_q[23:16] <= gmii_rxd;
                12'd4:  rx_dst_mac_q[15:8]  <= gmii_rxd;
                12'd5:  rx_dst_mac_q[7:0]   <= gmii_rxd;
                12'd6:  rx_src_mac_q[47:40] <= gmii_rxd;
                12'd7:  rx_src_mac_q[39:32] <= gmii_rxd;
                12'd8:  rx_src_mac_q[31:24] <= gmii_rxd;
                12'd9:  rx_src_mac_q[23:16] <= gmii_rxd;
                12'd10: rx_src_mac_q[15:8]  <= gmii_rxd;
                12'd11: rx_src_mac_q[7:0]   <= gmii_rxd;
                12'd12: rx_eth_type_hi_q    <= gmii_rxd;
                12'd13: begin
                  rx_is_arp_q <= ({rx_eth_type_hi_q, gmii_rxd} == 16'h0806);
                  rx_is_udp_q <= ({rx_eth_type_hi_q, gmii_rxd} == 16'h0800);
                end
                default: ;
              endcase

              // ARP Body (14..41)
              if (rx_is_arp_q) begin
                case (rx_pos_q)
                  12'd20: rx_arp_op_q[15:8]  <= gmii_rxd;
                  12'd21: rx_arp_op_q[7:0]   <= gmii_rxd;
                  12'd22: rx_arp_sha_q[47:40]<= gmii_rxd;
                  12'd23: rx_arp_sha_q[39:32]<= gmii_rxd;
                  12'd24: rx_arp_sha_q[31:24]<= gmii_rxd;
                  12'd25: rx_arp_sha_q[23:16]<= gmii_rxd;
                  12'd26: rx_arp_sha_q[15:8] <= gmii_rxd;
                  12'd27: rx_arp_sha_q[7:0]  <= gmii_rxd;
                  12'd28: rx_arp_spa_q[31:24]<= gmii_rxd;
                  12'd29: rx_arp_spa_q[23:16]<= gmii_rxd;
                  12'd30: rx_arp_spa_q[15:8] <= gmii_rxd;
                  12'd31: rx_arp_spa_q[7:0]  <= gmii_rxd;
                  12'd38: rx_arp_tpa_q[31:24]<= gmii_rxd;
                  12'd39: rx_arp_tpa_q[23:16]<= gmii_rxd;
                  12'd40: rx_arp_tpa_q[15:8] <= gmii_rxd;
                  12'd41: rx_arp_tpa_q[7:0]  <= gmii_rxd;
                  default: ;
                endcase
              end

              // IPv4 (14..33) + UDP (34..41) + KU5P App Header (42..57) + Payload (58..)
              if (rx_is_udp_q) begin
                case (rx_pos_q)
                  12'd14: rx_ip_ihl_ok_q      <= (gmii_rxd == 8'h45);
                  12'd23: rx_ip_proto_q       <= gmii_rxd;
                  12'd26: rx_ip_src_q[31:24]  <= gmii_rxd;
                  12'd27: rx_ip_src_q[23:16]  <= gmii_rxd;
                  12'd28: rx_ip_src_q[15:8]   <= gmii_rxd;
                  12'd29: rx_ip_src_q[7:0]    <= gmii_rxd;
                  12'd30: rx_ip_dst_q[31:24]  <= gmii_rxd;
                  12'd31: rx_ip_dst_q[23:16]  <= gmii_rxd;
                  12'd32: rx_ip_dst_q[15:8]   <= gmii_rxd;
                  12'd33: rx_ip_dst_q[7:0]    <= gmii_rxd;
                  12'd36: rx_udp_dport_q[15:8]<= gmii_rxd;
                  12'd37: rx_udp_dport_q[7:0] <= gmii_rxd;
                  // KU5P App Header (little-endian!)
                  12'd42: rx_magic_q[7:0]     <= gmii_rxd;
                  12'd43: rx_magic_q[15:8]    <= gmii_rxd;
                  12'd44: rx_magic_q[23:16]   <= gmii_rxd;
                  12'd45: rx_magic_q[31:24]   <= gmii_rxd;
                  12'd46: rx_app_type_q       <= gmii_rxd;
                  12'd47: rx_app_sub_q        <= gmii_rxd;
                  12'd48: rx_app_seq_q[7:0]   <= gmii_rxd;
                  12'd49: rx_app_seq_q[15:8]  <= gmii_rxd;
                  12'd50: rx_app_lba_q[7:0]   <= gmii_rxd;
                  12'd51: rx_app_lba_q[15:8]  <= gmii_rxd;
                  12'd52: rx_app_lba_q[23:16] <= gmii_rxd;
                  12'd53: rx_app_lba_q[27:24] <= gmii_rxd[3:0];
                  12'd57: begin
                    // Last byte of 16B app header -> classify packet!
                    if (rx_udp_ok) begin
                      if (rx_app_type_q == 8'h02 && disk_active_q && !disk_is_wr_q &&
                          rx_app_seq_q == disk_seq_q && rx_app_lba_q == disk_lba_q &&
                          rx_app_sub_q < 8'd4 && !rd_chunk_mask_q[rx_app_sub_q[1:0]]) begin
                        rx_rd_chunk_ok_q  <= 1'b1;
                        rx_rd_chunk_idx_q <= rx_app_sub_q[1:0];
                      end else if (rx_app_type_q == 8'h04 && disk_active_q && disk_is_wr_q &&
                                   rx_app_seq_q == disk_seq_q && rx_app_lba_q == disk_lba_q) begin
                        rx_wr_ack_ok_q <= 1'b1;
                      end else if (rx_app_type_q == 8'h05) begin
                        rx_info_ok_q   <= 1'b1;
                        rx_info_secs_q <= rx_app_lba_q[27:0];
                      end else if (rx_app_type_q == 8'h10) begin
                        rx_kbd_ok_q  <= 1'b1;
                        rx_hid_len_q <= (rx_app_sub_q > 8'd32) ? 6'd32 : rx_app_sub_q[5:0];
                      end else if (rx_app_type_q == 8'h11) begin
                        rx_mse_ok_q  <= 1'b1;
                        rx_hid_len_q <= (rx_app_sub_q > 8'd32) ? 6'd32 : rx_app_sub_q[5:0];
                      end else if (rx_app_type_q == 8'h30) begin
                        rx_fb_req_ok_q <= 1'b1;
                      end
                    end
                  end
                  default: ;
                endcase

                // Payload Streaming (rx_pos_q >= 58)
                if (rx_pos_q >= 12'd58) begin
                  logic [11:0] poff;
                  poff = rx_pos_q - 12'd58;
                  if (rx_rd_chunk_ok_q && poff < 12'd1024) begin
                    // Stream 1024B directly into 4 KiB cache_ram (256 dwords per chunk)
                    case (poff[1:0])
                      2'd0: rx_dw_acc_q[7:0]   <= gmii_rxd;
                      2'd1: rx_dw_acc_q[15:8]  <= gmii_rxd;
                      2'd2: rx_dw_acc_q[23:16] <= gmii_rxd;
                      2'd3: begin
                        gmii_cache_we    <= 1'b1;
                        gmii_cache_waddr <= {rx_rd_chunk_idx_q, poff[9:2]};
                        gmii_cache_wdata <= {gmii_rxd, rx_dw_acc_q[23:0]};
                      end
                    endcase
                  end else if ((rx_kbd_ok_q || rx_mse_ok_q) && poff < 12'd32) begin
                    rx_hid_tmp[poff[4:0]] <= gmii_rxd;
                  end
                end
              end
            end
            default: rx_st_q <= RX_IDLE;
          endcase
        end
      end
    end
  end

  // ==========================================================================
  // 4. Ethernet TX Engine (ARP Reply, ARP Request, UDP RD_REQ / WR_REQ / CON)
  // ==========================================================================
  typedef enum logic [2:0] {
    TX_IDLE    = 3'd0,
    TX_PRE     = 3'd1,
    TX_FRAME   = 3'd2,
    TX_FCS     = 3'd3,
    TX_IFG     = 3'd4
  } tx_st_t;

  typedef enum logic [2:0] {
    PKT_ARP_REP = 3'd0,
    PKT_ARP_REQ = 3'd1,
    PKT_RD_REQ  = 3'd2,
    PKT_WR_REQ  = 3'd3,
    PKT_CONSOLE = 3'd4,
    PKT_FB_LINE = 3'd5,
    PKT_FB_DONE = 3'd6
  } tx_pkt_t;

  tx_st_t      tx_st_q;
  tx_pkt_t     tx_pkt_q;
  logic [10:0] tx_pos_q, tx_end_q; // frame body bytes (60..1082)
  logic [3:0]  tx_sub_q;           // preamble / FCS / IFG counter
  logic [31:0] tx_crc_q;
  logic [15:0] tx_ip_id_q;
  logic [5:0]  tx_con_len_q;
  logic [47:0] tx_dst_mac_q;
  logic [31:0] tx_dst_ip_q;
  logic [27:0] tx_lba_q;
  logic [15:0] tx_seq_q;
  logic        tx_fb_bank_q, tx_fb_chunk_q;
  logic [10:0] tx_fb_y_q, tx_fb_w_q, tx_fb_h_q;
  logic [9:0]  tx_fb_px_q;
  logic [15:0] tx_fb_aud_peak_q, tx_fb_aud_nz_q;
  logic [15:0] fb_rd_q;

  // Port B of fb_buf (gmii_clk domain): pure 1-cycle registered SDP BRAM read!
  wire [10:0] fb_next_tx_pos = ((tx_st_q == TX_FRAME) && gmii_tx_step) ? (tx_pos_q + 11'd1) : tx_pos_q;
  wire [9:0]  fb_rd_px       = (fb_next_tx_pos >= 11'd58)
                               ? ({tx_fb_chunk_q, 9'd0} + (fb_next_tx_pos[10:1] - 10'd29))
                               : {tx_fb_chunk_q, 9'd0};
  always_ff @(posedge gmii_clk) begin
    if ((tx_st_q == TX_PRE || tx_st_q == TX_FRAME) && (tx_pkt_q == PKT_FB_LINE))
      fb_rd_q <= fb_buf[{tx_fb_bank_q, fb_rd_px}];
  end

  wire tx_accept_arp_rep = (tx_st_q == TX_IDLE) && need_arp_rep_q;
  wire tx_accept_arp_req = (tx_st_q == TX_IDLE) && !need_arp_rep_q && need_arp_req_q;
  wire tx_accept_disk    = (tx_st_q == TX_IDLE) && !need_arp_rep_q && !need_arp_req_q && need_disk_tx_q;
  wire tx_accept_fb_line = (tx_st_q == TX_IDLE) && !need_arp_rep_q && !need_arp_req_q && !need_disk_tx_q && need_fb_line_q;
  wire tx_accept_fb_done = (tx_st_q == TX_IDLE) && !need_arp_rep_q && !need_arp_req_q && !need_disk_tx_q && !need_fb_line_q && need_fb_done_q;
  wire tx_accept_con     = (tx_st_q == TX_IDLE) && !need_arp_rep_q && !need_arp_req_q && !need_disk_tx_q && !need_fb_line_q && !need_fb_done_q && need_con_tx_q;

  // Dynamic IPv4 header fields & one's-complement checksum
  wire [15:0] tx_udp_len = (tx_pkt_q == PKT_WR_REQ)  ? 16'd536 : // 8 + 16 + 512
                           (tx_pkt_q == PKT_FB_LINE) ? (16'd24 + {5'd0, tx_fb_px_q, 1'b0}) :
                           (tx_pkt_q == PKT_CONSOLE) ? (16'd24 + {10'd0, tx_con_len_q}) :
                                                       16'd24;   // 8 + 16
  wire [15:0] tx_ip_len  = 16'd20 + tx_udp_len;

  // Compute IPv4 header checksum combinationally
  logic [15:0] tx_ip_csum;
  always_comb begin
    logic [19:0] s;
    s = 20'h4500 + {4'd0, tx_ip_len} + {4'd0, tx_ip_id_q} + 20'h4000 + 20'h4011 +
        {4'd0, FPGA_IP[31:16]} + {4'd0, FPGA_IP[15:0]} +
        {4'd0, tx_dst_ip_q[31:16]} + {4'd0, tx_dst_ip_q[15:0]};
    s = {4'd0, s[15:0]} + {16'd0, s[19:16]};
    s = {4'd0, s[15:0]} + {16'd0, s[19:16]};
    tx_ip_csum = ~s[15:0];
  end

  // Combinational TX byte generator for current tx_pos_q
  logic [7:0] tx_body_byte;
  always_comb begin
    logic [10:0] poff;
    logic [31:0] dw;
    poff         = 11'd0;
    dw           = 32'd0;
    tx_body_byte = 8'h00;
    // Ethernet Header (0..13)
    if (tx_pos_q < 11'd14) begin
      case (tx_pos_q[3:0])
        4'd0:  tx_body_byte = tx_dst_mac_q[47:40];
        4'd1:  tx_body_byte = tx_dst_mac_q[39:32];
        4'd2:  tx_body_byte = tx_dst_mac_q[31:24];
        4'd3:  tx_body_byte = tx_dst_mac_q[23:16];
        4'd4:  tx_body_byte = tx_dst_mac_q[15:8];
        4'd5:  tx_body_byte = tx_dst_mac_q[7:0];
        4'd6:  tx_body_byte = FPGA_MAC[47:40];
        4'd7:  tx_body_byte = FPGA_MAC[39:32];
        4'd8:  tx_body_byte = FPGA_MAC[31:24];
        4'd9:  tx_body_byte = FPGA_MAC[23:16];
        4'd10: tx_body_byte = FPGA_MAC[15:8];
        4'd11: tx_body_byte = FPGA_MAC[7:0];
        4'd12: tx_body_byte = 8'h08;
        4'd13: tx_body_byte = (tx_pkt_q == PKT_ARP_REP || tx_pkt_q == PKT_ARP_REQ) ? 8'h06 : 8'h00;
        default: tx_body_byte = 8'h00;
      endcase
    end else if (tx_pkt_q == PKT_ARP_REP || tx_pkt_q == PKT_ARP_REQ) begin
      // ARP Packet (14..41, padded with 0s to 60)
      case (tx_pos_q)
        11'd14: tx_body_byte = 8'h00; 11'd15: tx_body_byte = 8'h01; // HTYPE=Eth
        11'd16: tx_body_byte = 8'h08; 11'd17: tx_body_byte = 8'h00; // PTYPE=IPv4
        11'd18: tx_body_byte = 8'h06; 11'd19: tx_body_byte = 8'h04; // HLEN=6, PLEN=4
        11'd20: tx_body_byte = 8'h00;
        11'd21: tx_body_byte = (tx_pkt_q == PKT_ARP_REP) ? 8'h02 : 8'h01; // Reply/Req
        11'd22: tx_body_byte = FPGA_MAC[47:40]; 11'd23: tx_body_byte = FPGA_MAC[39:32];
        11'd24: tx_body_byte = FPGA_MAC[31:24]; 11'd25: tx_body_byte = FPGA_MAC[23:16];
        11'd26: tx_body_byte = FPGA_MAC[15:8];  11'd27: tx_body_byte = FPGA_MAC[7:0];
        11'd28: tx_body_byte = FPGA_IP[31:24];  11'd29: tx_body_byte = FPGA_IP[23:16];
        11'd30: tx_body_byte = FPGA_IP[15:8];   11'd31: tx_body_byte = FPGA_IP[7:0];
        11'd32: tx_body_byte = (tx_pkt_q == PKT_ARP_REP) ? tx_dst_mac_q[47:40] : 8'h00;
        11'd33: tx_body_byte = (tx_pkt_q == PKT_ARP_REP) ? tx_dst_mac_q[39:32] : 8'h00;
        11'd34: tx_body_byte = (tx_pkt_q == PKT_ARP_REP) ? tx_dst_mac_q[31:24] : 8'h00;
        11'd35: tx_body_byte = (tx_pkt_q == PKT_ARP_REP) ? tx_dst_mac_q[23:16] : 8'h00;
        11'd36: tx_body_byte = (tx_pkt_q == PKT_ARP_REP) ? tx_dst_mac_q[15:8]  : 8'h00;
        11'd37: tx_body_byte = (tx_pkt_q == PKT_ARP_REP) ? tx_dst_mac_q[7:0]   : 8'h00;
        11'd38: tx_body_byte = tx_dst_ip_q[31:24]; 11'd39: tx_body_byte = tx_dst_ip_q[23:16];
        11'd40: tx_body_byte = tx_dst_ip_q[15:8];  11'd41: tx_body_byte = tx_dst_ip_q[7:0];
        default: tx_body_byte = 8'h00;
      endcase
    end else begin
      // IPv4 (14..33) + UDP (34..41) + KU5P App Header (42..57) + Payload (58..)
      case (tx_pos_q)
        11'd14: tx_body_byte = 8'h45; // Ver 4, IHL 5
        11'd15: tx_body_byte = 8'h00;
        11'd16: tx_body_byte = tx_ip_len[15:8];
        11'd17: tx_body_byte = tx_ip_len[7:0];
        11'd18: tx_body_byte = tx_ip_id_q[15:8];
        11'd19: tx_body_byte = tx_ip_id_q[7:0];
        11'd20: tx_body_byte = 8'h40; // DF
        11'd21: tx_body_byte = 8'h00;
        11'd22: tx_body_byte = 8'h40; // TTL 64
        11'd23: tx_body_byte = 8'h11; // UDP
        11'd24: tx_body_byte = tx_ip_csum[15:8];
        11'd25: tx_body_byte = tx_ip_csum[7:0];
        11'd26: tx_body_byte = FPGA_IP[31:24]; 11'd27: tx_body_byte = FPGA_IP[23:16];
        11'd28: tx_body_byte = FPGA_IP[15:8];  11'd29: tx_body_byte = FPGA_IP[7:0];
        11'd30: tx_body_byte = tx_dst_ip_q[31:24]; 11'd31: tx_body_byte = tx_dst_ip_q[23:16];
        11'd32: tx_body_byte = tx_dst_ip_q[15:8];  11'd33: tx_body_byte = tx_dst_ip_q[7:0];
        // UDP Header
        11'd34: tx_body_byte = UDP_PORT[15:8]; 11'd35: tx_body_byte = UDP_PORT[7:0];
        11'd36: tx_body_byte = UDP_PORT[15:8]; 11'd37: tx_body_byte = UDP_PORT[7:0];
        11'd38: tx_body_byte = tx_udp_len[15:8];
        11'd39: tx_body_byte = tx_udp_len[7:0];
        11'd40: tx_body_byte = 8'h00; 11'd41: tx_body_byte = 8'h00; // UDP csum = 0
        // KU5P App Header (42..57)
        11'd42: tx_body_byte = 8'h4B; // 'K'
        11'd43: tx_body_byte = 8'h55; // 'U'
        11'd44: tx_body_byte = 8'h35; // '5'
        11'd45: tx_body_byte = 8'h50; // 'P'
        11'd46: tx_body_byte = (tx_pkt_q == PKT_RD_REQ)  ? 8'h01 :
                               (tx_pkt_q == PKT_WR_REQ)  ? 8'h03 :
                               (tx_pkt_q == PKT_FB_LINE) ? 8'h31 :
                               (tx_pkt_q == PKT_FB_DONE) ? 8'h32 : 8'h20;
        11'd47: tx_body_byte = (tx_pkt_q == PKT_CONSOLE) ? {2'd0, tx_con_len_q} :
                               (tx_pkt_q == PKT_FB_LINE) ? {7'd0, tx_fb_chunk_q} : 8'h00;
        11'd48: tx_body_byte = tx_seq_q[7:0];
        11'd49: tx_body_byte = tx_seq_q[15:8];
        11'd50: tx_body_byte = (tx_pkt_q == PKT_FB_LINE) ? tx_fb_y_q[7:0] :
                               (tx_pkt_q == PKT_FB_DONE) ? tx_fb_aud_peak_q[7:0] : tx_lba_q[7:0];
        11'd51: tx_body_byte = (tx_pkt_q == PKT_FB_LINE) ? {5'd0, tx_fb_y_q[10:8]} :
                               (tx_pkt_q == PKT_FB_DONE) ? tx_fb_aud_peak_q[15:8] : tx_lba_q[15:8];
        11'd52: tx_body_byte = (tx_pkt_q == PKT_FB_LINE) ? tx_fb_w_q[7:0] :
                               (tx_pkt_q == PKT_FB_DONE) ? tx_fb_aud_nz_q[7:0] : tx_lba_q[23:16];
        11'd53: tx_body_byte = (tx_pkt_q == PKT_FB_LINE) ? {5'd0, tx_fb_w_q[10:8]} :
                               (tx_pkt_q == PKT_FB_DONE) ? tx_fb_aud_nz_q[15:8] : {4'd0, tx_lba_q[27:24]};
        11'd54: tx_body_byte = (tx_pkt_q == PKT_FB_LINE || tx_pkt_q == PKT_FB_DONE) ? tx_fb_h_q[7:0] : 8'h00;
        11'd55: tx_body_byte = (tx_pkt_q == PKT_FB_LINE || tx_pkt_q == PKT_FB_DONE) ? {5'd0, tx_fb_h_q[10:8]} : 8'h00;
        11'd56: tx_body_byte = (tx_pkt_q == PKT_FB_LINE) ? tx_fb_px_q[7:0] :
                               (tx_pkt_q == PKT_FB_DONE) ? tx_fb_w_q[7:0] : 8'h00;
        11'd57: tx_body_byte = (tx_pkt_q == PKT_FB_LINE) ? {6'd0, tx_fb_px_q[9:8]} :
                               (tx_pkt_q == PKT_FB_DONE) ? {5'd0, tx_fb_w_q[10:8]} : 8'h00;
        default: begin
          if (tx_pos_q >= 11'd58) begin
            poff = tx_pos_q - 11'd58;
            if (tx_pkt_q == PKT_WR_REQ && poff < 11'd512) begin
              dw = wr_ram[poff[8:2]];
              tx_body_byte = dw[8*poff[1:0] +: 8];
            end else if (tx_pkt_q == PKT_FB_LINE && poff < {tx_fb_px_q, 1'b0}) begin
              tx_body_byte = poff[0] ? fb_rd_q[15:8] : fb_rd_q[7:0];
            end else if (tx_pkt_q == PKT_CONSOLE && poff < {5'd0, tx_con_len_q}) begin
              tx_body_byte = con_buf_g[poff[4:0]];
            end
          end
        end
      endcase
    end
  end

  always_ff @(posedge gmii_clk) begin
    if (gmii_rst) begin
      tx_st_q      <= TX_IDLE;
      tx_pkt_q     <= PKT_ARP_REP;
      tx_pos_q     <= 11'd0;
      tx_end_q     <= 11'd60;
      tx_sub_q     <= 4'd0;
      tx_crc_q     <= 32'hFFFF_FFFF;
      tx_ip_id_q   <= 16'd1;
      tx_con_len_q <= 6'd0;
      tx_dst_mac_q <= 48'hFFFF_FFFF_FFFF;
      tx_dst_ip_q  <= HOST_IP;
      tx_lba_q         <= 28'd0;
      tx_seq_q         <= 16'd0;
      tx_fb_bank_q     <= 1'b0;
      tx_fb_chunk_q    <= 1'b0;
      tx_fb_y_q        <= 11'd0;
      tx_fb_w_q        <= 11'd0;
      tx_fb_h_q        <= 11'd0;
      tx_fb_px_q       <= 10'd0;
      tx_fb_aud_peak_q <= 16'd0;
      tx_fb_aud_nz_q   <= 16'd0;
      gmii_tx_en       <= 1'b0;
      gmii_txd     <= 8'd0;
      dbg_tx_cnt   <= 8'd0;
    end else begin
      case (tx_st_q)
        TX_IDLE: begin
          gmii_tx_en <= 1'b0;
          gmii_txd   <= 8'd0;
          if (tx_accept_arp_rep) begin
            tx_pkt_q     <= PKT_ARP_REP;
            tx_dst_mac_q <= arp_rep_mac_q;
            tx_dst_ip_q  <= arp_rep_ip_q;
            tx_end_q     <= 11'd60;
            tx_sub_q     <= 4'd0;
            tx_st_q      <= TX_PRE;
          end else if (tx_accept_arp_req) begin
            tx_pkt_q     <= PKT_ARP_REQ;
            tx_dst_mac_q <= 48'hFFFF_FFFF_FFFF;
            tx_dst_ip_q  <= host_ip_q;
            tx_end_q     <= 11'd60;
            tx_sub_q     <= 4'd0;
            tx_st_q      <= TX_PRE;
          end else if (tx_accept_disk) begin
            tx_pkt_q     <= disk_is_wr_q ? PKT_WR_REQ : PKT_RD_REQ;
            tx_dst_mac_q <= host_mac_q;
            tx_dst_ip_q  <= host_ip_q;
            tx_lba_q     <= disk_lba_q;
            tx_seq_q     <= disk_seq_q;
            tx_end_q     <= disk_is_wr_q ? 11'd570 : 11'd60;
            tx_ip_id_q   <= tx_ip_id_q + 16'd1;
            tx_sub_q     <= 4'd0;
            tx_st_q      <= TX_PRE;
          end else if (tx_accept_fb_line) begin
            logic [9:0]  cpx;
            logic [10:0] flen;
            logic [10:0] rem_w;
            rem_w = g_fb_w_q - 11'd512;
            cpx   = g_fb_chunk_q ? ((rem_w > 11'd512) ? 10'd512 : rem_w[9:0])
                                 : ((g_fb_w_q > 11'd512) ? 10'd512 : g_fb_w_q[9:0]);
            flen  = 11'd58 + {cpx, 1'b0};
            tx_pkt_q      <= PKT_FB_LINE;
            tx_dst_mac_q  <= host_mac_q;
            tx_dst_ip_q   <= host_ip_q;
            tx_seq_q      <= g_fb_seq_q;
            tx_fb_bank_q  <= g_fb_bank_q;
            tx_fb_chunk_q <= g_fb_chunk_q;
            tx_fb_y_q     <= g_fb_y_q;
            tx_fb_w_q     <= g_fb_w_q;
            tx_fb_h_q     <= g_fb_h_q;
            tx_fb_px_q    <= cpx;
            tx_end_q      <= (flen < 11'd60) ? 11'd60 : flen;
            tx_ip_id_q    <= tx_ip_id_q + 16'd1;
            tx_sub_q      <= 4'd0;
            tx_st_q       <= TX_PRE;
          end else if (tx_accept_fb_done) begin
            tx_pkt_q         <= PKT_FB_DONE;
            tx_dst_mac_q     <= host_mac_q;
            tx_dst_ip_q      <= host_ip_q;
            tx_seq_q         <= g_fb_seq_q;
            tx_fb_w_q        <= g_fb_w_q;
            tx_fb_h_q        <= g_fb_h_q;
            tx_fb_aud_peak_q <= g_fb_aud_peak_q;
            tx_fb_aud_nz_q   <= g_fb_aud_nz_q;
            tx_end_q         <= 11'd60;
            tx_ip_id_q       <= tx_ip_id_q + 16'd1;
            tx_sub_q         <= 4'd0;
            tx_st_q          <= TX_PRE;
          end else if (tx_accept_con) begin
            logic [10:0] flen;
            flen = 11'd58 + {5'd0, con_len_g_q};
            tx_pkt_q     <= PKT_CONSOLE;
            tx_dst_mac_q <= host_mac_q;
            tx_dst_ip_q  <= host_ip_q;
            tx_con_len_q <= con_len_g_q;
            tx_end_q     <= (flen < 11'd60) ? 11'd60 : flen;
            tx_ip_id_q   <= tx_ip_id_q + 16'd1;
            tx_sub_q     <= 4'd0;
            tx_st_q      <= TX_PRE;
          end
        end

        TX_PRE: begin
          gmii_tx_en <= 1'b1;
          gmii_txd   <= (tx_sub_q == 4'd7) ? 8'hD5 : 8'h55;
          if (gmii_tx_step) begin
            if (tx_sub_q == 4'd7) begin
              tx_pos_q <= 11'd0;
              tx_crc_q <= 32'hFFFF_FFFF;
              tx_st_q  <= TX_FRAME;
            end else begin
              tx_sub_q <= tx_sub_q + 4'd1;
            end
          end
        end

        TX_FRAME: begin
          gmii_tx_en <= 1'b1;
          gmii_txd   <= tx_body_byte;
          if (gmii_tx_step) begin
            tx_crc_q <= crc32_byte(tx_crc_q, tx_body_byte);
            if (tx_pos_q + 11'd1 == tx_end_q) begin
              tx_sub_q <= 4'd0;
              tx_st_q  <= TX_FCS;
            end else begin
              tx_pos_q <= tx_pos_q + 11'd1;
            end
          end
        end

        TX_FCS: begin
          gmii_tx_en <= 1'b1;
          case (tx_sub_q[1:0])
            2'd0: gmii_txd <= ~tx_crc_q[7:0];
            2'd1: gmii_txd <= ~tx_crc_q[15:8];
            2'd2: gmii_txd <= ~tx_crc_q[23:16];
            2'd3: gmii_txd <= ~tx_crc_q[31:24];
          endcase
          if (gmii_tx_step) begin
            if (tx_sub_q[1:0] == 2'd3) begin
              dbg_tx_cnt <= dbg_tx_cnt + 8'd1;
              tx_sub_q   <= 4'd0;
              tx_st_q    <= TX_IFG;
            end else begin
              tx_sub_q <= tx_sub_q + 4'd1;
            end
          end
        end

        TX_IFG: begin
          gmii_tx_en <= 1'b0;
          gmii_txd   <= 8'd0;
          if (gmii_tx_step) begin
            if (tx_sub_q == 4'd11)
              tx_st_q <= TX_IDLE;
            else
              tx_sub_q <= tx_sub_q + 4'd1;
          end
        end

        default: tx_st_q <= TX_IDLE;
      endcase
    end
  end
endmodule
