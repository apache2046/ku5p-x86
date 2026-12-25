// The transcendental unit with the registers that the bench looks at (the sum before the rounding)
module trans_wrap (input logic clk, rst, stop, start, input logic [2:0] op, input logic [79:0] fa, fb, output logic done, output logic [79:0] res, output logic [3:0] cc, output logic nr, sg, output logic [15:0] ex, output logic [66:0] gr,
                   output logic sv, output logic [99:0] sm, output logic [16:0] sx, output logic idle);
  x87_trans u (.clk, .rst, .abort(stop), .start, .op_sel(op), .pc_mode(2'd3), .rc_mode(2'd0), .fa, .fb, .done, .res, .fpcc_out(cc), .need_rnd(nr), .rnd_sgn_out(sg), .rnd_exp_out(ex), .rnd_grs_out(gr));
  assign sv = u.fr2_q; assign sm = u.fn_q; assign sx = u.fnx_q; assign idle = !u.run_c;
endmodule
