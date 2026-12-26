// The S3 with 4 MB of video memory (with its DDR4 port and the bridge) next to the version with 1 MB on the chip and a drawing engine with
// an ideal memory: same I/O writes, rasters compared by the test bench, memory contents compared with the ideal one
module top(
  input  logic clk, ui_clk, rst, ui_rst, init_calib_complete,
  // both cards: I/O and configuration writes
  input  logic iow0, iow1, input logic [9:0] io_a, input logic [7:0] io_wdata, input logic cfg_wr, input logic [7:0] cfg_a, cfg_wdata,
  output logic [28:0] ras0, ras1,                                   // {ce, hs, vs, blank, active, rgb}
  output logic il1, fl1, sc_go, sc_wr, sc_start, output logic [8:0] sc_beats,
  // posted writes
  input  logic wcq0, wcq1, input logic [18:0] wcr0, wcr1, input logic [7:0] wcb, input logic [63:0] wcd, output logic wck0, wck1,
  // accesses of the 4 MB card
  input  logic c_io, c_req, c_we, input logic [31:0] c_a, input logic [3:0] c_be, input logic [31:0] c_wd, output logic c_done, output logic [31:0] c_rd, output logic busy1,
  // line reads
  input  logic lr_go, input logic [18:0] lr_row, output logic lr_ack, lr_v, output logic [63:0] lr_q,
  // reference engine
  input  logic e_wv, e_pix, input logic [15:0] e_port, input logic [3:0] e_be, input logic [31:0] e_wd, output logic e_wr, busy0,
  output logic mq, mw, output logic [21:0] ma, output logic [7:0] mb, output logic [63:0] md, input logic mk, input logic [63:0] mr,
  // guest memory traffic
  input  logic ram_req, ram_wr, input logic [21:0] ram_line_addr, output logic ram_cmd_ack, ram_rd_valid,
  // controller
  output logic [28:0] app_addr, output logic [2:0] app_cmd, output logic app_en, output logic [255:0] app_wdf_data, output logic app_wdf_end,
  output logic [31:0] app_wdf_mask, output logic app_wdf_wren, input logic [255:0] app_rd_data, input logic app_rd_data_valid, app_rdy, app_wdf_rdy
);
  s3_trio64 #(.CLK_HZ(160000000), .S3_MB(1)) u0(.clk, .rst, .dce25(1'b0), .dce28(1'b0), .io_wr(iow0), .io_rd(1'b0), .io_a, .io_wdata, .io_rdata(), .io_sel(), .cfg_wr, .cfg_a, .cfg_wdata, .cfg_q(), .is_io(1'b1), .mem_addr(32'd0), .mem_hit(), .rom_hit(), .req(1'b0), .we(1'b0), .be(4'd0), .wdata(32'd0), .done(), .rdata(), .irq(),
    .vm_go(), .vm_row(), .vm_be(), .vm_wd(), .vm_room(1'b1), .vr_req(), .vr_row(), .vr_q(64'd0), .vr_done(1'b0), .sc_go(), .sc_cur(), .sc_cur_line(), .sc_line(), .sc_beats(), .sc_bank(), .sc_start(), .sc_wr(1'b0), .sc_a(9'd0), .sc_cur_wr(1'b0), .sc_d(128'd0), .ov_go(), .ov_line(), .ov_beats(), .ov_bank(), .ov_wr(1'b0),
    .il_on(), .il_field(), .ce(ras0[28]), .hs(ras0[27]), .vs(ras0[26]), .blank(ras0[25]), .active(ras0[24]), .rgb(ras0[23:0]), .dbg_a(8'd0), .dbg_q(), .lfb_wc_en_q(), .lfb_wc_bar_hi_q(), .wc_req(wcq0), .wc_row(wcr0), .wc_be(wcb), .wc_data(wcd), .wc_ack(wck0));

  logic vm_go, vm_room, vr_req, vr_done, sc_cur, sc_bank, sc_cur_wr;
  logic [18:0] vm_row, vr_row;
  logic [7:0] vm_be;
  logic [63:0] vm_wd, vr_q;
  logic [21:4] sc_cur_line, sc_line;
  logic [8:0] sc_a;
  logic [127:0] sc_d;
  logic ov_go, ov_bank, ov_wr;
  logic [21:4] ov_line;
  logic [8:0] ov_beats;
  s3_trio64 #(.CLK_HZ(160000000), .S3_MB(4)) u1(.clk, .rst, .dce25(1'b0), .dce28(1'b0), .io_wr(iow1), .io_rd(1'b0), .io_a, .io_wdata, .io_rdata(), .io_sel(), .cfg_wr, .cfg_a, .cfg_wdata, .cfg_q(), .is_io(c_io), .mem_addr(c_a), .mem_hit(), .rom_hit(), .req(c_req), .we(c_we), .be(c_be), .wdata(c_wd), .done(c_done), .rdata(c_rd), .irq(),
    .vm_go, .vm_row, .vm_be, .vm_wd, .vm_room, .vr_req, .vr_row, .vr_q, .vr_done, .sc_go, .sc_cur, .sc_cur_line, .sc_line, .sc_beats, .sc_bank, .sc_start, .sc_wr, .sc_a, .sc_cur_wr, .sc_d, .ov_go, .ov_line, .ov_beats, .ov_bank, .ov_wr,
    .il_on(il1), .il_field(fl1), .ce(ras1[28]), .hs(ras1[27]), .vs(ras1[26]), .blank(ras1[25]), .active(ras1[24]), .rgb(ras1[23:0]), .dbg_a(8'd0), .dbg_q(), .lfb_wc_en_q(), .lfb_wc_bar_hi_q(), .wc_req(wcq1), .wc_row(wcr1), .wc_be(wcb), .wc_data(wcd), .wc_ack(wck1),
    .lr_go, .lr_row, .lr_ack, .lr_v, .lr_q);
  assign busy1 = u1.e_busy;

  s3_accel u2(.clk, .rst, .cr50(u1.s3_cfg[31:24]), .cr31_b1(u1.s3_cfg[9]), .cr53_b3(u1.cr53[3]), .enh(u1.s3_cfg[4]), .w_valid(e_wv), .w_ready(e_wr), .w_pix(e_pix), .w_port(e_port), .w_be(e_be), .w_data(e_wd), .r_port(16'd0), .r_ready(), .r_done(1'b0), .r_q(),
    .m_req(mq), .m_we(mw), .m_a(ma), .m_be(mb), .m_wd(md), .m_ack(mk), .m_rd(mr), .busy(busy0), .bus32(), .dbg_a(5'd0), .dbg_q());

  logic v_rst, vw_valid, vw_ready, vq_valid, vq_ready, vd_valid;
  logic [19:0] vw_addr, vq_addr;
  logic [255:0] vw_data, vd_data;
  logic [31:0] vw_be;
  vid_mem_port #(.CLEAR(1'b0)) u_vp(.clk, .rst, .vm_go, .vm_row, .vm_be, .vm_wd, .vm_room, .vr_req, .vr_row, .vr_q, .vr_done, .sc_go, .sc_cur, .sc_cur_line, .sc_line, .sc_beats, .sc_bank, .sc_wr, .sc_a, .sc_cur_wr, .sc_d, .ov_go, .ov_line, .ov_beats, .ov_bank, .ov_wr,
    .fw_v(1'b0), .fw_line(19'd0), .fw_d(256'd0), .fw_rdy(), .fr_go(1'b0), .fr_line(19'd0), .fr_n(8'd0), .fr_v(), .fr_i(), .fr_d(), .fr_rdy(1'b1), .ui_clk, .ui_rst(v_rst), .vw_valid, .vw_addr, .vw_data, .vw_be, .vw_ready, .vq_valid, .vq_addr, .vq_ready, .vd_valid, .vd_data);
  ku5p_ddr4_bridge u_br(
    .g_valid(1'b0), .g_wr(1'b0), .g_addr(26'd0), .g_data(256'd0), .g_be(32'd0), .g_ready(), .gd_valid(), .gd_data(),
    .soc_clk(clk), .soc_rst(rst), .ram_req, .ram_wr, .ram_line_addr, .ram_wdata(256'd0), .ram_pipe_en(1'b1), .ram_ack(), .ram_cmd_ack, .ram_rd_valid, .ram_rdata(), .ui_clk, .ui_rst, .init_calib_complete,
    .app_addr, .app_cmd, .app_en, .app_wdf_data, .app_wdf_end, .app_wdf_mask, .app_wdf_wren, .app_rd_data, .app_rd_data_valid, .app_rdy, .app_wdf_rdy, .v_rst, .vw_valid, .vw_addr, .vw_data, .vw_be, .vw_ready, .vq_valid, .vq_addr, .vq_ready, .vd_valid, .vd_data);
endmodule
