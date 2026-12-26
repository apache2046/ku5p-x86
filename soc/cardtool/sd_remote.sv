// ============================================================================
// sd_remote.sv — an SD card for a program on the host (tools/ku5_card.py): one command after the other, with 512-byte blocks out of or into a ring of
// 512 blocks (a memory for each direction). What the commands mean, the initialization, erasing, errors: all that is done by the program. This module CAN WRITE: it is not part of the PC.
//
//   A request (rq) stands still when go_tog changes. Words, the lowest first:
//     0  [5:0] command  [9:8] answer (0 none, 1 48 bits, 2 136 bits, 3 R3)  [10] busy may follow  [13:12] data: 1 from the card, 2 to the card
//        [15] blocks of 8 bytes  [16] of 64 bytes  [17] from the card, for nobody: the ring is no limit (speed)  [18] no command, only word 4, and 100 periods
//        [31:24] its number: it is carried out when this one is new; the one at work ends then (blocks that are missing stay missing)
//     1  argument     2  number of blocks     3  first block in the ring     5  limit: blocks before this one may be moved (lim_tog: a new one; at least 1 for reading)
//     4  [1:0] clock: 0 390 kHz, 1 25 MHz, 2 50 MHz  [7:4] time of sampling (sd_phy.sv)  [8] the clock goes on when nothing is to do
//     6  patience for data and busy, in 65536 clocks (0.26 ms)
//   State (st), words: 0 [7:0] number of the last request that is complete, [8] at work, [9] no answer, [10] damaged answer, [15:12] data: see E_*,
//        [16] switch of the slot (0: a card), [17] CMD, [23:20] DAT lines, [31:24] version;  1 blocks done;  2 .. 5 the answer (48 bits: its 32 bits in word 2);
//        6, 7 clocks from the command to the end;  8 longest busy time;  9 limit
// ============================================================================
module sd_remote #(parameter int SLOW = 640) (
  input  logic         clk, rst,
  (* IOB = "FALSE" *) output logic [3:0] sd_dat_o, output logic [3:0] sd_dat_t, output logic sd_clk, sd_cmd_o, sd_cmd_t,
  input  logic         sd_cmd_i, input logic [3:0] sd_dat_i, input logic sd_cd_n,
  input  logic         go_tog, lim_tog, input logic [223:0] rq, input logic [31:0] lim_d,
  output logic [319:0] st,
  output logic [14:0]  m_a, output logic m_we, output logic [63:0] m_d, input logic [63:0] m_q        // the ring: 512 blocks of 64 words; m_q two clocks after m_a
);
  localparam logic [3:0] E_CRC = 4'd1, E_LATE = 4'd2, E_NOSTAT = 4'd3, E_REFUSED = 4'd4, E_WRITE = 4'd5, E_BUSY = 4'd6;
  typedef enum logic [2:0] { S_IDLE, S_SET, S_CMD, S_DATA, S_DONE } s_t;
  typedef enum logic [3:0] { D_OFF, D_WAIT, D_DATA, D_CRC, D_END, D_ROOM, D_GAP, D_OUT, D_SUM, D_LAST, D_SKIP, D_STAT, D_ANS, D_BUSY } d_t;
  s_t           s;
  d_t           d;
  (* ASYNC_REG = "TRUE" *) logic [2:0] go_s, lim_s, cd_s;
  logic [5:0]   idx; logic [1:0] kind, dir, speed; logic busy, b8, b64, sink, keep;
  logic [31:0]  arg, n, pos, lim; logic [8:0] base; logic [3:0] tap; logic [15:0] pat;
  logic [7:0]   tag, tag_done; logic no_cmd, pend;
  logic [3:0]   err;
  logic [39:0]  t; logic [31:0] bmax, bt; logic [127:0] ans;
  logic [31:0]  tm; logic tm_0;                      // patience; it is over (one clock)
  logic [10:0]  w;
  logic         want, fall, sv, q_cmd, c_go, c_idle, c_sent, c_done, c_late, c_bad, r_v, r_b; logic [3:0] q_dat; logic [5:0] r_idx; logic [31:0] r_arg; logic [7:0] r_n;
  sd_clock #(.SLOW(SLOW)) u_sd_clock (.clk, .rst, .speed, .want, .tap, .sd_clk, .cmd_i(sd_cmd_i), .dat_i(sd_dat_i), .fall, .sv, .q_cmd, .q_dat);
  sd_command u_sd_command (.clk, .rst, .fall, .sv, .q_cmd, .q_d0(q_dat[0]), .go(c_go), .idx, .arg, .kind, .busy, .cmd_o(sd_cmd_o), .cmd_t(sd_cmd_t), .idle(c_idle), .sent(c_sent), .done(c_done),
    .late(c_late), .bad(c_bad), .r_idx, .r_arg, .r_v, .r_n, .r_b);

  logic         room, next, fin;                     // block pos may be moved, the one after it, too; it is the last one (pos stands still for a long time)
  logic [63:0]  sh; logic [9:0] dn; logic [2:0] sk; logic [2:0] sr;
  logic         c_clr, c_en, c_z; logic [3:0] c_in, c_top;
  sd_crc16 u_crc (.clk, .clr(c_clr), .en(c_en), .d(c_in), .top(c_top), .zero(c_z));
  wire [9:0]    last = b8 ? 10'd15 : b64 ? 10'd127 : 10'd1023;                             // (4 bits each)
  always_comb begin
    c_clr = (d == D_WAIT) || (d == D_GAP) || (d == D_ROOM);
    c_en  = (d == D_DATA || d == D_CRC) ? sv : (d == D_OUT || d == D_SUM) && fall;
    c_in  = (d == D_DATA || d == D_CRC) ? q_dat : (d == D_OUT) ? sh[7:4] : c_top;
  end
  // the byte order in a word: the first byte is the lowest; the high half of a byte is first on the lines
  wire [63:0]   sh_in = dn[0] ? {sh[63:60], q_dat, sh[55:0]} : {q_dat, 4'd0, sh[63:8]};   // (after an even one the high half stands on top; after the odd one the byte is complete)
  wire [63:0]   sh_out = dn[0] ? {8'd0, sh[63:8]} : {sh[63:8], sh[3:0], sh[7:4]};

  always_ff @(posedge clk) begin
    go_s <= {go_s[1:0], go_tog}; lim_s <= {lim_s[1:0], lim_tog}; cd_s <= {cd_s[1:0], sd_cd_n};
    c_go <= 1'b0; m_we <= 1'b0;
    if (lim_s[2] != lim_s[1]) lim <= lim_d;
    // (room only counts in D_ROOM, from the second clock on: in the first one it would still be about the block before. That was the defect of version 1: with an empty
    // ring it sent old contents, with a right CRC, and went on without a limit)
    room <= (d == D_ROOM) && (pos < lim); next <= (pos + 32'd1 != lim) || fin || sink; fin <= (pos + 32'd1 == n);
    tm_0 <= (tm == 32'd1); if (tm != 32'd0) tm <= tm - 32'd1;
    if (s == S_CMD || s == S_DATA) t <= t + 40'd1;
    if (r_v && r_n >= 8'd8) ans <= {ans[126:0], r_b};
    want <= (s == S_SET || s == S_CMD || s == S_DATA || keep || !(&w[4:0])) && !(d == D_CRC && !next);     // (without room the clock stops in the CRC of the block before: samples on their way still belong to that)

    // ---- requests ----
    if (go_s[2] != go_s[1]) pend <= (rq[31:24] != tag);
    case (s)
      S_IDLE: begin
        if (sv && !(&w[4:0])) w <= w + 11'd1;        // (32 more periods, then the clock stands still)
        if (pend) begin
          pend <= 1'b0; no_cmd <= rq[18]; tag <= rq[31:24]; idx <= rq[5:0]; kind <= rq[9:8]; busy <= rq[10]; dir <= rq[18] ? 2'd0 : rq[13:12]; b8 <= rq[15]; b64 <= rq[16]; sink <= rq[17];
          arg <= rq[63:32]; n <= rq[95:64]; base <= rq[104:96]; speed <= rq[129:128]; tap <= rq[135:132]; keep <= rq[136]; lim <= rq[191:160]; pat <= rq[207:192];
          pos <= '0; err <= '0; w <= '0; s <= S_SET; t <= '0; bmax <= '0;
        end
      end
      S_SET: begin                                   // two periods, so that another clock has begun
        if (sv) w <= w + 11'd1;
        if (no_cmd) begin if (w == 11'd100) s <= S_DONE; end
        else if (w == 11'd2) begin c_go <= 1'b1; s <= S_CMD; ans <= '0; end
      end
      S_CMD: begin
        if (c_sent && dir == 2'd1) begin d <= D_WAIT; tm <= {pat, 16'hFFFF}; end
        if (c_done) begin
          if (kind != 2'd2) ans <= {96'd0, r_arg};
          if (c_late || c_bad || dir == 2'd0) begin s <= S_DONE; d <= D_OFF; end
          else begin s <= S_DATA; if (dir == 2'd2) d <= D_ROOM; end
        end
      end
      S_DATA: if (d == D_OFF) s <= S_DONE;
      default: begin tag_done <= tag; w <= '0; s <= S_IDLE; end
    endcase

    // ---- blocks from the card ----
    case (d)
      D_WAIT: begin
        dn <= '0;
        if (sv && !q_dat[0]) d <= D_DATA; else if (tm_0) begin err <= E_LATE; d <= D_OFF; end
      end
      D_DATA: if (sv) begin
        dn <= dn + 10'd1; sh <= sh_in;
        if (&dn[3:0]) begin m_we <= 1'b1; m_d <= sh_in; m_a <= {base + pos[8:0], dn[9:4]}; end
        if (dn == last) begin dn <= '0; d <= D_CRC; end
      end
      D_CRC: if (sv) begin dn <= dn + 10'd1; if (dn == 10'd15) d <= D_END; end
      D_END: if (sv) begin
        if (!c_z || !(&q_dat)) begin err <= E_CRC; d <= D_OFF; end
        else begin pos <= pos + 32'd1; tm <= {pat, 16'hFFFF}; d <= fin ? D_OFF : D_WAIT; end
      end

      // ---- blocks to the card ----
      D_ROOM: begin dn <= '0; m_a <= {base + pos[8:0], 6'd0}; if (room) d <= D_GAP; end
      D_GAP: if (fall) begin                         // three periods, then the start bits
        dn <= dn + 10'd1; sh <= m_q;
        if (dn == 10'd3) begin sd_dat_t <= '0; sd_dat_o <= '0; dn <= '0; m_a[5:0] <= 6'd1; d <= D_OUT; end
      end
      D_OUT: if (fall) begin
        sd_dat_o <= sh[7:4]; dn <= dn + 10'd1; sh <= sh_out;
        if (&dn[3:0]) begin sh <= m_q; m_a[5:0] <= m_a[5:0] + 6'd1; end
        if (dn == 10'd1023) begin dn <= '0; d <= D_SUM; end
      end
      D_SUM:  if (fall) begin sd_dat_o <= c_top; dn <= dn + 10'd1; if (dn == 10'd15) d <= D_LAST; end
      D_LAST: begin dn <= '0; sk <= '0; if (fall) begin sd_dat_o <= '1; d <= D_SKIP; end end
      D_SKIP: begin                                  // the line is given back; two samples are still from this side
        if (fall) sd_dat_t <= '1;
        if (sv) begin sk <= sk + 3'd1; if (sk == 3'd1) d <= D_STAT; end
      end
      D_STAT: begin
        if (fall) sd_dat_t <= '1;
        if (sv) begin dn <= dn + 10'd1; sk <= '0; if (!q_dat[0]) d <= D_ANS; else if (dn == 10'd20) begin err <= E_NOSTAT; d <= D_OFF; end end
      end
      D_ANS: if (sv) begin                           // 3 bits, the end bit
        sk <= sk + 3'd1; if (sk != 3'd3) sr <= {sr[1:0], q_dat[0]};
        if (sk == 3'd3) begin sk <= '0; bt <= '0; tm <= {pat, 16'hFFFF}; if (sr == 3'b010) d <= D_BUSY; else begin err <= (sr == 3'b101) ? E_REFUSED : E_WRITE; d <= D_OFF; end end
      end
      D_BUSY: begin
        bt <= bt + 32'd1; if (bt > bmax) bmax <= bt;
        if (sv) begin
          sk <= q_dat[0] ? sk + 3'd1 : 3'd0;
          if (sk == 3'd3 && q_dat[0]) begin pos <= pos + 32'd1; d <= fin ? D_OFF : D_ROOM; end
        end
        if (tm_0) begin err <= E_BUSY; d <= D_OFF; end
      end
      default: sd_dat_t <= '1;
    endcase
    if (s == S_DATA && pend) begin d <= D_OFF; s <= S_DONE; end
    if (rst) begin
      s <= S_IDLE; d <= D_OFF; tag <= '0; tag_done <= '0; speed <= '0; tap <= 4'd8; keep <= 1'b0; sd_dat_t <= '1; sd_dat_o <= '1; w <= '1; want <= 1'b0; lim <= '0; n <= '0; pos <= '0; err <= '0; sink <= 1'b0;
      idx <= '0; kind <= '0; dir <= '0; busy <= 1'b0; b8 <= 1'b0; b64 <= 1'b0; t <= '0; bmax <= '0; tm <= '0; tm_0 <= 1'b0; go_s <= '0; lim_s <= '0; pend <= 1'b0; no_cmd <= 1'b0;
    end
  end
  assign st = {lim, bmax, 24'd0, t, ans, pos, 8'd2, q_dat, 2'd0, q_cmd, cd_s[2], err, 1'b0, c_bad, c_late, s != S_IDLE, tag_done};
endmodule
