// atapi_wrap.sv — unit test top (tb_atapi.cpp): the disk controller with the CD-ROM drive at the link to the host (ku5_link, DDR4 bridge). Beside it the
// controller as it was before the drive (pc_ata_ide_ref, from the git history): it gets the same accesses and the same sectors, and the disk has to be
// the same in every clock. While the drive is selected the old one sees an access in the clock in which the new one takes it.
module atapi_wrap #(parameter int RETRY = 25000, parameter int CD_AGAIN = 13) (
  input  logic soc_clk, soc_rst, ui_clk, ui_rst, init_calib_complete, gmii_clk, gmii_rst,
  // the PC
  input  logic io_req, io_wr, input logic [15:0] io_port, input logic [1:0] io_width, input logic [31:0] io_wdata, output logic io_ack, output logic [31:0] io_rdata, output logic irq,
  input  logic pic_wr, pic_slave, pic_a0, input logic [7:0] pic_d, input logic pic_ack, output logic pic_int, output logic [7:0] pic_vec,          // interrupt controllers
  output logic [31:0] pic_st,                                         // requests and those in service of the first one, of the second one
  // network
  input  logic gmii_rx_dv, gmii_rx_valid, gmii_rx_er, input logic [7:0] gmii_rxd, input logic gmii_tx_step, output logic gmii_tx_en, output logic [7:0] gmii_txd,
  // memory controller
  output logic [28:0] app_addr, output logic [2:0] app_cmd, output logic app_en, output logic [255:0] app_wdf_data, output logic app_wdf_end,
  output logic [31:0] app_wdf_mask, output logic app_wdf_wren, input logic [255:0] app_rd_data, input logic app_rd_data_valid, app_rdy, app_wdf_rdy,
  // for the test
  input  logic cmp_on, output logic [31:0] n_diff, output logic [7:0] diff,
  output logic cd_on, output logic [3:0] cd_st, output logic cd_sel, cd_irq, early, output logic [15:0] q_tail, q_head, output logic [31:0] n_drop, n_miss, n_kept
);
  logic [27:0] disk_sectors, blk_lba; logic blk_rd_req, blk_wr_req, blk_buf_we, blk_done; logic [6:0] blk_buf_waddr, blk_buf_raddr; logic [31:0] blk_buf_wdata, blk_buf_rdata;
  logic cd_req, cd_busy, cd_ans, irq_new; logic [120:0] cd_c; logic [59:0] cd_a;
  pc_ata_ide u_new (.clk(soc_clk), .rst(soc_rst), .blk_err(1'b0), .*);

  pic u_pic (.clk(soc_clk), .rst_n(!soc_rst), .io_address(pic_a0), .io_read(1'b0), .io_readdata(), .io_write(pic_wr), .io_writedata(pic_d), .io_master_cs(!pic_slave), .io_slave_cs(pic_slave),
             .interrupt_input({1'b0, irq, 14'd0}), .irq14_drop(irq_new), .interrupt_do(pic_int), .interrupt_vector(pic_vec), .interrupt_done(pic_ack));

  assign pic_st = {u_pic.pic_mas.irr, u_pic.pic_mas.isr, u_pic.pic_sla.irr, u_pic.pic_sla.isr};

  logic k_valid, k_wr, k_ready, kd_valid; logic [25:0] k_addr; logic [255:0] k_data, kd_data;
  logic v_rst, vw_ready, vq_ready, vd_valid; logic [255:0] vd_data, ram_rdata; logic ram_ack, ram_cmd_ack, ram_rd_valid;
  logic [7:0] n_ok, n_tx, n_again8, n_crc8, n_drop8; logic in_req, link, busy; logic [191:0] in_d;
  // (the slot for a card is empty: the reader gives up after some microseconds here, and looks again now and then)
  ku5_link #(.RETRY(RETRY), .CD_AGAIN(CD_AGAIN), .SD_SLOW(20), .SD_PWR(200), .SD_POLL(200000)) u_link (.*, .mem_ready(init_calib_complete), .in_ack(1'b0), .con_we(1'b0), .con_data(8'd0), .pc_state(224'd0), .blk_err(),
    .sd_clk(), .sd_cmd_o(), .sd_cmd_t(), .sd_cmd_i(1'b1), .sd_dat_i(4'hF), .sd_cd_n(1'b1), .key_a(1'b0), .bm_tog(1'b0), .bm_d(8'd0), .ct_tog(1'b0), .ct_d(16'd0), .hold(), .up(), .menu_on(), .refused(), .show(), .card_st());
  ku5p_ddr4_bridge u_br (.*, .g_valid(1'b0), .g_wr(1'b0), .g_addr(26'd0), .g_data(256'd0), .g_be(32'd0), .g_ready(), .gd_valid(), .gd_data(), .ram_pipe_en(1'b1), .ram_req(1'b0), .ram_wr(1'b0), .ram_line_addr(22'd0), .ram_wdata(256'd0),
                         .vw_valid(1'b0), .vw_addr(20'd0), .vw_data(256'd0), .vw_be(32'd0), .vq_valid(1'b0), .vq_addr(20'd0));
  assign cd_st = u_new.u_cd.st;  assign cd_sel = u_new.cd_sel;
  assign q_tail = u_link.u_store.q_tail;  assign q_head = u_link.u_store.q_head;  assign n_drop = u_link.u_store.n_drop;  assign n_miss = u_link.u_store.n_miss;

  // the interrupt of the drive rises with the end of BSY, never before
  logic cd_irq_q = 1'b0; initial early = 1'b0;
  always @(posedge soc_clk) begin cd_irq_q <= cd_irq; if (cd_irq && !cd_irq_q && u_new.u_cd.busy) early <= 1'b1; end

  // requests the controller has given up and asked for again while the first one was still on its way
  logic again = 1'b0; wire again_c = u_link.gone && u_link.bst != u_link.B_IDLE && (u_link.b_wr ? blk_wr_req : blk_rd_req) && blk_lba == u_link.b_lba; initial n_kept = 0;
  always @(posedge soc_clk) begin again <= again_c; if (again_c && !again) n_kept <= n_kept + 1; end

  // --------------------------------------------------------------------------
  // The disk as it was
  // --------------------------------------------------------------------------
  logic r_ack, r_irq, r_new, r_rd, r_wr; logic [31:0] r_rdata, r_buf; logic [27:0] r_lba;
  wire  mine = !u_new.cd_go;                         // the sector that comes is for the disk
  pc_ata_ide_ref u_ref (.clk(soc_clk), .rst(soc_rst), .disk_sectors, .io_req(u_new.cd_sel ? u_new.cpu_fire : io_req), .io_wr, .io_port, .io_width, .io_wdata,
    .io_ack(r_ack), .io_rdata(r_rdata), .irq(r_irq), .irq_new(r_new), .blk_rd_req(r_rd), .blk_wr_req(r_wr), .blk_lba(r_lba), .blk_buf_we(blk_buf_we && mine), .blk_buf_waddr, .blk_buf_wdata,
    .blk_buf_raddr, .blk_buf_rdata(r_buf), .blk_done(blk_done && mine), .blk_err(1'b0));
  wire [109:0] s_new = {u_new.st_q, u_new.reg_features, u_new.reg_error, u_new.reg_sec_cnt, u_new.reg_sec_num, u_new.reg_cyl_lo, u_new.reg_cyl_hi, u_new.reg_dev_head, u_new.reg_dev_ctrl,
                        u_new.st_bsy, u_new.st_drdy, u_new.st_drq, u_new.st_err, u_new.irq_q, u_new.irq_rearm_q, u_new.rem_secs_q, u_new.mult_cur_q, u_new.is_multi_q, u_new.mult_rem_q, u_new.div_busy_q, u_new.div_cnt_q, 5'd0};
  wire [109:0] s_ref = {u_ref.st_q, u_ref.reg_features, u_ref.reg_error, u_ref.reg_sec_cnt, u_ref.reg_sec_num, u_ref.reg_cyl_lo, u_ref.reg_cyl_hi, u_ref.reg_dev_head, u_ref.reg_dev_ctrl,
                        u_ref.st_bsy, u_ref.st_drdy, u_ref.st_drq, u_ref.st_err, u_ref.irq_q, u_ref.irq_rearm_q, u_ref.rem_secs_q, u_ref.mult_cur_q, u_ref.is_multi_q, u_ref.mult_rem_q, u_ref.div_busy_q, u_ref.div_cnt_q, 5'd0};
  wire  alone = !u_new.cd_sel && !(u_new.slave_sel && cd_on);        // the disk (or nobody) is selected: the PC sees the same, too
  logic alone_q = 1'b0; always @(posedge soc_clk) alone_q <= alone;  // (irq_new comes once more when the drive is left with its interrupt up)
  initial begin n_diff = 0; diff = 0; end
  always @(posedge soc_clk) if (!soc_rst && cmp_on) begin
    logic [7:0] x;
    x = {alone && alone_q && irq_new != r_new, u_new.wr_req_q && blk_buf_rdata != r_buf, (u_new.st_q == u_new.IDE_RD_DATA || u_new.st_q == u_new.IDE_WR_DATA || u_new.st_q == u_new.IDE_IDENT_RD) && u_new.buf_byte_q != u_ref.buf_byte_q, {r_rd, r_wr, r_lba} != {u_new.rd_req_q, u_new.wr_req_q, u_new.cur_lba_q},
         s_new != s_ref, alone && irq != r_irq, alone && u_new.acc_q && !u_new.acc_wr_q && io_rdata != r_rdata, alone && io_ack != r_ack};
    if (x != 0) begin
      n_diff <= n_diff + 1; diff <= diff | x;
      if (n_diff < 4) $display("  the disk is different (%b) at %0t: port %h, write %b, %h instead of %h; states %0d and %0d", x, $time, io_port, io_wr, io_rdata, r_rdata, u_new.st_q, u_ref.st_q);
    end
  end
endmodule
