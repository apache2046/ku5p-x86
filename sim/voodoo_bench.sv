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
  assign p_tx = dut.u_sst1.tmu.front_done; assign p_tx_base = dut.u_sst1.tmu.address.selected_base; assign p_tx_x0 = dut.u_sst1.tmu.address.x0; assign p_tx_x1 = dut.u_sst1.tmu.address.x1; assign p_tx_y0 = dut.u_sst1.tmu.address.y0; assign p_tx_y1 = dut.u_sst1.tmu.address.y1;
  assign p_tx_w = dut.u_sst1.tmu.address.width; assign p_tx_f = {dut.u_sst1.tmu.address.is_16bit, dut.u_sst1.tmu.address.bilinear};
`ifdef OLD
  assign post_rdy = 1'b0; assign p_held = 1'b0; assign p_tri = dut.u_sst1.fbi.state == dut.u_sst1.fbi.ST_TRI_SETUP;
  assign p_norow = dut.u_sst1.fbi.stream_step && !dut.u_sst1.fbi.stream_issue;       // (a position outside)
`else
  assign p_norow = dut.u_sst1.fbi.state == dut.u_sst1.fbi.ST_TRI_STREAM && !dut.u_sst1.fbi.walk_valid;
  assign p_tri = dut.u_sst1.fbi.state == dut.u_sst1.fbi.ST_TRI_SETUP; assign p_held = 1'b0;          // (nothing is held back: triangles do not overlap)
`endif
endmodule
