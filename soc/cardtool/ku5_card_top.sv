// ============================================================================
// ku5_card_top.sv — "card tool" for the ATK-KU5: a program on the host (tools/ku5_card.py) reads and writes the microSD card in slot J12 over the
// network cable of the PC (same address, UDP port 8650). A bitstream of its own: loaded over JTAG for the time of the job, the PC's one comes back afterwards.
// No DDR4, no processor. LED0 blinks: the clock runs; LED1: the program has been heard, flickers while the card works.
// ============================================================================
module ku5_card_top #(parameter logic [31:0] FPGA_IP = 32'h0A_0A_17_F6) (
  input  logic       sys_clk_p, sys_clk_n, sys_rst_n,
  output logic [1:0] led, output logic uart_txd, fan_pwm,
  input  logic       eth_rxc, eth_rx_ctl, input logic [3:0] eth_rxd,
  output logic       eth_txc, eth_tx_ctl, output logic [3:0] eth_txd, output logic eth_rst_n, eth_mdc, inout wire eth_mdio,
  output logic       sd_clk, inout wire sd_cmd, inout wire [3:0] sd_dat, input logic sd_cd_n
);
  logic clk100, fb, fb_b, c250, c50, clk, clk_50m, locked;
  IBUFDS u_ibufds (.I(sys_clk_p), .IB(sys_clk_n), .O(clk100));
  MMCME4_BASE #(.BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(10.0), .CLKOUT0_DIVIDE_F(4.0), .CLKOUT1_DIVIDE(20), .STARTUP_WAIT("FALSE")) u_mmcm (
    .CLKIN1(clk100), .RST(!sys_rst_n), .PWRDWN(1'b0), .CLKFBIN(fb_b), .CLKFBOUT(fb), .CLKOUT0(c250), .CLKOUT1(c50), .LOCKED(locked));
  BUFG u_bufg_fb (.I(fb), .O(fb_b));
  BUFG u_bufg_clk (.I(c250), .O(clk));
  BUFG u_bufg_50 (.I(c50), .O(clk_50m));

  (* ASYNC_REG = "TRUE" *) logic [2:0] rst_s = '1, lk_s = '0;
  always_ff @(posedge clk) begin lk_s <= {lk_s[1:0], locked}; rst_s <= {rst_s[1:0], !lk_s[2]}; end
  wire rst = rst_s[2];

  // ---- network: as in ku5p_pc_top.sv (1000 or 100 Mbit/s is measured) ----
  assign eth_mdc = 1'b0; assign eth_mdio = 1'bz; assign uart_txd = 1'b1;
  logic       gmii_clk, gmii_rx_dv, gmii_rx_valid, gmii_rx_er, gmii_tx_step, gmii_tx_en; logic [7:0] gmii_rxd, gmii_txd;
  logic [7:0] gdiv = '0; always_ff @(posedge gmii_clk) gdiv <= gdiv + 8'd1;
  (* ASYNC_REG = "TRUE" *) logic [2:0] g_s = '0;
  logic [15:0] mt = '0; logic [12:0] mc = '0; logic gig = 1'b1;
  always_ff @(posedge clk_50m) begin
    g_s <= {g_s[1:0], gdiv[7]};
    if (mt == 16'd49999) begin mt <= '0; mc <= '0; if (mc > 13'd450) gig <= 1'b1; else if (mc > 13'd50) gig <= 1'b0; end
    else begin mt <= mt + 16'd1; if (g_s[2] ^ g_s[1]) mc <= mc + 13'd1; end
  end
  rgmii_phy_ku5p u_rgmii_phy (.clk_50m, .sys_rst_n, .is_gigabit(gig), .txc_invert(1'b0), .eth_rxc, .eth_rx_ctl, .eth_rxd, .eth_txc, .eth_tx_ctl, .eth_txd, .eth_rst_n,
    .gmii_clk, .gmii_rx_dv, .gmii_rx_valid, .gmii_rx_er, .gmii_rxd, .gmii_tx_step, .gmii_tx_en, .gmii_txd);
  (* ASYNC_REG = "TRUE" *) logic [2:0] gr_s = '1;
  always_ff @(posedge gmii_clk) gr_s <= {gr_s[1:0], !eth_rst_n || !sys_rst_n || !locked};

  // ---- the slot ----
  logic       cmd_o, cmd_t, cmd_i, link, busy; logic [3:0] dat_o, dat_t, dat_i; logic [7:0] n_ok;
  IOBUF u_cmd_pad (.I(cmd_o), .O(cmd_i), .T(cmd_t), .IO(sd_cmd));
  for (genvar i = 0; i < 4; i++) begin : g_dat IOBUF u_dat_pad (.I(dat_o[i]), .O(dat_i[i]), .T(dat_t[i]), .IO(sd_dat[i])); end
  card_core #(.FPGA_IP(FPGA_IP)) u_core (.clk, .rst, .gmii_clk, .gmii_rst(gr_s[2]), .gmii_rx_dv, .gmii_rx_valid, .gmii_rx_er, .gmii_rxd, .gmii_tx_step, .gmii_tx_en, .gmii_txd,
    .sd_clk, .sd_cmd_o(cmd_o), .sd_cmd_t(cmd_t), .sd_dat_o(dat_o), .sd_dat_t(dat_t), .sd_cmd_i(cmd_i), .sd_dat_i(dat_i), .sd_cd_n, .link, .busy, .n_ok);

  // ---- LEDs, fan at 30 % ----
  logic [25:0] hb = '0; logic [10:0] pw = '0; (* ASYNC_REG = "TRUE" *) logic [1:0] l_s = '0, b_s = '0;
  always_ff @(posedge clk_50m) begin
    hb <= hb + 26'd1; pw <= (pw == 11'd1999) ? 11'd0 : pw + 11'd1; fan_pwm <= (pw < 11'd600); l_s <= {l_s[0], link}; b_s <= {b_s[0], busy};
  end
  assign led = {l_s[1] ^ b_s[1], hb[25]};
endmodule
