// card_wrap.sv — unit test top: ku5_link with the microSD card's lines, and ku5p_ddr4_bridge at one memory controller (tb_card.cpp). The times of the card and of
// the claim are shorter than on the board; SLOW is a parameter: 640 as on the board, less for the long random runs.
module card_wrap #(parameter int RETRY = 25000, parameter int QB = 9, parameter int SLOW = 40, parameter int CLAIM = 1_000_000, parameter int AHEAD = 64) (
  input  logic soc_clk, soc_rst, ui_clk, ui_rst, init_calib_complete, gmii_clk, gmii_rst,
  output logic v_keep, output logic [27:0] disk_sectors,
  input  logic blk_rd_req, blk_wr_req, input logic [27:0] blk_lba, output logic blk_buf_we, output logic [6:0] blk_buf_waddr, output logic [31:0] blk_buf_wdata,
  output logic [6:0] blk_buf_raddr, input logic [31:0] blk_buf_rdata, output logic blk_done, blk_err,
  output logic in_req, output logic [191:0] in_d, input logic in_ack,
  output logic cd_on,
  input  logic gmii_rx_dv, input logic [7:0] gmii_rxd, output logic gmii_tx_en, output logic [7:0] gmii_txd,
  output logic link, busy,
  output logic sd_clk, sd_cmd_o, sd_cmd_t, input logic sd_cmd_i, input logic [3:0] sd_dat_i, input logic sd_cd_n,
  input  logic key_a, bm_tog, input logic [7:0] bm_d, input logic ct_tog, input logic [15:0] ct_d,
  output logic hold, up, menu_on, refused, output logic [3:0] show, output logic [127:0] card_st,
  input  logic ram_req, ram_wr, input logic [21:0] ram_line_addr, input logic [255:0] ram_wdata, output logic ram_ack, ram_cmd_ack, ram_rd_valid, output logic [255:0] ram_rdata,
  output logic [28:0] app_addr, output logic [2:0] app_cmd, output logic app_en, output logic [255:0] app_wdf_data, output logic app_wdf_end,
  output logic [31:0] app_wdf_mask, output logic app_wdf_wren, input logic [255:0] app_rd_data, input logic app_rd_data_valid, app_rdy, app_wdf_rdy,
  output logic [31:0] n_wr, n_miss, n_piece, output logic [15:0] q_len,
  // for the test of the places: the place of a sector, and a count of places taken from sectors of the disk while the card is in use (must stay 0)
  input  logic [27:0] t_lba, output logic [14:0] t_place, output logic [31:0] v_lost, v_cd, v_dup, v_near, output logic [9:0] v_a, output logic [31:0] v_again
);
  initial v_again = '0;
  always @(posedge ui_clk) if (u_link.u_card.page && u_link.u_card.dn_q && u_link.u_card.pos[6:1] > 2) v_again <= v_again + 1;            // KBs read again although their 64 KB are complete
  assign v_a = {u_link.u_card.pv, 5'(u_link.u_store.st), 3'(u_link.u_card.a)};
  logic k_valid, k_wr, k_ready, kd_valid; logic [25:0] k_addr; logic [255:0] k_data, kd_data;
  logic v_rst, vw_ready, vq_ready, vd_valid; logic [255:0] vd_data;
  logic [7:0] n_ok, n_tx, n_again8, n_crc8, n_drop8; logic cd_busy, cd_ans; logic [59:0] cd_a;
  ku5_link #(.RETRY(RETRY), .QB(QB), .SD_SLOW(SLOW), .SD_PWR(130 * SLOW), .SD_OCR(4_000_000), .SD_DAT(1_500_000), .SD_POLL(30_000), .SD_CD(500), .CLAIM(CLAIM), .TAKE(34'd2_500_000), .ALIVE(300_000), .AHEAD(AHEAD)) u_link (.*, .mem_ready(init_calib_complete),
    .gmii_rx_valid(1'b1), .gmii_rx_er(1'b0), .gmii_tx_step(1'b1), .cd_req(1'b0), .cd_c('0), .con_we(1'b0), .con_data(8'd0), .pc_state('0));
  ku5p_ddr4_bridge u_br (.*, .g_valid(1'b0), .g_wr(1'b0), .g_addr(26'd0), .g_data(256'd0), .g_be(32'd0), .g_ready(), .gd_valid(), .gd_data(), .ram_pipe_en(1'b1), .vw_valid(1'b0), .vw_addr(20'd0), .vw_data(256'd0), .vw_be(32'd0), .vq_valid(1'b0), .vq_addr(20'd0));
  assign n_wr = u_link.u_store.n_wr;
  assign v_keep = u_link.u_store.keep;
  assign n_miss = u_link.u_store.n_miss;
  assign n_piece = u_link.u_store.n_piece;
  assign q_len = u_link.u_store.q_head - u_link.u_store.q_tail;
  assign t_place = {u_link.u_store.mod7(t_lba[27:19]), t_lba[18:7]};
  initial {v_lost, v_cd, v_dup, v_near} = '0;
  always @(posedge ui_clk) if (!ui_rst) begin
    if (u_link.u_store.st == u_link.u_store.S_DO && u_link.u_store.keep) begin
      if (u_link.u_store.e_used && !u_link.u_store.e_same) v_lost <= v_lost + 1;
      if (u_link.u_store.c_lba[27] && u_link.u_store.job == u_link.u_store.J_PIECE) v_cd <= v_cd + 1;
    end
    if (u_link.u_card.want_v && u_link.u_card.dup && u_link.u_card.chk == 0) v_dup <= v_dup + 1;
    if (u_link.u_card.want_v && u_link.u_card.near && u_link.u_card.chk == 1) v_near <= v_near + 1;
  end
endmodule
