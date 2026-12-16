// ============================================================================
// ku5p_pc_top.sv — Standalone ATK-KU5 (XCKU5P-FFVB676-2-I) PC SoC Top-Level
//
// Zero Linux / Zero RV64 coprocessor! Pure single-FPGA IBM PC/AT + PCI +
// S3 Trio64V+ + Sound Blaster 16 + OPL3 + Gigabit UDP Disk/HID + 720p60 HDMI A/V!
//
// Interfaces on ALIENTEK ATK-KU5:
//   - 100 MHz diff clock (J23) + 2 GB 32-bit DDR4 (ddr4_0 MIG -> 128 MiB RAM)
//   - HDMI OUT (J7, Bank 65 1.8V LVDS, jumper J5 1-2): 1280x720p60 + 48kHz PCM
//   - YT8531 Gigabit Ethernet RGMII (Bank 87 LVCMOS33): Pure-RTL UDP Disk & HID
//   - J16 Physical PS/2 Open-Drain Dual-Mux (J11/J10 KBD, J9/H9 MSE, LVCMOS33)
//   - CH340E USB UART TX (F15, 115200 8N1) mirroring Bochs 0xE9 / COM1 console
//   - Status LEDs (G26/G25) + Quiet 25 kHz / 30% Fan PWM (AE18)
// ============================================================================
module ku5p_pc_top #(
  parameter real   SOC_CLK_DIV_F = 9.0,            // 1106.25 / 9.0 = 122.917 MHz (0-violation KU5P sign-off!)
  parameter int    SOC_CLK_RATE  = 122_916_667,
  parameter string BIOS_256_HEX  = "../soc/firmware/boot0_pci_256.hex",
  parameter string VBIOS_256_HEX = "../soc/firmware/64V1506_256.hex",
  parameter string VBIOS_32_HEX  = "../soc/firmware/64V1506.hex"
) (
  input  logic        sys_clk_p,
  input  logic        sys_clk_n,
  input  logic        sys_rst_n,
  input  logic [1:0]  key,
  output logic        uart_txd,
  input  logic        uart_rxd,
  output logic [1:0]  led,
  output logic        fan_pwm,

  // ---- HDMI OUT (J7, Bank 65 1.8V LVDS, J5 = 1-2) ----
  output logic        tmds_clk_p,
  output logic        tmds_clk_n,
  output logic [2:0]  tmds_data_p,
  output logic [2:0]  tmds_data_n,

  // ---- Physical J16 PS/2 Open-Drain Bus (Bank 87 LVCMOS33) ----
  // [0]=J11 kbd_clk, [1]=J10 kbd_dat, [2]=J9 mouse_clk, [3]=H9 mouse_dat
  inout  wire  [3:0]  ps2_bus,

  // ---- YT8531 Gigabit Ethernet RGMII (Bank 87 LVCMOS33) ----
  input  logic        eth_rxc,
  input  logic        eth_rx_ctl,
  input  logic [3:0]  eth_rxd,
  output logic        eth_txc,
  output logic        eth_tx_ctl,
  output logic [3:0]  eth_txd,
  output logic        eth_rst_n,
  output logic        eth_mdc,
  inout  wire         eth_mdio,

  // ---- Onboard 2 GB 32-bit DDR4 (Bank 66 / Bank 67) ----
  output logic        c0_ddr4_act_n,
  output logic [16:0] c0_ddr4_adr,
  output logic [1:0]  c0_ddr4_ba,
  output logic [0:0]  c0_ddr4_bg,
  output logic [0:0]  c0_ddr4_cke,
  output logic [0:0]  c0_ddr4_odt,
  output logic [0:0]  c0_ddr4_cs_n,
  output logic [0:0]  c0_ddr4_ck_t,
  output logic [0:0]  c0_ddr4_ck_c,
  output logic        c0_ddr4_reset_n,
  inout  wire  [3:0]  c0_ddr4_dm_dbi_n,
  inout  wire  [31:0] c0_ddr4_dq,
  inout  wire  [3:0]  c0_ddr4_dqs_c,
  inout  wire  [3:0]  c0_ddr4_dqs_t
);
  // ==========================================================================
  // 1. ATK-KU5 DDR4 MIG IP (ddr4_0) -> 250 MHz ui_clk + 50 MHz addn_ui_clkout1
  // ==========================================================================
  logic         ui_clk, ui_rst, clk_50m, calib_done;
  logic [28:0]  app_addr;
  logic [2:0]   app_cmd;
  logic         app_en, app_wdf_end, app_wdf_wren;
  logic [255:0] app_wdf_data, app_rd_data;
  logic [31:0]  app_wdf_mask;
  logic         app_rd_data_end, app_rd_data_valid, app_rdy, app_wdf_rdy;

  ddr4_0 u_ddr4_0 (
    .sys_rst                   (~sys_rst_n),
    .c0_sys_clk_p              (sys_clk_p),
    .c0_sys_clk_n              (sys_clk_n),
    .c0_ddr4_act_n             (c0_ddr4_act_n),
    .c0_ddr4_adr               (c0_ddr4_adr),
    .c0_ddr4_ba                (c0_ddr4_ba),
    .c0_ddr4_bg                (c0_ddr4_bg),
    .c0_ddr4_cke               (c0_ddr4_cke),
    .c0_ddr4_odt               (c0_ddr4_odt),
    .c0_ddr4_cs_n              (c0_ddr4_cs_n),
    .c0_ddr4_ck_t              (c0_ddr4_ck_t),
    .c0_ddr4_ck_c              (c0_ddr4_ck_c),
    .c0_ddr4_reset_n           (c0_ddr4_reset_n),
    .c0_ddr4_dm_dbi_n          (c0_ddr4_dm_dbi_n),
    .c0_ddr4_dq                (c0_ddr4_dq),
    .c0_ddr4_dqs_c             (c0_ddr4_dqs_c),
    .c0_ddr4_dqs_t             (c0_ddr4_dqs_t),
    .c0_init_calib_complete    (calib_done),
    .c0_ddr4_ui_clk            (ui_clk),
    .c0_ddr4_ui_clk_sync_rst   (ui_rst),
    .addn_ui_clkout1           (clk_50m),
    .dbg_clk                   (),
    .dbg_bus                   (),
    .c0_ddr4_app_addr          (app_addr),
    .c0_ddr4_app_cmd           (app_cmd),
    .c0_ddr4_app_en            (app_en),
    .c0_ddr4_app_hi_pri        (1'b0),
    .c0_ddr4_app_wdf_data      (app_wdf_data),
    .c0_ddr4_app_wdf_end       (app_wdf_end),
    .c0_ddr4_app_wdf_mask      (app_wdf_mask),
    .c0_ddr4_app_wdf_wren      (app_wdf_wren),
    .c0_ddr4_app_rd_data       (app_rd_data),
    .c0_ddr4_app_rd_data_end   (app_rd_data_end),
    .c0_ddr4_app_rd_data_valid (app_rd_data_valid),
    .c0_ddr4_app_rdy           (app_rdy),
    .c0_ddr4_app_wdf_rdy       (app_wdf_rdy)
  );

  // ==========================================================================
  // 2. Clock Generation:
  //    u_soc_mmcm  : 50 MHz * 22.125 = 1106.25 MHz VCO
  //                  CLKOUT0 / SOC_CLK_DIV_F (7.375 -> 150.000 MHz SoC)
  //                  CLKOUT1 / 45            (-> 24.583 MHz OPL3 audio, +0.03%)
  //    u_hdmi_mmcm : 50 MHz / 2 * 59.375 = 1484.375 MHz VCO
  //                  CLKOUT0 / 20.0 -> 74.21875 MHz pix_clk (CEA-861 720p60)
  //                  CLKOUT1 / 4    -> 371.09375 MHz (5x) & /2 -> 185.547 MHz (2.5x)
  // ==========================================================================
  logic soc_fb, soc_fb_buf, clk_soc_raw, clk_aud_raw, clk_soc, clk_audio, soc_mmcm_locked;

  MMCME4_BASE #(
    .BANDWIDTH        ("OPTIMIZED"),
    .CLKIN1_PERIOD    (20.0),
    .DIVCLK_DIVIDE    (1),
    .CLKFBOUT_MULT_F  (22.125),
    .CLKOUT0_DIVIDE_F (SOC_CLK_DIV_F),
    .CLKOUT1_DIVIDE   (45),
    .STARTUP_WAIT     ("FALSE")
  ) u_soc_mmcm (
    .CLKIN1   (clk_50m),
    .RST      (ui_rst),
    .PWRDWN   (1'b0),
    .CLKFBIN  (soc_fb_buf),
    .CLKFBOUT (soc_fb),
    .CLKOUT0  (clk_soc_raw),
    .CLKOUT1  (clk_aud_raw),
    .LOCKED   (soc_mmcm_locked)
  );
  BUFG u_bufg_soc_fb (.I(soc_fb),      .O(soc_fb_buf));
  BUFG u_bufg_soc    (.I(clk_soc_raw), .O(clk_soc));
  BUFG u_bufg_aud    (.I(clk_aud_raw), .O(clk_audio));

  logic hdmi_fb, hdmi_fb_buf, pix_raw, serial_raw, pix_clk, pixel_clk_5x, pixel_clk_2_5x, hdmi_locked;

  MMCME4_BASE #(
    .BANDWIDTH        ("OPTIMIZED"),
    .CLKIN1_PERIOD    (20.0),
    .DIVCLK_DIVIDE    (2),
    .CLKFBOUT_MULT_F  (59.375),
    .CLKOUT0_DIVIDE_F (20.0),
    .CLKOUT1_DIVIDE   (4),
    .STARTUP_WAIT     ("FALSE")
  ) u_hdmi_mmcm (
    .CLKIN1   (clk_50m),
    .RST      (ui_rst),
    .PWRDWN   (1'b0),
    .CLKFBIN  (hdmi_fb_buf),
    .CLKFBOUT (hdmi_fb),
    .CLKOUT0  (pix_raw),
    .CLKOUT1  (serial_raw),
    .LOCKED   (hdmi_locked)
  );
  BUFG u_bufg_hdmi_fb (.I(hdmi_fb), .O(hdmi_fb_buf));
  BUFG u_bufg_pix     (.I(pix_raw), .O(pix_clk));
  BUFGCE_DIV #(.BUFGCE_DIVIDE(1), .SIM_DEVICE("ULTRASCALE_PLUS")) u_bufg_5x (
    .I(serial_raw), .CE(1'b1), .CLR(1'b0), .O(pixel_clk_5x)
  );
  BUFGCE_DIV #(.BUFGCE_DIVIDE(2), .SIM_DEVICE("ULTRASCALE_PLUS")) u_bufg_25x (
    .I(serial_raw), .CE(1'b1), .CLR(1'b0), .O(pixel_clk_2_5x)
  );

  // ==========================================================================
  // 3. Synchronized Domain Resets & Pushbuttons (key[0]=soft reset, key[1]=phys PS/2 mode)
  // ==========================================================================
  (* ASYNC_REG = "TRUE" *) logic [2:0] calib_sync = 3'b000;
  (* ASYNC_REG = "TRUE" *) logic [2:0] uirst_sync = 3'b111;
  (* ASYNC_REG = "TRUE" *) logic [2:0] slock_sync = 3'b000;
  (* ASYNC_REG = "TRUE" *) logic [1:0] key0_sync  = 2'b11;
  (* ASYNC_REG = "TRUE" *) logic [1:0] key1_sync  = 2'b11;

  logic [6:0] soc_rst_cnt = 7'd0;
  logic       soc_rst;

  always_ff @(posedge clk_soc) begin
    calib_sync <= {calib_sync[1:0], calib_done};
    uirst_sync <= {uirst_sync[1:0], ui_rst};
    slock_sync <= {slock_sync[1:0], soc_mmcm_locked};
    key0_sync  <= {key0_sync[0],    key[0]};
    key1_sync  <= {key1_sync[0],    key[1]};

    if (uirst_sync[2] || !calib_sync[2] || !slock_sync[2] || !key0_sync[1])
      soc_rst_cnt <= 7'd0;
    else if (soc_rst_cnt != 7'd127)
      soc_rst_cnt <= soc_rst_cnt + 7'd1;
  end
  assign soc_rst = (soc_rst_cnt != 7'd127);

  (* ASYNC_REG = "TRUE" *) logic [2:0] pix_rel_q = 3'b000;
  always_ff @(posedge pix_clk or negedge hdmi_locked) begin
    if (!hdmi_locked) pix_rel_q <= 3'b000;
    else              pix_rel_q <= {pix_rel_q[1:0], 1'b1};
  end
  wire pix_rst = !pix_rel_q[2];

  // ==========================================================================
  // 4. DDR4 256-bit Cache-Line CDC Bridge (128 MiB Guest RAM)
  // ==========================================================================
  logic         ram_req, ram_wr, ram_ack;
  logic [26:5]  ram_addr;
  logic [255:0] ram_wdata, ram_rdata;

  ku5p_ddr4_bridge u_ddr4_bridge (
    .soc_clk             (clk_soc),
    .soc_rst             (soc_rst),
    .ram_req             (ram_req),
    .ram_wr              (ram_wr),
    .ram_line_addr       (ram_addr),
    .ram_wdata           (ram_wdata),
    .ram_ack             (ram_ack),
    .ram_rdata           (ram_rdata),
    .ui_clk              (ui_clk),
    .ui_rst              (ui_rst),
    .init_calib_complete (calib_done),
    .app_addr            (app_addr),
    .app_cmd             (app_cmd),
    .app_en              (app_en),
    .app_wdf_data        (app_wdf_data),
    .app_wdf_end         (app_wdf_end),
    .app_wdf_mask        (app_wdf_mask),
    .app_wdf_wren        (app_wdf_wren),
    .app_rd_data         (app_rd_data),
    .app_rd_data_valid   (app_rd_data_valid),
    .app_rdy             (app_rdy),
    .app_wdf_rdy         (app_wdf_rdy)
  );

  // ==========================================================================
  // 5. YT8531 Gigabit RGMII PHY + Pure-RTL UDP Disk & HID Client
  // ==========================================================================
  // YT8531 on ATK-KU5 is hardware-strapped to RGMII-ID 1000 Mbps; keep MDIO idle.
  assign eth_mdc  = 1'b0;
  assign eth_mdio = 1'bz;

  logic       gmii_clk, gmii_rx_dv, gmii_rx_valid, gmii_rx_er, gmii_tx_step, gmii_tx_en;
  logic [7:0] gmii_rxd, gmii_txd;

  rgmii_phy_ku5p u_rgmii_phy (
    .clk_50m       (clk_50m),
    .sys_rst_n     (sys_rst_n),
    .is_gigabit    (1'b1),
    .txc_invert    (1'b0),
    .eth_rxc       (eth_rxc),
    .eth_rx_ctl    (eth_rx_ctl),
    .eth_rxd       (eth_rxd),
    .eth_txc       (eth_txc),
    .eth_tx_ctl    (eth_tx_ctl),
    .eth_txd       (eth_txd),
    .eth_rst_n     (eth_rst_n),
    .gmii_clk      (gmii_clk),
    .gmii_rx_dv    (gmii_rx_dv),
    .gmii_rx_valid (gmii_rx_valid),
    .gmii_rx_er    (gmii_rx_er),
    .gmii_rxd      (gmii_rxd),
    .gmii_tx_step  (gmii_tx_step),
    .gmii_tx_en    (gmii_tx_en),
    .gmii_txd      (gmii_txd)
  );

  (* ASYNC_REG = "TRUE" *) logic [2:0] gmii_rst_sync = 3'b111;
  always_ff @(posedge gmii_clk) begin
    gmii_rst_sync <= {gmii_rst_sync[1:0], (!eth_rst_n || !sys_rst_n)};
  end
  wire gmii_rst = gmii_rst_sync[2];

  logic [27:0] disk_sectors;
  logic        blk_rd_req, blk_wr_req, blk_buf_we, blk_done, blk_err;
  logic [27:0] blk_lba;
  logic [6:0]  blk_buf_waddr, blk_buf_raddr;
  logic [31:0] blk_buf_wdata, blk_buf_rdata;
  logic        kbd_inj_we, kbd_inj_ready, mouse_inj_we, mouse_inj_ready;
  logic [7:0]  kbd_inj_data, mouse_inj_data;
  logic        dbg_char_we;
  logic [7:0]  dbg_char_data;
  logic        net_link_seen, net_disk_busy;

  udp_disk_hid_client u_udp_client (
    .soc_clk         (clk_soc),
    .soc_rst         (soc_rst),
    .disk_sectors    (disk_sectors),
    .blk_rd_req      (blk_rd_req),
    .blk_wr_req      (blk_wr_req),
    .blk_lba         (blk_lba),
    .blk_buf_we      (blk_buf_we),
    .blk_buf_waddr   (blk_buf_waddr),
    .blk_buf_wdata   (blk_buf_wdata),
    .blk_buf_raddr   (blk_buf_raddr),
    .blk_buf_rdata   (blk_buf_rdata),
    .blk_done        (blk_done),
    .blk_err         (blk_err),
    .kbd_inj_we      (kbd_inj_we),
    .kbd_inj_data    (kbd_inj_data),
    .kbd_inj_ready   (kbd_inj_ready),
    .mouse_inj_we    (mouse_inj_we),
    .mouse_inj_data  (mouse_inj_data),
    .mouse_inj_ready (mouse_inj_ready),
    .dbg_char_we     (dbg_char_we),
    .dbg_char_data   (dbg_char_data),
    .gmii_clk        (gmii_clk),
    .gmii_rst        (gmii_rst),
    .gmii_rx_dv      (gmii_rx_dv),
    .gmii_rx_valid   (gmii_rx_valid),
    .gmii_rx_er      (gmii_rx_er),
    .gmii_rxd        (gmii_rxd),
    .gmii_tx_step    (gmii_tx_step),
    .gmii_tx_en      (gmii_tx_en),
    .gmii_txd        (gmii_txd),
    .net_link_seen   (net_link_seen),
    .net_disk_busy   (net_disk_busy)
  );

  // ==========================================================================
  // 6. Physical J16 Open-Drain PS/2 IOBUFs (Wired-AND with Virtual UDP HID)
  // ==========================================================================
  logic [3:0] ps2_in_raw, ps2_oe_n;
  for (genvar p = 0; p < 4; p++) begin : gen_ps2_iobuf
    IOBUF u_ps2_pad (
      .I  (1'b0),
      .O  (ps2_in_raw[p]),
      .T  (ps2_oe_n[p]),
      .IO (ps2_bus[p])
    );
  end

  // ==========================================================================
  // 7. Standalone ku5p-x86 PC SoC Core
  // ==========================================================================
  logic               vid_ce, vid_hs, vid_vs, vid_de;
  logic [23:0]        vid_rgb;
  logic               aud_sample_valid;
  logic signed [23:0] aud_sample_l, aud_sample_r;
  logic [2:0]         dbg_ret_insn_v;

  pc_soc_top #(
    .CLK_HZ        (real'(SOC_CLK_RATE)),
    .CLOCK_RATE_HZ (28'(SOC_CLK_RATE)),
    .BIOS_256_HEX  (BIOS_256_HEX),
    .VBIOS_256_HEX (VBIOS_256_HEX),
    .VBIOS_32_HEX  (VBIOS_32_HEX)
  ) u_pc_soc (
    .clk                    (clk_soc),
    .clk_audio              (clk_audio),
    .rst                    (soc_rst),
    .ram_req                (ram_req),
    .ram_wr                 (ram_wr),
    .ram_addr               (ram_addr),
    .ram_wdata              (ram_wdata),
    .ram_ack                (ram_ack),
    .ram_rdata              (ram_rdata),
    .disk_sectors           (disk_sectors),
    .blk_rd_req             (blk_rd_req),
    .blk_wr_req             (blk_wr_req),
    .blk_lba                (blk_lba),
    .blk_buf_we             (blk_buf_we),
    .blk_buf_waddr          (blk_buf_waddr),
    .blk_buf_wdata          (blk_buf_wdata),
    .blk_buf_raddr          (blk_buf_raddr),
    .blk_buf_rdata          (blk_buf_rdata),
    .blk_done               (blk_done),
    .blk_err                (blk_err),
    .kbd_inj_we             (kbd_inj_we),
    .kbd_inj_data           (kbd_inj_data),
    .kbd_inj_ready          (kbd_inj_ready),
    .mouse_inj_we           (mouse_inj_we),
    .mouse_inj_data         (mouse_inj_data),
    .mouse_inj_ready        (mouse_inj_ready),
    .phys_ps2_kbclk_in      (ps2_in_raw[0]),
    .phys_ps2_kbdat_in      (ps2_in_raw[1]),
    .phys_ps2_kbclk_oe_n    (ps2_oe_n[0]),
    .phys_ps2_kbdat_oe_n    (ps2_oe_n[1]),
    .phys_ps2_mouseclk_in   (ps2_in_raw[2]),
    .phys_ps2_mousedat_in   (ps2_in_raw[3]),
    .phys_ps2_mouseclk_oe_n (ps2_oe_n[2]),
    .phys_ps2_mousedat_oe_n (ps2_oe_n[3]),
    // Hold KEY1 low to suppress virtual auto-responder when using physical-only J16 PS/2
    .phys_ps2_kbd_present   (!key1_sync[1]),
    .phys_ps2_mouse_present (!key1_sync[1]),
    .vid_ce                 (vid_ce),
    .vid_hs                 (vid_hs),
    .vid_vs                 (vid_vs),
    .vid_de                 (vid_de),
    .vid_rgb                (vid_rgb),
    .aud_sample_valid       (aud_sample_valid),
    .aud_sample_l           (aud_sample_l),
    .aud_sample_r           (aud_sample_r),
    .dbg_char_we            (dbg_char_we),
    .dbg_char_data          (dbg_char_data),
    .dbg_post_code          (),
    .dbg_post_we            (),
    .dbg_cpu_halted         (),
    .dbg_cpu_pc             (),
    .dbg_ret_insn_v         (dbg_ret_insn_v),
    .dbg_cr0                (),
    .dbg_cpl                (),
    .dbg_eflags             (),
    .dbg_cs_base            (),
    .dbg_f1_pc              (),
    .dbg_rob_head_pc        (),
    .dbg_rob_head_op        (),
    .dbg_rob_cnt            (),
    .dbg_pic_intr           (),
    .dbg_pic_vec            (),
    .dbg_io_v               (),
    .dbg_io_wr              (),
    .dbg_io_port            (),
    .dbg_io_data            (),
    .dbg_io_pending         (),
    .dbg_mmio_pending       (),
    .dbg_mmio_addr          ()
  );

  // ==========================================================================
  // 8. 1280x720p60 HDMI Video + 48 kHz Stereo PCM Audio Transmitter (J7)
  // ==========================================================================
  logic [6:0][31:0] hdmi_stats_nc;

  pc_hdmi_av u_hdmi_av (
    .src_clk          (clk_soc),
    .src_rst          (soc_rst),
    .src_ce           (vid_ce),
    .src_de           (vid_de),
    .src_vs           (vid_vs),
    .src_rgb          (vid_rgb),
    .aud_sample_valid (aud_sample_valid),
    .aud_sample_l     (aud_sample_l),
    .aud_sample_r     (aud_sample_r),
    .pix_clk          (pix_clk),
    .pixel_clk_5x     (pixel_clk_5x),
    .pixel_clk_2_5x   (pixel_clk_2_5x),
    .pix_rst          (pix_rst),
    .tmds_clk_p       (tmds_clk_p),
    .tmds_clk_n       (tmds_clk_n),
    .tmds_data_p      (tmds_data_p),
    .tmds_data_n      (tmds_data_n),
    .hdmi_stats       (hdmi_stats_nc)
  );

  // ==========================================================================
  // 9. CH340E USB UART TX (115200 8N1) Mirroring Bochs 0xE9 / COM1 Console
  // ==========================================================================
  localparam int UART_DIV = SOC_CLK_RATE / 115200;
  logic [7:0]  utx_fifo [0:63];
  logic [5:0]  utx_wr_q, utx_rd_q;
  logic [15:0] utx_cnt_q;
  logic [3:0]  utx_bit_q;
  logic [9:0]  utx_shf_q;
  logic        utx_busy_q;

  wire [5:0] utx_wr_next = utx_wr_q + 6'd1;
  always_ff @(posedge clk_soc) begin
    if (soc_rst) begin
      utx_wr_q   <= 6'd0;
      utx_rd_q   <= 6'd0;
      utx_cnt_q  <= 16'd0;
      utx_bit_q  <= 4'd0;
      utx_shf_q  <= 10'h3FF;
      utx_busy_q <= 1'b0;
    end else begin
      if (dbg_char_we && (utx_wr_next != utx_rd_q)) begin
        utx_fifo[utx_wr_q] <= dbg_char_data;
        utx_wr_q           <= utx_wr_next;
      end
      if (!utx_busy_q) begin
        if (utx_rd_q != utx_wr_q) begin
          utx_shf_q  <= {1'b1, utx_fifo[utx_rd_q], 1'b0};
          utx_rd_q   <= utx_rd_q + 6'd1;
          utx_bit_q  <= 4'd0;
          utx_cnt_q  <= 16'(UART_DIV - 1);
          utx_busy_q <= 1'b1;
        end
      end else if (utx_cnt_q != 16'd0) begin
        utx_cnt_q <= utx_cnt_q - 16'd1;
      end else begin
        utx_shf_q <= {1'b1, utx_shf_q[9:1]};
        if (utx_bit_q == 4'd9) begin
          utx_busy_q <= 1'b0;
        end else begin
          utx_bit_q <= utx_bit_q + 4'd1;
          utx_cnt_q <= 16'(UART_DIV - 1);
        end
      end
    end
  end
  assign uart_txd = utx_busy_q ? utx_shf_q[0] : 1'b1;

  // ==========================================================================
  // 10. Status LEDs & Quiet 25 kHz / 30% Fan PWM (AE18)
  // ==========================================================================
  logic [25:0] hb_cnt  = 26'd0;
  logic [10:0] pwm_cnt = 11'd0;
  always_ff @(posedge clk_50m) begin
    hb_cnt  <= hb_cnt + 26'd1;
    pwm_cnt <= (pwm_cnt == 11'd1999) ? 11'd0 : (pwm_cnt + 11'd1);
    fan_pwm <= (pwm_cnt < 11'd600);
  end

  (* ASYNC_REG = "TRUE" *) logic [1:0] link_sync_50m = 2'b00;
  (* ASYNC_REG = "TRUE" *) logic [1:0] busy_sync_50m = 2'b00;
  always_ff @(posedge clk_50m) begin
    link_sync_50m <= {link_sync_50m[0], net_link_seen};
    busy_sync_50m <= {busy_sync_50m[0], net_disk_busy};
  end

  // LED0: DDR4 calib heartbeat; LED1: solid when Mac UDP host linked, blinks on disk I/O
  assign led[0] = calib_done ? hb_cnt[25] : 1'b0;
  assign led[1] = link_sync_50m[1] ^ busy_sync_50m[1];
endmodule
