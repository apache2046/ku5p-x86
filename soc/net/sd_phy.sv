// ============================================================================
// sd_phy.sv — the lines of an SD card (native mode, 3.3 V): its clock and the time of sampling (sd_clock), commands and their answers (sd_command).
// Used by the PC (sd_reader.sv, which can only read) and by the card tool (soc/cardtool).
//
//   Clock      made of clk (250 MHz): 5 clocks a period at 50 MHz (2 high), 10 at 25 MHz, SLOW at the beginning. The card's clock, the command line and the
//              inputs are registers in slices next to the pins: those in the I/O blocks of this bank (HD) need 8 ns a period. The FPGA changes its lines with the falling edge.
//   Sampling   TAP clocks after the edge with which the card changes its lines: the rising one at 50 MHz, the falling one at 25 MHz. The worst case at 50 MHz,
//              from the card specification and the routed delays of another design with this slot: 4.8 (clock out) + 14 (card) + 1 (board) + 3 (in) = 22.8 ns after
//              the rising edge the data are there, 20 + 2.2 + 2.5 + 1.2 = 25.9 ns after it they may go: 6 clocks (24 ns). sd_reader.sv begins with 5 and goes on to 6 and 7 after errors.
//              At 25 MHz they are there from 23 to 43 ns after the falling edge: 8 clocks.
//   Every edge of the clock gives exactly one sample (sv), also when the clock is stopped in between.
// ============================================================================
module sd_clock #(
  parameter int SLOW = 640                           // clocks a period at the beginning (390 kHz at 250 MHz; the card may have 100 .. 400 kHz)
) (
  input  logic       clk, rst,
  input  logic [1:0] speed,                          // 0 SLOW, 1 25 MHz, 2 50 MHz (from the next period on)
  input  logic       want,                           // the next period has an edge
  input  logic [3:0] tap,
  (* IOB = "FALSE" *) output logic sd_clk,
  input  logic       cmd_i, input logic [3:0] dat_i,
  output logic       fall,                           // the clock before a falling edge: what is given to the pins now changes with it
  output logic       sv, q_cmd, output logic [3:0] q_dat
);
  logic [1:0]  f;
  logic [9:0]  cnt, top, half;
  logic        on, high;                             // this period has an edge; the clock is high (a copy: the register at the pin has no other load)
  wire         per = (cnt >= top), down = (cnt == half);
  assign fall = down && on;
  always_ff @(posedge clk) begin
    if (per) begin
      cnt  <= '0; on <= want; f <= speed;
      top  <= (speed == 2'd0) ? 10'(SLOW - 1)     : (speed == 2'd1) ? 10'd9 : 10'd4;
      half <= (speed == 2'd0) ? 10'(SLOW / 2 - 1) : (speed == 2'd1) ? 10'd4 : 10'd1;
    end else cnt <= cnt + 10'd1;
    sd_clk <= per ? want : high && !down;
    high   <= per ? want : high && !down;
    if (rst) begin cnt <= '0; on <= 1'b0; sd_clk <= 1'b0; high <= 1'b0; f <= 2'd0; top <= 10'(SLOW - 1); half <= 10'(SLOW / 2 - 1); end
  end

  (* IOB = "FALSE" *) logic       in_cmd;
  (* IOB = "FALSE" *) logic [3:0] in_dat;
  logic [15:0] ev;                                   // the edge, 0 .. 15 clocks ago (at the slow clock: the end of the period)
  always_ff @(posedge clk) begin
    in_cmd <= cmd_i; in_dat <= dat_i; q_cmd <= in_cmd; q_dat <= in_dat;
    ev <= {ev[14:0], (per ? speed == 2'd2 && want : f == 2'd1 && down && on) || (per && on && f == 2'd0)};
    sv <= ev[tap];
    if (rst) begin ev <= '0; sv <= 1'b0; end
  end
endmodule

// ============================================================================
// A command: 48 bits out, the answer in, at least 9 periods of rest. kind: 0 no answer, 1 48 bits, 2 136 bits, 3 48 bits without CRC and number (R3);
// busy: the card may hold DAT0 low afterwards, the rest begins when it is high.
// ============================================================================
module sd_command (
  input  logic         clk, rst, fall, sv, q_cmd, q_d0,
  input  logic         go, input logic [5:0] idx, input logic [31:0] arg, input logic [1:0] kind, input logic busy,
  (* IOB = "FALSE" *) output logic cmd_o, cmd_t,      // (cmd_t = 1: the line is not driven)
  output logic         idle, sent, done,             // sent: the command is out, data may follow from now on; done: over, with
  output logic         late, bad,                    //   no answer; a damaged one
  output logic [5:0]   r_idx, output logic [31:0] r_arg,
  output logic         r_v, output logic [7:0] r_n, output logic r_b                 // every bit of the answer, from the start bit's successor on (1 .. 135)
);
  typedef enum logic [2:0] { X_IDLE, X_TX, X_END, X_SKIP, X_WAIT, X_RX, X_REST } x_t;
  x_t          x;
  logic [39:0] tsh; logic [6:0] c7; logic [7:0] xn;
  function automatic logic [6:0] crc7(input logic [6:0] c, input logic d); return {c[5:0], 1'b0} ^ ((c[6] ^ d) ? 7'h09 : 7'h00); endfunction
  wire         long = (kind == 2'd2);
  assign idle = (x == X_IDLE);
  assign r_v  = (x == X_RX) && sv;
  assign r_n  = xn;
  assign r_b  = q_cmd;
  always_ff @(posedge clk) begin
    done <= 1'b0; sent <= 1'b0;
    if (fall && x != X_TX) cmd_t <= 1'b1;            // (after the last bit has stood for a whole period)
    case (x)
      X_IDLE: begin xn <= '0; c7 <= '0; if (go) begin tsh <= {2'b01, idx, arg}; x <= X_TX; late <= 1'b0; bad <= 1'b0; end end
      X_TX: if (fall) begin                          // 40 bits, 7 of the CRC, the last one
        cmd_t <= 1'b0; xn <= xn + 8'd1;
        if (xn < 8'd40) begin cmd_o <= tsh[39]; tsh <= {tsh[38:0], 1'b1}; c7 <= crc7(c7, tsh[39]); end
        else begin cmd_o <= c7[6]; c7 <= {c7[5:0], 1'b1}; end
        if (xn == 8'd47) begin x <= X_END; sent <= 1'b1; end
      end
      X_END:  if (sv) x <= X_SKIP;                   // (two samples are still from this side)
      X_SKIP: begin xn <= '0; c7 <= '0; if (sv) x <= (kind == 2'd0) ? X_REST : X_WAIT; end
      X_WAIT: if (sv) begin
        xn <= xn + 8'd1;
        if (!q_cmd) begin x <= X_RX; xn <= 8'd1; end
        else if (xn == 8'd100) begin late <= 1'b1; xn <= '0; x <= X_REST; end              // (the card answers within 64 periods)
      end
      X_RX: if (sv) begin
        xn <= xn + 8'd1; c7 <= (long && xn < 8'd8) ? 7'd0 : crc7(c7, q_cmd);
        if (xn < 8'd40) {r_idx, r_arg} <= {r_idx[4:0], r_arg, q_cmd};
        if (xn == (long ? 8'd135 : 8'd47)) begin
          bad <= !q_cmd || (kind != 2'd3 && c7 != 7'd0) || (kind == 2'd1 && r_idx != idx) || (kind == 2'd3 && r_idx != 6'd63); xn <= '0; x <= X_REST;
        end
      end
      default: begin                                 // X_REST
        if (sv) xn <= (busy && !q_d0) ? 8'd0 : xn + 8'd1;
        if (xn == 8'd9) begin done <= 1'b1; x <= X_IDLE; end
      end
    endcase
    if (rst) begin x <= X_IDLE; cmd_t <= 1'b1; cmd_o <= 1'b1; late <= 1'b0; bad <= 1'b0; end
  end
endmodule

// ============================================================================
// CRC16 of the four data lines
// ============================================================================
module sd_crc16 (input logic clk, clr, en, input logic [3:0] d, output logic [3:0] top, output logic zero);
  logic [15:0] c [0:3];
  assign top = {c[3][15], c[2][15], c[1][15], c[0][15]};
  always_ff @(posedge clk) begin
    zero <= (c[0] | c[1] | c[2] | c[3]) == 16'd0;
    for (int i = 0; i < 4; i++)
      if (clr) c[i] <= '0; else if (en) c[i] <= {c[i][14:0], 1'b0} ^ ((c[i][15] ^ d[i]) ? 16'h1021 : 16'd0);
  end
endmodule
