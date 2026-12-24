// pad_probe.sv: has bank 65 (TMDS pins, keys) a supply? The eight TMDS pins are plain LVCMOS inputs/outputs here (they end at the 0.1 uF capacitors): each is driven high and low and released, and read back.
// Control: the two LED pins of a 1.2 V bank, the same way. UART 115200: "H=<8 pins driven high> L=<driven low> Z=<released after high> LED=<high><low> K=<keys>"
module pad_probe (input wire sys_clk_p, sys_clk_n, output wire uart_txd, fan_pwm, inout wire [7:0] tm, inout wire [1:0] led, input wire [1:0] key);
  wire ci, clk; IBUFDS ib (.I(sys_clk_p), .IB(sys_clk_n), .O(ci)); BUFG bg (.I(ci), .O(clk));
  logic [11:0] pwm = 0; always_ff @(posedge clk) pwm <= pwm + 1'b1; assign fan_pwm = pwm < 1230;
  logic o = 0, z = 1; assign tm = z ? 8'hzz : {8{o}}; assign led = z ? 2'bzz : {2{o}}; (* ASYNC_REG = "TRUE" *) logic [11:0] s0, s1; always_ff @(posedge clk) begin s0 <= {key, led, tm}; s1 <= s0; end
  logic [25:0] t = 0; logic [11:0] h = 0, l = 0, r = 0; always_ff @(posedge clk) begin t <= t + 1'b1;
    case (t[15:12]) 0: begin z <= 0; o <= 0; end 4: begin z <= 0; o <= 1; end 8: begin z <= 1; end default: ; endcase                // 40 us each: low, high, released
    if (t[15:0] == 16'h3fff) l <= s1; if (t[15:0] == 16'h7fff) h <= s1; if (t[15:0] == 16'h8100) r <= s1; end
  function automatic [7:0] hx(input [3:0] n); return n < 10 ? 8'h30 + n : 8'h37 + n; endfunction
  localparam int N = 32; logic [N*8-1:0] msg; logic [6:0] n = 0; logic [9:0] sh = '1; logic [3:0] b = 0; logic [9:0] d = 0; assign uart_txd = sh[0];
  wire [N*8-1:0] line = {"H=", hx(h[7:4]), hx(h[3:0]), " L=", hx(l[7:4]), hx(l[3:0]), " Z=", hx(r[7:4]), hx(r[3:0]), " LED=", hx({2'd0, h[9:8]}), hx({2'd0, l[9:8]}), " K=", hx({2'd0, s1[11:10]}), "   ", 8'h0d, 8'h0a};
  always_ff @(posedge clk) if (t == 0) begin msg <= line; n <= N; end else if (d != 0) d <= d - 1'b1;
    else if (b != 0) begin sh <= {1'b1, sh[9:1]}; b <= b - 1'b1; d <= 867; end
    else if (n != 0) begin sh <= {1'b1, msg[N*8-1-:8], 1'b0}; msg <= msg << 8; n <= n - 1'b1; b <= 9; d <= 867; end
endmodule
