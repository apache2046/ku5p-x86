// Test wrapper: the S3 core with only its I/O port and raster connected (displayed columns per Win98 driver mode)
module top(input logic clk, rst, io_wr, input logic [9:0] io_a, input logic [7:0] io_wdata, input logic cfg_wr, input logic [7:0] cfg_a, cfg_wdata, output logic ce, hs, vs, blank, active);
  s3_trio64 #(.CLK_HZ(160000000), .S3_MB(1)) u(.clk, .rst, .dce25(1'b0), .dce28(1'b0), .io_wr, .io_rd(1'b0), .io_a, .io_wdata, .io_rdata(), .io_sel(), .cfg_wr, .cfg_a, .cfg_wdata, .cfg_q(), .is_io(1'b1), .mem_addr(32'd0), .mem_hit(), .rom_hit(), .req(1'b0), .we(1'b0), .be(4'd0), .wdata(32'd0), .done(), .rdata(), .irq(),
    .vm_go(), .vm_row(), .vm_be(), .vm_wd(), .vm_room(1'b1), .vr_req(), .vr_row(), .vr_q(64'd0), .vr_done(1'b0), .sc_go(), .sc_cur(), .sc_cur_line(), .sc_line(), .sc_beats(), .sc_bank(), .sc_start(), .sc_wr(1'b0), .sc_a(9'd0), .sc_cur_wr(1'b0), .sc_d(128'd0), .ov_go(), .ov_line(), .ov_beats(), .ov_bank(), .ov_wr(1'b0),
    .ce, .hs, .vs, .blank, .active, .rgb(), .dbg_a(8'd0), .dbg_q(), .lfb_wc_en_q(), .lfb_wc_bar_hi_q(), .wc_req(1'b0), .wc_row(19'd0), .wc_be(8'd0), .wc_data(64'd0), .wc_ack());
endmodule
