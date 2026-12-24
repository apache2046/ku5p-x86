// ============================================================================
// vid_mem_port.sv — everything of the video side that lives in DDR4, on one port
//
//   vm_*  every write of the S3's video memory (64-bit rows): gathered into 32-byte lines
//   vr_*  reads of video memory past the first megabyte (CPU and drawing engine), one row at a time: 8-line read buffer with prefetch
//   sc_*  the next display line and the cursor row of the enhanced modes, into the S3's line buffer
//   ov_*  the next line of its overlay, into the overlay's line buffer (the data on sc_a, sc_d)
//   fw_*  the frame store of the HDMI output: lines written by the capture side
//   fr_*  and rows of it read back for the output
//
// Memory map (32-byte lines): 0x00000 - 0x1FFFF video memory (4 MB), 0x80000 - 0xFFFFF frame store (16 MB).
// Order: a read of video memory waits for writes of the same line that have not reached the memory controller yet; the controller keeps the
// order of accesses to one address. The display and the frame store read whatever is in memory.
// ============================================================================
module vid_afifo #(
  parameter int W  = 32,
  parameter int LD = 4                    // 2^LD entries
) (
  input  logic          wclk,
  input  logic          wrst,
  input  logic          we,               // (only while !full)
  input  logic [W-1:0]  wd,
  output logic          full,
  output logic [LD:0]   wcnt,             // entries as seen by the writer (never too small)
  input  logic          rclk,
  input  logic          rrst,
  input  logic          re,
  output logic [W-1:0]  rd,               // first word falls through
  output logic          empty
);
  (* ram_style = "distributed" *) logic [W-1:0] mem [0:(1 << LD)-1];
  logic [LD:0] wp, wg, rp, rg;
  (* ASYNC_REG = "TRUE" *) logic [LD:0] rg1, rg2, wg1, wg2;
  function automatic logic [LD:0] g2b(input logic [LD:0] g);
    logic [LD:0] b;
    b[LD] = g[LD];
    for (int i = LD - 1; i >= 0; i--) b[i] = b[i+1] ^ g[i];
    return b;
  endfunction
  wire [LD:0] wp1 = wp + (LD+1)'(1), rp1 = rp + (LD+1)'(1);
  assign wcnt  = wp - g2b(rg2);
  assign full  = wcnt[LD];
  assign empty = (rg == wg2);
  assign rd    = mem[rp[LD-1:0]];
  always_ff @(posedge wclk) begin
    if (!full) mem[wp[LD-1:0]] <= wd;     // (the free entry takes whatever is there: nobody reads it before the pointer moves; 'we' comes late, to every bit)
    if (wrst) begin wp <= '0; wg <= '0; rg1 <= '0; rg2 <= '0; end
    else begin
      rg1 <= rg; rg2 <= rg1;
      if (we) begin wp <= wp1; wg <= wp1 ^ (wp1 >> 1); end
    end
`ifdef SIMULATION
    if (!wrst && we && full) $fatal(1, "vid_afifo overflow");
`endif
  end
  always_ff @(posedge rclk) begin
    if (rrst) begin rp <= '0; rg <= '0; wg1 <= '0; wg2 <= '0; end
    else begin
      wg1 <= wg; wg2 <= wg1;
      if (re) begin rp <= rp1; rg <= rp1 ^ (rp1 >> 1); end
    end
`ifdef SIMULATION
    if (!rrst && re && empty) $fatal(1, "vid_afifo underflow");
`endif
  end
endmodule

module vid_mem_port #(
  parameter bit CLEAR = 1'b1              // clear the video memory once after configuration (0: the simulator's memory starts with zeros)
) (
  input  logic         clk,               // SoC clock
  input  logic         rst,

  // Video memory writes
  input  logic         vm_go,
  input  logic [18:0]  vm_row,
  input  logic [7:0]   vm_be,
  input  logic [63:0]  vm_wd,
  output logic         vm_room,           // at least 8 more writes may come after it falls

  // Video memory reads (vr_req is held until vr_done)
  input  logic         vr_req,
  input  logic [18:0]  vr_row,
  output logic [63:0]  vr_q,
  output logic         vr_done,

  // Display line and cursor row (addresses in 16-byte units)
  input  logic         sc_go,
  input  logic         sc_cur,
  input  logic [21:4]  sc_cur_line,
  input  logic [21:4]  sc_line,
  input  logic [8:0]   sc_beats,          // 16-byte beats, 0 = no line
  input  logic         sc_bank,
  output logic         sc_wr,
  output logic [8:0]   sc_a,
  output logic         sc_cur_wr,
  output logic [127:0] sc_d,
  input  logic         ov_go    = 1'b0,
  input  logic [21:4]  ov_line  = 18'd0,
  input  logic [8:0]   ov_beats = 9'd0,
  input  logic         ov_bank  = 1'b0,
  output logic         ov_wr,

  // HDMI frame store
  input  logic         fw_v,
  input  logic [18:0]  fw_line,
  input  logic [255:0] fw_d,
  output logic         fw_rdy,
  input  logic         fr_go,             // read fr_n lines from fr_line on; a new request replaces one that is not finished
  input  logic [18:0]  fr_line,
  input  logic [7:0]   fr_n,
  output logic         fr_v,              // one line of the current request, in order
  output logic [6:0]   fr_i,
  output logic [255:0] fr_d,
  input  logic         fr_rdy,

  // Memory controller clock: commands (taken with v_ready) and read data in order
  input  logic         ui_clk,
  input  logic         ui_rst,            // follows rst (synchronised), too
  output logic         vw_valid,
  output logic [19:0]  vw_addr,
  output logic [255:0] vw_data,
  output logic [31:0]  vw_be,
  input  logic         vw_ready,
  output logic         vq_valid,
  output logic [19:0]  vq_addr,
  input  logic         vq_ready,
  input  logic         vd_valid,
  input  logic [255:0] vd_data
);
  // --------------------------------------------------------------------------
  // 1. Writes: open line -> FIFO
  // --------------------------------------------------------------------------
  logic         wo_v;
  logic [16:0]  wo_line;
  logic [31:0]  wo_be;
  logic [255:0] wo_d;
  logic [4:0]   wo_age;
  logic         wq_we, wq_full, wq_re, wq_empty;
  logic [307:0] wq_wd, wq_rd;
  logic [4:0]   wq_cnt;
  logic         hold_wr;                  // a read waits for the open line
  logic         clr_busy;                 // video memory is being cleared after configuration

  wire        wo_same = wo_v && (wo_line == vm_row[18:2]);
  wire        wo_push = wo_v && !wq_full && (vm_go ? !wo_same : ((&wo_be) || (&wo_age) || hold_wr));
  // The frame store's writes cannot wait long (the dots of the picture come at a fixed rate): 32 entries. They get through whatever the program
  // draws: when the write FIFO is down to 7 entries they go before the next write of the video memory, which sees vm_room a clock later
  (* ram_style = "distributed" *) logic [274:0] fq [0:31];
  logic [5:0]   fq_wp, fq_rp;
  logic         fo_v;
  logic [274:0] fo_q;
  wire  [5:0]   fq_cnt = fq_wp - fq_rp;
  wire          fw_take = fo_v && !clr_busy && !wo_push && (wq_cnt <= 5'd7);
  wire          fq_pop  = (fq_cnt != 6'd0) && (!fo_v || fw_take);
  assign fw_rdy = !fq_cnt[5];
  always_ff @(posedge clk) begin
    if (fw_v && fw_rdy) fq[fq_wp[4:0]] <= {fw_line, fw_d};
    if (fq_pop) fo_q <= fq[fq_rp[4:0]];
    if (rst) begin fq_wp <= 6'd0; fq_rp <= 6'd0; fo_v <= 1'b0; end
    else begin
      if (fw_v && fw_rdy) fq_wp <= fq_wp + 6'd1;
      if (fq_pop) fq_rp <= fq_rp + 6'd1;
      fo_v <= fq_pop || (fo_v && !fw_take);
    end
  end

  // Clear the 4 MB once after configuration: the S3's on-chip copy starts with zeros, too
  logic        clr_done = !CLEAR;
  logic [17:0] clr_a = 18'd0;
  assign clr_busy = !clr_done;
  wire         clr_we = clr_busy && !rst && !wq_full;
  always_ff @(posedge clk)
    if (rst) clr_a <= 18'd0;                               // (lines in the FIFO are lost with the reset: start again)
    else if (clr_we) begin
      clr_a <= clr_a + 18'd1;
      if (clr_a == 18'h1FFFF) clr_done <= 1'b1;
    end

  assign wq_we = clr_we || wo_push || fw_take;
  assign wq_wd = clr_busy ? {2'b00, clr_a, 32'hFFFF_FFFF, 256'd0} : wo_push ? {3'b000, wo_line, wo_be, wo_d} : {1'b1, fo_q[274:256], 32'hFFFF_FFFF, fo_q[255:0]};
  always_ff @(posedge clk) begin
    vm_room <= !clr_busy && (wq_cnt <= 5'd7);
    if (rst) begin
      wo_v    <= 1'b0;
      wo_age  <= 5'd0;
      vm_room <= 1'b0;
    end else begin
      if (vm_go) begin
        wo_v    <= 1'b1;
        wo_line <= vm_row[18:2];
        wo_age  <= 5'd0;
        for (int i = 0; i < 32; i++) begin
          if ((vm_row[1:0] == 2'(i / 8)) && vm_be[i % 8]) begin
            wo_be[i]        <= 1'b1;
            wo_d[8*i +: 8]  <= vm_wd[8*(i % 8) +: 8];
          end else if (!wo_same) wo_be[i] <= 1'b0;
        end
      end else begin
        if (wo_push) wo_v <= 1'b0;
        if (!(&wo_age)) wo_age <= wo_age + 5'd1;
      end
    end
`ifdef SIMULATION
    if (!rst && vm_go && wo_v && !wo_same && wq_full) $fatal(1, "vid_mem_port: write lost");
`endif
  end
  vid_afifo #(.W(308), .LD(4)) u_wq (.wclk(clk), .wrst(rst), .we(wq_we), .wd(wq_wd), .full(wq_full), .wcnt(wq_cnt),
                                 .rclk(ui_clk), .rrst(ui_rst), .re(wq_re), .rd(wq_rd), .empty(wq_empty));
  assign vw_valid = !wq_empty;
  assign {vw_addr, vw_be, vw_data} = wq_rd;
  assign wq_re = vw_valid && vw_ready;

  // Lines in the write FIFO (as the writer sees it) for the order of reads
  logic [16:0] wt_line [0:15];
  logic [15:0] wt_vid;
  logic [3:0]  wt_wp;
  always_ff @(posedge clk)
    if (rst) begin wt_wp <= 4'd0; wt_vid <= 16'd0; end
    else if (wq_we) begin wt_line[wt_wp] <= wq_wd[304:288]; wt_vid[wt_wp] <= !wq_wd[307]; wt_wp <= wt_wp + 4'd1; end
  // The line that is needed and the next prefetch line are checked. (A slot is in the FIFO when it is one of the last wq_cnt ones)
  logic [16:0] ck_vl, ck_pf;
  logic        dep_vl, dep_pf;
  always_comb begin
    logic in_q;
    dep_vl = (wo_v && (wo_line == ck_vl)) || (vm_go && (vm_row[18:2] == ck_vl));
    dep_pf = (wo_v && (wo_line == ck_pf)) || (vm_go && (vm_row[18:2] == ck_pf));
    for (int j = 0; j < 16; j++) begin
      in_q = wt_vid[j] && ({1'b0, 4'(wt_wp - 4'd1 - 4'(j))} < wq_cnt);
      if (in_q && (wt_line[j] == ck_vl)) dep_vl = 1'b1;
      if (in_q && (wt_line[j] == ck_pf)) dep_pf = 1'b1;
    end
  end

  // --------------------------------------------------------------------------
  // 2. Reads: requesters -> FIFO; at most 16 lines on the way (the size of the answer FIFO)
  // --------------------------------------------------------------------------
  typedef enum logic [2:0] {O_SC = 3'd0, O_CUR = 3'd1, O_VR = 3'd2, O_FR = 3'd3, O_OV = 3'd4} own_t;
  typedef struct packed {
    own_t       own;
    logic       ep;                       // display / frame store: request generation, older ones are dropped
    logic [7:0] idx;                      // display: line number, frame store: line number, vr: buffer slot
  } tag_t;
  logic         rq_we, rq_full, rq_re, rq_empty, ds_we, ds_re, ds_empty, ds_full;
  logic [19:0]  rq_wd, rq_rd;
  logic [4:0]   rq_cnt, ds_cnt, fly;
  logic [255:0] ds_rd;
  tag_t         tg_mem [0:15];
  logic [3:0]   tg_wp, tg_rp;
  tag_t         tg_wd;
  wire tag_t    tg = tg_mem[tg_rp];

  // 2a. Display line
  logic        sc_act, sc_ep, sc_half, sc_bk, cu_act, cu_half;
  logic [16:0] sc_ln, cu_ln;
  logic [7:0]  sc_i, sc_n;                // lines requested / wanted
  logic [8:0]  sc_nb;
  // 2a'. Overlay line
  logic        ov_act, ov_ep, ov_half, ov_bk;
  logic [16:0] ov_ln;
  logic [7:0]  ov_i, ov_n;
  logic [8:0]  ov_nb;
  // 2b. Frame store
  logic        fr_act, fr_ep;
  logic [18:0] fr_ln;
  logic [7:0]  fr_k, fr_cnt;
  // 2c. Video memory reads: 8 lines
  logic [7:0]  rb_v, rb_p, rb_x;          // valid, on the way, on the way but written meanwhile
  logic [16:0] rb_t [0:7];
  logic [255:0] rb_d [0:7];
  logic [2:0]  rb_nx;
  logic [16:0] vl_last;                   // last line read
  logic        vl_dir;                    // direction of the last two neighbouring lines
  logic [2:0]  pf_k;                      // next prefetch distance (0 = none)
  wire  [16:0] vl = vr_row[18:2];
  logic        vr_hit, vr_pend;
  logic [2:0]  vr_slot;
  always_comb begin
    vr_hit = 1'b0; vr_pend = 1'b0; vr_slot = 3'd0;
    for (int i = 0; i < 8; i++)
      if ((rb_v[i] || (rb_p[i] && !rb_x[i])) && (rb_t[i] == vl)) begin
        vr_hit = rb_v[i]; vr_pend = !rb_v[i]; vr_slot = 3'(i);
      end
  end
  wire         vr_need = vr_req && !vr_done && !vr_hit && !vr_pend;
  assign hold_wr = vr_need && wo_v && (wo_line == vl);
  wire [16:0]  pf_ln   = vl_dir ? (vl_last - 17'(pf_k)) : (vl_last + 17'(pf_k));
  logic        pf_have;                   // (or cannot be read now: skipped)
  assign ck_vl = vl;
  assign ck_pf = pf_ln;
  always_comb begin
    pf_have = dep_pf;
    for (int i = 0; i < 8; i++) if ((rb_v[i] || rb_p[i]) && (rb_t[i] == pf_ln)) pf_have = 1'b1;
  end
  // the slot that is replaced next must not be on the way
  wire         rb_free = !rb_p[rb_nx];
  wire         rd_ok   = !rq_full && (fly <= 5'd14) && !rst;
  wire         go_vr   = rd_ok && vr_need && !dep_vl && rb_free;
  wire         go_cu   = rd_ok && !go_vr && cu_act;
  wire         go_sc   = rd_ok && !go_vr && !cu_act && sc_act;
  wire         go_ov   = rd_ok && !go_vr && !cu_act && !sc_act && ov_act;
  wire         go_fr   = rd_ok && !go_vr && !cu_act && !sc_act && !ov_act && fr_act;
  wire         go_pf   = rd_ok && !vr_need && !cu_act && !sc_act && !ov_act && !fr_act && (pf_k != 3'd0) && !pf_have && rb_free;
  assign rq_we = go_vr || go_cu || go_sc || go_ov || go_fr || go_pf;
  always_comb begin
    tg_wd = '{own: O_VR, ep: 1'b0, idx: {5'd0, rb_nx}};
    rq_wd = {3'b000, go_vr ? vl : pf_ln};
    if (go_cu)      begin tg_wd = '{own: O_CUR, ep: sc_ep, idx: 8'd0};         rq_wd = {3'b000, cu_ln}; end
    else if (go_sc) begin tg_wd = '{own: O_SC,  ep: sc_ep, idx: sc_i};         rq_wd = {3'b000, sc_ln}; end
    else if (go_ov) begin tg_wd = '{own: O_OV,  ep: ov_ep, idx: ov_i};         rq_wd = {3'b000, ov_ln}; end
    else if (go_fr) begin tg_wd = '{own: O_FR,  ep: fr_ep, idx: fr_k};         rq_wd = {1'b1, fr_ln}; end
  end
  vid_afifo #(.W(20), .LD(4)) u_rq (.wclk(clk), .wrst(rst), .we(rq_we), .wd(rq_wd), .full(rq_full), .wcnt(rq_cnt),
                                .rclk(ui_clk), .rrst(ui_rst), .re(rq_re), .rd(rq_rd), .empty(rq_empty));
  assign vq_valid = !rq_empty;
  assign vq_addr  = rq_rd;
  assign rq_re    = vq_valid && vq_ready;
  assign ds_we    = vd_valid;
  vid_afifo #(.W(256), .LD(4)) u_ds (.wclk(ui_clk), .wrst(ui_rst), .we(ds_we), .wd(vd_data), .full(ds_full), .wcnt(ds_cnt),
                                 .rclk(clk), .rrst(rst), .re(ds_re), .rd(ds_rd), .empty(ds_empty));

  // Answers: a display line takes two clocks (two beats of the line buffer), the others one
  logic       ds_2nd;
  wire        an_v  = !ds_empty;
  wire        an_ov = an_v && (tg.own == O_OV) && (tg.ep == ov_ep);
  wire        an_ln = an_v && (tg.own == O_SC) && (tg.ep == sc_ep) || an_ov;
  wire        ln_h  = an_ov ? ov_half : sc_half;
  wire [8:0]  sc_b0 = {tg.idx, 1'b0} - {8'd0, ln_h};          // beat number of the line's first half (-1: before the display line)
  wire        ln_wr = an_ln && !(!ds_2nd && (tg.idx == 8'd0) && ln_h) && ((sc_b0 + {8'd0, ds_2nd}) < (an_ov ? ov_nb : sc_nb));
  wire        an_fr = an_v && (tg.own == O_FR) && (tg.ep == fr_ep);
  assign ds_re = an_v && (an_ln ? ds_2nd : an_fr ? fr_rdy : 1'b1);
  assign fr_v  = an_fr;
  assign fr_i  = tg.idx[6:0];
  assign fr_d  = ds_rd;

  always_ff @(posedge clk) begin
    // display line and cursor: registered towards the line buffer
    sc_wr     <= ln_wr && !an_ov;
    ov_wr     <= ln_wr && an_ov;
    sc_a      <= {an_ov ? ov_bk : sc_bk, 8'(sc_b0 + {8'd0, ds_2nd})};
    sc_cur_wr <= an_v && (tg.own == O_CUR) && (tg.ep == sc_ep);
    sc_d      <= ((tg.own == O_CUR) ? cu_half : ds_2nd) ? ds_rd[255:128] : ds_rd[127:0];
    if (an_v && (tg.own == O_VR)) rb_d[tg.idx[2:0]] <= ds_rd;
    if (rq_we) tg_mem[tg_wp] <= tg_wd;
    vr_q <= rb_d[vr_slot][64*vr_row[1:0] +: 64];
    if (rst) begin
      {sc_act, sc_ep, cu_act, fr_act, fr_ep, ds_2nd, vr_done, vl_dir, sc_wr, sc_cur_wr, ov_wr, ov_act, ov_ep, ov_half, ov_bk} <= '0;
      ov_i <= 8'd0; ov_n <= 8'd0; ov_nb <= 9'd0;
      rb_v <= 8'd0; rb_p <= 8'd0; rb_x <= 8'd0; rb_nx <= 3'd0; pf_k <= 3'd0; fly <= 5'd0; tg_wp <= 4'd0; tg_rp <= 4'd0;
      sc_i <= 8'd0; sc_n <= 8'd0; sc_nb <= 9'd0; sc_half <= 1'b0; sc_bk <= 1'b0; cu_half <= 1'b0; fr_k <= 8'd0; fr_cnt <= 8'd0; vl_last <= 17'd0;
    end else begin
      fly <= fly + {4'd0, rq_we} - {4'd0, ds_re};
      if (rq_we) tg_wp <= tg_wp + 4'd1;
      if (ds_re) tg_rp <= tg_rp + 4'd1;
      ds_2nd <= an_ln && !ds_2nd;

      // display line
      if (sc_go) begin
        sc_ep   <= !sc_ep;
        sc_act  <= (sc_beats != 9'd0);
        sc_ln   <= sc_line[21:5];
        sc_half <= sc_line[4];
        sc_bk   <= sc_bank;
        sc_nb   <= sc_beats;
        sc_i    <= 8'd0;
        sc_n    <= 8'((10'(sc_beats) + 10'(sc_line[4]) + 10'd1) >> 1);
        cu_act  <= sc_cur;
        cu_ln   <= sc_cur_line[21:5];
        cu_half <= sc_cur_line[4];
        if (!an_ov) ds_2nd <= 1'b0;
      end else begin
        if (go_cu) cu_act <= 1'b0;
        if (go_sc) begin
          sc_i  <= sc_i + 8'd1;
          sc_ln <= sc_ln + 17'd1;
          if (8'(sc_i + 8'd1) == sc_n) sc_act <= 1'b0;
        end
      end

      // overlay line
      if (ov_go) begin
        ov_ep   <= !ov_ep;
        ov_act  <= (ov_beats != 9'd0);
        ov_ln   <= ov_line[21:5];
        ov_half <= ov_line[4];
        ov_bk   <= ov_bank;
        ov_nb   <= ov_beats;
        ov_i    <= 8'd0;
        ov_n    <= 8'((10'(ov_beats) + 10'(ov_line[4]) + 10'd1) >> 1);
        if (an_ov) ds_2nd <= 1'b0;
      end else if (go_ov) begin
        ov_i  <= ov_i + 8'd1;
        ov_ln <= ov_ln + 17'd1;
        if (8'(ov_i + 8'd1) == ov_n) ov_act <= 1'b0;
      end

      // frame store
      if (fr_go) begin
        fr_ep  <= !fr_ep;
        fr_act <= (fr_n != 8'd0);
        fr_ln  <= fr_line;
        fr_k   <= 8'd0;
        fr_cnt <= fr_n;
      end else if (go_fr) begin
        fr_k  <= fr_k + 8'd1;
        fr_ln <= fr_ln + 19'd1;
        if (8'(fr_k + 8'd1) == fr_cnt) fr_act <= 1'b0;
      end

      // video memory reads
      vr_done <= vr_req && !vr_done && vr_hit && !(vm_go && (vm_row[18:2] == vl));
      if (vr_req && !vr_done && vr_hit) begin
        if (vl != vl_last) begin
          vl_last <= vl;
          if (vl == 17'(vl_last + 17'd1))      begin vl_dir <= 1'b0; pf_k <= 3'd1; end
          else if (vl == 17'(vl_last - 17'd1)) begin vl_dir <= 1'b1; pf_k <= 3'd1; end
          else                                 pf_k <= 3'd0;
        end else if (pf_k != 3'd0) begin
          if (go_pf || (pf_have && !vr_need)) pf_k <= (pf_k == 3'd4) ? 3'd0 : (pf_k + 3'd1);
        end
      end else if ((pf_k != 3'd0) && (go_pf || (pf_have && !vr_need))) pf_k <= (pf_k == 3'd4) ? 3'd0 : (pf_k + 3'd1);
      if (go_vr || go_pf) begin
        rb_t[rb_nx] <= go_vr ? vl : pf_ln;
        rb_v[rb_nx] <= 1'b0;
        rb_p[rb_nx] <= 1'b1;
        rb_x[rb_nx] <= 1'b0;
        rb_nx       <= rb_nx + 3'd1;
      end
      if (an_v && (tg.own == O_VR)) begin
        rb_p[tg.idx[2:0]] <= 1'b0;
        rb_v[tg.idx[2:0]] <= !rb_x[tg.idx[2:0]] && !(vm_go && (vm_row[18:2] == rb_t[tg.idx[2:0]]));
      end
      // a write makes a buffered copy stale
      if (vm_go)
        for (int i = 0; i < 8; i++)
          if (rb_t[i] == vm_row[18:2]) begin
            rb_v[i] <= 1'b0;
            if (rb_p[i]) rb_x[i] <= 1'b1;
          end
    end
`ifdef SIMULATION
    if (!rst && (fly > 5'd16)) $fatal(1, "vid_mem_port: too many reads on the way");
`endif
  end
endmodule
