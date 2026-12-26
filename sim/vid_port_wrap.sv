// vid_port_wrap.sv — unit test top: vid_mem_port and ku5p_ddr4_bridge at one memory controller (tb_vid_port.cpp)
module vid_port_wrap (
  input  logic soc_clk, soc_rst, ui_clk, ui_rst, init_calib_complete,
  // guest memory
  input  logic ram_req, ram_wr, input logic [21:0] ram_line_addr, input logic [255:0] ram_wdata,
  output logic ram_ack, ram_cmd_ack, ram_rd_valid, output logic [255:0] ram_rdata,
  // video
  input  logic vm_go, input logic [18:0] vm_row, input logic [7:0] vm_be, input logic [63:0] vm_wd, output logic vm_room,
  input  logic vr_req, input logic [18:0] vr_row, output logic [63:0] vr_q, output logic vr_done,
  input  logic sc_go, sc_cur, input logic [17:0] sc_cur_line, sc_line, input logic [8:0] sc_beats, input logic sc_bank,
  output logic sc_wr, output logic [8:0] sc_a, output logic sc_cur_wr, output logic [127:0] sc_d,
  input  logic ov_go, input logic [17:0] ov_line, input logic [8:0] ov_beats, input logic ov_bank, output logic ov_wr,
  input  logic fw_v, input logic [18:0] fw_line, input logic [255:0] fw_d, output logic fw_rdy,
  input  logic fr_go, input logic [18:0] fr_line, input logic [7:0] fr_n, output logic fr_v, output logic [6:0] fr_i, output logic [255:0] fr_d, input logic fr_rdy,
  // the disk store (soc/net/ku5_store.sv), in the clock of the memory controller
  input  logic k_valid, k_wr, input logic [25:0] k_addr, input logic [255:0] k_data, output logic k_ready, kd_valid, output logic [255:0] kd_data,
  // the Voodoo (soc/voodoo/voodoo_mem.sv), too
  input  logic g_valid, g_wr, input logic [25:0] g_addr, input logic [255:0] g_data, input logic [31:0] g_be, output logic g_ready, gd_valid, output logic [255:0] gd_data,
  // controller
  output logic [28:0] app_addr, output logic [2:0] app_cmd, output logic app_en, output logic [255:0] app_wdf_data, output logic app_wdf_end,
  output logic [31:0] app_wdf_mask, output logic app_wdf_wren, input logic [255:0] app_rd_data, input logic app_rd_data_valid, app_rdy, app_wdf_rdy
);
  logic v_rst, vw_valid, vw_ready, vq_valid, vq_ready, vd_valid;
  logic [19:0] vw_addr, vq_addr;
  logic [255:0] vw_data, vd_data;
  logic [31:0] vw_be;
  ku5p_ddr4_bridge u_br (.*, .ram_pipe_en(1'b1));
  vid_mem_port #(.CLEAR(1'b0)) u_vp (.*, .clk(soc_clk), .rst(soc_rst), .ui_rst(v_rst));
endmodule
