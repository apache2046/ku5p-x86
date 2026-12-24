// hdmi_probe.sv: test design for the HDMI output of the ATK-KU5 board.
// 1280x720p60 DVI with a picture whose every pixel is known (frame number in the first rows), and the supply voltages measured by SYSMONE4 (VUSER0 = VCCO of the bank BANK; 65 is the
// bank of the TMDS pins: jumper J5 of the base board selects 1.8 V or 1.2 V) on the USB UART, 115200 baud, about twice a second: "T=.... I=.... A=.... B=65 V=....", 10-bit codes in the upper bits.
module hdmi_probe #(parameter int BANK = 65) (
  input  wire sys_clk_p, sys_clk_n,
  output wire uart_txd, fan_pwm,
  output wire tmds_clk_p, tmds_clk_n,
  output wire [2:0] tmds_data_p, tmds_data_n
);
  wire clk100_i, clk, fb, fbb, pix_raw, ser_raw, pix, clk5, clk25, lk; IBUFDS ib (.I(sys_clk_p), .IB(sys_clk_n), .O(clk100_i)); BUFG bg (.I(clk100_i), .O(clk));
  MMCME4_BASE #(.CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(4), .CLKFBOUT_MULT_F(59.375), .CLKOUT0_DIVIDE_F(20.0), .CLKOUT1_DIVIDE(4)) mm (  // the clocks of ku5p_pc_top: VCO 1484.375 MHz, 74.21875 / 371.09 MHz
    .CLKIN1(clk100_i), .CLKFBIN(fbb), .CLKFBOUT(fb), .CLKOUT0(pix_raw), .CLKOUT1(ser_raw), .LOCKED(lk), .PWRDWN(1'b0), .RST(1'b0), .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6());
  BUFG b0 (.I(fb), .O(fbb)); BUFG b1 (.I(pix_raw), .O(pix));
  BUFGCE_DIV #(.BUFGCE_DIVIDE(1), .SIM_DEVICE("ULTRASCALE_PLUS")) b2 (.I(ser_raw), .CE(1'b1), .CLR(~lk), .O(clk5));
  BUFGCE_DIV #(.BUFGCE_DIVIDE(2), .SIM_DEVICE("ULTRASCALE_PLUS")) b3 (.I(ser_raw), .CE(1'b1), .CLR(~lk), .O(clk25));
  logic [3:0] rs = '1; always_ff @(posedge pix or negedge lk) if (!lk) rs <= '1; else rs <= {rs[2:0], 1'b0}; wire rst = rs[3];

  // ---- 720p60 (CEA-861: vertical sync changes with the leading edge of horizontal sync) ----
  logic [10:0] x = 0; logic [9:0] y = 0; logic [31:0] frame = 0;
  always_ff @(posedge pix) if (rst) begin x <= 0; y <= 0; frame <= 0; end else begin
    x <= x == 1649 ? 0 : x + 1'b1; if (x == 1649) begin y <= y == 749 ? 0 : y + 1'b1; if (y == 749) frame <= frame + 1'b1; end end
  logic de, hs, vs; logic [23:0] rgb; wire [10:0] bar = frame[7:0] * 5; wire [7:0] ramp = 8'(x / 5);
  always_ff @(posedge pix) begin
    de <= x < 1280 && y < 720; hs <= x >= 1390 && x < 1430; if (x == 1390) vs <= y >= 725 && y < 730;
    if      (y < 32)  rgb <= frame[5'(31 - x / 40)] ? 24'hffffff : 24'h000000;                                        // frame number, bit 31 left
    else if (y < 288) case (x / 160) 0: rgb <= 24'hffffff; 1: rgb <= 24'hffff00; 2: rgb <= 24'h00ffff; 3: rgb <= 24'h00ff00; 4: rgb <= 24'hff00ff; 5: rgb <= 24'hff0000; 6: rgb <= 24'h0000ff; default: rgb <= 24'h000000; endcase
    else if (y < 352) rgb <= {3{ramp}};
    else if (y < 416) rgb <= {ramp, 16'd0};
    else if (y < 480) rgb <= {8'd0, ramp, 8'd0};
    else if (y < 544) rgb <= {16'd0, ramp};
    else if (y < 608) rgb <= x[0] ^ y[0] ? 24'hffffff : 24'h000000;                                                    // single pixels
    else              rgb <= x >= bar && x < bar + 11'd5 ? 24'hffffff : x[4] ^ y[4] ? 24'h404040 : 24'h202020;                        // a bar that moves 5 pixels a frame
  end
  wire [29:0] sym;
  for (genvar c = 0; c < 3; c++) begin : g dvi_encoder e (.clkin(pix), .rstin(rst), .din(rgb[c*8+:8]), .c0(c == 0 & hs), .c1(c == 0 & vs), .de(de), .dout(sym[c*10+:10])); end
  hdmi_tx_pads pads (.pclk(pix), .pixel_clk_5x(clk5), .pixel_clk_2_5x(clk25), .reset_n(~rst), .symbols(sym), .tmds_clk_p, .tmds_clk_n, .tmds_data_p, .tmds_data_n);

  // ---- supply voltages ----
  logic [11:0] pwm = 0; always_ff @(posedge clk) pwm <= pwm + 1'b1; assign fan_pwm = pwm < 1230;                    // 30 % like the other designs
  logic [7:0] da; logic den = 0; wire drdy; wire [15:0] dq;
  SYSMONE4 #(.INIT_40(16'h0000), .INIT_41(16'h2ED0), .INIT_42(16'h1400), .INIT_46(16'h0001), .INIT_48(16'h4701), .INIT_49(16'h0000), .SIM_DEVICE("ULTRASCALE_PLUS"), .SYSMON_VUSER0_BANK(BANK), .SYSMON_VUSER0_MONITOR("VCCO")) sm (
    .DCLK(clk), .DEN(den), .DWE(1'b0), .DADDR(da), .DI(16'd0), .DO(dq), .DRDY(drdy), .RESET(1'b0), .CONVST(1'b0), .CONVSTCLK(1'b0), .VP(1'b0), .VN(1'b0), .VAUXP(16'd0), .VAUXN(16'd0), .I2C_SCLK(1'b1), .I2C_SDA(1'b1),
    .I2C_SCLK_TS(), .I2C_SDA_TS(), .SMBALERT_TS(), .ALM(), .OT(), .CHANNEL(), .EOC(), .EOS(), .BUSY(), .JTAGBUSY(), .JTAGLOCKED(), .JTAGMODIFIED(), .MUXADDR(), .ADC_DATA());
  logic [15:0] v [8]; logic [25:0] t = 0; logic [2:0] k = 0; wire [7:0] ad [8] = '{8'h00, 8'h01, 8'h02, 8'h80, 8'h81, 8'h82, 8'h83, 8'h06};
  always_ff @(posedge clk) begin t <= t + 1'b1; den <= 0; if (t[13:0] == 0) begin da <= ad[k]; den <= 1; end if (drdy) begin v[k] <= dq; k <= k + 1'b1; end end
  function automatic [7:0] hx(input [3:0] h); return h < 10 ? 8'h30 + h : 8'h37 + h; endfunction
  function automatic [31:0] hx4(input [15:0] w); return {hx(w[15:12]), hx(w[11:8]), hx(w[7:4]), hx(w[3:0])}; endfunction
  localparam int N = 36; logic [N*8-1:0] msg; logic [6:0] n = 0; logic [9:0] sh = '1; logic [3:0] b = 0; logic [9:0] d = 0; assign uart_txd = sh[0];
  wire [N*8-1:0] line = {"T=", hx4(v[0]), " I=", hx4(v[1]), " A=", hx4(v[2]), " B=", 8'(8'h30 + BANK / 10), 8'(8'h30 + BANK % 10), " V=", hx4(v[3]), 8'h0d, 8'h0a};
  always_ff @(posedge clk) if (t == 0) begin msg <= line; n <= N; end
    else if (d != 0) d <= d - 1'b1;
    else if (b != 0) begin sh <= {1'b1, sh[9:1]}; b <= b - 1'b1; d <= 867; end
    else if (n != 0) begin sh <= {1'b1, msg[N*8-1-:8], 1'b0}; msg <= msg << 8; n <= n - 1'b1; b <= 9; d <= 867; end
endmodule
