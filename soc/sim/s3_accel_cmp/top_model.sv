// One drawing engine with its memory port; the test bench (tb_model.cpp) has a model of the commands in software
module top_model(input logic clk, rst, input logic [7:0] cr50, input logic w_v, w_pix, input logic [15:0] w_port, input logic [3:0] w_be, input logic [31:0] w_data, output logic w_r, input logic [15:0] r_port, output logic [31:0] r_q, output logic busy,
  output logic mq, mw, output logic [21:0] ma, output logic [7:0] mb, output logic [63:0] md, input logic mk, input logic [63:0] mr);
  s3_accel u(.clk, .rst, .cr50, .cr31_b1(1'b0), .cr53_b3(1'b1), .enh(1'b1), .w_valid(w_v), .w_ready(w_r), .w_pix, .w_port, .w_be, .w_data, .r_port, .r_ready(), .r_done(1'b0), .r_q, .m_req(mq), .m_we(mw), .m_a(ma), .m_be(mb), .m_wd(md), .m_ack(mk), .m_rd(mr), .busy, .bus32(), .dbg_a(5'd0), .dbg_q());
endmodule
