// ============================================================================
// ku5_link.sv — everything the PC has from the host through one network cable: its disk (kept in the DDR4, ku5_store), keyboard and mouse
// (ku5_vhid), the console, and a report of its state. No processor, no software on this side; the protocol is in ku5_net.sv, the other end is
// tools/ku5_server.py. The picture is not sent: it comes out of the HDMI port.
//
// The disk can also come from the microSD card in the slot of the board, without any host: ku5_card.sv, between the network and the store.
//
// Clocks: gmii_clk (network), ui_clk (memory: the disk store) and soc_clk (the PC). Everything crosses with a level and its answer (the data stand
// still in between), or through cdc_fifo.
// ============================================================================
module ku5_link #(
  parameter logic [31:0] FPGA_IP = 32'h0A_0A_17_F6,
  parameter int          RETRY   = 4_000_000,
  parameter int          CD_AGAIN = 18,
  parameter int          QB      = 14,
  parameter int          SD_SLOW = 640, SD_PWR = 300_000, SD_OCR = 300_000_000, SD_DAT = 62_500_000, SD_POLL = 100_000_000, SD_CD = 4_000_000, CLAIM = 1_500_000_000, ALIVE = 1_000_000_000, AHEAD = 512,      // ku5_card
  parameter logic [33:0] TAKE = 34'd7_500_000_000
) (
  // ---- the PC (soc_clk) ----
  input  logic         soc_clk, soc_rst,
  output logic [27:0]  disk_sectors,
  input  logic         blk_rd_req, blk_wr_req, input logic [27:0] blk_lba,
  output logic         blk_buf_we, output logic [6:0] blk_buf_waddr, output logic [31:0] blk_buf_wdata,
  output logic [6:0]   blk_buf_raddr, input logic [31:0] blk_buf_rdata,
  output logic         blk_done, blk_err,                             // blk_err: with blk_done, the sector could not be read
  output logic         in_req,  output logic [191:0] in_d, input logic in_ack,        // an input packet, until in_ack (one clock)
  output logic         cd_on,                                         // CD-ROM drive (pc_atapi_cd.sv): the host has one; command and answer
  input  logic         cd_req,  input logic [120:0] cd_c, output logic cd_busy, cd_ans, output logic [59:0] cd_a,
  input  logic         con_we,  input  logic [7:0]   con_data,
  input  logic [223:0] pc_state,                                      // the last 28 bytes of the report

  // ---- the card in the slot (ku5_card.sv; levels and registers that stand still behind a toggle, from any clock) ----
  output logic         sd_clk, sd_cmd_o, sd_cmd_t, input logic sd_cmd_i, input logic [3:0] sd_dat_i, input logic sd_cd_n,
  input  logic         key_a, bm_tog, input logic [7:0] bm_d, input logic ct_tog, input logic [15:0] ct_d,
  output logic         hold, up, menu_on, refused, output logic [3:0] show, output logic [127:0] card_st,

  // ---- memory (ui_clk) ----
  input  logic         ui_clk, ui_rst, mem_ready,
  output logic         k_valid, k_wr, output logic [25:0] k_addr, output logic [255:0] k_data,
  input  logic         k_ready, kd_valid, input logic [255:0] kd_data,

  // ---- network (gmii_clk) ----
  input  logic         gmii_clk, gmii_rst,
  input  logic         gmii_rx_dv, gmii_rx_valid, gmii_rx_er, input logic [7:0] gmii_rxd,
  input  logic         gmii_tx_step, output logic gmii_tx_en, output logic [7:0] gmii_txd,

  output logic         link, busy,
  output logic [7:0]   n_ok, n_tx, n_again8, n_crc8, n_drop8
);
  // --------------------------------------------------------------------------
  // Network and disk store
  // --------------------------------------------------------------------------
  logic         rx_v, rx_rep, rx_pop, tx_full, tx_push, tx_we;
  logic [1:0]   rx_kind, tx_kind;  logic [27:0] rx_lba, tx_lba; logic [15:0] rx_seq, tx_seq; logic [31:0] rx_fl, tx_fl;
  logic [4:0]   rx_ln; logic [3:0] tx_ln; logic [255:0] rx_q, tx_d;
  logic         nin_req, nin_ack, st_req, con_v, con_pop; logic [1:0] st_ack; logic [191:0] nin_d; logic [479:0] st_d; logic [7:0] con_c;
  logic [15:0]  n_crc, n_full;
  logic         ncd_busy, ncd_ans, s_cd_on, k_cd_on; logic [15:0] ncd_med, b_med;
  logic         c_v, c_rep, c_pop, n_push, keep, w_bad, s_req, b_err; logic [1:0] c_kind; logic [27:0] c_lba; logic [15:0] c_seq; logic [31:0] c_fl; logic [255:0] c_q;            // packets as the store gets them
  ku5_net #(.FPGA_IP(FPGA_IP), .CD_AGAIN(CD_AGAIN)) u_net (
    .gmii_clk, .gmii_rst, .gmii_rx_dv, .gmii_rx_valid, .gmii_rx_er, .gmii_rxd, .gmii_tx_step, .gmii_tx_en, .gmii_txd,
    .ui_clk, .ui_rst, .rx_v, .rx_kind, .rx_rep, .rx_lba, .rx_seq, .rx_fl, .rx_pop, .rx_ln, .rx_q,
    .tx_full, .tx_push(n_push), .tx_kind, .tx_lba, .tx_seq, .tx_fl, .tx_we, .tx_ln, .tx_d,
    .in_req(nin_req), .in_d(nin_d), .in_ack_a(nin_ack), .st_req, .st_ack_a(st_ack), .st_d,
    .cd_req_a(cd_req), .cd_c, .cd_busy(ncd_busy), .cd_ans(ncd_ans), .cd_a, .cd_med(ncd_med), .con_v, .con_d(con_c), .con_pop,
    .link, .n_ok, .n_tx, .n_crc, .n_full);

  ku5_card #(.SLOW(SD_SLOW), .T_PWR(SD_PWR), .T_OCR(SD_OCR), .T_DAT(SD_DAT), .T_POLL(SD_POLL), .T_CD(SD_CD), .CLAIM(CLAIM), .ALIVE(ALIVE), .TAKE(TAKE), .AHEAD(AHEAD)) u_card (
    .clk(ui_clk), .rst(ui_rst), .sd_clk, .sd_cmd_o, .sd_cmd_t, .sd_cmd_i, .sd_dat_i, .sd_cd_n,
    .n_rx_v(rx_v), .n_rx_kind(rx_kind), .n_rx_rep(rx_rep), .n_rx_lba(rx_lba), .n_rx_seq(rx_seq), .n_rx_fl(rx_fl), .n_rx_pop(rx_pop), .n_rx_q(rx_q),
    .s_rx_v(c_v), .s_rx_kind(c_kind), .s_rx_rep(c_rep), .s_rx_lba(c_lba), .s_rx_seq(c_seq), .s_rx_fl(c_fl), .s_rx_pop(c_pop), .rx_ln, .s_rx_q(c_q),
    .s_tx_push(tx_push), .s_tx_kind(tx_kind), .s_tx_lba(tx_lba), .n_tx_push(n_push),
    .keep, .w_bad, .s_ready, .s_cd_on, .s_req, .s_q_tail(q_tail), .hold, .up, .menu_on, .refused, .show, .cd_on(k_cd_on), .pc_rst_a(soc_rst), .key_a, .bm_tog, .bm_d, .ct_tog, .ct_d, .st(card_st));

  logic         b_req, b_wr, b_ack, rb_we, s_ready; logic [27:0] b_lba, s_sectors; logic [3:0] rb_a, wb_a; logic [255:0] rb_d, wb_q;
  logic [31:0]  disk_id, n_rd, n_wr, n_miss, n_piece, n_drop, n_wait, n_again; logic [15:0] q_tail, q_head;
  ku5_store #(.RETRY(RETRY), .QB(QB)) u_store (
    .clk(ui_clk), .rst(ui_rst), .start(mem_ready), .keep, .w_bad, .req(s_req), .b_err,
    .b_req_a(b_req), .b_wr, .b_lba, .b_med, .b_ack, .rb_we, .rb_a, .rb_d, .wb_a, .wb_q,
    .rx_v(c_v), .rx_kind(c_kind), .rx_rep(c_rep), .rx_lba(c_lba), .rx_seq(c_seq), .rx_fl(c_fl), .rx_pop(c_pop), .rx_ln, .rx_q(c_q),
    .tx_full, .tx_push, .tx_kind, .tx_lba, .tx_seq, .tx_fl, .tx_we, .tx_ln, .tx_d,
    .k_valid, .k_wr, .k_addr, .k_data, .k_ready, .kd_valid, .kd_data,
    .ready(s_ready), .cd_on(s_cd_on), .sectors(s_sectors), .disk_id, .q_tail, .q_head, .busy, .n_rd, .n_wr, .n_miss, .n_piece, .n_drop, .n_wait, .n_again);
  assign n_again8 = n_again[7:0];
  assign n_crc8   = n_crc[7:0];
  assign n_drop8  = n_drop[7:0];

  // --------------------------------------------------------------------------
  // Sectors for the IDE controller: request with a level, 16 lines of 32 bytes in a buffer for each direction. A request the controller has given up
  // (reset, the other device selected) is finished without an answer, also when it asks for the same sector again in the meantime. Reading is withdrawn as soon
  // as the controller wants another sector (or this one of another disc): nobody may ever answer (a sector of the CD-ROM drive, and the cable is out), and the
  // disk must not wait for that. Not earlier: a driver that looks at the disk again and again while it waits for the CD would ask the host for this sector every
  // few microseconds, faster than the answers fit through the cable. B_QUIT: until no old answer can come any more.
  // --------------------------------------------------------------------------
  (* ram_style = "distributed" *) logic [255:0] rb [0:15];
  always_ff @(posedge ui_clk) if (rb_we) rb[rb_a] <= rb_d;
  for (genvar i = 0; i < 8; i++) begin : g_wb
    (* ram_style = "distributed" *) logic [31:0] wb [0:15];
    always_ff @(posedge soc_clk) if (bst == B_FILL && bn[2:0] == 3'(i)) wb[bn[6:3]] <= blk_buf_rdata;
    assign wb_q[32*i +: 32] = wb[wb_a];
  end
  typedef enum logic [2:0] { B_IDLE, B_FILL, B_WAIT, B_COPY, B_END, B_QUIT } bst_t;
  bst_t         bst;
  logic [7:0]   bn;
  logic         gone;                                // the controller has given this request up
  wire          same = !gone && blk_lba == b_lba && (b_wr ? blk_wr_req : blk_rd_req);
  logic         other;                               // it wants something else now
  (* ASYNC_REG = "TRUE" *) logic [1:0] med_s;        // the disc is another one
  (* ASYNC_REG = "TRUE" *) logic [2:0] back_s;
  wire  [255:0] rb_q = rb[bn[6:3]];
  assign blk_buf_raddr = bn[6:0];
  always_ff @(posedge soc_clk) begin
    blk_done <= 1'b0; blk_buf_we <= 1'b0; back_s <= {back_s[1:0], b_ack};
    blk_buf_waddr <= bn[6:0]; blk_buf_wdata <= rb_q[32*bn[2:0] +: 32];
    gone <= (bst != B_IDLE) && !same; med_s <= {med_s[0], b_med != ncd_med}; other <= blk_wr_req || (blk_rd_req && (blk_lba != b_lba || med_s[1]));
    case (bst)
      B_IDLE: begin
        bn <= '0; blk_err <= 1'b0;
        if (!back_s[2] && !blk_done && (blk_rd_req || blk_wr_req)) begin
          b_lba <= blk_lba; b_med <= ncd_med; b_wr <= !blk_rd_req; b_req <= blk_rd_req; bst <= blk_rd_req ? B_WAIT : B_FILL;
        end
      end
      B_FILL: begin bn <= bn + 8'd1; if (bn == 8'd127) begin b_req <= 1'b1; bst <= B_WAIT; end end
      B_WAIT: begin
        bn <= '0;
        if (back_s[2]) begin bst <= (b_wr || b_err) ? B_END : B_COPY; blk_done <= b_wr && same; blk_err <= b_err; end       // (b_err stands as long as b_ack)
        else if (gone && other && !b_wr) begin b_req <= 1'b0; bst <= B_QUIT; end
      end
      B_COPY: begin
        blk_buf_we <= same; bn <= bn + 8'd1;
        if (bn == 8'd127) bst <= B_END;
      end
      B_QUIT: begin bn <= bn + 8'd1; if (bn == 8'd15) bst <= B_IDLE; end
      default: begin                                 // (reading: the last word is written in this clock)
        blk_done <= !b_wr && b_req && same; b_req <= 1'b0;
        if (!b_req) bst <= B_IDLE;
      end
    endcase
    if (soc_rst) begin bst <= B_IDLE; b_req <= 1'b0; blk_done <= 1'b0; blk_err <= 1'b0; bn <= '0; blk_buf_we <= 1'b0; end
  end
  // the size of the disk (stands still for a long time)
  (* ASYNC_REG = "TRUE" *) logic [2:0] srdy_s;
  always_ff @(posedge soc_clk) begin srdy_s <= {srdy_s[1:0], s_ready}; if (srdy_s[2]) disk_sectors <= s_sectors; else disk_sectors <= 28'd4194304; end

  // --------------------------------------------------------------------------
  // CD-ROM drive: levels both ways, what they announce stands still
  // --------------------------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic [2:0] cbusy_s, cans_s, con_s;
  always_ff @(posedge soc_clk) begin cbusy_s <= {cbusy_s[1:0], ncd_busy}; cans_s <= {cans_s[1:0], ncd_ans}; con_s <= {con_s[1:0], k_cd_on}; end
  assign cd_busy = cbusy_s[2];
  assign cd_ans  = cans_s[2];
  assign cd_on   = con_s[2];

  // --------------------------------------------------------------------------
  // Input packets
  // --------------------------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic [2:0] nin_s;
  logic nin_done = 1'b0;                             // taken: the answer stands until the request is gone
  always_ff @(posedge soc_clk) begin
    nin_s <= {nin_s[1:0], nin_req};
    if (!nin_s[2]) nin_done <= 1'b0; else if (in_ack) nin_done <= 1'b1;
  end
  assign in_req  = nin_s[2] && !nin_done && !soc_rst;
  assign in_d    = nin_d;
  assign nin_ack = nin_done;

  // --------------------------------------------------------------------------
  // Console, state
  // --------------------------------------------------------------------------
  cdc_fifo #(.W(8), .LG(6)) u_con (.wclk(soc_clk), .wrst(1'b0), .push(con_we), .wd(con_data), .full(), .wa(),
                                   .rclk(gmii_clk), .rrst(gmii_rst), .pop(con_pop), .rv(con_v), .rd(con_c), .ra());

  // both sides put their part into a register when they are asked and hold it until the question is gone
  (* ASYNC_REG = "TRUE" *) logic [2:0] sq_soc, sq_ui;
  logic [223:0] sr_soc; logic [255:0] sr_ui;
  logic         sa_ui;
  always_ff @(posedge soc_clk) begin sq_soc <= {sq_soc[1:0], st_req}; if (sq_soc[1] && !sq_soc[2]) sr_soc <= pc_state; end
  always_ff @(posedge ui_clk)  begin
    sq_ui <= {sq_ui[1:0], st_req}; sa_ui <= sq_ui[2];
    if (sq_ui[1] && !sq_ui[2]) sr_ui <= {n_wait, n_again[15:0], n_drop[15:0], n_piece, n_miss, n_wr, n_rd, disk_id, q_head, q_tail};
  end
  assign st_ack = {sq_soc[2], sa_ui};
  assign st_d   = {sr_soc, sr_ui};                   // (the lowest byte first: 32 bytes of the disk, 28 bytes of the PC)
endmodule
