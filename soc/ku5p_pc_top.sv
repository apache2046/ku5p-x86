// ============================================================================
// ku5p_pc_top.sv — top level of the PC on the ATK-KU5 board (XCKU5P-FFVB676-2-I): clocks, resets, memory, disk, network, HDMI, telemetry.
// The PC itself is pc_soc_top.sv.
//
//   - 100 MHz differential clock, 2 GB DDR4 with 32 bits (ddr4_0): 128 MB memory of the PC, 4 MB of the S3, frame store, disk store, Voodoo
//   - HDMI OUT (J7, bank 65, 1.8 V LVDS, jumper J5 1-2): 1280x720p60, sound 48 kHz
//   - YT8531 gigabit Ethernet, RGMII (bank 87, LVCMOS33): disk, CD-ROM, keyboard and mouse, console, state (soc/net/ku5_link.sv)
//   - microSD slot J12 (3.3 V, 4 data lines, read only): the disk without any host, chosen in a menu (soc/net/ku5_card.sv)
//   - J16: PS/2 keyboard (J11/J10) and mouse (J9/H9), open drain, LVCMOS33, beside the virtual ones
//   - CH340E USB UART, output only (F15, 115200 8N1): what the PC writes to port E9h / 402h and COM1
//   - LEDs (G26/G25), fan (AE18)
// ============================================================================
module ku5p_pc_top #(
  parameter real         SOC_CLK_MULT_F = 30.0,          // 50 MHz * 30 = 1500 MHz
  parameter real         SOC_CLK_DIV_F  = 9.375,         // 1500 / 9.375 = 160 MHz; after routing the clock may be changed (fpga/soc_clock.tcl)
  parameter int          SOC_AUD_DIV    = 61,            // 1500 / 61 = 24.59 MHz for the OPL3 (24.576 would be exact)
  parameter int          SOC_CLK_RATE   = 160_000_000,
  parameter logic [31:0] FPGA_IP       = 32'h0A_0A_17_F6, // 10.10.23.246
  parameter string       BIOS_256_HEX  = "../soc/firmware/boot0_pci_256.hex",
  parameter string       VBIOS_256_HEX = "../soc/firmware/64V1506_256.hex",
  parameter string       VBIOS_32_HEX  = "../soc/firmware/64V1506.hex"
) (
  input  logic        sys_clk_p,
  input  logic        sys_clk_n,
  input  logic        sys_rst_n,
  input  logic [1:0]  key,
  output logic        uart_txd,
  input  logic        uart_rxd,
  output logic [1:0]  led,
  output logic        fan_pwm,

  // ---- HDMI OUT (J7, bank 65, 1.8 V LVDS, J5 = 1-2) ----
  output logic        tmds_clk_p,
  output logic        tmds_clk_n,
  output logic [2:0]  tmds_data_p,
  output logic [2:0]  tmds_data_n,

  // ---- J16: PS/2, open drain (bank 87, LVCMOS33) ----
  // [0]=J11 kbd_clk, [1]=J10 kbd_dat, [2]=J9 mouse_clk, [3]=H9 mouse_dat
  inout  wire  [3:0]  ps2_bus,

  // ---- PCF8563, a clock with a battery, I2C (bank 84, LVCMOS33) ----
  inout  wire         iic_scl,
  inout  wire         iic_sda,

  // ---- microSD slot J12 (Bank 84 LVCMOS33): the data lines are inputs, nothing here can write a card ----
  output logic        sd_clk,
  inout  wire         sd_cmd,
  input  logic [3:0]  sd_dat,
  input  logic        sd_cd_n,

  // ---- YT8531 gigabit Ethernet, RGMII (bank 87, LVCMOS33) ----
  input  logic        eth_rxc,
  input  logic        eth_rx_ctl,
  input  logic [3:0]  eth_rxd,
  output logic        eth_txc,
  output logic        eth_tx_ctl,
  output logic [3:0]  eth_txd,
  output logic        eth_rst_n,
  output logic        eth_mdc,
  inout  wire         eth_mdio,

  // ---- 2 GB DDR4, 32 bits (banks 66 and 67) ----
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
  // 1. DDR4 Controller (ddr4_0): 250 MHz ui_clk, 50 MHz addn_ui_clkout1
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
  // 2. Clocks (all from the 50 MHz of the DDR4 controller):
  //    u_soc_mmcm  : 1500 MHz; / SOC_CLK_DIV_F: the PC, / SOC_AUD_DIV: the OPL3, / VD_DIV: the Voodoo
  //    u_hdmi_mmcm : 50 MHz / 2 * 59.375 = 1484.375 MHz
  //                  CLKOUT0 / 20.0 -> 74.21875 MHz pix_clk (720p60)
  //                  CLKOUT1 / 4    -> 371.09375 MHz (5x), / 2 -> 185.547 MHz (2.5x)
  // ==========================================================================
  logic soc_fb, soc_fb_buf, clk_soc_raw, clk_aud_raw, clk_soc, clk_audio, soc_mmcm_locked;
  localparam int VD_DIV = 12;                                // the Voodoo's clock: 1500 MHz / 12 = 125 MHz
  logic clk_vd_raw, clk_vd;

  MMCME4_BASE #(
    .BANDWIDTH        ("OPTIMIZED"),
    .CLKIN1_PERIOD    (20.0),
    .DIVCLK_DIVIDE    (1),
    .CLKFBOUT_MULT_F  (SOC_CLK_MULT_F),
    .CLKOUT0_DIVIDE_F (SOC_CLK_DIV_F),
    .CLKOUT1_DIVIDE   (SOC_AUD_DIV),
    .CLKOUT2_DIVIDE   (VD_DIV),
    .STARTUP_WAIT     ("FALSE")
  ) u_soc_mmcm (
    .CLKIN1   (clk_50m),
    .RST      (ui_rst),
    .PWRDWN   (1'b0),
    .CLKFBIN  (soc_fb_buf),
    .CLKFBOUT (soc_fb),
    .CLKOUT0  (clk_soc_raw),
    .CLKOUT1  (clk_aud_raw),
    .CLKOUT2  (clk_vd_raw),
    .LOCKED   (soc_mmcm_locked)
  );
  BUFG u_bufg_soc_fb (.I(soc_fb),      .O(soc_fb_buf));
  BUFG u_bufg_soc    (.I(clk_soc_raw), .O(clk_soc));
  BUFG u_bufg_aud    (.I(clk_aud_raw), .O(clk_audio));
  BUFG u_bufg_vd     (.I(clk_vd_raw), .O(clk_vd));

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
  // 3. Resets and Buttons (key[0] = reset, key[1] = PS/2 from the pins of J16 only)
  //    From JTAG (USER4): jtag_ctrl_q[0] = reset, [1] = other phase of the transmit clock, [2] = ignore key[0],
  //    [6:4] = bank of the telemetry
  // ==========================================================================
  logic [15:0] jtag_ctrl_q = 16'd0;
  (* ASYNC_REG = "TRUE" *) logic [1:0] jtag_rst_sync  = 2'b00;
  (* ASYNC_REG = "TRUE" *) logic [1:0] jtag_igk0_sync = 2'b00;
  (* ASYNC_REG = "TRUE" *) logic [1:0] jtag_txci_sync = 2'b00;

  (* ASYNC_REG = "TRUE" *) logic [2:0] calib_sync = 3'b000;
  (* ASYNC_REG = "TRUE" *) logic [2:0] uirst_sync = 3'b111;
  (* ASYNC_REG = "TRUE" *) logic [2:0] slock_sync = 3'b000;
  (* ASYNC_REG = "TRUE" *) logic [1:0] key0_sync     = 2'b11;
  (* ASYNC_REG = "TRUE" *) logic [1:0] key1_sync     = 2'b11;
  (* ASYNC_REG = "TRUE" *) logic [1:0] net_link_sync = 2'b00;
  logic        net_link_seen, net_disk_busy;
  // the card in the slot: the PC has to wait while the disk is chosen or changed; the card is its disk; the menu runs (then KEY0 is a key of the menu, not the reset)
  logic        card_hold, card_up, card_menu, card_refused;
  (* ASYNC_REG = "TRUE" *) logic [2:0] card_hold_s = 3'b111;
  (* ASYNC_REG = "TRUE" *) logic [2:0] card_up_s = 3'b000, card_menu_s = 3'b000, card_ref_s = 3'b000;

  logic [6:0]  soc_rst_cnt     = 7'd0;
  logic [29:0] cold_net_wait_q = 30'd0;
  logic        cold_net_done_q = 1'b0;
  logic        soc_rst         = 1'b1;

  always_ff @(posedge clk_soc) begin
    calib_sync     <= {calib_sync[1:0], calib_done};
    uirst_sync     <= {uirst_sync[1:0], ui_rst};
    slock_sync     <= {slock_sync[1:0], soc_mmcm_locked};
    key0_sync      <= {key0_sync[0],    key[0]};
    key1_sync      <= {key1_sync[0],    key[1]};
    net_link_sync  <= {net_link_sync[0], net_link_seen};
    jtag_rst_sync  <= {jtag_rst_sync[0],  jtag_ctrl_q[0]};
    jtag_igk0_sync <= {jtag_igk0_sync[0], jtag_ctrl_q[2]};
    jtag_txci_sync <= {jtag_txci_sync[0], jtag_ctrl_q[1]};

    card_hold_s    <= {card_hold_s[1:0], card_hold};
    card_up_s      <= {card_up_s[1:0],   card_up};
    card_menu_s    <= {card_menu_s[1:0], card_menu};
    card_ref_s     <= {card_ref_s[1:0],  card_refused};

    // After the configuration of the FPGA the PC waits until the host program is seen on the network, or about 4.5 s, so that the BIOS finds its disk.
    // A card in the slot is looked at first (ku5_card: hold); with a disk of the card nobody has to be waited for.
    if (!uirst_sync[2] && calib_sync[2] && slock_sync[2] && !cold_net_done_q && !card_hold_s[2]) begin
      if (card_up_s[2] || net_link_sync[1] || (cold_net_wait_q >= 30'd737_000_000))
        cold_net_done_q <= 1'b1;
      else
        cold_net_wait_q <= cold_net_wait_q + 30'd1;
    end

    if (uirst_sync[2] || !calib_sync[2] || !slock_sync[2] || !cold_net_done_q || card_hold_s[2] ||
        (!key0_sync[1] && !jtag_igk0_sync[1] && !card_menu_s[2]) || jtag_rst_sync[1]) begin
      soc_rst_cnt <= 7'd0;
      soc_rst     <= 1'b1;
    end else if (soc_rst_cnt != 7'd127) begin
      soc_rst_cnt <= soc_rst_cnt + 7'd1;
      soc_rst     <= 1'b1;
    end else begin
      soc_rst     <= 1'b0;
    end
  end

  (* ASYNC_REG = "TRUE" *) logic [2:0] pix_rel_q = 3'b000;
  always_ff @(posedge pix_clk or negedge hdmi_locked) begin
    if (!hdmi_locked) pix_rel_q <= 3'b000;
    else              pix_rel_q <= {pix_rel_q[1:0], 1'b1};
  end
  wire pix_rst = !pix_rel_q[2];

  // ==========================================================================
  // 4. DDR4 Bridge: Lines of 32 Bytes between the Clock of the PC and ui_clk
  // ==========================================================================
  logic         ram_req, ram_wr, ram_ack, ram_cmd_ack, ram_rd_valid;
  logic [26:5]  ram_addr;
  logic [255:0] ram_wdata, ram_rdata;

  logic         k_valid, k_wr, k_ready, kd_valid;             // the disk store
  logic [25:0]  k_addr;
  logic [255:0] k_data, kd_data;
  logic         v_rst, vw_valid, vw_ready, vq_valid, vq_ready, vd_valid;
  logic [19:0]  vw_addr, vq_addr;
  logic [255:0] vw_data, vd_data;
  logic [31:0]  vw_be;

  logic         g_valid, g_wr, g_ready, gd_valid;             // the Voodoo
  logic [25:0]  g_addr;
  logic [255:0] g_data, gd_data;
  logic [31:0]  g_be;

  ku5p_ddr4_bridge u_ddr4_bridge (
    .soc_clk             (clk_soc),
    .soc_rst             (soc_rst),
    .ram_req             (ram_req),
    .ram_wr              (ram_wr),
    .ram_line_addr       (ram_addr),
    .ram_wdata           (ram_wdata),
    .ram_pipe_en         (1'b1),
    .ram_ack             (ram_ack),
    .ram_cmd_ack         (ram_cmd_ack),
    .ram_rd_valid        (ram_rd_valid),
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
    .app_wdf_rdy         (app_wdf_rdy),
    .v_rst               (v_rst),
    .vw_valid            (vw_valid),
    .vw_addr             (vw_addr),
    .vw_data             (vw_data),
    .vw_be               (vw_be),
    .vw_ready            (vw_ready),
    .vq_valid            (vq_valid),
    .vq_addr             (vq_addr),
    .vq_ready            (vq_ready),
    .vd_valid            (vd_valid),
    .vd_data             (vd_data),
    .k_valid, .k_wr, .k_addr, .k_data, .k_ready, .kd_valid, .kd_data,
    .g_valid, .g_wr, .g_addr, .g_data, .g_be, .g_ready, .gd_valid, .gd_data
  );

  // Video side of the DDR4: the S3's 4 MB and the frame store of the HDMI output
  logic         vm_go, vm_room, vr_req, vr_done, sc_go, sc_cur, sc_bank, sc_wr, sc_cur_wr;
  logic [18:0]  vm_row, vr_row;
  logic [7:0]   vm_be;
  logic [63:0]  vm_wd, vr_q;
  logic [21:4]  sc_cur_line, sc_line;
  logic [8:0]   sc_beats, sc_a;
  logic [127:0] sc_d;
  logic         ov_go, ov_bank, ov_wr;
  logic [21:4]  ov_line;
  logic [8:0]   ov_beats;
  logic         fw_v, fw_rdy, fr_go, fr_v, fr_rdy;
  logic [18:0]  fw_line, fr_line;
  logic [255:0] fw_d, fr_d;
  logic [7:0]   fr_n;
  logic [6:0]   fr_i;
  vid_mem_port u_vid_mem (
    .clk(clk_soc), .rst(soc_rst),
    .vm_go(vm_go), .vm_row(vm_row), .vm_be(vm_be), .vm_wd(vm_wd), .vm_room(vm_room),
    .vr_req(vr_req), .vr_row(vr_row), .vr_q(vr_q), .vr_done(vr_done),
    .sc_go(sc_go), .sc_cur(sc_cur), .sc_cur_line(sc_cur_line), .sc_line(sc_line), .sc_beats(sc_beats), .sc_bank(sc_bank),
    .sc_wr(sc_wr), .sc_a(sc_a), .sc_cur_wr(sc_cur_wr), .sc_d(sc_d),
    .ov_go(ov_go), .ov_line(ov_line), .ov_beats(ov_beats), .ov_bank(ov_bank), .ov_wr(ov_wr),
    .fw_v(fw_v), .fw_line(fw_line), .fw_d(fw_d), .fw_rdy(fw_rdy),
    .fr_go(fr_go), .fr_line(fr_line), .fr_n(fr_n), .fr_v(fr_v), .fr_i(fr_i), .fr_d(fr_d), .fr_rdy(fr_rdy),
    .ui_clk(ui_clk), .ui_rst(v_rst),
    .vw_valid(vw_valid), .vw_addr(vw_addr), .vw_data(vw_data), .vw_be(vw_be), .vw_ready(vw_ready),
    .vq_valid(vq_valid), .vq_addr(vq_addr), .vq_ready(vq_ready), .vd_valid(vd_valid), .vd_data(vd_data)
  );

  // ==========================================================================
  // 5. Ethernet PHY YT8531 (the link itself: section 10b)
  // ==========================================================================
  // The board straps the YT8531 to RGMII-ID, 1000 Mbit/s; MDIO is not used
  assign eth_mdc  = 1'b0;
  assign eth_mdio = 1'bz;

  logic       gmii_clk, gmii_rx_dv, gmii_rx_valid, gmii_rx_er, gmii_tx_step, gmii_tx_en;
  logic [7:0] gmii_rxd, gmii_txd;

  // Speed of the link from the clock of the PHY (125 MHz: 1000 Mbit/s, 25 MHz: 100 Mbit/s), counted for 1 ms
  logic [7:0] gmii_div_cnt = 8'd0;
  always_ff @(posedge gmii_clk) gmii_div_cnt <= gmii_div_cnt + 8'd1;

  (* ASYNC_REG = "TRUE" *) logic [2:0] gmii_msb_sync = 3'b000;
  wire gmii_tick_256 = gmii_msb_sync[2] ^ gmii_msb_sync[1];

  logic [15:0] eth_meas_timer  = 16'd0;
  logic [12:0] eth_meas_ticks  = 13'd0;
  logic        eth_is_1000m_q  = 1'b1;
  logic        eth_clk_alive_q = 1'b0;

  always_ff @(posedge clk_50m) begin
    gmii_msb_sync <= {gmii_msb_sync[1:0], gmii_div_cnt[7]};
    if (eth_meas_timer == 16'd49999) begin
      eth_meas_timer  <= 16'd0;
      eth_meas_ticks  <= 13'd0;
      eth_clk_alive_q <= (eth_meas_ticks > 13'd10);
      if (eth_meas_ticks > 13'd450)
        eth_is_1000m_q <= 1'b1; // about 976 ticks/ms at 125 MHz
      else if (eth_meas_ticks > 13'd50)
        eth_is_1000m_q <= 1'b0; // about 195 ticks/ms at 25 MHz
    end else begin
      eth_meas_timer <= eth_meas_timer + 16'd1;
      if (gmii_tick_256) eth_meas_ticks <= eth_meas_ticks + 13'd1;
    end
  end

  rgmii_phy_ku5p u_rgmii_phy (
    .clk_50m       (clk_50m),
    .sys_rst_n     (sys_rst_n),
    .is_gigabit    (eth_is_1000m_q),
    .txc_invert    (jtag_txci_sync[1]),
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
  logic         cd_on, cd_req, cd_busy, cd_ans, cd_irq;       // CD-ROM drive: commands to the host program, answers
  logic [120:0] cd_c;
  logic [59:0]  cd_a;
  logic         in_req, in_ack;
  logic [191:0] in_d;
  logic [31:0]  hid_state;
  logic [24:0]  cur_pos;
  logic         dbg_char_we, dbg_char_full, dbg_char_busy;
  logic [7:0]   dbg_char_data;
  logic [7:0]   udp_rx_ok_cnt, udp_tx_cnt, udp_retry_cnt, udp_crc_err_cnt, udp_bad_seq_cnt;

  logic               vid_ce, vid_hs, vid_vs, vid_de;
  logic [23:0]        vid_rgb;
  logic               vid_ilace, vid_field;
  // 5b. Voodoo Graphics beside the S3: while its video is on, its picture goes to the output (as through the cable of the real card)
  logic               s3v_ce, s3v_hs, s3v_vs, s3v_de, s3v_ilace, s3v_field, vdv_on, vdv_ce, vdv_hs, vdv_vs, vdv_blank;
  logic [23:0]        s3v_rgb, vdv_rgb;
  logic               vd_cfg_wr, vd_req, vd_we, vd_hit, vd_done;
  logic [7:0]         vd_cfg_a, vd_cfg_wd, vd_cfg_q;
  logic [31:0]        vd_addr, vd_wdata, vd_rdata;
  logic [3:0]         vd_be;
  logic               vp_en, vp_rdy, vp_v;
  logic [7:0]         vp_tag;
  logic [23:2]        vp_addr;
  logic [31:0]        vp_wdata;
  logic [3:0]         vp_be;
  voodoo_card #(.DOT_HALVES(60 / VD_DIV)) u_voodoo (.post_en(vp_en), .post_tag(vp_tag), .post_rdy(vp_rdy), .post_v(vp_v), .post_addr(vp_addr), .post_wdata(vp_wdata), .post_be(vp_be), .clk(clk_soc), .rst(soc_rst), .gclk(clk_vd), .cfg_wr(vd_cfg_wr), .cfg_a(vd_cfg_a), .cfg_wdata(vd_cfg_wd), .cfg_q(vd_cfg_q),
    .mem_addr(vd_addr), .mem_hit(vd_hit), .req(vd_req), .we(vd_we), .be(vd_be), .wdata(vd_wdata), .done(vd_done), .rdata(vd_rdata),
    .video_active(vdv_on), .ce(vdv_ce), .hs(vdv_hs), .vs(vdv_vs), .blank(vdv_blank), .rgb(vdv_rgb),
    .ui_clk, .ui_rst, .g_valid, .g_wr, .g_addr, .g_data, .g_be, .g_ready, .gd_valid, .gd_data);
  always_ff @(posedge clk_soc) begin
    vid_ce <= vdv_on ? vdv_ce : s3v_ce; vid_hs <= vdv_on ? vdv_hs : s3v_hs; vid_vs <= vdv_on ? vdv_vs : s3v_vs; vid_de <= vdv_on ? !vdv_blank : s3v_de;
    vid_rgb <= vdv_on ? vdv_rgb : s3v_rgb; vid_ilace <= !vdv_on && s3v_ilace; vid_field <= !vdv_on && s3v_field;
  end
  logic               aud_sample_valid;
  logic signed [23:0] aud_sample_l, aud_sample_r;
  // ==========================================================================
  // 6. PS/2 Pins of J16, Open Drain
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
  // 6a. microSD slot J12, and what the menu of the card has: port EAh. Read: 01b, 0, 0, 0, last choice refused, KEY1, KEY0 (1: pressed); FFh when the menu
  //     is not the disk. Written: Axh start disk x, 0xh disk x is marked (soc/net/ku5_card.sv)
  // ==========================================================================
  logic         sd_cmd_i, sd_cmd_o, sd_cmd_t;
  IOBUF u_sd_cmd_pad (.I(sd_cmd_o), .O(sd_cmd_i), .T(sd_cmd_t), .IO(sd_cmd));
  logic         bm_we, bm_tog_q = 1'b0;
  logic [7:0]   bm_d, bm_d_q = 8'd0;
  logic [3:0]   card_show;
  logic [127:0] card_st;
  wire  [7:0]   bm_q = card_menu_s[2] ? {5'b01000, card_ref_s[2], !key1_sync[1], !key0_sync[1]} : 8'hFF;
  always_ff @(posedge clk_soc) if (bm_we && card_menu_s[2]) begin bm_d_q <= bm_d; bm_tog_q <= !bm_tog_q; end
  logic [15:0]  jtag_card_q = 16'd0;                 // command word A55Dh (see ct_d in ku5_card.sv)
  logic         jtag_card_tog_q = 1'b0;

  // ==========================================================================
  // 6b. PCF8563, the Clock with a Battery (I2C, clk_50m)
  // ==========================================================================
  logic        iic_scl_in, iic_sda_in, iic_scl_oe_n, iic_sda_oe_n;
  IOBUF u_iic_scl_pad (.I(1'b0), .O(iic_scl_in), .T(iic_scl_oe_n), .IO(iic_scl));
  IOBUF u_iic_sda_pad (.I(1'b0), .O(iic_sda_in), .T(iic_sda_oe_n), .IO(iic_sda));

  logic [55:0] jtag_rtc_wr_q    = 56'd0;
  logic        jtag_rtc_is_wr_q = 1'b0;
  logic        jtag_rtc_tog_q   = 1'b0;

  (* ASYNC_REG = "TRUE" *) logic [2:0] jtag_rtc_tog_50m = 3'b000;
  (* ASYNC_REG = "TRUE" *) logic [2:0] soc_rst_50m      = 3'b111;
  logic        rtc_req_rd_50m_q = 1'b0;
  logic        rtc_req_wr_50m_q = 1'b0;
  logic [55:0] rtc_wr_lat_50m_q = 56'd0;
  logic        rtc_busy_50m, rtc_valid_50m, rtc_vl_50m, rtc_ack_err_50m, rtc_sync_pulse_50m;
  logic [7:0]  rtc_done_cnt_50m;
  logic [55:0] rtc_rd_bcd_50m;
  logic        rtc_sync_tog_50m_q = 1'b0;

  always_ff @(posedge clk_50m) begin
    jtag_rtc_tog_50m <= {jtag_rtc_tog_50m[1:0], jtag_rtc_tog_q};
    soc_rst_50m      <= {soc_rst_50m[1:0], soc_rst};
    rtc_req_rd_50m_q <= 1'b0;
    rtc_req_wr_50m_q <= 1'b0;
    if (ui_rst) begin
      rtc_sync_tog_50m_q <= 1'b0;
    end else begin
      if (jtag_rtc_tog_50m[2] ^ jtag_rtc_tog_50m[1]) begin
        rtc_wr_lat_50m_q <= jtag_rtc_wr_q;
        if (jtag_rtc_is_wr_q) rtc_req_wr_50m_q <= 1'b1;
        else                  rtc_req_rd_50m_q <= 1'b1;
      end else if (!soc_rst_50m[2] && soc_rst_50m[1]) begin
        // Every reset of the PC reads the time again (about 1.2 ms; mostly the reset lasts longer, so the BIOS
        // finds the new time)
        rtc_req_rd_50m_q <= 1'b1;
      end
      if (rtc_sync_pulse_50m)
        rtc_sync_tog_50m_q <= ~rtc_sync_tog_50m_q;
    end
  end

  pcf8563_rtc_bridge #(
    .CLK_HZ    (50_000_000),
    .I2C_HZ    (100_000),
    .BOOT_WAIT (5000)
  ) u_pcf8563 (
    .clk         (clk_50m),
    .rst         (ui_rst),
    .scl_in      (iic_scl_in),
    .sda_in      (iic_sda_in),
    .scl_oe_n    (iic_scl_oe_n),
    .sda_oe_n    (iic_sda_oe_n),
    .read_req    (rtc_req_rd_50m_q),
    .write_req   (rtc_req_wr_50m_q),
    .wr_bcd_time (rtc_wr_lat_50m_q),
    .busy        (rtc_busy_50m),
    .rtc_valid   (rtc_valid_50m),
    .rtc_vl      (rtc_vl_50m),
    .rtc_ack_err (rtc_ack_err_50m),
    .done_cnt    (rtc_done_cnt_50m),
    .sync_pulse  (rtc_sync_pulse_50m),
    .rd_bcd_time (rtc_rd_bcd_50m)
  );

  // The flags come into clk_soc through flip-flops; rd_bcd_time stands still long before and after
  (* ASYNC_REG = "TRUE" *) logic [1:0] rtc_valid_soc_s = 2'b00;
  (* ASYNC_REG = "TRUE" *) logic [2:0] rtc_sync_soc_s  = 3'b000;
  always_ff @(posedge clk_soc) begin
    rtc_valid_soc_s <= {rtc_valid_soc_s[0], rtc_valid_50m};
    rtc_sync_soc_s  <= {rtc_sync_soc_s[1:0], rtc_sync_tog_50m_q};
  end
  wire ext_rtc_sync_soc = rtc_sync_soc_s[2] ^ rtc_sync_soc_s[1];

  // ==========================================================================
  // 7. The PC
  // ==========================================================================
  logic [2:0]         dbg_ret_insn_v;
  logic [7:0]         dbg_post_code;
  logic               dbg_cpu_halted, dbg_pic_intr, dbg_io_pending, dbg_mmio_pending;
  logic [31:0]        dbg_cpu_pc, dbg_cs_base, dbg_f1_pc, dbg_rob_head_pc;
  logic [31:0]        dbg_cr0, dbg_cr2, dbg_cr3, dbg_eflags;
  logic [31:0]        dbg_arch_eax, dbg_arch_ebx, dbg_arch_ecx, dbg_arch_edx, dbg_arch_esp;
  logic [15:0]        dbg_cs_sel, dbg_ss_sel, dbg_sys_fault_err;
  logic [31:0]        dbg_sys_done_eip;
  logic               dbg_sys_done, dbg_sys_faulted, dbg_intr_ack;
  logic [4:0]         dbg_sys_fault_vec;
  logic [7:0]         dbg_pic_vec;
  logic [1:0]         dbg_cpl;
  logic [6:0]         dbg_rob_head_op, dbg_rob_cnt;
  logic [15:0]        dbg_io_port;
  logic               pmu_l1d_miss_cyc, pmu_hum_hit, pmu_l2_miss_cyc;
  logic               pmu_tlb_walk_busy, pmu_uc_hit_cyc, pmu_flush_cyc;
  logic [6:0]         pmu_flush_vec;

  // The clock rate for the link and for JTAG (soc/konst.sv, fpga/soc_clock.tcl: it is chosen after routing)
  wire  [27:0] k_rate;
  wire  [15:0] k_mhz;
  logic [27:0] k_rate_m1_q;
  konst #(28, 28'(SOC_CLK_RATE)) u_k_rate (.clk(clk_soc), .q(k_rate));
  konst #(16, 16'(SOC_CLK_RATE / 100_000)) u_k_mhz (.clk(clk_soc), .q(k_mhz));
  always_ff @(posedge clk_soc) k_rate_m1_q <= k_rate - 28'd1;

  pc_soc_top #(
    .CLK_HZ        (real'(SOC_CLK_RATE)),
    .CLOCK_RATE_HZ (28'(SOC_CLK_RATE)),
    .BIOS_256_HEX  (BIOS_256_HEX),
    .VBIOS_256_HEX (VBIOS_256_HEX),
    .VBIOS_32_HEX  (VBIOS_32_HEX),
    .S3_MB         (4)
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
    .ram_pipe_en            (1'b1),
    .ram_cmd_ack            (ram_cmd_ack),
    .ram_rd_valid           (ram_rd_valid),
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
    .cd_on, .cd_req, .cd_c, .cd_busy, .cd_ans, .cd_a, .cd_irq,
    .in_req, .in_d, .in_ack, .hid_state, .cur_pos,
    .phys_ps2_kbclk_in      (ps2_in_raw[0]),
    .phys_ps2_kbdat_in      (ps2_in_raw[1]),
    .phys_ps2_kbclk_oe_n    (ps2_oe_n[0]),
    .phys_ps2_kbdat_oe_n    (ps2_oe_n[1]),
    .phys_ps2_mouseclk_in   (ps2_in_raw[2]),
    .phys_ps2_mousedat_in   (ps2_in_raw[3]),
    .phys_ps2_mouseclk_oe_n (ps2_oe_n[2]),
    .phys_ps2_mousedat_oe_n (ps2_oe_n[3]),
    // KEY1 held down: the virtual keyboard and mouse do not answer, for real ones at J16
    // (in the menu of the card KEY1 goes to the next disk)
    .phys_ps2_kbd_present   (!key1_sync[1] && !card_menu_s[2]),
    .phys_ps2_mouse_present (!key1_sync[1] && !card_menu_s[2]),
    .vid_ce                 (s3v_ce),
    .vid_hs                 (s3v_hs),
    .vid_vs                 (s3v_vs),
    .vid_de                 (s3v_de),
    .vid_rgb                (s3v_rgb),
    .vid_ilace(s3v_ilace), .vid_field(s3v_field),
    .vd_cfg_wr, .vd_cfg_a, .vd_cfg_wd, .vd_cfg_q, .vd_addr, .vd_wdata, .vd_req, .vd_we, .vd_be, .vd_hit, .vd_done, .vd_rdata,
    .vp_en, .vp_tag, .vp_rdy, .vp_v, .vp_addr, .vp_wdata, .vp_be,
    .vm_go(vm_go), .vm_row(vm_row), .vm_be(vm_be), .vm_wd(vm_wd), .vm_room(vm_room),
    .vr_req(vr_req), .vr_row(vr_row), .vr_q(vr_q), .vr_done(vr_done),
    .sc_go(sc_go), .sc_cur(sc_cur), .sc_cur_line(sc_cur_line), .sc_line(sc_line), .sc_beats(sc_beats), .sc_bank(sc_bank),
    .sc_wr(sc_wr), .sc_a(sc_a), .sc_cur_wr(sc_cur_wr), .sc_d(sc_d),
    .ov_go(ov_go), .ov_line(ov_line), .ov_beats(ov_beats), .ov_bank(ov_bank), .ov_wr(ov_wr),
    .aud_sample_valid       (aud_sample_valid),
    .aud_sample_l           (aud_sample_l),
    .aud_sample_r           (aud_sample_r),
    .ext_rtc_valid          (rtc_valid_soc_s[1]),
    .ext_rtc_sync           (ext_rtc_sync_soc),
    .ext_rtc_bcd_time       (rtc_rd_bcd_50m),
    .bm_q, .bm_we, .bm_d,
    .dbg_char_we            (dbg_char_we),
    .dbg_char_data          (dbg_char_data),
    .dbg_char_full          (dbg_char_full),
    .dbg_char_busy          (dbg_char_busy),
    .dbg_post_code          (dbg_post_code),
    .dbg_post_we            (),
    .dbg_cpu_halted         (dbg_cpu_halted),
    .dbg_cpu_pc             (dbg_cpu_pc),
    .dbg_ret_insn_v         (dbg_ret_insn_v),
    .dbg_cr0                (dbg_cr0),
    .dbg_cpl                (dbg_cpl),
    .dbg_eflags             (dbg_eflags),
    .dbg_cs_base            (dbg_cs_base),
    .dbg_f1_pc              (dbg_f1_pc),
    .dbg_rob_head_pc        (dbg_rob_head_pc),
    .dbg_rob_head_op        (dbg_rob_head_op),
    .dbg_rob_cnt            (dbg_rob_cnt),
    .dbg_pic_intr           (dbg_pic_intr),
    .dbg_pic_vec            (dbg_pic_vec),
    .dbg_io_v               (),
    .dbg_io_wr              (),
    .dbg_io_port            (dbg_io_port),
    .dbg_io_data            (),
    .dbg_io_pending         (dbg_io_pending),
    .dbg_mmio_pending       (dbg_mmio_pending),
    .dbg_mmio_addr          (),
    .dbg_cr2                (dbg_cr2),
    .dbg_cr3                (dbg_cr3),
    .dbg_arch_eax           (dbg_arch_eax),
    .dbg_arch_ebx           (dbg_arch_ebx),
    .dbg_arch_ecx           (dbg_arch_ecx),
    .dbg_arch_edx           (dbg_arch_edx),
    .dbg_arch_esp           (dbg_arch_esp),
    .dbg_cs_sel             (dbg_cs_sel),
    .dbg_ss_sel             (dbg_ss_sel),
    .dbg_sys_done           (dbg_sys_done),
    .dbg_sys_faulted        (dbg_sys_faulted),
    .dbg_sys_fault_vec      (dbg_sys_fault_vec),
    .dbg_sys_fault_err      (dbg_sys_fault_err),
    .dbg_sys_done_eip       (dbg_sys_done_eip),
    .dbg_intr_ack           (dbg_intr_ack),
    .pmu_l1d_miss_cyc       (pmu_l1d_miss_cyc),
    .pmu_hum_hit            (pmu_hum_hit),
    .pmu_l2_miss_cyc        (pmu_l2_miss_cyc),
    .pmu_tlb_walk_busy      (pmu_tlb_walk_busy),
    .pmu_uc_hit_cyc         (pmu_uc_hit_cyc),
    .pmu_flush_cyc          (pmu_flush_cyc),
    .pmu_flush_vec          (pmu_flush_vec)
  );

  // ==========================================================================
  // 8. HDMI: 1280x720p60 and Sound (J7)
  // ==========================================================================
  logic [6:0][31:0] hdmi_stats_nc;
  logic [63:0]      hdmi_scaler_info;
  logic [31:0]      hdmi_frame_crc;

  pc_hdmi_av u_hdmi_av (
    .src_clk          (clk_soc),
    .src_rst          (soc_rst),
    .src_ce           (vid_ce),
    .src_de           (vid_de),
    .src_vs           (vid_vs),
    .src_rgb          (vid_rgb),
    .src_ilace(vid_ilace), .src_field(vid_field), .fw_v(fw_v), .fw_line(fw_line), .fw_d(fw_d), .fw_rdy(fw_rdy), .fr_go(fr_go), .fr_line(fr_line), .fr_n(fr_n),
    .fr_v(fr_v), .fr_i(fr_i), .fr_d(fr_d), .fr_rdy(fr_rdy), .frame_crc(hdmi_frame_crc),
    .aud_sample_valid (aud_sample_valid),
    .aud_sample_l     (aud_sample_l),
    .aud_sample_r     (aud_sample_r),
    .pix_clk          (pix_clk),
    .pixel_clk_5x     (pixel_clk_5x),
    .pixel_clk_2_5x   (pixel_clk_2_5x),
    .pix_rst          (pix_rst),
    .diag_status      ({net_disk_busy, net_link_seen, eth_is_1000m_q, eth_clk_alive_q, calib_done}),
    .tmds_clk_p       (tmds_clk_p),
    .tmds_clk_n       (tmds_clk_n),
    .tmds_data_p      (tmds_data_p),
    .tmds_data_n      (tmds_data_n),
    .hdmi_stats       (hdmi_stats_nc),
    .scaler_info      (hdmi_scaler_info)
  );

  // ==========================================================================
  // 9. UART, Output Only: Console of the PC
  // ==========================================================================
  wire [11:0] k_uart;
  konst #(12, 12'((SOC_CLK_RATE + 57_600) / 115_200)) u_k_uart (.clk(clk_soc), .q(k_uart));
  console_uart u_uart (.clk(clk_soc), .rst(soc_rst), .bit_clocks(k_uart), .we(dbg_char_we), .data(dbg_char_data), .full(dbg_char_full), .busy(dbg_char_busy), .txd(uart_txd));

  // ==========================================================================
  // 10. LEDs and Fan (25 kHz, 30 %)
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

  // The menu of the card: LED1 flashes as many times as the number of the marked disk, then there is a pause
  (* ASYNC_REG = "TRUE" *) logic [1:0] menu_sync_50m = 2'b00;
  logic [5:0] flash_q = 6'd0;
  always_ff @(posedge clk_50m) begin
    menu_sync_50m <= {menu_sync_50m[0], card_menu};
    if (hb_cnt[22:0] == 23'd0) flash_q <= (flash_q >= {1'b0, card_show, 1'b0} + 6'd8) ? 6'd0 : flash_q + 6'd1;       // (0.17 s; card_show stands still for a long time)
  end
  wire flash_on = !flash_q[0] && (flash_q < {1'b0, card_show, 1'b0} + 6'd2);

  // LED0 blinks when the DDR4 is ready; LED1 is on while the host program is there, and changes with the work of the disk
  assign led[0] = calib_done ? hb_cnt[25] : 1'b0;
  assign led[1] = menu_sync_50m[1] ? flash_on : (link_sync_50m[1] ^ busy_sync_50m[1]);

  // ==========================================================================
  // 11. Telemetry and Control over JTAG (BSCANE2, USER4): 8 banks of 256 bits, chosen with jtag_ctrl_q[6:4], read with tools/ku5_jtag_probe.py.
  //     Bits 255:240 are the mark of the bank:
  //       0 (55AAh) state of clocks, resets, disk, network; addresses, counters       4 (55A4h) PCF8563, scaler, pictures per second
  //       1 (55A1h) CR0, CR3, EFLAGS, registers                                       5 (55A5h) performance counters, clock
  //       2 (55A2h) last fault that is no page fault, last page fault                 6 (55A6h) flushes by their reason
  //       3 (55A3h) a second fault, last 4 interrupts, CR2, errors of the network     7 (55A7h) CRC of the picture, sample for the profiler, card
  //     Written: A55Ah control word, A55Ch time for the PCF8563, A55Dh command for the card
  //     What is measured (events in bank 0, pictures in 4, all of 5 and 6) is one sample, copied in one clock of the PC (snap_hold). A new one is taken in every test
  //     logic reset and by every control word, but not when its bit 7 is set: then the bank that it chooses shows the sample of the bank before
  // ==========================================================================
  logic [31:0] ret_insn_cnt_q  = 32'd0;
  logic [15:0] ram_req_cnt_q   = 16'd0;
  logic [15:0] ram_ack_cnt_q   = 16'd0;
  logic        ram_req_prev_q  = 1'b0;
  logic [7:0]  vid_frame_cnt_q = 8'd0;
  logic        s3_seen_nz_soc_q = 1'b0;
  // Pictures that differ from the one before, counted at the output of the graphics chip (an interlaced picture is two of vid_vs_total_q, but one here)
  logic        pic_end, pic_new, pic_lit;
  pic_sig u_pic_sig (.clk(clk_soc), .rst(soc_rst), .ce(vid_ce), .de(vid_de), .vs(vid_vs), .ilace(vid_ilace), .field(vid_field), .rgb(vid_rgb), .end_q(pic_end), .new_q(pic_new), .lit_q(pic_lit));
  logic [31:0] vid_uniq_total_q = 32'd0;
  logic [17:0] vid_vs_total_q   = 18'd0;
  logic [27:0] vid_sec_cyc_q    = 28'd0;
  logic [6:0]  vid_uniq_win_q   = 7'd0;
  logic [6:0]  vid_vs_win_q     = 7'd0;
  logic [6:0]  vid_uniq_fps_q   = 7'd0;
  logic [6:0]  vid_vs_fps_q     = 7'd0;

  // The last faults and interrupts
  logic [15:0] fault_cnt_q = 16'd0, pf_cnt_q = 16'd0, inta_cnt_q = 16'd0;
  logic [31:0] inta_hist_q = 32'd0;
  logic [31:0] f0_info_q = 32'd0, f0_eip_q = 32'd0, f0_cs_q = 32'd0, f0_insns_q = 32'd0;
  logic [31:0] f1_info_q = 32'd0, f1_eip_q = 32'd0, f1_insns_q = 32'd0;
  logic [31:0] pf_cr2_q  = 32'd0, pf_eip_q = 32'd0;
  logic [15:0] pf_err_q  = 16'd0;
  logic [31:0] last_sys_eip_q = 32'd0;
  // Performance counters (bank 5)
  logic [31:0] pmu_cyc_cnt_q  = 32'd0;
  logic [31:0] pmu_l1d_miss_q = 32'd0;
  logic [31:0] pmu_hum_hit_q  = 32'd0;
  logic [31:0] pmu_l2_miss_q  = 32'd0;
  logic [31:0] pmu_tlb_walk_q = 32'd0;
  logic [31:0] pmu_uc_hit_q   = 32'd0;
  logic [31:0] pmu_flush_q    = 32'd0;
  // Flushes by their reason (bank 6)
  logic [31:0] pmu_fl_cond_q  = 32'd0;
  logic [31:0] pmu_fl_ret_q   = 32'd0;
  logic [31:0] pmu_fl_ind_q   = 32'd0;
  logic [31:0] pmu_fl_rep_q   = 32'd0;
  logic [31:0] pmu_fl_mmu_q   = 32'd0;
  logic [31:0] pmu_fl_viol_q  = 32'd0;
  logic [31:0] pmu_fl_sys_q   = 32'd0;

  always_ff @(posedge clk_soc) begin
    if (soc_rst) begin
      ret_insn_cnt_q   <= 32'd0;
      ram_req_cnt_q    <= 16'd0;
      ram_ack_cnt_q    <= 16'd0;
      ram_req_prev_q   <= 1'b0;
      vid_frame_cnt_q  <= 8'd0;
      s3_seen_nz_soc_q <= 1'b0;
      vid_uniq_total_q <= 32'd0;
      vid_vs_total_q   <= 18'd0;
      vid_sec_cyc_q    <= 28'd0;
      vid_uniq_win_q   <= 7'd0;
      vid_vs_win_q     <= 7'd0;
      vid_uniq_fps_q   <= 7'd0;
      vid_vs_fps_q     <= 7'd0;
      fault_cnt_q      <= 16'd0;
      pf_cnt_q         <= 16'd0;
      inta_cnt_q       <= 16'd0;
      inta_hist_q      <= 32'd0;
      f0_info_q        <= 32'd0;
      f0_eip_q         <= 32'd0;
      f0_cs_q          <= 32'd0;
      f0_insns_q       <= 32'd0;
      f1_info_q        <= 32'd0;
      f1_eip_q         <= 32'd0;
      f1_insns_q       <= 32'd0;
      pf_cr2_q         <= 32'd0;
      pf_eip_q         <= 32'd0;
      pf_err_q         <= 16'd0;
      last_sys_eip_q   <= 32'd0;
      pmu_cyc_cnt_q    <= 32'd0;
      pmu_l1d_miss_q   <= 32'd0;
      pmu_hum_hit_q    <= 32'd0;
      pmu_l2_miss_q    <= 32'd0;
      pmu_tlb_walk_q   <= 32'd0;
      pmu_uc_hit_q     <= 32'd0;
      pmu_flush_q      <= 32'd0;
      pmu_fl_cond_q    <= 32'd0;
      pmu_fl_ret_q     <= 32'd0;
      pmu_fl_ind_q     <= 32'd0;
      pmu_fl_rep_q     <= 32'd0;
      pmu_fl_mmu_q     <= 32'd0;
      pmu_fl_viol_q    <= 32'd0;
      pmu_fl_sys_q     <= 32'd0;
    end else begin
      ret_insn_cnt_q <= ret_insn_cnt_q +
                        {30'd0, {1'b0, dbg_ret_insn_v[0]} + {1'b0, dbg_ret_insn_v[1]} + {1'b0, dbg_ret_insn_v[2]}};
      pmu_cyc_cnt_q  <= pmu_cyc_cnt_q  + 32'd1;
      if (pmu_l1d_miss_cyc)  pmu_l1d_miss_q <= pmu_l1d_miss_q + 32'd1;
      if (pmu_hum_hit)       pmu_hum_hit_q  <= pmu_hum_hit_q  + 32'd1;
      if (pmu_l2_miss_cyc)   pmu_l2_miss_q  <= pmu_l2_miss_q  + 32'd1;
      if (pmu_tlb_walk_busy) pmu_tlb_walk_q <= pmu_tlb_walk_q + 32'd1;
      if (pmu_uc_hit_cyc)    pmu_uc_hit_q   <= pmu_uc_hit_q   + 32'd1;
      if (pmu_flush_cyc)     pmu_flush_q    <= pmu_flush_q    + 32'd1;
      if (pmu_flush_vec[0])  pmu_fl_cond_q  <= pmu_fl_cond_q  + 32'd1;
      if (pmu_flush_vec[1])  pmu_fl_ret_q   <= pmu_fl_ret_q   + 32'd1;
      if (pmu_flush_vec[2])  pmu_fl_ind_q   <= pmu_fl_ind_q   + 32'd1;
      if (pmu_flush_vec[3])  pmu_fl_rep_q   <= pmu_fl_rep_q   + 32'd1;
      if (pmu_flush_vec[4])  pmu_fl_mmu_q   <= pmu_fl_mmu_q   + 32'd1;
      if (pmu_flush_vec[5])  pmu_fl_viol_q  <= pmu_fl_viol_q  + 32'd1;
      if (pmu_flush_vec[6])  pmu_fl_sys_q   <= pmu_fl_sys_q   + 32'd1;
      ram_req_prev_q <= ram_req;
      if (ram_req && ram_cmd_ack)                       ram_req_cnt_q <= ram_req_cnt_q + 16'd1;
      ram_ack_cnt_q <= ram_ack_cnt_q + {15'd0, ram_rd_valid} + {15'd0, (ram_req && ram_wr && ram_cmd_ack)};
      begin
        logic sec_tick;
        sec_tick = (vid_sec_cyc_q == k_rate_m1_q);
        if (pic_end) vid_frame_cnt_q  <= vid_frame_cnt_q  + 8'd1;
        if (pic_end) vid_vs_total_q   <= vid_vs_total_q   + 18'd1;
        if (pic_new) vid_uniq_total_q <= vid_uniq_total_q + 32'd1;
        if (pic_lit) s3_seen_nz_soc_q <= 1'b1;
        if (sec_tick) begin
          vid_sec_cyc_q  <= 28'd0;
          vid_vs_fps_q   <= vid_vs_win_q   + {6'd0, pic_end};
          vid_uniq_fps_q <= vid_uniq_win_q + {6'd0, pic_new};
          vid_vs_win_q   <= 7'd0;
          vid_uniq_win_q <= 7'd0;
        end else begin
          vid_sec_cyc_q  <= vid_sec_cyc_q + 28'd1;
          if (pic_end && !(&vid_vs_win_q))   vid_vs_win_q   <= vid_vs_win_q   + 7'd1;
          if (pic_new && !(&vid_uniq_win_q)) vid_uniq_win_q <= vid_uniq_win_q + 7'd1;
        end
      end
      if (dbg_intr_ack) begin
        inta_cnt_q  <= inta_cnt_q + 16'd1;
        inta_hist_q <= {inta_hist_q[23:0], dbg_pic_vec};
      end
      if (dbg_sys_done) begin
        last_sys_eip_q <= dbg_sys_done_eip;
        if (dbg_sys_faulted) begin
          if (dbg_sys_fault_vec == 5'd14) begin
            pf_cnt_q <= pf_cnt_q + 16'd1;
            pf_cr2_q <= dbg_cr2;
            pf_eip_q <= dbg_rob_head_pc;
            pf_err_q <= dbg_sys_fault_err;
          end else begin
            fault_cnt_q <= fault_cnt_q + 16'd1;
            f0_info_q   <= {3'd0, dbg_sys_fault_vec, dbg_cpl, 6'd0, dbg_sys_fault_err};
            f0_eip_q    <= dbg_rob_head_pc;
            f0_cs_q     <= dbg_cs_base;
            f0_insns_q  <= ret_insn_cnt_q;
            if (dbg_sys_fault_vec != 5'd6) begin
              // The last fault that is neither #UD nor #PF is kept (#GP, #SS, #NP, #DF, #DE, #TS, #NM)
              f1_info_q  <= {3'd0, dbg_sys_fault_vec, dbg_cpl, 6'd0, dbg_sys_fault_err};
              f1_eip_q   <= dbg_rob_head_pc;
              f1_insns_q <= ret_insn_cnt_q;
            end
          end
        end
      end
    end
  end

  // ==========================================================================
  // 10b. The link to the host: disk (kept in the DDR4), keyboard and mouse, console, state (soc/net/ku5_link.sv, tools/ku5_server.py)
  // ==========================================================================
  // What the host can ask for, 28 bytes, the lowest first: 0 keyboard and mouse (ku5_vhid), 4 columns and 6 rows of the picture, 8 column and
  // 10 row of the hardware cursor (signed), 12 cursor on, interlaced, processor halted, 13 POST code, 14 CD-ROM drive: there, interrupt, a command waits
  // for the host, its answer is here, 15 number of the last command, 16 different pictures, 20 pictures, 24 clock
  wire [223:0] pc_state = {
    {4'd0, k_rate}, 14'd0, vid_vs_total_q, vid_uniq_total_q, cd_c[119:112], 4'd0, cd_ans, cd_req, cd_irq, cd_on, dbg_post_code, 5'd0, dbg_cpu_halted, vid_ilace, cur_pos[24],
    {4{cur_pos[11]}}, cur_pos[11:0], {4{cur_pos[23]}}, cur_pos[23:12], 6'd0, hdmi_scaler_info[52:43], 5'd0, hdmi_scaler_info[63:53], hid_state};

  ku5_link #(.FPGA_IP(FPGA_IP)) u_link (
    .soc_clk(clk_soc), .soc_rst, .disk_sectors,
    .blk_rd_req, .blk_wr_req, .blk_lba, .blk_buf_we, .blk_buf_waddr, .blk_buf_wdata, .blk_buf_raddr, .blk_buf_rdata, .blk_done,
    .blk_err,
    .cd_on, .cd_req, .cd_c, .cd_busy, .cd_ans, .cd_a, .in_req, .in_d, .in_ack, .con_we(dbg_char_we), .con_data(dbg_char_data), .pc_state,
    .sd_clk, .sd_cmd_o, .sd_cmd_t, .sd_cmd_i, .sd_dat_i(sd_dat), .sd_cd_n, .key_a(!key[1]), .bm_tog(bm_tog_q), .bm_d(bm_d_q), .ct_tog(jtag_card_tog_q), .ct_d(jtag_card_q),
    .hold(card_hold), .up(card_up), .menu_on(card_menu), .refused(card_refused), .show(card_show), .card_st,
    .ui_clk, .ui_rst, .mem_ready(calib_done), .k_valid, .k_wr, .k_addr, .k_data, .k_ready, .kd_valid, .kd_data,
    .gmii_clk, .gmii_rst, .gmii_rx_dv, .gmii_rx_valid, .gmii_rx_er, .gmii_rxd, .gmii_tx_step, .gmii_tx_en, .gmii_txd,
    .link(net_link_seen), .busy(net_disk_busy),
    .n_ok(udp_rx_ok_cnt), .n_tx(udp_tx_cnt), .n_again8(udp_retry_cnt), .n_crc8(udp_crc_err_cnt), .n_drop8(udp_bad_seq_cnt));

  // One sample of everything that is measured: the 8 banks are read one after the other, milliseconds apart, and a counter that is read while it counts can show old and new bits
  wire         bscan_tck;
  logic        snap_ask, snap_busy;
  logic [5:0]  snap_n;                                 // number of the sample
  logic [16:0][31:0] held;
  snap_hold #(17 * 32) u_snap (.clk(clk_soc), .rclk(bscan_tck), .ask(snap_ask), .busy(snap_busy), .n_q(snap_n), .q(held), .d({
    pmu_fl_sys_q, pmu_fl_viol_q, pmu_fl_mmu_q, pmu_fl_rep_q, pmu_fl_ind_q, pmu_fl_ret_q, pmu_fl_cond_q,          // 16..10: bank 6
    pmu_flush_q, pmu_uc_hit_q, pmu_tlb_walk_q, pmu_l2_miss_q, pmu_hum_hit_q, pmu_l1d_miss_q, pmu_cyc_cnt_q,      // 9..3: bank 5
    {vid_vs_fps_q, vid_uniq_fps_q, vid_vs_total_q}, vid_uniq_total_q,                                            // 2, 1: bank 4
    ret_insn_cnt_q}));                                                                                           // 0: bank 0
  wire [15:0] snap_mark = {1'b1, snap_busy, 8'd0, snap_n};      // in the banks 4 and 6 (0 up to vd16): there are samples, the new one is not there yet, its number

  // Bank 0: state of the board and the PC (55AAh)
  wire [31:0] jtag_w0 = {
    calib_done, ui_rst, soc_mmcm_locked, hdmi_locked,
    key1_sync[1], key0_sync[1], sys_rst_n, soc_rst,
    eth_clk_alive_q, eth_is_1000m_q, net_link_seen, net_disk_busy,
    blk_rd_req, blk_wr_req, ram_req, ram_ack,
    dbg_cpu_halted, dbg_io_pending, dbg_mmio_pending, dbg_pic_intr,
    s3_seen_nz_soc_q, gmii_rst, eth_rst_n, 1'b1, snap_busy, 1'b0, snap_n        // (the last 9 bits as in snap_mark)
  };
  wire [31:0] jtag_w1 = dbg_cpu_pc;
  wire [31:0] jtag_w2 = {dbg_rob_cnt, dbg_cpl, dbg_rob_head_op, dbg_f1_pc[15:0]};
  wire [31:0] jtag_w3 = {dbg_post_code, dbg_cs_base[31:8]};
  wire [31:0] jtag_w4 = held[0];                       // retired events
  wire [31:0] jtag_w5 = {ram_req_cnt_q, ram_ack_cnt_q};
  wire [31:0] jtag_w6 = {blk_lba[15:0], udp_rx_ok_cnt, udp_tx_cnt};
  wire [31:0] jtag_w7 = {16'h55AA, vid_frame_cnt_q, dbg_io_port[7:0]};

  // Bank 1: control registers and general registers (55A1h)
  wire [255:0] jtag_bank0 = {jtag_w7, jtag_w6, jtag_w5, jtag_w4, jtag_w3, jtag_w2, jtag_w1, jtag_w0};
  wire [255:0] jtag_bank1 = {
    {16'h55A1, inta_cnt_q},
    {dbg_cs_sel, dbg_ss_sel},
    dbg_arch_esp,
    dbg_arch_ebx,
    dbg_arch_eax,
    dbg_eflags,
    dbg_cr3,
    dbg_cr0
  };
  // Bank 2: last fault that is no #PF, last #PF, their numbers (55A2h)
  wire [255:0] jtag_bank2 = {
    {16'h55A2, pf_err_q},
    {fault_cnt_q, pf_cnt_q},
    pf_eip_q,
    pf_cr2_q,
    f0_insns_q,
    f0_cs_q,
    f0_eip_q,
    f0_info_q
  };
  // Bank 3: last fault that is neither #PF nor #UD, last 4 interrupts, CR2, errors of the network (55A3h)
  wire [255:0] jtag_bank3 = {
    {16'h55A3, last_sys_eip_q[15:0]},
    {dbg_arch_ecx[7:0], udp_retry_cnt, udp_crc_err_cnt, udp_bad_seq_cnt},
    dbg_arch_edx,
    dbg_cr2,
    inta_hist_q,
    f1_insns_q,
    f1_eip_q,
    f1_info_q
  };

  // Bank 4: PCF8563, scaler, pictures per second (55A4h)
  wire [255:0] jtag_bank4 = {
    {16'h55A4, snap_mark},
    held[2:1],                                         // {pictures and different pictures in the last second, pictures}, different pictures
    hdmi_scaler_info[63:32],
    hdmi_scaler_info[31:0],
    {8'd0, rtc_rd_bcd_50m[55:32]},
    rtc_rd_bcd_50m[31:0],
    {rtc_busy_50m, rtc_valid_50m, rtc_vl_50m, rtc_ack_err_50m, 4'd0, rtc_done_cnt_50m, 16'd0}
  };

  // Bank 5: performance counters (55A5h; bits 15:0 of the top word = clock in MHz x 10)
  wire [255:0] jtag_bank5 = {
    {16'h55A5, k_mhz},
    held[9:3]
  };

  // Bank 6: flushes by their reason (55A6h)
  wire [255:0] jtag_bank6 = {
    {16'h55A6, snap_mark},
    held[16:10]
  };

  // Bank 7 (magic 0x55A7): CRC-32 of the source pixels of the last HDMI frame (compare with a screenshot); a sample for the profiler
  // (ku5_jtag_probe.py --profile): address of the instruction at the head of the ROB, entries, CPL, its operation, halted / waiting for a device;
  // the state of the card in the slot (st in ku5_card.sv, ku5_jtag_probe.py --card)
  wire [255:0] jtag_bank7 = {
    {16'h55A7, 16'h5344},                            // ("SD": this bitstream has the card)
    card_st,
    {dbg_rob_cnt, dbg_cpl, dbg_rob_head_op, 13'd0, dbg_io_pending, dbg_mmio_pending, dbg_cpu_halted},
    dbg_rob_head_pc,
    hdmi_frame_crc
  };

  wire bscan_cap, bscan_rst, bscan_sel, bscan_shf, bscan_tck_raw, bscan_tdi, bscan_upd;
  logic [255:0] bscan_sr_q = 256'd0;

  BSCANE2 #(
    .JTAG_CHAIN (4)
  ) u_bscan4 (
    .CAPTURE (bscan_cap),
    .DRCK    (),
    .RESET   (bscan_rst),
    .RUNTEST (),
    .SEL     (bscan_sel),
    .SHIFT   (bscan_shf),
    .TCK     (bscan_tck_raw),
    .TDI     (bscan_tdi),
    .TMS     (),
    .UPDATE  (bscan_upd),
    .TDO     (bscan_sr_q[0])
  );
  BUFG u_bufg_bscan (.I(bscan_tck_raw), .O(bscan_tck));

  logic bscan_rst_q = 1'b0;
  assign snap_ask = bscan_rst ? !bscan_rst_q : (bscan_sel && bscan_upd && (bscan_sr_q[31:16] == 16'hA55A) && !bscan_sr_q[7]);
  always_ff @(posedge bscan_tck) begin
    bscan_rst_q <= bscan_rst;
    if (bscan_rst) begin
      jtag_ctrl_q <= 16'd0;
    end else if (bscan_sel) begin
      if (bscan_cap) begin
        case (jtag_ctrl_q[6:4])
          3'd0:    bscan_sr_q <= jtag_bank0;
          3'd1:    bscan_sr_q <= jtag_bank1;
          3'd2:    bscan_sr_q <= jtag_bank2;
          3'd3:    bscan_sr_q <= jtag_bank3;
          3'd4:    bscan_sr_q <= jtag_bank4;
          3'd5:    bscan_sr_q <= jtag_bank5;
          3'd6:    bscan_sr_q <= jtag_bank6;
          3'd7:    bscan_sr_q <= jtag_bank7;
          default: bscan_sr_q <= jtag_bank0;
        endcase
      end else if (bscan_shf) begin
        bscan_sr_q <= {bscan_tdi, bscan_sr_q[255:1]};
      end else if (bscan_upd) begin
        if (bscan_sr_q[31:16] == 16'hA55A) begin
          jtag_ctrl_q <= bscan_sr_q[15:0];
        end else if (bscan_sr_q[31:16] == 16'hA55C) begin
          jtag_rtc_wr_q    <= bscan_sr_q[87:32];
          jtag_rtc_is_wr_q <= bscan_sr_q[88];
          jtag_rtc_tog_q   <= ~jtag_rtc_tog_q;
        end else if (bscan_sr_q[31:16] == 16'hA55D) begin
          jtag_card_q      <= bscan_sr_q[47:32];
          jtag_card_tog_q  <= ~jtag_card_tog_q;
        end
      end
    end
  end
endmodule

// ============================================================================
// pic_sig: is a picture of the graphics chip another one than the one before? It gets a signature of 32 bits, a CRC over 24 bits a dot whose polynomial has few terms
// (x^32 + x^7 + x^6 + x^2 + 1, primitive): one LUT of 5 inputs a bit. Up to vd16 it was rotate and add: 32 turns are none, so plain areas and what moved up or down over them were
// lost, and the two fields of an interlaced picture were always two new pictures
// ============================================================================
module pic_sig (
  input  logic        clk, rst,
  input  logic        ce, de, vs, ilace, field,         // interlaced: field is that of the dots before vs, a picture ends with field 1 (each field alone differs from the one before)
  input  logic [23:0] rgb,
  output logic        end_q, new_q, lit_q               // for one clock: vs has begun, the picture was a new one, a dot was not black
);
  logic        vs_prev_q, vs_q, whole_q, de_q;
  logic [23:0] dot_q;
  logic [31:0] sig_q, old_q;
  wire         rise = ce && vs && !vs_prev_q;
  wire  [31:0] h    = {8'd0, sig_q[31:8]};
  always_ff @(posedge clk) begin
    if (ce) vs_prev_q <= vs;
    vs_q <= rise; whole_q <= rise && (field || !ilace); de_q <= ce && de && !rise; dot_q <= rgb;
    if (whole_q) begin sig_q <= '1; old_q <= sig_q; end
    else if (de_q) sig_q <= {sig_q[7:0], 24'd0} ^ h ^ (h << 2) ^ (h << 6) ^ (h << 7) ^ {8'd0, dot_q};          // sig * x^24 + dot
    end_q <= vs_q; new_q <= whole_q && (sig_q != old_q); lit_q <= de_q && (dot_q != 24'd0);
    if (rst) begin vs_prev_q <= 1'b0; vs_q <= 1'b0; whole_q <= 1'b0; de_q <= 1'b0; sig_q <= '1; old_q <= '0; end_q <= 1'b0; new_q <= 1'b0; lit_q <= 1'b0; end
  end
endmodule

// ============================================================================
// snap_hold: many counters (clk) for a reader with another clock (rclk). ask: all are copied in the same clock and stand still until the next ask. busy: not done yet, q must not be
// used; it ends more than one clock of the reader (167 ns) after q has changed, so no bit is on its way then, and the paths need no limit (asynchronous groups in atk_ku5_pc.xdc)
// ============================================================================
module snap_hold #(parameter int W = 32) (
  input  logic         clk,
  input  logic [W-1:0] d,
  output logic [W-1:0] q   = '0,
  output logic [5:0]   n_q = 6'd0,                      // number of the sample
  input  logic         rclk, ask,                       // (while it is busy an ask is part of the one before)
  output logic         busy
);
  logic req_q = 1'b0, seen_q = 1'b0, go_q = 1'b0, ack_q = 1'b0;
  (* ASYNC_REG = "TRUE" *) logic [1:0] req_s = 2'b00;
  (* ASYNC_REG = "TRUE" *) logic [1:0] ack_s = 2'b00;
  assign busy = req_q ^ ack_s[1];
  always_ff @(posedge rclk) begin
    ack_s <= {ack_s[0], ack_q};
    if (ask && !busy) req_q <= !req_q;
  end
  always_ff @(posedge clk) begin                        // (no reset: a sample is taken while the PC is in reset, too)
    req_s <= {req_s[0], req_q}; seen_q <= req_s[1]; go_q <= req_s[1] ^ seen_q;
    if (go_q) begin q <= d; n_q <= n_q + 6'd1; ack_q <= seen_q; end
  end
endmodule

// ============================================================================
// console_uart: 64 characters wait for the serial line (8N1, output only). It sends whether anybody listens or not, so full never lasts longer than a character.
// Port E9h does not ask and loses what does not fit; COM1 has full and busy in its line status register (3FDh)
// ============================================================================
module console_uart (
  input  logic        clk, rst,
  input  logic [11:0] bit_clocks,
  input  logic        we, input logic [7:0] data,
  output logic        full, busy, txd                    // full: three places are left
);
  logic [7:0]  fifo [0:63];
  logic [5:0]  wr_q, rd_q;
  logic [11:0] cnt_q;
  logic [3:0]  bit_q;
  logic [9:0]  shf_q;
  logic        send_q;
  wire  [5:0]  wr_next = wr_q + 6'd1;
  assign txd = send_q ? shf_q[0] : 1'b1;
  always_ff @(posedge clk) begin
    full <= 6'(wr_q - rd_q) >= 6'd60;
    busy <= send_q || (wr_q != rd_q) || we;
    if (we && (wr_next != rd_q)) begin fifo[wr_q] <= data; wr_q <= wr_next; end
    if (!send_q) begin
      if (rd_q != wr_q) begin shf_q <= {1'b1, fifo[rd_q], 1'b0}; rd_q <= rd_q + 6'd1; bit_q <= 4'd0; cnt_q <= bit_clocks; send_q <= 1'b1; end
    end else if (cnt_q > 12'd1) cnt_q <= cnt_q - 12'd1;
    else begin
      shf_q <= {1'b1, shf_q[9:1]}; bit_q <= bit_q + 4'd1; cnt_q <= bit_clocks;
      if (bit_q == 4'd9) send_q <= 1'b0;
    end
    if (rst) begin wr_q <= '0; rd_q <= '0; cnt_q <= '0; bit_q <= '0; shf_q <= '1; send_q <= 1'b0; full <= 1'b0; busy <= 1'b0; end
  end
endmodule
