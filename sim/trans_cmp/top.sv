// The transcendental unit of an earlier revision and the present one, same operands
module top(input logic clk, rst, start, stop, input logic [2:0] op, input logic [79:0] fa, fb, output logic d0, d1, nr0, nr1, s0, s1, output logic [79:0] r0, r1, output logic [3:0] c0, c1, output logic [15:0] e0, e1, output logic [66:0] g0, g1);
  x87_trans_ref u0(.clk, .rst, .abort(stop), .start, .op_sel(op), .pc_mode(2'd3), .rc_mode(2'd0), .fa, .fb, .done(d0), .res(r0), .fpcc_out(c0), .need_rnd(nr0), .rnd_sgn_out(s0), .rnd_exp_out(e0), .rnd_grs_out(g0));
  x87_trans     u1(.clk, .rst, .abort(stop), .start, .op_sel(op), .pc_mode(2'd3), .rc_mode(2'd0), .fa, .fb, .done(d1), .res(r1), .fpcc_out(c1), .need_rnd(nr1), .rnd_sgn_out(s1), .rnd_exp_out(e1), .rnd_grs_out(g1));
endmodule
