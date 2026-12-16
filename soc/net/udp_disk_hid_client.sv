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
  parameter logic [31:0] FPGA_IP         = 32'h0A_56_00_02, // 10.86.0.2
  parameter logic [31:0] HOST_IP         = 32'h0A_56_00_01, // 10.86.0.1
  parameter logic [15:0] UDP_PORT        = 16'd8650,
  parameter logic [27:0] DEFAULT_SECTORS = 28'd4194304,     // 2 GiB fallback
  parameter logic [23:0] RETRY_TICKS     = 24'd625_000      // ~5 ms @ 125 MHz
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
  output logic        net_disk_busy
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
  // --------------------------------------------------------------------------
  (* ram_style = "block" *) logic [31:0] cache_ram [0:1023];
  (* ram_style = "distributed" *) logic [31:0] wr_ram [0:127];

  // Shared cross-domain request registers (stable before toggle fires!)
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
  logic [7:0]  copy_idx_q;      // 0..128 (pipeline stage for 1-cycle BRAM read)
  logic        rd_pipe_v_q;
  logic [6:0]  rd_pipe_addr_q;
  logic [31:0] cache_rd_q;

  (* ASYNC_REG = "TRUE" *) logic [2:0] done_sync_soc_q;
  wire done_pulse_soc = done_sync_soc_q[2] ^ done_sync_soc_q[1];

  (* ASYNC_REG = "TRUE" *) logic [2:0] info_sync_soc_q;
  wire info_pulse_soc = info_sync_soc_q[2] ^ info_sync_soc_q[1];

  // Port B of cache_ram (soc_clk domain): pure read-only SDP BRAM port!
  // (On a write hitting the cached 4 KiB line, we cleanly invalidate cache_valid_q.)
  wire [9:0] soc_cache_raddr = {cur_lba_q[2:0], copy_idx_q[6:0]};
  always_ff @(posedge soc_clk) begin
    cache_rd_q <= cache_ram[soc_cache_raddr];
  end

  assign blk_buf_raddr = copy_idx_q[6:0];
  assign blk_buf_we    = rd_pipe_v_q;
  assign blk_buf_waddr = rd_pipe_addr_q;
  assign blk_buf_wdata = cache_rd_q;
  assign blk_err       = 1'b0;

  always_ff @(posedge soc_clk) begin
    blk_done    <= 1'b0;
    rd_pipe_v_q <= 1'b0;

    if (soc_rst) begin
      soc_st_q        <= S_IDLE;
      cache_valid_q   <= 1'b0;
      cache_tag_q     <= 25'd0;
      cur_lba_q       <= 28'd0;
      copy_idx_q      <= 8'd0;
      rd_pipe_addr_q  <= 7'd0;
      req_tog_soc_q   <= 1'b0;
      req_is_wr_q     <= 1'b0;
      req_lba_q       <= 28'd0;
      req_seq_q       <= 16'd1;
      done_sync_soc_q <= 3'd0;
      info_sync_soc_q <= 3'd0;
      disk_sectors    <= DEFAULT_SECTORS;
    end else begin
      done_sync_soc_q <= {done_sync_soc_q[1:0], done_tog_gmii_q};
      info_sync_soc_q <= {info_sync_soc_q[1:0], info_tog_gmii_q};
      if (info_pulse_soc && info_sectors_gmii_q != 28'd0)
        disk_sectors <= info_sectors_gmii_q;

      case (soc_st_q)
        S_IDLE: begin
          if (blk_rd_req && !blk_done) begin
            cur_lba_q  <= blk_lba;
            copy_idx_q <= 8'd0;
            if (cache_valid_q && (blk_lba[27:3] == cache_tag_q)) begin
              soc_st_q <= S_RD_HIT;
            end else begin
              req_is_wr_q   <= 1'b0;
              req_lba_q     <= {blk_lba[27:3], 3'b000}; // 8-sector aligned 4 KiB fetch!
              req_seq_q     <= req_seq_q + 16'd1;
              req_tog_soc_q <= ~req_tog_soc_q;
              soc_st_q      <= S_RD_MISS;
            end
          end else if (blk_wr_req && !blk_done) begin
            cur_lba_q  <= blk_lba;
            copy_idx_q <= 8'd0;
            if (cache_valid_q && (blk_lba[27:3] == cache_tag_q))
              cache_valid_q <= 1'b0;
            soc_st_q   <= S_WR_COPY;
          end
        end

        S_RD_MISS: begin
          if (done_pulse_soc) begin
            cache_valid_q <= 1'b1;
            cache_tag_q   <= cur_lba_q[27:3];
            copy_idx_q    <= 8'd0;
            soc_st_q      <= S_RD_HIT;
          end
        end

        S_RD_HIT: begin
          // Stream 128 dwords from cache_ram into pc_ata_ide's 512B sector buffer
          if (copy_idx_q < 8'd128) begin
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
          // Copy 128 dwords from pc_ata_ide's sector buffer into wr_ram (combinational rdata)
          wr_ram[copy_idx_q[6:0]] <= blk_buf_rdata;
          if (copy_idx_q == 8'd127) begin
            req_is_wr_q   <= 1'b1;
            req_lba_q     <= cur_lba_q;
            req_seq_q     <= req_seq_q + 16'd1;
            req_tog_soc_q <= ~req_tog_soc_q;
            soc_st_q      <= S_WR_WAIT;
          end else begin
            copy_idx_q <= copy_idx_q + 8'd1;
          end
        end

        S_WR_WAIT: begin
          if (done_pulse_soc) begin
            blk_done <= 1'b1;
            soc_st_q <= S_IDLE;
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
  wire req_pulse_g = req_sync_g_q[2] ^ req_sync_g_q[1];

  logic [47:0] host_mac_q;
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
  logic        rx_is_arp_q, rx_is_udp_q;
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
  logic        rx_kbd_ok_q, rx_mse_ok_q;
  logic [5:0]  rx_hid_len_q;
  logic [7:0]  rx_hid_tmp [0:31];

  // Port A of cache_ram (gmii_clk write during RD_DATA payload, bytes 58..1081)
  logic        gmii_cache_we;
  logic [9:0]  gmii_cache_waddr;
  logic [31:0] gmii_cache_wdata;
  always_ff @(posedge gmii_clk) begin
    if (gmii_cache_we)
      cache_ram[gmii_cache_waddr] <= gmii_cache_wdata;
  end

  wire rx_mac_ok = (rx_dst_mac_q == FPGA_MAC) || (rx_dst_mac_q == 48'hFFFF_FFFF_FFFF);
  wire rx_udp_ok = rx_is_udp_q && rx_mac_ok && (rx_ip_proto_q == 8'd17) &&
                   (rx_ip_dst_q == FPGA_IP) && (rx_udp_dport_q == UDP_PORT) &&
                   (rx_magic_q == 32'h5035_554B); // "KU5P" LE

  // HID dequeue from gmii_clk FIFO -> soc_clk toggle + 1-byte/cycle RX burst drainer
  // (avoids 32x32 barrel-shifted parallel FIFO write muxes -> saves ~18,000 LUTs!)
  logic       kbd_inflight_g_q, mse_inflight_g_q;
  logic [1:0] hid_drain_kind_q; // 0=idle, 1=kbd, 2=mse
  logic [4:0] hid_drain_idx_q;
  logic [5:0] hid_drain_rem_q;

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
      rx_hid_len_q       <= 6'd0;

      req_sync_g_q       <= 3'd0;
      host_mac_q         <= 48'hFFFF_FFFF_FFFF;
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
    end else begin
      req_sync_g_q     <= {req_sync_g_q[1:0], req_tog_soc_q};
      kbd_ack_sync_g_q <= {kbd_ack_sync_g_q[1:0], kbd_ack_soc_q};
      mse_ack_sync_g_q <= {mse_ack_sync_g_q[1:0], mse_ack_soc_q};
      con_tog_sync_g_q <= {con_tog_sync_g_q[1:0], con_tog_s_q};

      // Clear TX trigger flags once TX FSM accepts them
      if (tx_accept_arp_rep) need_arp_rep_q <= 1'b0;
      if (tx_accept_arp_req) need_arp_req_q <= 1'b0;
      if (tx_accept_disk)    need_disk_tx_q <= 1'b0;
      if (tx_accept_con) begin
        need_con_tx_q   <= 1'b0;
        con_len_g_q     <= 6'd0;
        con_flush_cnt_q <= 19'd0;
      end

      // Console byte arrival from soc_clk
      if ((con_tog_sync_g_q[2] ^ con_tog_sync_g_q[1]) && !need_con_tx_q) begin
        con_ack_g_q <= ~con_ack_g_q;
        if (con_len_g_q < 6'd32) begin
          con_buf_g[con_len_g_q[4:0]] <= con_hold_s_q;
          con_len_g_q                 <= con_len_g_q + 6'd1;
          con_flush_cnt_q             <= 19'd0;
          if ((con_len_g_q == 6'd31) || (con_hold_s_q == 8'h0A)) begin
            if (host_mac_valid_q) need_con_tx_q <= 1'b1;
          end
        end
      end else if (con_len_g_q != 6'd0 && !need_con_tx_q) begin
        if (con_flush_cnt_q == 19'd250_000) begin // ~2 ms idle flush @ 125 MHz
          if (host_mac_valid_q) need_con_tx_q <= 1'b1;
          else                  con_len_g_q   <= 6'd0;
          con_flush_cnt_q <= 19'd0;
        end else begin
          con_flush_cnt_q <= con_flush_cnt_q + 19'd1;
        end
      end

      // HID FIFOs -> soc_clk toggle handshake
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

      // New Disk Request from soc_clk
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
      end else if (disk_active_q) begin
        if (retry_cnt_q >= RETRY_TICKS) begin
          retry_cnt_q <= 24'd0;
          if (host_mac_valid_q)
            need_disk_tx_q <= 1'b1;
          else
            need_arp_req_q <= 1'b1;
        end else begin
          retry_cnt_q <= retry_cnt_q + 24'd1;
        end
      end

      // ---- RX Ethernet Frame State Machine ----
      if (!gmii_rx_dv) begin
        if (rx_st_q == RX_BODY) begin
          // End of frame! Verify IEEE 802.3 CRC-32 residue (0xDEBB20E3)
          if (rx_crc_q == 32'hDEBB_20E3 && rx_pos_q >= 12'd64) begin
            // 1. ARP Request/Reply
            if (rx_is_arp_q && rx_mac_ok && (rx_arp_tpa_q == FPGA_IP)) begin
              if (rx_arp_spa_q == HOST_IP) begin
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
            // 2. KU5P UDP Application Packet
            if (rx_udp_ok) begin
              if (rx_ip_src_q == HOST_IP) begin
                host_mac_q       <= rx_src_mac_q;
                host_mac_valid_q <= 1'b1;
              end
              // RD_DATA chunk (4 x 1024B chunks complete the 4 KiB read!)
              if (rx_rd_chunk_ok_q && disk_active_q && !disk_is_wr_q) begin
                logic [3:0] new_mask;
                new_mask = rd_chunk_mask_q | (4'b0001 << rx_rd_chunk_idx_q);
                rd_chunk_mask_q <= new_mask;
                retry_cnt_q     <= 24'd0;
                if (new_mask == 4'b1111) begin
                  disk_active_q   <= 1'b0;
                  done_tog_gmii_q <= ~done_tog_gmii_q;
                end
              end
              // WR_ACK
              if (rx_wr_ack_ok_q && disk_active_q && disk_is_wr_q) begin
                disk_active_q   <= 1'b0;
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
            end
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
                rx_rd_chunk_ok_q <= 1'b0;
                rx_wr_ack_ok_q   <= 1'b0;
                rx_info_ok_q     <= 1'b0;
                rx_kbd_ok_q      <= 1'b0;
                rx_mse_ok_q      <= 1'b0;
                rx_hid_len_q     <= 6'd0;
              end else if (gmii_rxd != 8'h55) begin
                rx_st_q <= RX_IDLE;
              end
            end
            RX_BODY: begin
              rx_crc_q <= crc32_byte(rx_crc_q, gmii_rxd);
              rx_pos_q <= rx_pos_q + 12'd1;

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
                          rx_app_seq_q == disk_seq_q && rx_app_sub_q < 8'd4) begin
                        rx_rd_chunk_ok_q  <= 1'b1;
                        rx_rd_chunk_idx_q <= rx_app_sub_q[1:0];
                      end else if (rx_app_type_q == 8'h04 && disk_active_q && disk_is_wr_q &&
                                   rx_app_seq_q == disk_seq_q) begin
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
    PKT_CONSOLE = 3'd4
  } tx_pkt_t;

  tx_st_t      tx_st_q;
  tx_pkt_t     tx_pkt_q;
  logic [10:0] tx_pos_q, tx_end_q; // frame body bytes (60..570)
  logic [3:0]  tx_sub_q;           // preamble / FCS / IFG counter
  logic [31:0] tx_crc_q;
  logic [15:0] tx_ip_id_q;
  logic [5:0]  tx_con_len_q;
  logic [47:0] tx_dst_mac_q;
  logic [31:0] tx_dst_ip_q;
  logic [27:0] tx_lba_q;
  logic [15:0] tx_seq_q;

  wire tx_accept_arp_rep = (tx_st_q == TX_IDLE) && need_arp_rep_q;
  wire tx_accept_arp_req = (tx_st_q == TX_IDLE) && !need_arp_rep_q && need_arp_req_q;
  wire tx_accept_disk    = (tx_st_q == TX_IDLE) && !need_arp_rep_q && !need_arp_req_q && need_disk_tx_q;
  wire tx_accept_con     = (tx_st_q == TX_IDLE) && !need_arp_rep_q && !need_arp_req_q && !need_disk_tx_q && need_con_tx_q;

  // Dynamic IPv4 header fields & one's-complement checksum
  wire [15:0] tx_udp_len = (tx_pkt_q == PKT_WR_REQ)  ? 16'd536 : // 8 + 16 + 512
                           (tx_pkt_q == PKT_CONSOLE) ? (16'd24 + {10'd0, tx_con_len_q}) :
                                                       16'd24;   // 8 + 16
  wire [15:0] tx_ip_len  = 16'd20 + tx_udp_len;

  // Compute IPv4 header checksum combinationally
  logic [15:0] tx_ip_csum;
  always_comb begin
    logic [19:0] s;
    s = 20'h4500 + {4'd0, tx_ip_len} + {4'd0, tx_ip_id_q} + 20'h4000 + 20'h4011 +
        {4'd0, FPGA_IP[31:16]} + {4'd0, FPGA_IP[15:0]} +
        {4'd0, HOST_IP[31:16]} + {4'd0, HOST_IP[15:0]};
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
        11'd30: tx_body_byte = HOST_IP[31:24]; 11'd31: tx_body_byte = HOST_IP[23:16];
        11'd32: tx_body_byte = HOST_IP[15:8];  11'd33: tx_body_byte = HOST_IP[7:0];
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
        11'd46: tx_body_byte = (tx_pkt_q == PKT_RD_REQ) ? 8'h01 :
                               (tx_pkt_q == PKT_WR_REQ) ? 8'h03 : 8'h20;
        11'd47: tx_body_byte = (tx_pkt_q == PKT_CONSOLE) ? {2'd0, tx_con_len_q} : 8'h00;
        11'd48: tx_body_byte = tx_seq_q[7:0];
        11'd49: tx_body_byte = tx_seq_q[15:8];
        11'd50: tx_body_byte = tx_lba_q[7:0];
        11'd51: tx_body_byte = tx_lba_q[15:8];
        11'd52: tx_body_byte = tx_lba_q[23:16];
        11'd53: tx_body_byte = {4'd0, tx_lba_q[27:24]};
        default: begin
          if (tx_pos_q >= 11'd58) begin
            poff = tx_pos_q - 11'd58;
            if (tx_pkt_q == PKT_WR_REQ && poff < 11'd512) begin
              dw = wr_ram[poff[8:2]];
              tx_body_byte = dw[8*poff[1:0] +: 8];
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
      tx_lba_q     <= 28'd0;
      tx_seq_q     <= 16'd0;
      gmii_tx_en   <= 1'b0;
      gmii_txd     <= 8'd0;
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
            tx_dst_ip_q  <= HOST_IP;
            tx_end_q     <= 11'd60;
            tx_sub_q     <= 4'd0;
            tx_st_q      <= TX_PRE;
          end else if (tx_accept_disk) begin
            tx_pkt_q     <= disk_is_wr_q ? PKT_WR_REQ : PKT_RD_REQ;
            tx_dst_mac_q <= host_mac_q;
            tx_dst_ip_q  <= HOST_IP;
            tx_lba_q     <= disk_lba_q;
            tx_seq_q     <= disk_seq_q;
            tx_end_q     <= disk_is_wr_q ? 11'd570 : 11'd60;
            tx_ip_id_q   <= tx_ip_id_q + 16'd1;
            tx_sub_q     <= 4'd0;
            tx_st_q      <= TX_PRE;
          end else if (tx_accept_con) begin
            logic [10:0] flen;
            flen = 11'd58 + {5'd0, con_len_g_q};
            tx_pkt_q     <= PKT_CONSOLE;
            tx_dst_mac_q <= host_mac_q;
            tx_dst_ip_q  <= HOST_IP;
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
              tx_sub_q <= 4'd0;
              tx_st_q  <= TX_IFG;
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
