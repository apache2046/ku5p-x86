// Two PCI bridges with the S3 behind them (4 MB): u0 gets every access with its handshake, u1 gets the writes into the window at A0000h, into the
// linear frame buffer and to the engine's registers as posted writes, as the processor sends them. tb.cpp plays the processor and the memory past the first megabyte for both.
module top(
  input  logic clk, rst,
  input  logic [1:0] req, is_io, we, input logic [31:0] addr [0:1], input logic [1:0] io_width [0:1], input logic [3:0] be [0:1], input logic [31:0] wdata [0:1],
  output logic [1:0] ack, output logic [31:0] rdata [0:1],
  output logic lfb_en, win_en, eng_en, lfb_rdy, output logic [11:0] lfb_tag, input logic lfb_v, lfb_win, lfb_eng, input logic [21:2] lfb_addr, input logic [31:0] lfb_wdata, input logic [3:0] lfb_be,
  output logic [1:0] vm_go, output logic [18:0] vm_row [0:1], output logic [7:0] vm_be [0:1], output logic [63:0] vm_wd [0:1], input logic [1:0] vm_room,
  output logic [1:0] vr_req, output logic [18:0] vr_row [0:1], input logic [63:0] vr_q [0:1], input logic [1:0] vr_done, output logic [5:0] fill, output logic lin
);
  logic e0, w0, r0, g0; logic [11:0] t0;
  pc_s3_pci_bridge #(.CLK_HZ(160.0e6), .S3_MB(4)) u0(.clk, .rst, .req(req[0]), .is_io(is_io[0]), .we(we[0]), .addr(addr[0]), .io_width(io_width[0]), .mmio_be(be[0]), .wdata(wdata[0]), .ack(ack[0]), .rdata(rdata[0]),
    .lfb_en(e0), .lfb_tag(t0), .lfb_rdy(r0), .win_en(w0), .eng_en(g0), .lfb_v(1'b0), .lfb_win(1'b0), .lfb_eng(1'b0), .lfb_addr(20'd0), .lfb_wdata(32'd0), .lfb_be(4'd0), .lfb_rreq(1'b0), .lfb_rline(17'd0), .lfb_rrow(2'd0), .lfb_rv(), .lfb_rdata(),
    .vid_ce(), .vid_hs(), .vid_vs(), .vid_de(), .vid_rgb(), .vid_ilace(), .vid_field(), .vm_go(vm_go[0]), .vm_row(vm_row[0]), .vm_be(vm_be[0]), .vm_wd(vm_wd[0]), .vm_room(vm_room[0]),
    .vr_req(vr_req[0]), .vr_row(vr_row[0]), .vr_q(vr_q[0]), .vr_done(vr_done[0]), .sc_go(), .sc_cur(), .sc_cur_line(), .sc_line(), .sc_beats(), .sc_bank(), .ov_go(), .ov_line(), .ov_beats(), .ov_bank(), .s3_irq());
  pc_s3_pci_bridge #(.CLK_HZ(160.0e6), .S3_MB(4)) u1(.clk, .rst, .req(req[1]), .is_io(is_io[1]), .we(we[1]), .addr(addr[1]), .io_width(io_width[1]), .mmio_be(be[1]), .wdata(wdata[1]), .ack(ack[1]), .rdata(rdata[1]),
    .lfb_en, .lfb_tag, .lfb_rdy, .win_en, .eng_en, .lfb_v, .lfb_win, .lfb_eng, .lfb_addr, .lfb_wdata, .lfb_be, .lfb_rreq(1'b0), .lfb_rline(17'd0), .lfb_rrow(2'd0), .lfb_rv(), .lfb_rdata(),
    .vid_ce(), .vid_hs(), .vid_vs(), .vid_de(), .vid_rgb(), .vid_ilace(), .vid_field(), .vm_go(vm_go[1]), .vm_row(vm_row[1]), .vm_be(vm_be[1]), .vm_wd(vm_wd[1]), .vm_room(vm_room[1]),
    .vr_req(vr_req[1]), .vr_row(vr_row[1]), .vr_q(vr_q[1]), .vr_done(vr_done[1]), .sc_go(), .sc_cur(), .sc_cur_line(), .sc_line(), .sc_beats(), .sc_bank(), .ov_go(), .ov_line(), .ov_beats(), .ov_bank(), .s3_irq());
  assign fill = u1.wc_cnt;
  assign lin = u1.s3_win_lin;
endmodule
