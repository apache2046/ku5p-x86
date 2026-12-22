// Two drawing engines (the reference and the one under test) behind the same command stream, each with its own memory port
module top(input logic clk, rst, input logic [7:0] cr50, input logic cr31_b1, cr53_b3, enh, input logic w_pix, input logic [15:0] w_port, input logic [3:0] w_be, input logic [31:0] w_data,
  input logic wv0, wv1, output logic wr0, wr1, input logic [15:0] r_port, output logic [31:0] rq0, rq1, output logic busy0, busy1,
  output logic mq0, mw0, mq1, mw1, output logic [21:0] ma0, ma1, output logic [7:0] mb0, mb1, output logic [63:0] md0, md1, input logic mk0, mk1, input logic [63:0] mr0, mr1);
  s3_accel_ref u0(.clk, .rst, .cr50, .cr31_b1, .cr53_b3, .enh, .w_valid(wv0), .w_ready(wr0), .w_pix, .w_port, .w_be, .w_data, .r_port, .r_ready(), .r_done(1'b0), .r_q(rq0), .m_req(mq0), .m_we(mw0), .m_a(ma0), .m_be(mb0), .m_wd(md0), .m_ack(mk0), .m_rd(mr0), .busy(busy0), .bus32(), .dbg_a(5'd0), .dbg_q());
  s3_accel     u1(.clk, .rst, .cr50, .cr31_b1, .cr53_b3, .enh, .w_valid(wv1), .w_ready(wr1), .w_pix, .w_port, .w_be, .w_data, .r_port, .r_ready(), .r_done(1'b0), .r_q(rq1), .m_req(mq1), .m_we(mw1), .m_a(ma1), .m_be(mb1), .m_wd(md1), .m_ack(mk1), .m_rd(mr1), .busy(busy1), .bus32(), .dbg_a(5'd0), .dbg_q());
endmodule
