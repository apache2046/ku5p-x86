// ============================================================================
// ku5_card.sv — the disk of the PC from the microSD card in the slot (ui_clk). It stands between the network (ku5_net) and the disk store (ku5_store) and does for the
// store what the host program does: it answers the sector that is wanted first, reads on behind it, and fills the memory with the rest of the disk when nothing else is
// to do. The card is only read (sd_reader.sv); what the guest writes stays in the DDR4 and is gone when the power goes.
//
//   Card       made by tools/mkcard.py. Sector 0: a boot sector, sector 1: the header, up to menu_len - 1: a small program that shows the list of disks; then the disks.
//              Header, words of 32 bits, little-endian: 0, 1 "KU5CARD1"  2 [15:0] version 1, [31:16] number of disks (1 .. 16)  3 [7:0] disk that starts by itself,
//              [15:8] seconds the menu waits (0: no menu), [16] do not wait for a host  4 serial number  5 menu_len  8 + 7n .. 14 + 7n: disk n: name (16 bytes), first
//              sector, sectors, 0  127: makes the sum of all words 0. A disk has an even number of sectors, 1792 MB at most (see keep in ku5_store.sv).
//   Source     A host that has a disk wins as long as no person has chosen (a key in the menu, JTAG): while the menu is there, and when a disk of the card has started by
//              itself, for TAKE clocks from the beginning (the network needs about 13 s after the FPGA has been loaded, the menu does not wait that long). Then the PC is
//              reset. Later the card keeps the PC. Without a menu the card waits CLAIM clocks for the host. Packets of a host for its own disk are dropped while the card
//              is in use; keyboard, mouse, console, CD-ROM drive go on.
//   Menu       The first sectors of the card are a disk, too: the PC starts from it and runs the program there. It says which disk it wants (pick, port EAh of the PC,
//              which exists only as long as the menu is the disk), the PC is reset (hold) and starts from that disk. To the menu again: reset key of the board.
//   Card out   The PC goes on with the sectors it has, for others it waits. Only the same card (identification, serial number) is taken again.
//   Bad sector After TRIES errors in a row the PC gets an error for a sector it wants; what is only read ahead is left out.
// ============================================================================
module ku5_card #(
  parameter int SLOW = 640, T_PWR = 300_000, T_OCR = 300_000_000, T_DAT = 62_500_000, T_POLL = 100_000_000, T_CD = 4_000_000,             // sd_reader
  parameter int CLAIM = 1_500_000_000,               // 6 s
  parameter int ALIVE = 1_000_000_000,               // 4 s without a word from the host: it is gone
  parameter logic [33:0] TAKE = 34'd7_500_000_000,   // 30 s: so long a host can take over from a disk that has started by itself
  parameter int AHEAD = 512,                         // KB read behind a sector that was wanted
  parameter int TRIES = 12
) (
  input  logic         clk, rst,
  output logic         sd_clk, sd_cmd_o, sd_cmd_t, input logic sd_cmd_i, input logic [3:0] sd_dat_i, input logic sd_cd_n,

  // ---- packets of the host, and what of them goes to the store ----
  input  logic         n_rx_v, input logic [1:0] n_rx_kind, input logic n_rx_rep, input logic [27:0] n_rx_lba, input logic [15:0] n_rx_seq, input logic [31:0] n_rx_fl,
  output logic         n_rx_pop, input logic [255:0] n_rx_q,
  output logic         s_rx_v, output logic [1:0] s_rx_kind, output logic s_rx_rep, output logic [27:0] s_rx_lba, output logic [15:0] s_rx_seq, output logic [31:0] s_rx_fl,
  input  logic         s_rx_pop, input logic [4:0] rx_ln, output logic [255:0] s_rx_q,
  // ---- packets of the store: the sectors it wants from the card do not go to the host ----
  input  logic         s_tx_push, input logic [1:0] s_tx_kind, input logic [27:0] s_tx_lba, output logic n_tx_push,

  // ---- the store ----
  output logic         keep, w_bad, input logic s_ready, s_cd_on, s_req, input logic [15:0] s_q_tail,

  // ---- the PC ----
  output logic         hold,                         // it has to be in reset: the disk is being chosen or changed
  output logic         up,                           // the card is its disk
  output logic         menu_on, refused, output logic [3:0] show,                                   // the menu is its disk; the last choice was no good; the disk that is marked
  output logic         cd_on,                        // there is a CD-ROM drive
  input  logic         pc_rst_a, key_a,              // levels: the PC is in reset; the key for the menu is pressed
  input  logic         bm_tog, input logic [7:0] bm_d,                                              // what the menu says: Axh start disk x, 0xh disk x is marked, C0h somebody has pressed a key
  input  logic         ct_tog, input logic [15:0] ct_d,                                             // JTAG: [3:0] disk [4] start it [5] the menu again [6] no disks of a host [7] no card
                                                                                                    //   [8] 25 MHz at most [9] sampling time [13:10] this one
  output logic [127:0] st
);
  localparam logic [31:0] MAXS = 32'd3_670_016;      // 1792 MB
  localparam logic [4:0]  MENU = 5'd16;
  typedef enum logic [1:0] { NONE, NET, CARD } src_t;
  src_t         src;
  logic         used;                                // the card's disk has been chosen or read
  logic         person, young; logic [33:0] t_tk;    // somebody has chosen: no host can take over; TAKE is not over
  logic [4:0]   sel;
  assign keep = (src == CARD);
  assign menu_on = (src == CARD) && (sel == MENU) && !stop_pc;

  (* ASYNC_REG = "TRUE" *) logic [2:0] bm_s, ct_s, pr_s, ky_s;
  logic         bm_new, ct_new; logic [15:0] ct;
  always_ff @(posedge clk) begin
    bm_s <= {bm_s[1:0], bm_tog}; ct_s <= {ct_s[1:0], ct_tog}; pr_s <= {pr_s[1:0], pc_rst_a}; ky_s <= {ky_s[1:0], key_a}; bm_new <= bm_s[2] ^ bm_s[1]; ct_new <= ct_s[2] ^ ct_s[1]; if (ct_s[2] ^ ct_s[1]) ct <= ct_d;
    if (rst) begin bm_new <= 1'b0; ct_new <= 1'b0; ct <= '0; end
  end

  // --------------------------------------------------------------------------
  // The card
  // --------------------------------------------------------------------------
  logic         r_idle, r_go, r_stop, r_room, w_v, s_ok, r_fail, r_ready, r_tried, r_hs, r_hc; logic [6:0] w_a; logic [31:0] w_d, r_sec, r_cid; logic [1:0] r_way; logic [7:0] r_why; logic [15:0] r_err;
  sd_reader #(.SLOW(SLOW), .T_PWR(T_PWR), .T_OCR(T_OCR), .T_DAT(T_DAT), .T_POLL(T_POLL), .T_CD(T_CD)) u_sd_reader (
    .clk, .rst, .en(src != NET && !ct[7]), .sd_clk, .sd_cmd_o, .sd_cmd_t, .sd_cmd_i, .sd_dat_i, .sd_cd_n, .idle(r_idle), .go(r_go), .sec(r_sec), .stop(r_stop), .room(r_room), .w_v, .w_a, .w_d, .s_ok, .fail(r_fail),
    .only25(ct[8]), .tap_v(ct[9]), .tap_n(ct[13:10]), .ready(r_ready), .tried(r_tried), .hs(r_hs), .hc(r_hc), .cid(r_cid), .way(r_way), .why(r_why), .n_err(r_err));

  // --------------------------------------------------------------------------
  // The header, read as it comes: entry [tsel] is what counts
  // --------------------------------------------------------------------------
  logic         h_on, h_ok, m1, m2, m3, e_ok, first;             // first: the card itself says which disk
  logic [4:0]   tsel, h_n; logic [31:0] h_sum, h_ser, h_len, e_a, e_n; logic [32:0] e_e; logic h_now;
  logic [2:0]   ew; logic [4:0] en;
  always_ff @(posedge clk) begin
    if (w_v && h_on) begin
      h_sum <= (w_a == 7'd0) ? w_d : h_sum + w_d;
      case (w_a)
        7'd0: m1 <= (w_d == "C5UK");
        7'd1: m2 <= (w_d == "1DRA");
        7'd2: begin m3 <= (w_d[15:0] == 16'd1) && (w_d[31:16] != 16'd0) && (w_d[31:16] <= 16'd16); h_n <= w_d[20:16]; end
        7'd3: h_now <= w_d[16];                      // (the disk that starts: below)
        7'd4: h_ser <= w_d;
        7'd5: h_len <= w_d;
        default: ;
      endcase
      if (w_a == 7'd7) begin ew <= '0; en <= '0; end
      else begin
        if (ew == 3'd6) begin ew <= '0; en <= en + 5'd1; end else ew <= ew + 3'd1;
        if (en == tsel && w_a > 7'd7) begin if (ew == 3'd4) e_a <= w_d; if (ew == 3'd5) e_n <= w_d; end
      end
    end
    e_e  <= {1'b0, e_a} + {1'b0, e_n};
    h_ok <= m1 && m2 && m3 && (h_sum == 32'd0) && !h_len[0] && (h_len >= 32'd2) && (h_len <= MAXS);
    e_ok <= (tsel < h_n) && !e_n[0] && (e_n != 32'd0) && (e_n <= MAXS) && (e_a >= h_len) && !e_e[32];
  end

  // --------------------------------------------------------------------------
  // Two pages of 1 KB between the card and the store
  // --------------------------------------------------------------------------
  logic [1:0]   pv;                                  // the page is full
  logic         wp, rp; logic [26:0] p_lba [0:1];
  logic [27:0]  pos;                                 // sector of the disk that comes now
  logic [4:0]   ln_q; logic [255:0] pq;
  for (genvar i = 0; i < 8; i++) begin : g_page
    (* ram_style = "distributed" *) logic [31:0] mem [0:63];
    always_ff @(posedge clk) begin if (w_v && w_a[2:0] == 3'(i)) mem[{wp, pos[0], w_a[6:3]}] <= w_d; pq[32*i +: 32] <= mem[{rp, ln_q}]; end
  end
  always_ff @(posedge clk) ln_q <= rx_ln;
  assign r_room = !pos[0] || !pv[!wp];
  assign s_rx_q = (a == A_PIECE) ? pq : n_rx_q;

  // --------------------------------------------------------------------------
  // One packet after the other for the store: of the host, or from here
  // --------------------------------------------------------------------------
  typedef enum logic [2:0] { A_IDLE, A_LOOK, A_NET, A_PIECE, A_INFO } a_t;
  a_t           a;
  logic         n_zero, inf_v, net_cd, take;         // the host has no disk; a disk has to be announced; the host has a CD-ROM drive; the host takes over
  logic [27:0]  len; logic [31:0] id;
  logic [30:0]  t_al;
  assign s_rx_v = (a == A_NET) || (a == A_PIECE) || (a == A_INFO);
  assign cd_on  = (src == CARD) ? net_cd : s_cd_on;
  wire          mine = (s_tx_kind == 2'd0) && !s_tx_lba[27] && keep;
  assign n_tx_push = s_tx_push && !mine;
  wire          may_take = !ct[6] && !pick && (src == NONE || (src == CARD && (ct[7] || (!person && (!used || young)))));

  always_ff @(posedge clk) begin
    n_rx_pop <= 1'b0; take <= 1'b0; n_zero <= (n_rx_lba == 28'd0);
    if (t_al != 31'd0) t_al <= t_al - 31'd1; else if (pr_s[2] || src != CARD) net_cd <= 1'b0;                      // (a drive does not vanish while the PC runs)
    case (a)
      A_IDLE:
        if (n_rx_v && !n_rx_pop) a <= A_LOOK;
        else if (src == CARD && inf_v) begin a <= A_INFO; s_rx_kind <= 2'd2; s_rx_rep <= 1'b0; s_rx_lba <= len; s_rx_seq <= '0; s_rx_fl <= id; end
        else if (src == CARD && pv[rp]) begin a <= A_PIECE; s_rx_kind <= 2'd0; s_rx_rep <= 1'b1; s_rx_lba <= {p_lba[rp], 1'b0}; s_rx_seq <= '0; s_rx_fl <= {id[15:0], s_q_tail}; end
      A_LOOK: begin
        s_rx_kind <= n_rx_kind; s_rx_rep <= n_rx_rep; s_rx_lba <= n_rx_lba; s_rx_seq <= n_rx_seq; s_rx_fl <= n_rx_fl; a <= A_NET;
        if (n_rx_kind == 2'd2) begin
          net_cd <= n_rx_rep; t_al <= 31'(ALIVE);
          if (!n_zero && may_take) take <= 1'b1;
          else if (n_zero || src != NET) begin n_rx_pop <= 1'b1; a <= A_IDLE; end          // (a host without a disk; or not now)
        end else if (src == CARD && (n_rx_kind == 2'd1 || (n_rx_kind == 2'd0 && !n_rx_lba[27]))) begin n_rx_pop <= 1'b1; a <= A_IDLE; end
      end
      A_NET:   if (s_rx_pop) begin n_rx_pop <= 1'b1; a <= A_IDLE; end
      default: if (s_rx_pop) a <= A_IDLE;            // (the page is free, or the disk announced: below)
    endcase
    if (rst) begin a <= A_IDLE; net_cd <= 1'b0; t_al <= '0; end
  end

  // --------------------------------------------------------------------------
  // Which 64 KB of the disk are complete in the memory: a bit for each. They are not read again, neither in the background nor behind a wanted sector
  // --------------------------------------------------------------------------
  (* ram_style = "block" *) logic done [0:32767];
  logic         dn_we, dn_d, dn_q, dn_q0, clean; logic [14:0] dn_wa, dn_ra; logic [15:0] dn_clr;                     // clean: these 64 KB came from their first sector on
  always_ff @(posedge clk) begin if (dn_we) done[dn_wa] <= dn_d; dn_q0 <= done[dn_ra]; dn_q <= dn_q0; end

  // --------------------------------------------------------------------------
  // The steps
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] { C_OFF, C_HEAD, C_HEAD2, C_CHECK, C_WAIT, C_ALIEN, C_DRAIN, C_INFO, C_READY, C_NET, C_RUN, C_GO, C_STREAM, C_STOP } c_t;
  c_t           c;
  logic         stop_pc, early;                      // early: the PC has not started yet since power on, and it is not known what the card has
  logic         pick, wrong, claim_0; logic [4:0] pick_n; logic [30:0] t_cl;
  logic [31:0]  start, my_cid, my_ser; logic [6:0] gen; logic [3:0] k;
  logic         want_v, exc, near, dup; logic [27:0] want, d_w; logic [27:0] fill; logic [2:0] chk; logic [9:0] left; logic [3:0] nf;
  logic         full; logic [15:0] n_skip, n_want; logic [27:0] beat;
  wire [27:0]   even = {pos[27:1], 1'b0};
  wire          same = (r_cid == my_cid) && (h_ser == my_ser);
  wire          page = s_ok && pos[0] && (c == C_STREAM || c == C_STOP);        // a page is complete

  always_ff @(posedge clk) begin
    r_go <= 1'b0; r_stop <= 1'b0; w_bad <= 1'b0; k <= (k == 4'd0) ? 4'd0 : k - 4'd1;
    claim_0 <= (t_cl == 31'd0); if (t_cl != 31'd0) t_cl <= t_cl - 31'd1;
    young <= (t_tk != 34'd0); if (t_tk != 34'd0) t_tk <= t_tk - 34'd1;
    full <= (fill >= len); dn_ra <= (c == C_STREAM) ? pos[21:7] : fill[21:7]; dn_we <= 1'b0;
    if (!dn_clr[15]) begin dn_we <= 1'b1; dn_d <= 1'b0; dn_wa <= dn_clr[14:0]; dn_clr <= dn_clr + 16'd1; end
    // what the store wants
    d_w <= want - even; near <= (d_w[27:5] == 23'd0); dup <= (pv[0] && p_lba[0] == want[27:1]) || (pv[1] && p_lba[1] == want[27:1]);
    if (chk != 3'd0) chk <= chk - 3'd1;
    if (s_tx_push && mine) begin want_v <= 1'b1; want <= {s_tx_lba[27:1], 1'b0}; chk <= 3'd4; n_want <= n_want + 16'd1; if (s_tx_lba[27:1] != want[27:1]) nf <= '0; end
    else if (want_v && dup && chk == 3'd0) want_v <= 1'b0;           // (on its way into the memory: the store looks again when it is there)
    // pages
    if (a == A_PIECE && s_rx_pop) begin pv[rp] <= 1'b0; rp <= !rp; end
    if (a == A_INFO && s_rx_pop) inf_v <= 1'b0;
    if (s_ok && (c == C_STREAM || c == C_STOP)) begin pos <= pos + 28'd1; chk <= 3'd4; end
    if (page) begin
      pv[wp] <= 1'b1; p_lba[wp] <= pos[27:1]; wp <= !wp; nf <= '0;
      if (fill == even) begin fill <= fill + 28'd2; exc <= 1'b0; end else if (left != 10'd0) left <= left - 10'd1;
      if (want_v && want == even) begin want_v <= 1'b0; left <= 10'(AHEAD); end
      if (pos[6:1] == 6'd0) clean <= 1'b1;
      if (pos[6:1] == 6'h3F && clean) begin dn_we <= 1'b1; dn_d <= 1'b1; dn_wa <= pos[21:7]; end
    end
    // choices
    if (bm_new && menu_on) begin
      if (bm_d[7:4] == 4'hA) begin pick <= 1'b1; pick_n <= {1'b0, bm_d[3:0]}; refused <= 1'b0; end
      if (bm_d[7:4] == 4'h0) show <= bm_d[3:0];
      if (bm_d[7:4] == 4'hC) person <= 1'b1;
    end
    if (ct_new && (ct[4] || ct[5])) begin person <= 1'b1; pick <= 1'b1; pick_n <= ct[5] ? MENU : {1'b0, ct[3:0]}; refused <= 1'b0; if (src == NET) begin src <= NONE; c <= C_OFF; end end
    if (src == CARD && sel != MENU && !stop_pc && s_req) used <= 1'b1;

    if (ct[7]) pick <= 1'b0;                         // (the card is forbidden: a choice would wait for it for ever, and no host could take over)

    if (w_v && h_on && first && w_a == 7'd3) tsel <= (w_d[15:8] != 8'd0 || ky_s[2]) ? MENU : {1'b0, w_d[3:0]};
    beat <= beat + 28'd1;

    case (c)
      C_OFF: begin h_on <= 1'b0; if (r_ready && r_idle && !r_go) c <= C_HEAD; end
      C_HEAD: begin r_go <= 1'b1; r_sec <= 32'd1; h_on <= 1'b1; first <= !pick && src != CARD; if (pick) tsel <= pick_n; else if (src == CARD) tsel <= sel; c <= C_HEAD2; end
      C_HEAD2:
        if (s_ok) begin r_stop <= 1'b1; h_on <= 1'b0; k <= 4'd6; c <= C_CHECK; end
        else if (r_fail) c <= C_OFF;
      C_CHECK: if (k == 4'd0 && r_idle) begin        // what kind of card is this?
        wrong <= 1'b0;
        if (src == CARD && !same && !(menu_on && h_ok)) begin wrong <= 1'b1; c <= C_ALIEN; end               // another one: its sectors must not come into this disk
        else if (!h_ok) c <= C_ALIEN;
        else if (src == CARD && !same) begin src <= NONE; pick <= 1'b0; c <= C_OFF; end                      // (in the menu nothing is lost: begin with the new one)
        else if (pick) begin
          pick <= 1'b0;
          if (tsel == MENU || e_ok) begin used <= (tsel != MENU); c <= C_DRAIN; stop_pc <= 1'b1; src <= CARD; end
          else begin refused <= 1'b1; if (src == CARD) c <= C_RUN; else begin tsel <= MENU; first <= 1'b1; c <= C_WAIT; end end
        end
        else if (src == CARD) c <= C_RUN;            // it is back
        else begin if (tsel != MENU && !e_ok) tsel <= MENU; c <= C_WAIT; end
      end
      C_WAIT:                                        // is there a host? (while the menu is there it can still come)
        if (pick) c <= C_OFF;
        else if (first && (tsel == MENU || claim_0 || h_now)) begin src <= CARD; used <= 1'b0; stop_pc <= 1'b1; c <= C_DRAIN; end
      C_ALIEN: begin if (pick) begin pick <= 1'b0; refused <= 1'b1; end if (beat == 28'd0 && r_idle) c <= C_HEAD; end              // until another card is in (looks again every second: the switch of the slot may be broken)
      C_DRAIN: begin                                 // nothing of the disk before is on its way to the store
        my_cid <= r_cid; my_ser <= h_ser; want_v <= 1'b0;
        if (pv == 2'd0 && a == A_IDLE && k == 4'd0) begin
          sel <= tsel; start <= (tsel == MENU) ? 32'd0 : e_a; len <= (tsel == MENU) ? h_len[27:0] : e_n[27:0]; id <= {h_ser[31:12], gen, tsel[3:0], 1'b0}; gen <= gen + 7'd1; dn_clr <= '0;
          fill <= '0; pos <= '0; nf <= '0; show <= tsel[3:0]; inf_v <= 1'b1; c <= C_INFO;
        end
      end
      C_INFO:  begin want_v <= 1'b0; if (!inf_v) begin k <= 4'd8; c <= C_READY; end end
      C_READY: begin want_v <= 1'b0; if (k == 4'd0 && s_ready && dn_clr[15]) begin stop_pc <= 1'b0; c <= (src == CARD) ? C_RUN : C_NET; end end
      C_NET:   ;                                     // the host has the disk
      C_RUN: begin                                   // the card does nothing
        exc <= want_v; left <= 10'(AHEAD); pos <= want_v ? want : fill;
        if (pick) c <= C_HEAD;
        else if (r_idle && !r_go && !pv[wp] && chk == 3'd0) begin                                // (fill has not changed for four clocks: dn_q is about it)
          if (nf >= 4'(TRIES)) begin nf <= '0; n_skip <= n_skip + 16'd1; if (want_v) begin want_v <= 1'b0; w_bad <= 1'b1; end else if (!full) fill <= fill + 28'd2; end
          else if (!want_v && !full && fill[6:0] == 7'd0 && dn_q) begin fill <= fill + 28'd128; chk <= 3'd4; end
          else if (want_v ? !dup : !full) c <= C_GO;
        end
      end
      C_GO: begin clean <= 1'b0; r_sec <= start + {4'd0, pos}; r_go <= 1'b1; chk <= 3'd4; c <= C_STREAM; end
      C_STREAM: begin
        if (r_fail) begin nf <= nf + 4'd1; chk <= 3'd4; c <= C_RUN; end                          // (chk: dn_q is still about pos)
        else if (page && (pos + 28'd1 == len)) begin r_stop <= 1'b1; c <= C_STOP; end
        else if (pick || (chk == 3'd0 && ((want_v && !near && !dup) || (!want_v && ((exc && left == 10'd0) || (pos[6:0] == 7'd0 && dn_q)))))) begin r_stop <= 1'b1; c <= C_STOP; end
      end
      default: if (r_fail || (r_idle && !r_stop)) c <= C_RUN;        // C_STOP
    endcase

    if (!r_ready && (c == C_HEAD || c == C_HEAD2 || c == C_CHECK || c == C_WAIT || c == C_ALIEN || c == C_RUN || c == C_GO || c == C_STREAM || c == C_STOP)) c <= C_OFF;      // the card is out, or begins again
    if (take) begin                                  // the host has the disk from now on
      if (src == CARD) begin stop_pc <= 1'b1; k <= 4'd15; c <= C_READY; end else c <= C_NET;
      src <= NET; pv <= '0; wp <= 1'b0; rp <= 1'b0; inf_v <= 1'b0; want_v <= 1'b0; pick <= 1'b0; used <= 1'b0; person <= 1'b0;
    end
    if (src == NET && a == A_NET && c == C_READY) k <= 4'd15;        // (its announcement is still on the way to the store)
    if (src != NONE || (r_tried && !r_ready) || c == C_ALIEN || ct[7]) early <= 1'b0;
    if (rst) begin
      src <= NONE; c <= C_OFF; stop_pc <= 1'b0; early <= 1'b1; pick <= 1'b0; wrong <= 1'b0; refused <= 1'b0; used <= 1'b0; sel <= MENU; tsel <= MENU; show <= '0; pv <= '0; wp <= 1'b0; rp <= 1'b0; inf_v <= 1'b0; want_v <= 1'b0; h_on <= 1'b0; first <= 1'b1;
      t_cl <= 31'(CLAIM); t_tk <= TAKE; young <= 1'b1; person <= 1'b0; gen <= '0; k <= '0; beat <= '0; want <= '0; dn_clr <= 16'h8000; clean <= 1'b0; pos <= '0; fill <= '0; len <= '0; nf <= '0; exc <= 1'b0; left <= '0; chk <= '0; n_skip <= '0; n_want <= '0; my_cid <= '0; my_ser <= '0; r_go <= 1'b0; id <= '0; start <= '0;
    end
  end
  always_ff @(posedge clk) begin hold <= rst || early || stop_pc; up <= (src == CARD) && !stop_pc && !rst; end

  // word 0: [1:0] source (0 none, 1 host, 2 card) [2] used [7:3] disk (16: menu) [11:8] step [12] refused [13] another card [14] everything is in the memory [15] waits for a sector
  //         [16] card ready [17] tried [18] 50 MHz [19] block addresses [21:20] way [22] switch says: a card [23] a person has chosen [31:24] last error; 1 errors, sectors left out; 2 sectors in turn that are there; 3 wanted, serial number
  assign st = {h_ser[15:0], n_want, 4'd0, fill, n_skip, r_err, r_why, person, !sd_cd_n, r_way, r_hc, r_hs, r_tried, r_ready, want_v, full, wrong, refused, c, sel, used, src};
endmodule
