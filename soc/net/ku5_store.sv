// ============================================================================
// ku5_store.sv — the disk of the PC in the DDR4 (ui_clk): 1.75 GB of sectors, filled by the host, written back to it.
//
// The host decides what is here: it answers a request with the sector wanted and whatever it expects to be wanted next, and sends the rest of the
// image while nothing else is to do (tools/ku5_server.py). This module only keeps the sectors, knows which ones it has, and never loses a write.
//
//   Memory     64 KB of the disk belong to one place (its number modulo 28672). A row of the table for every place: 128 bits "sector is here",
//              the number of the 64 KB, "used". The table is in the DDR4, too; the row used last is in a register (always written through).
//   Read       here: 16 lines to the buffer of the controller. Not here: a request to the host (again every RETRY clocks); every piece that comes
//              in lets the controller's request look again.
//   Write      into the memory and into the queue of sectors to send (2^QB numbers): the PC goes on at once. The queue is sent in order, up to
//              WINDOW sectors on the way, and again from the first one without an acknowledgement after RETRY clocks.
//              The queue has its own copy of the 512 bytes (the log, 224 .. 232 MB): a number always means the same contents, however late or often it is sent.
//              So what the host has is at any moment the disk as it was after one of the guest's writes, also when the guest writes a sector again meanwhile.
//   Pieces     of 1 KB from the host never replace a sector that is here: what the guest has written is newer.
//   Place      taken by other 64 KB: only when the queue is empty (so the host has everything); pieces the host read before that time are refused
//              afterwards (they carry the number of writes the host had when it read them).
//   Disk       another number from the host: everything is forgotten. All packets carry the lower half of the number.
//   CD-ROM     sectors with bit 27 set. They are known by their number and by the number of the medium, which is in the row, too: after a change of the
//              medium the PC asks with the new one, the old sectors do not match any more and nothing has to be cleared. Nobody writes them, so their
//              places are free for others at any time. Requests and pieces have the number of the medium in the place of the number of writes.
//   Card       keep = 1: the disk comes from the card in the slot (ku5_card.sv), and what the guest writes has no other place than this memory, until the power
//              goes. So nothing may ever take the place of a written sector: the disk has at most 1792 MB (ku5_card refuses larger ones), then no two parts of it
//              share a place, and sectors of the CD-ROM drive have 64 MB of their own (160 .. 224 MB, places 28672 ..). Nothing goes into the queue. Behind the
//              end of the disk there are zeros, and what is written there is forgotten.
// ============================================================================
module ku5_store #(
  parameter int RETRY  = 4_000_000,    // 16 ms at 250 MHz
  parameter int QB     = 14,           // 2^QB written sectors can wait for the host (at most 14: the numbers have 16 bits, see old_q)
  parameter int WINDOW = 64
) (
  input  logic         clk, rst, start,              // start: the memory is ready
  input  logic         keep,                         // the disk is the card's: the guest's sectors stay here
  input  logic         w_bad,                        // (one clock) the sector that is wanted cannot be read

  // ---- the IDE controller's sectors: levels from soc_clk (req until ack, ack until !req), the data in two buffers of 16 lines ----
  input  logic         b_req_a, b_wr, input logic [27:0] b_lba, input logic [15:0] b_med,         // (number of the medium, for bit 27 of b_lba)
  output logic         b_ack, b_err,                 // b_err: instead of the data
  output logic         req,                          // there is a request
  output logic         rb_we, output logic [3:0] rb_a, output logic [255:0] rb_d,
  output logic [3:0]   wb_a,  input  logic [255:0] wb_q,

  // ---- packets from the host: the front one until rx_pop; line rx_ln of its data comes two clocks later ----
  input  logic         rx_v, input logic [1:0] rx_kind,              // 0 piece (1 KB), 1 writes the host has, 2 disk, 3 look into the memory
  input  logic         rx_rep,                       // piece: may take the place of other sectors
  input  logic [27:0]  rx_lba, input logic [15:0] rx_seq, input logic [31:0] rx_fl,
  output logic         rx_pop,
  output logic [4:0]   rx_ln, input logic [255:0] rx_q,

  // ---- packets to the host ----
  input  logic         tx_full,
  output logic         tx_push, output logic [1:0] tx_kind,          // 0 sector wanted, 1 sector written, 3 memory
  output logic [27:0]  tx_lba, output logic [15:0] tx_seq, output logic [31:0] tx_fl,
  output logic         tx_we, output logic [3:0] tx_ln, output logic [255:0] tx_d,

  // ---- DDR4 ----
  output logic         k_valid, k_wr, output logic [25:0] k_addr, output logic [255:0] k_data,
  input  logic         k_ready, kd_valid, input logic [255:0] kd_data,

  // ---- state ----
  output logic         ready,                        // a disk is there
  output logic         cd_on,                        // the host has a CD-ROM drive, too
  output logic [27:0]  sectors, output logic [31:0] disk_id,
  output logic [15:0]  q_tail, q_head,               // writes the host has, writes the guest has made
  output logic         busy,                         // the PC waits for the host
  output logic [31:0]  n_rd, n_wr, n_miss, n_piece, n_drop, n_wait, n_again          // (n_piece: all that came, so the host knows how many are on their way)
);
  // --------------------------------------------------------------------------
  // Where a sector is: 256 MB parts 1..7 of the DDR4 (part number of the disk modulo 7), the table at 240 MB, the log of the writes at 224 MB
  // --------------------------------------------------------------------------
  function automatic logic [2:0] mod7(input logic [8:0] u);
    logic [4:0] a; logic [3:0] b; logic [2:0] c;
    a = {2'd0, u[8:6]} + {2'd0, u[5:3]} + {2'd0, u[2:0]};            // 8 = 1 (mod 7)
    b = {2'd0, a[4:3]} + {1'b0, a[2:0]};
    c = b[2:0] + {2'd0, b[3]};
    return (c == 3'd7) ? 3'd0 : c;
  endfunction
  localparam int PLACES = 7 * 4096;
  localparam int CDS    = 1024;                      // places only for the CD-ROM drive (keep)
  localparam logic [14:0] NIL = 15'(PLACES + CDS);   // a row that is never used: zeros
  function automatic logic [25:0] table_line(input logic [14:0] s); return {3'b000, 4'b1111, 4'b0000, s}; endfunction
  function automatic logic [25:0] log_line(input logic [15:0] n, input logic [3:0] l); return {3'b000, 4'b1110, 1'b0, 14'(n[QB-1:0]), l}; endfunction      // write number n
  typedef struct packed { logic [15:0] med; logic used; logic [20:0] no; logic [127:0] here; } row_t;

  typedef enum logic [4:0] { S_START, S_CLEAR, S_IDLE, S_RX, S_PLACE, S_ROW, S_ROWW, S_CMP, S_DO, S_WR, S_PIECE, S_ROWS, S_RD, S_DQ, S_DQ2, S_END } st_t;
  typedef enum logic [1:0] { J_IDE, J_PIECE, J_SEND, J_LOOK } job_t;
  st_t  st; job_t job;
  logic        dead;                                 // the request at work was withdrawn (another one may be there already)
  logic        zero, bad_q;                          // a sector behind the end; the one that is wanted cannot be read
  logic [27:0] c_lba;  logic [14:0] c_s; logic [15:0] c_med;                       // the sector at work, its place, its medium
  row_t        row;    logic [14:0] row_s; logic row_ok, row_chg;
  logic        e_same, e_used, e_h0, e_h1, e_old;
  logic [14:0] clr;
  logic [5:0]  ln, rn;                               // lines given to the memory, lines come back
  logic [4:0]  ln_end;
  logic        have, hopeful;                        // a disk number was seen; the controller's request is worth a look
  logic        asked;                                // the host has been asked for the sector the controller waits for
  logic [15:0] rd_no, d_tail, d_old; logic id_ok, id_same;
  logic [$clog2(RETRY + 1)-1:0] t_rd, t_wr;
  logic        wr_late;
  logic [7:0]  t_us;
  logic [1:0]  pv; logic [4:0] pl0, pl1;             // lines of the packet on their way out of its memory

  // --------------------------------------------------------------------------
  // Queue of sectors to send: numbers count the writes, the lower QB bits are the place in this memory and in the log. 8 MB: what Windows writes in the background while the
  // host is away for a while. (When it is full the disk is busy; a BIOS or driver gives up after some seconds.)
  // --------------------------------------------------------------------------
  (* ram_style = "block" *) logic [27:0] dq [0:(1 << QB) - 1];
  logic [27:0] dq_q; logic [15:0] send_q;
  logic        dq_we, can_send;
  always_ff @(posedge clk) begin
    if (dq_we) dq[q_head[QB-1:0]] <= c_lba;
    dq_q <= dq[send_q[QB-1:0]];
  end
  logic [15:0] dq_n, dq_air; logic dq_none;          // writes the host does not have yet; on the way; none: a clock behind the numbers (which change at the end of a job)
  always_ff @(posedge clk) begin dq_n <= q_head - q_tail; dq_air <= send_q - q_tail; dq_none <= (q_head == q_tail); end
  logic [15:0] old_q;                                // a piece the host read before it had this many writes may be old

  // --------------------------------------------------------------------------
  // Commands for the memory: in order, 32 deep
  // --------------------------------------------------------------------------
  (* ram_style = "distributed" *) logic [282:0] kq [0:31];
  logic [5:0]   kq_w, kq_r;
  logic         kq_ok;                               // room for what is on the way
  logic         c_v, c_wr; logic [25:0] c_a; logic [255:0] c_d;
  wire          kq_some = (kq_w != kq_r);
  always_ff @(posedge clk) begin
    if (c_v) kq[kq_w[4:0]] <= {c_wr, c_a, c_d};
    if (!k_valid || k_ready) {k_wr, k_addr, k_data} <= kq[kq_r[4:0]];
    if (rst) begin kq_w <= '0; kq_r <= '0; k_valid <= 1'b0; kq_ok <= 1'b0; end
    else begin
      if (c_v) kq_w <= kq_w + 6'd1;
      if (!k_valid || k_ready) begin k_valid <= kq_some; if (kq_some) kq_r <= kq_r + 6'd1; end
      kq_ok <= (6'(kq_w - kq_r) < 6'd24);
    end
  end

  (* ASYNC_REG = "TRUE" *) logic [2:0] breq_s;
  always_ff @(posedge clk) breq_s <= rst ? 3'd0 : {breq_s[1:0], b_req_a};
  wire b_req = breq_s[2];
  assign req = b_req;
  wire tx_room = !tx_push && (!tx_full || (keep && !c_lba[27]));       // for a sector that is wanted (the card is asked without the network)

  always_ff @(posedge clk) ready <= have && (st != S_CLEAR);
  assign busy  = asked;
  logic [15:0] n_start = '0; always_ff @(posedge clk) n_start <= n_start + 16'd1;       // the numbers of a new start are not those of the last one
  wire [25:0] c_line = (c_s[14:12] == 3'd7) ? {3'd0, 4'd10 + {2'd0, c_lba[16:15]}, c_lba[14:0], 4'd0} : {c_s[14:12] + 3'd1, c_lba[18:0], 4'd0};       // first line of the sector

  // data that comes back: to the controller's buffer or into a packet
  assign rb_we = kd_valid && (st == S_RD) && (job == J_IDE);
  assign rb_a  = rn[3:0];
  assign rb_d  = kd_data;
  assign tx_we = kd_valid && (st == S_RD) && (job != J_IDE);
  assign tx_ln = rn[3:0];
  assign tx_d  = kd_data;
  assign wb_a  = ln[3:0];
  assign rx_ln = ln[4:0];

  always_ff @(posedge clk) begin
    rx_pop <= 1'b0; tx_push <= 1'b0; dq_we <= 1'b0; c_v <= 1'b0; pv <= {pv[0], 1'b0}; pl0 <= ln[4:0]; pl1 <= pl0;
    if (dq_we) q_head <= q_head + 16'd1;
    can_send <= (send_q != q_head) && (16'(send_q - q_tail) < 16'(WINDOW));

    // the controller's request is gone (end of the handshake, or the PC was reset)
    if (!b_req) begin b_ack <= 1'b0; b_err <= 1'b0; asked <= 1'b0; hopeful <= 1'b1; bad_q <= 1'b0; dead <= 1'b1; end
    else if (w_bad && asked && !tx_push) bad_q <= 1'b1;            // (not for a question that has just been asked)

    // time: ask again, send again
    if (asked) begin
      t_rd <= t_rd + 1'b1; t_us <= t_us + 8'd1; if (&t_us) n_wait <= n_wait + 32'd1;
      if (t_rd >= ($bits(t_rd))'(RETRY) && st != S_DO) begin asked <= 1'b0; hopeful <= 1'b1; n_again <= n_again + 32'd1; end
    end else t_rd <= '0;
    wr_late <= (t_wr == ($bits(t_wr))'(RETRY));
    if (send_q == q_tail) t_wr <= '0; else if (t_wr != ($bits(t_wr))'(RETRY)) t_wr <= t_wr + 1'b1;

    case (st)
      S_START: if (start) st <= S_IDLE;

      S_CLEAR: begin                                 // the table: nothing is here
        row_ok <= 1'b0;
        if (clr == NIL + 15'd1) begin clr <= '0; hopeful <= 1'b1; st <= S_IDLE; end
        else if (kq_ok) begin c_v <= 1'b1; c_wr <= 1'b1; c_a <= table_line(clr); c_d <= '0; clr <= clr + 15'd1; end
      end

      S_IDLE: begin
        ln <= '0; rn <= '0; row_chg <= 1'b0; zero <= 1'b0; if (b_req) dead <= 1'b0;
        d_tail <= rx_seq - q_tail; d_old <= rx_fl[15:0] - old_q; id_ok <= (rx_fl[31:16] == disk_id[15:0]); id_same <= (rx_fl == disk_id);
        if (b_req && !b_ack && bad_q)           begin job <= J_IDE; b_err <= 1'b1; bad_q <= 1'b0; asked <= 1'b0; st <= S_END; end
        else if (b_req && !b_ack && have && hopeful) begin job <= J_IDE; c_lba <= b_lba; st <= S_PLACE; end
        else if (rx_v && !rx_pop)               st <= S_RX;
        else if (wr_late && send_q != q_tail)   begin send_q <= q_tail; t_wr <= '0; n_again <= n_again + 32'd1; end
        else if (can_send && !tx_full && !tx_push) begin job <= J_SEND; st <= S_DQ; end
      end

      S_RX: begin                                    // a packet of the host
        st <= S_IDLE; can_send <= 1'b0; e_old <= !have || (!rx_lba[27] && (!id_ok || d_old[15]));
        case (rx_kind)
          2'd0: begin job <= J_PIECE; c_lba <= {rx_lba[27:1], 1'b0}; n_piece <= n_piece + 32'd1; st <= S_PLACE; end
          2'd1: begin                                // the host has all writes before number rx_seq
            rx_pop <= 1'b1;
            if (have && id_ok && d_tail != 16'd0 && d_tail <= dq_n) begin
              q_tail <= rx_seq; t_wr <= '0; hopeful <= 1'b1;
              if (d_tail > dq_air) send_q <= rx_seq;                 // (it had come, after all)
              if (16'(q_tail - old_q) >= 16'h2000) old_q <= q_tail - 16'h1000;       // (the comparison is good for 32767 writes)
            end
          end
          2'd2: begin
            rx_pop <= 1'b1; sectors <= rx_lba; cd_on <= rx_rep;
            if (!have || !id_same) begin
              have <= 1'b1; disk_id <= rx_fl; q_head <= n_start; q_tail <= n_start; send_q <= n_start; old_q <= n_start; asked <= 1'b0; st <= S_CLEAR;
            end
          end
          default: if (!tx_full && !tx_push) begin job <= J_LOOK; c_lba <= rx_lba; st <= S_RD; end
        endcase
      end

      // ---- is the sector here? ----
      S_PLACE: begin
        c_s <= (keep && c_lba[27]) ? {5'b11100, c_lba[16:7]} : {mod7(c_lba[27:19]), c_lba[18:7]}; c_med <= (job == J_IDE) ? b_med : rx_fl[15:0]; st <= S_ROW;
        if (keep && job == J_IDE && !c_lba[27] && c_lba[26:0] >= sectors[26:0]) begin zero <= 1'b1; asked <= 1'b0; st <= b_wr ? S_END : S_RD; end
      end
      S_ROW:
        if (row_ok && row_s == c_s) st <= S_CMP;
        else if (kq_ok) begin c_v <= 1'b1; c_wr <= 1'b0; c_a <= table_line(c_s); row_ok <= 1'b0; st <= S_ROWW; end
      S_ROWW: if (kd_valid) begin row <= kd_data[165:0]; row_s <= c_s; row_ok <= 1'b1; st <= S_CMP; end
      S_CMP: begin
        e_used <= row.used && !row.no[20]; e_same <= row.used && (row.no == c_lba[27:7]) && (!c_lba[27] || row.med == c_med); e_h0 <= row.here[c_lba[6:0]]; e_h1 <= row.here[{c_lba[6:1], 1'b1}]; st <= S_DO;
      end

      S_DO: begin
        st <= S_IDLE;                                // (unless something is to do)
        if (job == J_IDE && !b_wr) begin
          if (e_same && e_h0) begin st <= S_RD; asked <= 1'b0; n_rd <= n_rd + 32'd1; end
          else if (asked) hopeful <= 1'b0;
          else if (e_used && !e_same && !dq_none) hopeful <= 1'b0;   // the place is needed: when the host has all writes
          else if (tx_room) begin
            tx_push <= 1'b1; tx_kind <= 2'd0; tx_lba <= c_lba; tx_seq <= rd_no; tx_fl <= {disk_id[15:0], c_lba[27] ? c_med : q_tail}; rd_no <= rd_no + 16'd1;
            asked <= 1'b1; hopeful <= 1'b0; n_miss <= n_miss + 32'd1;
          end
        end else if (job == J_IDE) begin
          if (dq_n[QB] || (e_used && !e_same && !dq_none)) hopeful <= 1'b0;
          else begin
            if (!e_same) begin row <= '{med: c_med, used: 1'b1, no: c_lba[27:7], here: '0}; row_chg <= 1'b1; if (e_used) old_q <= q_head; end
            st <= S_WR;
          end
        end else begin                               // a piece
          if (e_old || (e_used && !e_same && (!rx_rep || !dq_none))) begin rx_pop <= 1'b1; n_drop <= n_drop + 32'd1; end
          else if (e_same && e_h0 && e_h1) rx_pop <= 1'b1;
          else begin
            if (!e_same) begin row <= '{med: c_med, used: 1'b1, no: c_lba[27:7], here: '0}; if (e_used) old_q <= q_head; end
            ln <= (e_same && e_h0) ? 6'd16 : 6'd0; ln_end <= (e_same && e_h1) ? 5'd15 : 5'd31; st <= S_PIECE;
          end
        end
      end

      // ---- a sector of the guest: memory, log, table, queue ----
      S_WR:
        if (kq_ok) begin
          c_v <= 1'b1; c_wr <= 1'b1; c_a <= ln[4] ? log_line(q_head, ln[3:0]) : {c_line[25:4], ln[3:0]}; c_d <= wb_q; ln <= ln + 6'd1;
          if (ln[3:0] == 4'd15 && (ln[4] || keep)) begin
            row.here[c_lba[6:0]] <= 1'b1; dq_we <= !keep; n_wr <= n_wr + 32'd1; st <= (row_chg || !e_h0) ? S_ROWS : S_END;
          end
        end

      // ---- a piece of the host: only the sectors that are not here ----
      S_PIECE: begin
        if (kq_ok && ln[4:0] <= ln_end && !ln[5]) begin pv[0] <= 1'b1; ln <= ln + 6'd1; end                    // line ln is read: here two clocks later
        if (pv[1]) begin
          c_v <= 1'b1; c_wr <= 1'b1; c_a <= {c_line[25:5], pl1}; c_d <= rx_q;
          if (pl1 == ln_end) begin
            row.here[c_lba[6:0]] <= 1'b1; row.here[{c_lba[6:1], 1'b1}] <= 1'b1; rx_pop <= 1'b1; hopeful <= 1'b1; st <= S_ROWS;
          end
        end
      end

      S_ROWS: if (kq_ok) begin c_v <= 1'b1; c_wr <= 1'b1; c_a <= table_line(row_s); c_d <= {90'd0, row}; st <= S_END; end       // (after the data)

      // ---- 16 lines from the memory: to the controller, or into a packet ----
      S_RD: begin
        if (kq_ok && !ln[4]) begin c_v <= 1'b1; c_wr <= 1'b0; c_a <= zero ? table_line(NIL) : (job == J_LOOK) ? {c_lba[25:4], ln[3:0]} : (job == J_SEND) ? log_line(send_q, ln[3:0]) : {c_line[25:4], ln[3:0]}; ln <= ln + 6'd1; end
        if (kd_valid) begin
          rn <= rn + 6'd1;
          if (rn[3:0] == 4'd15) begin
            st <= S_END; tx_lba <= c_lba; tx_fl <= {disk_id[15:0], q_tail};
            if (job == J_SEND) begin tx_push <= 1'b1; tx_kind <= 2'd1; tx_seq <= send_q; send_q <= send_q + 16'd1; end
            if (job == J_LOOK) begin tx_push <= 1'b1; tx_kind <= 2'd3; tx_seq <= rx_seq; rx_pop <= 1'b1; end
          end
        end
      end
      S_DQ:  st <= S_DQ2;                            // (dq_q has the number two clocks after send_q changed)
      S_DQ2: begin c_lba <= dq_q; st <= S_RD; end

      S_END: begin
        if (job == J_IDE && b_req && !dead) b_ack <= 1'b1;
        st <= S_IDLE;
      end
      default: st <= S_IDLE;
    endcase

    if (rst) begin
      st <= S_START; job <= J_IDE; clr <= '0; row_ok <= 1'b0; have <= 1'b0; hopeful <= 1'b1; asked <= 1'b0; b_ack <= 1'b0; c_v <= 1'b0; pv <= '0;
      q_head <= '0; q_tail <= '0; send_q <= '0; old_q <= '0; rd_no <= '0; t_rd <= '0; t_wr <= '0; t_us <= '0; sectors <= '0; disk_id <= '0; cd_on <= 1'b0; can_send <= 1'b0; wr_late <= 1'b0; b_err <= 1'b0; bad_q <= 1'b0; zero <= 1'b0; dead <= 1'b0;
      n_rd <= '0; n_wr <= '0; n_miss <= '0; n_piece <= '0; n_drop <= '0; n_wait <= '0; n_again <= '0;
    end
  end
endmodule
