// ============================================================================
// sd_reader.sv — reads sectors from an SD / microSD card (native mode, 4 data lines, 3.3 V; lines and commands: sd_phy.sv). It cannot write: the commands are
// those of cmd_of below, none of them writes or erases, and the data lines are inputs of the FPGA.
//
//   Start      CMD0, CMD8, ACMD41, CMD2, CMD3 at 390 kHz, then 25 MHz: CMD7, ACMD6 (4 lines), CMD16, CMD6 (high speed: 50 MHz, if the card can do it).
//              Nothing in the slot, or something goes wrong: again from the beginning every T_POLL clocks, so a card is found whenever it is put in.
//   Reading    go with a sector: CMD18, sectors come until stop: CMD12. A sector is good when the CRC16 of all four lines is right (s_ok). Without room for
//              the next sector the clock of the card stops in the CRC of this one. After an error the stream ends (fail); the user begins again where it wants.
//   Errors     Three in a row: the next way of the list, from the beginning: 50 MHz with the sampling time 5, 6, 7 (clocks of 4 ns), then 25 MHz. tap_v forces one.
//              5 (20 ns after the edge) is never too late, as the card's next change comes after its next edge; it can only be too early, and then 6 and 7 follow.
//              Measured on the board with a 64 GB SDXC card: the lines change 8 .. 12 ns after the edge, so 5 has 8 .. 12 ns on both sides.
// ============================================================================
module sd_reader #(
  parameter int SLOW   = 640,                        // clocks a period at the beginning (390 kHz at 250 MHz)
  parameter int T_PWR  = 300_000,                    // from the first clock to the first command: 1.2 ms (and at least 74 periods)
  parameter int T_OCR  = 300_000_000,                // the card gets ready: 1.2 s (the specification allows 1 s)
  parameter int T_DAT  = 62_500_000,                 // the first or next sector: 250 ms (100 ms)
  parameter int T_POLL = 100_000_000,                // 0.4 s
  parameter int T_CD   = 4_000_000                   // the switch in the slot stands still: 16 ms
) (
  input  logic        clk, rst, en,
  output logic        sd_clk, sd_cmd_o, sd_cmd_t, input logic sd_cmd_i, input logic [3:0] sd_dat_i, input logic sd_cd_n,

  // ---- reading ----
  output logic        idle,                          // go is taken
  input  logic        go, input logic [31:0] sec,
  input  logic        stop,                          // ends the stream; idle follows
  input  logic        room,                          // there is room for the sector after the one that comes now
  output logic        w_v, output logic [6:0] w_a, output logic [31:0] w_d,                      // its words, the first byte lowest
  output logic        s_ok, fail,                    // a sector is complete and right; the stream has ended with an error (then idle)

  // ---- state ----
  input  logic        only25, tap_v, input logic [3:0] tap_n,
  output logic        ready, tried, hs, hc,          // the card can be read; nobody answers, or four attempts have failed (who waits for the card need not wait longer); 50 MHz; block addresses (more than 2 GB)
  output logic [31:0] cid,                           // which card: a sum of its identification
  output logic [1:0]  way,
  output logic [7:0]  why, output logic [15:0] n_err // the last error: step, kind; how many
);
  typedef enum logic [3:0] { Q_IDLE, Q_IF, Q_APP, Q_OP, Q_CID, Q_RCA, Q_SEL, Q_APP4, Q_BUS, Q_LEN, Q_SPEED, Q_READ, Q_STOP } q_t;
  function automatic logic [5:0] cmd_of(input q_t s);
    case (s)
      Q_IDLE: return 6'd0;  Q_IF:  return 6'd8;  Q_APP, Q_APP4: return 6'd55; Q_OP: return 6'd41; Q_CID: return 6'd2; Q_RCA: return 6'd3; Q_SEL: return 6'd7;
      Q_BUS, Q_SPEED: return 6'd6; Q_LEN: return 6'd16; Q_READ: return 6'd18; default: return 6'd12;
    endcase
  endfunction
  q_t          q;
  logic [31:0] arg, sec_q, r_arg, cid_n; logic [15:0] rca; logic v2; logic [1:0] speed; logic [3:0] tap, q_dat;
  logic        want, fall, sv, q_cmd, c_go, c_sent, c_done, c_late, c_bad, r_v, r_b; logic [7:0] r_n;
  sd_clock #(.SLOW(SLOW)) u_sd_clock (.clk, .rst, .speed, .want, .tap, .sd_clk, .cmd_i(sd_cmd_i), .dat_i(sd_dat_i), .fall, .sv, .q_cmd, .q_dat);
  sd_command u_sd_command (.clk, .rst(rst || !en), .fall, .sv, .q_cmd, .q_d0(q_dat[0]), .go(c_go), .idx(cmd_of(q)), .arg, .kind((q == Q_IDLE) ? 2'd0 : (q == Q_CID) ? 2'd2 : (q == Q_OP) ? 2'd3 : 2'd1), .busy(q == Q_SEL),
    .cmd_o(sd_cmd_o), .cmd_t(sd_cmd_t), .idle(), .sent(c_sent), .done(c_done), .late(c_late), .bad(c_bad), .r_idx(), .r_arg, .r_v, .r_n, .r_b);
  always_ff @(posedge clk) begin
    tap <= tap_v ? tap_n : (speed != 2'd2) ? 4'd8 : (way == 2'd1) ? 4'd6 : (way == 2'd2) ? 4'd7 : 4'd5;
    if (r_v) begin if (r_n == 8'd7) cid_n <= '1; else if (r_n[7] == 1'b0 && r_n[6:0] > 7'd7) cid_n <= {cid_n[30:0], 1'b0} ^ ((cid_n[31] ^ r_b) ? 32'h04C1_1DB7 : 32'd0); end          // (bits 8 .. 127)
    case (q)
      Q_IF:                  arg <= 32'h0000_01AA;
      Q_APP, Q_APP4, Q_SEL:  arg <= {rca, 16'd0};
      Q_OP:                  arg <= {1'b0, v2, 1'b0, v2, 4'd0, 24'hFF8000};        // (block addresses, full speed for more than 32 GB, 2.7 .. 3.6 V; bit 24, the change to 1.8 V, stays 0)
      Q_BUS:                 arg <= 32'd2;
      Q_LEN:                 arg <= 32'd512;
      Q_SPEED:               arg <= 32'h80FF_FFF1;
      Q_READ:                arg <= hc ? sec_q : {sec_q[22:0], 9'd0};
      default:               arg <= '0;
    endcase
  end

  // --------------------------------------------------------------------------
  // Data: a start bit, 1024 times 4 bits (128 for the answer of CMD6), 16 bits of CRC on each line, the end bit
  // --------------------------------------------------------------------------
  typedef enum logic [2:0] { D_OFF, D_WAIT, D_DATA, D_CRC, D_END } d_t;
  typedef enum logic [3:0] { M_POLL, M_POWER, M_SEND, M_SEND2, M_CMD, M_SPEED, M_CALM, M_HIGH, M_READY, M_READ, M_AGAIN } m_t;
  d_t          dt;
  m_t          m;
  logic        d_arm, d_off, d_bad, d_ok, c_z;
  logic [9:0]  dn; logic [3:0] hi;
  sd_crc16 u_crc (.clk, .clr(dt == D_WAIT), .en(sv && (dt == D_DATA || dt == D_CRC)), .d(q_dat), .top(), .zero(c_z));
  wire         halt = (dt == D_CRC) && !room;        // (samples that are on their way still belong to the CRC)
  always_ff @(posedge clk) begin
    d_ok <= 1'b0; d_bad <= 1'b0; w_v <= 1'b0;
    if (w_v) w_a <= w_a + 7'd1;
    if (sv) case (dt)
      D_WAIT: begin dn <= '0; w_a <= '0; if (!q_dat[0]) dt <= D_DATA; end
      D_DATA: begin
        dn <= dn + 10'd1; hi <= q_dat; if (dn[0]) w_d <= {hi, q_dat, w_d[31:8]}; w_v <= (dn[2:0] == 3'd7);
        if (dn == ((q == Q_SPEED) ? 10'd127 : 10'd1023)) begin dt <= D_CRC; dn <= '0; end
      end
      D_CRC:  begin dn <= dn + 10'd1; if (dn == 10'd15) dt <= D_END; end
      D_END:  begin d_ok <= c_z && (&q_dat); d_bad <= !c_z || !(&q_dat); dt <= (q == Q_SPEED) ? D_OFF : D_WAIT; end
      default: ;
    endcase
    if (d_arm) dt <= D_WAIT;
    if (d_off || rst || !en) begin dt <= D_OFF; d_ok <= 1'b0; d_bad <= 1'b0; w_v <= 1'b0; end
  end
  assign s_ok = d_ok && (m == M_READ);

  // --------------------------------------------------------------------------
  // The steps
  // --------------------------------------------------------------------------
  logic        stop_q, bad, sp_ok;                   // the stream is to end; it ends with an error; the answer of CMD6 is complete
  logic [28:0] tm; logic over;                       // patience, or the time of a step; it is over
  logic [3:0]  ones, wk;                             // samples with all data lines at 1; periods after the last thing
  logic [1:0]  row;                                  // errors without a good sector in between
  (* ASYNC_REG = "TRUE" *) logic [2:0] cd_s;
  logic        cd_q, cd_new; logic [22:0] cd_t;      // the switch: only a change counts, it means "look again" (nothing depends on what it says)
  always_ff @(posedge clk) begin
    cd_s <= {cd_s[1:0], sd_cd_n}; cd_new <= 1'b0;
    if (cd_s[2] == cd_q) cd_t <= '0; else begin cd_t <= cd_t + 23'd1; if (cd_t == 23'(T_CD)) begin cd_q <= cd_s[2]; cd_new <= 1'b1; end end
    if (rst) begin cd_q <= 1'b0; cd_t <= '0; end
  end
  assign idle  = (m == M_READY);
  logic at_once;                                     // another sampling time: no pause before the new start
  logic [1:0] n_st;                                  // attempts that have failed. A card that only needs another sampling time is not one that does not answer
  wire   r_err = (r_arg[31:29] != 3'd0) || (r_arg[21:19] != 3'd0);   // status: out of range, address, block length, ECC, controller, general error (22 and 23 are about the command before)

  always_ff @(posedge clk) begin
    c_go <= 1'b0; d_arm <= 1'b0; d_off <= 1'b0; fail <= 1'b0;
    if (sv) ones <= !(&q_dat) ? 4'd0 : (&ones) ? ones : ones + 4'd1;
    if (tm != 29'd0 && !halt) begin tm <= tm - 29'd1; if (tm == 29'd1) over <= 1'b1; end
    want <= (m != M_POLL) && (m != M_AGAIN) && (m != M_READY || !(&wk)) && !halt;                // (some more periods after the last thing, then the clock stands still)
    if (m != M_READY) wk <= '0; else if (sv && !(&wk)) wk <= wk + 4'd1;
    if (stop) stop_q <= 1'b1;
    if (s_ok) row <= '0;
    if (d_ok) sp_ok <= 1'b1;
    if (w_v && w_a == 7'd4 && q == Q_SPEED) hs <= (w_d[3:0] == 4'd1);                            // (byte 16: function of group 1)
    case (m)
      M_POLL:  if (over) begin tm <= 29'(T_PWR); over <= 1'b0; speed <= 2'd0; m <= M_POWER; end
      M_POWER: begin rca <= '0; v2 <= 1'b0; hs <= 1'b0; q <= Q_IDLE; if (over) m <= M_SEND; end
      M_SEND:  m <= M_SEND2;                         // (arg is there two clocks after q)
      M_SEND2: begin c_go <= 1'b1; sp_ok <= 1'b0; m <= M_CMD; if (q != Q_OP && q != Q_APP) begin tm <= 29'(T_DAT); over <= 1'b0; end end
      M_CMD: begin
        if (c_sent && (q == Q_READ || q == Q_SPEED)) d_arm <= 1'b1;
        if (c_done) begin
          m <= M_SEND;
          case (q)
            Q_IDLE:  q <= Q_IF;
            Q_IF:    begin q <= Q_APP; v2 <= !c_late; tm <= 29'(T_OCR); over <= 1'b0; end        // (no answer: version 1)
            Q_APP:   q <= Q_OP;
            Q_OP:    begin q <= r_arg[31] ? Q_CID : Q_APP; hc <= r_arg[30] && v2; end
            Q_CID:   begin q <= Q_RCA; cid <= cid_n; end
            Q_RCA:   begin rca <= r_arg[31:16]; if (r_arg[31:16] != 16'd0) begin q <= Q_SEL; speed <= 2'd1; end end
            Q_SEL:   q <= Q_APP4;
            Q_APP4:  q <= Q_BUS;
            Q_BUS:   q <= Q_LEN;
            Q_LEN:   if (only25 || way == 2'd3) m <= M_CALM; else q <= Q_SPEED;
            Q_SPEED: m <= M_SPEED;
            Q_READ:  m <= M_READ;
            default: m <= M_CALM;                    // Q_STOP: whatever the answer is (there may have been nothing to stop)
          endcase
          if (q == Q_SPEED && c_late) m <= M_CALM;   // (a card of version 1.0 does not know it)
          else if (q != Q_STOP && ((c_late && q != Q_IF) || c_bad || (q == Q_IF && !c_late && r_arg[11:0] != 12'h1AA) || (q == Q_OP && !r_arg[31] && over) || (q == Q_READ && r_err))) begin
            why <= {q, 2'd0, c_late, c_bad}; n_err <= n_err + 16'd1;
            if (q == Q_READ) begin bad <= 1'b1; d_off <= 1'b1; q <= Q_STOP; m <= M_SEND; end else m <= M_AGAIN;
          end
        end else if (q == Q_SEL && over) begin why <= {q, 4'd4}; n_err <= n_err + 16'd1; m <= M_AGAIN; end          // (busy for ever)
      end
      M_SPEED: if (sp_ok) m <= M_CALM; else if (d_bad || over) begin why <= {q, 2'd1, over, d_bad}; n_err <= n_err + 16'd1; m <= M_AGAIN; end
      M_CALM:  begin ones <= '0; tm <= 29'(T_DAT); over <= 1'b0; d_off <= 1'b1; m <= M_HIGH; end
      M_HIGH:                                        // the data lines are quiet; then (at the beginning) the fast clock
        if (&ones) begin
          speed <= hs ? 2'd2 : 2'd1; ready <= 1'b1; fail <= bad; bad <= 1'b0; m <= M_READY;
          if (bad) begin row <= row + 2'd1; if (row == 2'd2) begin way <= way + 2'd1; at_once <= 1'b1; m <= M_AGAIN; end end
        end else if (over) begin why <= {q, 4'd8}; n_err <= n_err + 16'd1; fail <= bad; m <= M_AGAIN; end
      M_READY: if (go) begin sec_q <= sec; q <= Q_READ; stop_q <= 1'b0; m <= M_SEND; end
      M_READ: begin
        if (d_ok) begin tm <= 29'(T_DAT); over <= 1'b0; end
        if (d_bad || over) begin why <= {q, 2'd2, over, d_bad}; n_err <= n_err + 16'd1; bad <= 1'b1; end
        if (d_bad || over || stop_q) begin d_off <= 1'b1; q <= Q_STOP; m <= M_SEND; end
      end
      default: begin
        if (((q == Q_APP || q == Q_OP) && !why[0]) || (&n_st)) tried <= 1'b1; else n_st <= n_st + 2'd1;
        ready <= 1'b0; bad <= 1'b0; row <= '0; tm <= at_once ? 29'd0 : 29'(T_POLL); over <= at_once; at_once <= 1'b0; m <= M_POLL; end                     // M_AGAIN: from the beginning
    endcase
    if (cd_new) begin way <= '0; n_st <= '0; at_once <= 1'b0; m <= M_AGAIN; end
    if (rst || !en) begin
      m <= M_POLL; tm <= '0; over <= 1'b1; ready <= 1'b0; stop_q <= 1'b0; bad <= 1'b0; row <= '0; speed <= 2'd0; want <= 1'b0; q <= Q_IDLE; hs <= 1'b0; ones <= '0; wk <= '0; sp_ok <= 1'b0; c_go <= 1'b0; fail <= 1'b0;
    end
    if (rst) begin tried <= 1'b0; at_once <= 1'b0; n_st <= '0; way <= '0; why <= '0; n_err <= '0; hc <= 1'b0; cid <= '0; end
  end
endmodule
