// vid_scaler_wrap.sv — integration test top: HDMI scaler with its frame store behind vid_mem_port and ku5p_ddr4_bridge (tb_scaler.cpp)
module vid_scaler_wrap (
  input  logic soc_clk, soc_rst, ui_clk, ui_rst, init_calib_complete, pix_clk, pix_rst,
  input  logic src_ce, src_de, src_vs, input logic [23:0] src_rgb, input logic src_ilace, src_field,
  output logic [10:0] hdmi_x, output logic [9:0] hdmi_y, output logic hdmi_de, hdmi_hs, hdmi_vs, output logic [23:0] hdmi_rgb,
  output logic [63:0] scaler_info, output logic [31:0] frame_crc, lost,
  input  logic vm_go, input logic [18:0] vm_row, input logic [7:0] vm_be, input logic [63:0] vm_wd, output logic vm_room,
  // the disk store (soc/net/ku5_store.sv), in the clock of the memory controller
  input  logic k_valid, k_wr, input logic [25:0] k_addr, input logic [255:0] k_data, output logic k_ready, kd_valid, output logic [255:0] kd_data,
  output logic [28:0] app_addr, output logic [2:0] app_cmd, output logic app_en, output logic [255:0] app_wdf_data, output logic app_wdf_end,
  output logic [31:0] app_wdf_mask, output logic app_wdf_wren, input logic [255:0] app_rd_data, input logic app_rd_data_valid, app_rdy, app_wdf_rdy
);
  logic v_rst, vw_valid, vw_ready, vq_valid, vq_ready, vd_valid;
  logic [19:0] vw_addr, vq_addr;
  logic [255:0] vw_data, vd_data;
  logic [31:0] vw_be;
  logic fw_v, fw_rdy, fr_go, fr_v, fr_rdy;
  logic [18:0] fw_line, fr_line;
  logic [255:0] fw_d, fr_d;
  logic [7:0] fr_n;
  logic [6:0] fr_i;
  ku5p_ddr4_bridge u_br (.*, .g_valid(1'b0), .g_wr(1'b0), .g_addr(26'd0), .g_data(256'd0), .g_be(32'd0), .g_ready(), .gd_valid(), .gd_data(), .ram_req(1'b0), .ram_wr(1'b0), .ram_line_addr('0), .ram_wdata('0), .ram_pipe_en(1'b1), .ram_ack(), .ram_cmd_ack(), .ram_rd_valid(), .ram_rdata());
  vid_mem_port #(.CLEAR(1'b0)) u_vp (.*, .clk(soc_clk), .rst(soc_rst), .ui_rst(v_rst), .vr_req(1'b0), .vr_row('0), .vr_q(), .vr_done(),
    .sc_go(1'b0), .sc_cur(1'b0), .sc_cur_line('0), .sc_line('0), .sc_beats('0), .sc_bank(1'b0), .sc_wr(), .sc_a(), .sc_cur_wr(), .sc_d(), .ov_go(1'b0), .ov_line('0), .ov_beats('0), .ov_bank(1'b0), .ov_wr());
  assign lost = u_sc.lost_q;
  pc_video_scaler_720p u_sc (.*, .src_clk(soc_clk), .src_rst(soc_rst), .diag_status(5'd7));
endmodule
