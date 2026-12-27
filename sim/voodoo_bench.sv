// voodoo_bench.sv — top of the speed bench of the Voodoo (tb_voodoo_bench.cpp): the card as it is in the machine, and what its engine does in each clock of gclk
module voodoo_bench (
  input  logic clk, rst, gclk, ui_clk, ui_rst,
  input  logic cfg_wr, input logic [7:0] cfg_a, cfg_wdata, input logic [31:0] mem_addr, input logic req, we, input logic [3:0] be, input logic [31:0] wdata, output logic done, output logic [31:0] rdata,
  input logic post_v, input logic [23:2] post_addr, input logic [31:0] post_wdata, input logic [3:0] post_be, output logic post_rdy,
  output logic video_active, ce, hs, vs, blank, output logic [23:0] rgb,
  output logic g_valid, g_wr, output logic [25:0] g_addr, output logic [255:0] g_data, output logic [31:0] g_be, input logic g_ready, gd_valid, input logic [255:0] gd_data,
  // probes (gclk)
  output logic [4:0] p_state, output logic p_cmd, p_step, p_issue, p_issue_v, p_disp, p_tex_v, p_tex_r, p_col_n, p_col_r, p_aux_n, p_aux_r, p_retire, p_pass, p_swap, output logic [6:0] p_pend, p_join, output logic p_busy, p_fifo_e, output logic p_tex_wait, p_col_wait, p_aux_wait, p_tcmd, p_trow, p_norow, p_tri, p_held, output logic p_tx, output logic [23:0] p_tx_base, output logic [8:0] p_tx_x0, p_tx_x1, p_tx_y0, p_tx_y1, p_tx_w, output logic [1:0] p_tx_f
);
  logic mem_hit; logic [7:0] cfg_q;
`ifndef OLD
  logic post_en; logic [7:0] post_tag;
`endif
  voodoo_card dut (.*);
  assign p_state = 5'(dut.u_sst1.fbi.state); assign p_cmd = dut.u_sst1.render_cmd_valid; assign p_swap = dut.u_sst1.swaps_pending != 0;
  assign p_step = dut.u_sst1.fbi.stream_step; assign p_issue = dut.u_sst1.fbi.stream_issue; assign p_issue_v = dut.u_sst1.fbi.stream_issue_valid; assign p_disp = dut.u_sst1.fbi.stream_dispatch;
  assign p_tex_v = dut.u_sst1.fbi.stream_textured; assign p_tex_r = dut.u_sst1.fbi.texture_sample_ready; assign p_col_n = dut.u_sst1.fbi.need_color_read; assign p_col_r = dut.u_sst1.fbi.fb_color_lookup_ready;
  assign p_aux_n = dut.u_sst1.fbi.need_aux_read; assign p_aux_r = dut.u_sst1.fbi.fb_aux_lookup_ready; assign p_retire = dut.u_sst1.fbi.stream_retire_fire; assign p_pass = dut.u_sst1.fbi.perf_events.pixel_pass;
  assign p_pend = 7'(dut.u_sst1.fbi.stream_pending_count); assign p_join = 7'(dut.u_sst1.fbi.stream_join_count); assign p_busy = dut.u_sst1.busy; assign p_fifo_e = dut.h_empty && dut.u_sst1.frontend_core.frontend.fifo_empty;
  // what the oldest pixel waits for
  assign p_tex_wait = dut.u_sst1.fbi.stream_textured && !dut.u_sst1.fbi.texture_result_valid; assign p_col_wait = dut.u_sst1.fbi.need_color_read && !dut.u_sst1.fbi.fb_color_response_valid; assign p_aux_wait = dut.u_sst1.fbi.need_aux_read && !dut.u_sst1.fbi.fb_aux_response_valid;
  assign p_tcmd = dut.u_sst1.texture_cmd_valid; assign p_trow = dut.u_sst1.texture_cmd_valid && dut.u_sst1.texture_cmd_ready;
  // each texture sample: where the level begins, the texels, the width of the level, 16 bits, bilinear
  assign p_tx = dut.u_sst1.tmu.texel_valid; assign p_tx_base = dut.u_sst1.tmu.address.texel_base; assign p_tx_x0 = dut.u_sst1.tmu.address.texel_x0; assign p_tx_x1 = dut.u_sst1.tmu.address.texel_x1; assign p_tx_y0 = dut.u_sst1.tmu.address.texel_y0; assign p_tx_y1 = dut.u_sst1.tmu.address.texel_y1;
  assign p_tx_w = dut.u_sst1.tmu.address.texel_width; assign p_tx_f = {dut.u_sst1.tmu.address.texel_word, dut.u_sst1.tmu.address.bilinear};
`ifdef GATE
  // the synthesized circuit beside the source (sim/ut/gate.py voodoo_card): the same goes in, the same has to come out, in every clock
  logic n_done, n_post_rdy, n_post_en, n_active, n_ce, n_hs, n_vs, n_blank, n_valid, n_wr, n_hit; logic [31:0] n_rdata, n_be; logic [7:0] n_tag, n_cfg; logic [23:0] n_rgb; logic [25:0] n_addr; logic [255:0] n_data, g_mask;
  net_voodoo_card net (.clk, .rst, .gclk, .cfg_wr, .cfg_a, .cfg_wdata, .cfg_q(n_cfg), .mem_addr, .mem_hit(n_hit), .req, .we, .be, .wdata, .done(n_done), .post_en(n_post_en), .post_rdy(n_post_rdy), .post_tag(n_tag), .post_v, .post_addr, .post_wdata, .post_be, .rdata(n_rdata),
    .video_active(n_active), .ce(n_ce), .hs(n_hs), .vs(n_vs), .blank(n_blank), .rgb(n_rgb), .ui_clk, .ui_rst, .g_valid(n_valid), .g_wr(n_wr), .g_addr(n_addr), .g_data(n_data), .g_be(n_be), .g_ready, .gd_valid, .gd_data);
  int n_ui = 0, n_bad = 0, n_lines = 0; logic was_hs = 1'b0;
  always_comb for (int i = 0; i < 32; i++) g_mask[8*i +: 8] = {8{g_be[i]}};
  always @(posedge ui_clk) begin
    n_ui <= n_ui + 1;
    if (n_ui > 200 && (n_valid !== g_valid || (g_valid && (n_wr !== g_wr || n_addr !== g_addr || (g_wr && (n_be !== g_be || ((n_data ^ g_data) & g_mask) != 0)))))) begin
      n_bad <= n_bad + 1; if (n_bad < 5) $display("NETLIST clock %0d of the memory: valid %b/%b write %b/%b address %h/%h bytes %h/%h data %h/%h", n_ui, n_valid, g_valid, n_wr, g_wr, n_addr, g_addr, n_be, g_be, n_data & g_mask, g_data & g_mask); end
  end
  always @(posedge clk) begin
    if (ce) begin was_hs <= hs; if (hs && !was_hs) n_lines <= n_lines + 1; end                  // (the first line of all has not been read from memory)
    if (n_ui > 200 && (n_done !== done || (done && n_rdata !== rdata) || n_post_rdy !== post_rdy || n_post_en !== post_en || n_tag !== post_tag || n_hit !== mem_hit || n_cfg !== cfg_q || n_active !== video_active || n_ce !== ce || (ce && ({n_hs, n_vs, n_blank} !== {hs, vs, blank} || (!blank && n_lines > 1 && n_rgb !== rgb))))) begin
      n_bad <= n_bad + 1; if (n_bad < 5) $display("NETLIST at clock %0d of the memory: done %b/%b data %h/%h room %b/%b picture %b%b%b%b%b %h/%b%b%b%b%b %h", n_ui, n_done, done, n_rdata, rdata, n_post_rdy, post_rdy, n_active, n_ce, n_hs, n_vs, n_blank, n_rgb, video_active, ce, hs, vs, blank, rgb); end
    if (n_bad > 40) $fatal(1, "NETLIST differs");
  end
  final $display("netlist: %0d clocks compared, %0d differences", n_ui, n_bad);
`endif
`ifdef OLD
  assign post_rdy = 1'b0; assign p_held = 1'b0; assign p_tri = dut.u_sst1.fbi.state == dut.u_sst1.fbi.ST_TRI_SETUP;
  assign p_norow = dut.u_sst1.fbi.stream_step && !dut.u_sst1.fbi.stream_issue;       // (a position outside)
`else
  assign p_norow = dut.u_sst1.fbi.state == dut.u_sst1.fbi.ST_TRI_STREAM && !dut.u_sst1.fbi.walk_valid;
  assign p_tri = dut.u_sst1.fbi.state == dut.u_sst1.fbi.ST_TRI_SETUP; assign p_held = 1'b0;          // (nothing is held back: triangles do not overlap)
`endif
endmodule
