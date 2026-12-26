// link_wrap.sv — unit test top: ku5_link and ku5p_ddr4_bridge at one memory controller (tb_link.cpp)
module link_wrap #(parameter int RETRY = 25000, parameter int QB = 9) (
  input  logic soc_clk, soc_rst, ui_clk, ui_rst, init_calib_complete, gmii_clk, gmii_rst,
  output logic [27:0] disk_sectors,
  input  logic blk_rd_req, blk_wr_req, input logic [27:0] blk_lba, output logic blk_buf_we, output logic [6:0] blk_buf_waddr, output logic [31:0] blk_buf_wdata,
  output logic [6:0] blk_buf_raddr, input logic [31:0] blk_buf_rdata, output logic blk_done,
  output logic in_req, output logic [191:0] in_d, input logic in_ack,
  output logic cd_on, input logic cd_req, input logic [120:0] cd_c, output logic cd_busy, cd_ans, output logic [59:0] cd_a,
  input  logic con_we, input logic [7:0] con_data, input logic [223:0] pc_state,
  input  logic gmii_rx_dv, gmii_rx_valid, gmii_rx_er, input logic [7:0] gmii_rxd, input logic gmii_tx_step, output logic gmii_tx_en, output logic [7:0] gmii_txd,
  output logic link, busy,
  // guest memory (keeps the bridge busy)
  input  logic ram_req, ram_wr, input logic [21:0] ram_line_addr, input logic [255:0] ram_wdata, output logic ram_ack, ram_cmd_ack, ram_rd_valid, output logic [255:0] ram_rdata,
  // controller
  output logic [28:0] app_addr, output logic [2:0] app_cmd, output logic app_en, output logic [255:0] app_wdf_data, output logic app_wdf_end,
  output logic [31:0] app_wdf_mask, output logic app_wdf_wren, input logic [255:0] app_rd_data, input logic app_rd_data_valid, app_rdy, app_wdf_rdy,
  output logic [15:0] q_tail, q_head, output logic [31:0] n_drop, n_again, n_piece, n_miss,
  // how often the rare cases were met: waits for the queue before a place is taken, places taken again, old pieces, full queue, answers for writes that are to be sent again,
  // pieces of which one sector was here, ring of packets full
  output logic [31:0] v_block, v_taken, v_old, v_full, v_ahead, v_half, v_ring
);
  logic k_valid, k_wr, k_ready, kd_valid; logic [25:0] k_addr; logic [255:0] k_data, kd_data;
  logic v_rst, vw_ready, vq_ready, vd_valid; logic [255:0] vd_data;
  logic [7:0] n_ok, n_tx, n_again8, n_crc8, n_drop8;
  // (an empty slot: the reader gives up after some microseconds here, and looks again now and then)
  ku5_link #(.RETRY(RETRY), .QB(QB), .SD_SLOW(20), .SD_PWR(200), .SD_POLL(200000)) u_link (.*, .mem_ready(init_calib_complete), .blk_err(), .sd_clk(), .sd_cmd_o(), .sd_cmd_t(), .sd_cmd_i(1'b1), .sd_dat_i(4'hF), .sd_cd_n(1'b1),
    .key_a(1'b0), .bm_tog(1'b0), .bm_d(8'd0), .ct_tog(1'b0), .ct_d(16'd0), .hold(), .up(), .menu_on(), .refused(), .show(), .card_st());
  ku5p_ddr4_bridge u_br (.*, .g_valid(1'b0), .g_wr(1'b0), .g_addr(26'd0), .g_data(256'd0), .g_be(32'd0), .g_ready(), .gd_valid(), .gd_data(), .ram_pipe_en(1'b1), .vw_valid(1'b0), .vw_addr(20'd0), .vw_data(256'd0), .vw_be(32'd0), .vq_valid(1'b0), .vq_addr(20'd0));
  assign q_tail = u_link.u_store.q_tail;
  assign q_head = u_link.u_store.q_head;
  assign n_drop = u_link.u_store.n_drop;
  assign n_again = u_link.u_store.n_again;
  assign n_piece = u_link.u_store.n_piece;
  assign n_miss = u_link.u_store.n_miss;
  assign v_ring = 32'(u_link.u_net.n_full);
  initial {v_block, v_taken, v_old, v_full, v_ahead, v_half} = '0;
  always @(posedge ui_clk) if (!ui_rst) begin
    if (u_link.u_store.st == u_link.u_store.S_DO) begin
      if (u_link.u_store.e_used && !u_link.u_store.e_same) begin
        if (!u_link.u_store.dq_none) v_block <= v_block + 1;
        else if (u_link.u_store.job == u_link.u_store.J_PIECE ? (u_link.u_store.rx_rep && !u_link.u_store.e_old) : u_link.u_store.b_wr) v_taken <= v_taken + 1;
      end
      if (u_link.u_store.job == u_link.u_store.J_PIECE && u_link.u_store.e_old) v_old <= v_old + 1;
      if (u_link.u_store.job == u_link.u_store.J_PIECE && u_link.u_store.e_same && (u_link.u_store.e_h0 ^ u_link.u_store.e_h1)) v_half <= v_half + 1;
      if (u_link.u_store.job == u_link.u_store.J_IDE && u_link.u_store.b_wr && u_link.u_store.dq_n[9]) v_full <= v_full + 1;
    end
    if (u_link.u_store.st == u_link.u_store.S_RX && u_link.u_store.rx_kind == 1 && u_link.u_store.have && u_link.u_store.id_ok && u_link.u_store.d_tail != 0 && u_link.u_store.d_tail <= u_link.u_store.dq_n && u_link.u_store.d_tail > u_link.u_store.dq_air) v_ahead <= v_ahead + 1;
  end
endmodule
