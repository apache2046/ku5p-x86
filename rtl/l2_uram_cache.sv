// ============================================================================
// l2_uram_cache.sv - 1 MiB 4-way second-level cache (URAM), pipelined
//
// A lookup can start in every clock:  S0 address to the tag BRAM  S1 tag / data arrays are read  S2 compare  S3 act
// Sources in this order: read of the L1D, read of the L1I, write-back of an L1D line (posted, one line is buffered here), prefetch candidate.
//   read hit      the line goes to the L1 in S3 (three clocks after S0)
//   miss          an entry in the fill queue (4 entries, in the order in which the DDR4 answers). The new tag is written at once, a modified old line goes to
//                 the write-back buffer; the L1 goes on waiting and gets the line when the fill that brings it arrives (whoever asked for it).
//   fill          the line is written into the URAM in the clock after its arrival (own write port) and goes to the waiting L1 in the same clock
//   no room       nothing is changed, the request is looked up again, and it is the next one to get the room
// A set is locked while a lookup or a fill for it is under way or a posted write for it waits: every lookup sees complete tags and data. A request whose set is
// locked by a fill goes through the pipeline once without effect ("touch"), so that the stream detection sees it in time.
//
// Prefetch: second misses of the L1D (hum_pf_*, 2 entries), and 4 streams with a stride of -64..+63 lines within a page of 4 KiB; streams of consecutive lines run
// up to 3 lines ahead. Candidates only replace unmodified lines and leave one entry of the fill queue free. An L1D prefetch (d_is_pf) that misses is answered at
// once (d_pf_miss) and goes on as a candidate.
// mem_pipe_en = 0: one command at a time, mem_ack answers writes and brings the data of reads.
// ============================================================================
module l2_uram_cache (
  input  logic         clk,
  input  logic         rst,

  // L1D port (higher priority)
  input  logic         d_req,
  input  logic         d_wr,
  input  logic         d_is_pf,       // v6.4: 1=L1D L2-hit-only prefetch (abort on L2 miss!)
  input  logic [31:5]  d_addr,
  input  logic [255:0] d_wdata,
  output logic         d_ack,
  output logic         d_ack_may,     // from registers: this clock may bring the answer to a read (it need not: the lookup may miss)
  output logic         d_pf_miss,     // v6.4: 1 w/ d_ack -> L1D prefetch missed L2 (aborted)
  output logic [255:0] d_rdata,

  // High-priority 2nd-Demand-Miss MLP Prefetch Hint from L1D Hit-Under-Miss
  input  logic         hum_pf_valid,
  input  logic [31:5]  hum_pf_addr,

  // L1I port
  input  logic         i_req,
  input  logic [31:5]  i_addr,
  output logic         i_ack,
  output logic [255:0] i_rdata,

  // External Backing Memory (DDR4 / System RAM) 256-bit Port
  output logic         mem_req,
  output logic         mem_wr,
  output logic [31:5]  mem_addr,
  output logic [255:0] mem_wdata,
  input  logic         mem_ack,
  input  logic [255:0] mem_rdata,
  input  logic         mem_pipe_en,
  input  logic         mem_cmd_ack,
  input  logic         mem_rd_valid,

  // Performance Counters & Hardware PMU
  output logic [31:0]  cnt_l2_hits,
  output logic [31:0]  cnt_l2_misses,
  output logic         pmu_l2_miss_cyc
);

  localparam int SETS     = 8192;
  localparam int IDX_BITS = 13; // addr[17:5]
  localparam int TAG_BITS = 14; // addr[31:18]

  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w0 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w1 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w2 [0:SETS-1];
  (* ram_style = "ultra", cascade_height = 1 *) logic [255:0] l2_data_w3 [0:SETS-1];

  (* ram_style = "block", cascade_height = 1 *) logic [63:0]  l2_tags [0:SETS-1];   // 4 x {valid, modified, tag}
  (* ram_style = "block" *)                     logic [2:0]   l2_plru [0:SETS-1];

  logic                scrub_q;         // after reset: the tags are cleared
  logic [IDX_BITS-1:0] scrub_cnt;

  // ---- Lookups in S1, S2, S3 ----
  typedef struct packed {
    logic        v;
    logic        rd;                    // read of an L1 (l1pf: prefetch of the L1D; i: from the L1I)
    logic        i;
    logic        l1pf;
    logic        tch;                   // only for the stream detection
    logic        wr;                    // the posted write
    logic        str;                   // prefetch candidate of a stream (neither rd, tch nor wr: a candidate)
    logic [31:5] a;
  } op_t;
  op_t                 s1_q, s2_q, s3_q;
  logic                s3_hit_q, s3_vd_q, s3_cln_q;   // hit; the way to replace is modified; there is an unmodified way
  (* max_fanout = 64 *) logic [1:0] s3_way_q;         // way that hit or will be replaced
  logic [TAG_BITS-1:0] s3_vtag_q;
  logic [63:0]         s3_tags_q;
  logic [2:0]          s3_plru_q;

  // ---- Requests ----
  logic                d_wack_q;        // the write-back has been taken
  logic [6:0]          i_age_q;         // clocks that the L1I has waited; at 127 nothing new of the L1D is taken (all of them may want the same set)
  wire                 i_first = &i_age_q;
  logic                d_bsy_q, i_bsy_q, w_bsy_q;     // its lookup is in S1..S3
  logic                d_lk_q, i_lk_q, w_lk_q;        // its set was locked in the last clock: the others go first
  logic                d_fl_q, i_fl_q;                // ... by a fill
  logic                d_tr_q, i_tr_q;                // the stream detection has seen it
  logic                pw_v_q;          // posted write
  logic [31:5]         pw_a_q;
  logic [255:0]        pw_d_q;
  logic                pw_go_q;         // its tag is written, the data wait for the write port of the URAM
  logic [1:0]          pw_way_q;
  typedef enum logic [1:0] { RS_NONE, RS_D, RS_I, RS_W } rs_t;
  rs_t                 rs_q;            // this request was refused (no entry or no write-back buffer free): it is the next one to get them
  logic                p_v_q, p_str_q;  // prefetch candidate
  logic [31:5]         p_a_q;

  // ---- Fill queue ----
  logic [3:0]          f_v_q, f_dem_q;  // f_dem: a request of an L1 missed
  logic [31:5]         f_a_q [0:3];
  logic [1:0]          f_w_q [0:3];
  logic [2:0]          f_hd_q, f_sn_q, f_tl_q;        // next answer, next command, next free entry
  logic [2:0]          f_cnt_q;
  logic                fill_dm_q, fill_im_q;          // the line in uram_wd_q is the one the L1D / L1I waits for

  // ---- Write-back buffer, command to the memory ----
  logic                wb_v_q, wb_sn_q; // valid, its command has been given
  logic [2:0]          wb_age_q;        // it waits for the reads, but not for more than 7 clocks
  logic [31:5]         wb_a_q;
  logic [255:0]        wb_d_q;
  logic                mc_v_q, mc_wr_q;
  logic [31:5]         mc_a_q;

  wire rdv_c  = mem_pipe_en ? mem_rd_valid : (mem_ack && mc_v_q && !mc_wr_q);   // the line of entry f_hd_q is there
  wire cack_c = mem_pipe_en ? mem_cmd_ack  : mem_ack;

  // --------------------------------------------------------------------------
  // S0: select a request
  // --------------------------------------------------------------------------
  function automatic logic in_pipe(input logic [17:5] x);
    return (s1_q.v && !s1_q.tch && (s1_q.a[17:5] == x)) || (s2_q.v && !s2_q.tch && (s2_q.a[17:5] == x)) || (s3_q.v && !s3_q.tch && (s3_q.a[17:5] == x));
  endfunction
  function automatic logic in_fill(input logic [17:5] x);
    return (f_v_q[0] && (f_a_q[0][17:5] == x)) || (f_v_q[1] && (f_a_q[1][17:5] == x)) || (f_v_q[2] && (f_a_q[2][17:5] == x)) || (f_v_q[3] && (f_a_q[3][17:5] == x));
  endfunction

  wire d_rq  = d_req && !d_wr && !scrub_q;
  wire i_rq  = i_req && !scrub_q;
  wire d_flk = in_fill(d_addr[17:5]);
  wire i_flk = in_fill(i_addr[17:5]);
  wire d_ipl = in_pipe(d_addr[17:5]);
  wire d_lk  = d_ipl || d_flk || (wb_v_q && (wb_a_q == d_addr)) || (pw_v_q && (pw_a_q[17:5] == d_addr[17:5]));
  // (a write-back that is just being taken counts too: a read of the L1I that starts now would be answered behind it with the old line)
  wire i_lk  = in_pipe(i_addr[17:5]) || i_flk || (wb_v_q && (wb_a_q == i_addr)) || (pw_v_q && (pw_a_q[17:5] == i_addr[17:5])) ||
               (d_req && d_wr && !i_first && (d_addr[17:5] == i_addr[17:5]));
  wire w_lk  = in_pipe(pw_a_q[17:5]) || in_fill(pw_a_q[17:5]) || (wb_v_q && (wb_a_q == pw_a_q));
  wire p_lk  = in_pipe(p_a_q[17:5])  || in_fill(p_a_q[17:5])  || (wb_v_q && (wb_a_q == p_a_q)) || (pw_v_q && (pw_a_q[17:5] == p_a_q[17:5]));

  // Entries of the fill queue that are used or may be used by a lookup under way
  wire       s1_f   = s1_q.v && !s1_q.tch && !s1_q.wr;
  wire       s2_f   = s2_q.v && !s2_q.tch && !s2_q.wr;
  wire       s3_f   = s3_q.v && !s3_q.tch && !s3_q.wr;
  wire       p_room = ({1'b0, f_cnt_q} + {3'd0, s1_f} + {3'd0, s2_f} + {3'd0, s3_f}) <= 4'd2;

  // (the answer to a request needs no test here: its lookup is still marked as under way, or its set was locked in the last clock)
  wire       go_d   = d_rq && !i_first && !d_bsy_q && (!d_lk_q || (d_fl_q && !d_tr_q));
  wire       go_i   = !go_d && i_rq && !i_bsy_q && (!i_lk_q || (i_fl_q && !i_tr_q));
  wire       w_rdy  = pw_v_q && !w_bsy_q && !w_lk_q;
  wire       go_w   = !go_d && !go_i && w_rdy;
  wire       go_p   = !go_d && !go_i && !w_rdy && p_v_q && p_room && !i_first;
  wire       pw_new = d_req && d_wr && !pw_v_q && !i_first && !scrub_q && !d_ipl;       // write-back of the L1D is taken (not while its set is looked up)
  wire       in_d   = go_d && !d_lk_q && !d_lk;                      // the request itself (not a touch) enters
  wire       in_i   = go_i && !i_lk_q && !i_lk;
  wire       in_w   = go_w && !w_lk;
  wire [31:5] s0_a  = go_d ? d_addr : go_i ? i_addr : go_w ? pw_a_q : p_a_q;

  // --------------------------------------------------------------------------
  // Arrays
  // --------------------------------------------------------------------------
  logic [63:0]         tag_rd_r1, tag_rd_r2;
  logic                tag_we;
  logic [IDX_BITS-1:0] tag_widx;
  logic [63:0]         tag_wdata;
  logic [2:0]          plru_rd_q;
  logic                plru_we;
  logic [2:0]          plru_wdata;

  always_ff @(posedge clk) begin
    if (tag_we) l2_tags[tag_widx] <= tag_wdata;
    tag_rd_r1 <= l2_tags[s0_a[17:5]];
    tag_rd_r2 <= tag_rd_r1;
    if (plru_we) l2_plru[tag_widx] <= plru_wdata;
    plru_rd_q <= l2_plru[s1_q.a[17:5]];
  end

  logic                                      uram_re_q;
  logic [3:0]                                uram_we_q;
  (* max_fanout = 8 *)  logic [IDX_BITS-1:0] uram_ra0_q, uram_ra1_q, uram_ra2_q, uram_ra3_q;
  (* max_fanout = 8 *)  logic [IDX_BITS-1:0] uram_wa0_q, uram_wa1_q, uram_wa2_q, uram_wa3_q;
  (* max_fanout = 32 *) logic [255:0]        uram_wd_q;
  logic [255:0] dout_w0_r1, dout_w1_r1, dout_w2_r1, dout_w3_r1;
  logic [255:0] dout_w0_r2, dout_w1_r2, dout_w2_r2, dout_w3_r2;

  always_ff @(posedge clk) begin
    if (uram_we_q[0]) l2_data_w0[uram_wa0_q] <= uram_wd_q;
    if (uram_re_q)    dout_w0_r1 <= l2_data_w0[uram_ra0_q];
    dout_w0_r2 <= dout_w0_r1;
  end
  always_ff @(posedge clk) begin
    if (uram_we_q[1]) l2_data_w1[uram_wa1_q] <= uram_wd_q;
    if (uram_re_q)    dout_w1_r1 <= l2_data_w1[uram_ra1_q];
    dout_w1_r2 <= dout_w1_r1;
  end
  always_ff @(posedge clk) begin
    if (uram_we_q[2]) l2_data_w2[uram_wa2_q] <= uram_wd_q;
    if (uram_re_q)    dout_w2_r1 <= l2_data_w2[uram_ra2_q];
    dout_w2_r2 <= dout_w2_r1;
  end
  always_ff @(posedge clk) begin
    if (uram_we_q[3]) l2_data_w3[uram_wa3_q] <= uram_wd_q;
    if (uram_re_q)    dout_w3_r1 <= l2_data_w3[uram_ra3_q];
    dout_w3_r2 <= dout_w3_r1;
  end

  logic [255:0] dout_sel;                 // S3: the line of way s3_way_q (hit, or the old line)
  always_comb begin
    case (s3_way_q)
      2'd0:    dout_sel = dout_w0_r2;
      2'd1:    dout_sel = dout_w1_r2;
      2'd2:    dout_sel = dout_w2_r2;
      default: dout_sel = dout_w3_r2;
    endcase
  end

  // --------------------------------------------------------------------------
  // S2: compare
  // --------------------------------------------------------------------------
  logic [3:0]          w_val, w_dir, w_hit;
  logic [TAG_BITS-1:0] w_tag [0:3];
  logic                any_hit;
  logic [1:0]          hit_way, victim_way, new_way;
  always_comb begin
    for (int w = 0; w < 4; w++) begin
      w_tag[w] = tag_rd_r2[w*16 +: TAG_BITS];
      w_dir[w] = tag_rd_r2[w*16 + 14];
      w_val[w] = tag_rd_r2[w*16 + 15];
      w_hit[w] = w_val[w] && (w_tag[w] == s2_q.a[31:18]);
    end
    any_hit  = |w_hit;
    hit_way  = w_hit[0] ? 2'd0 : w_hit[1] ? 2'd1 : w_hit[2] ? 2'd2 : 2'd3;
    if (!w_val[0])      victim_way = 2'd0;
    else if (!w_val[1]) victim_way = 2'd1;
    else if (!w_val[2]) victim_way = 2'd2;
    else if (!w_val[3]) victim_way = 2'd3;
    else                victim_way = plru_rd_q[0] ? {1'b1, plru_rd_q[2]} : {1'b0, plru_rd_q[1]};
  end
  wire       s2_dem   = (s2_q.rd && !s2_q.l1pf) || s2_q.wr;          // may replace a modified line
  wire [3:0] w_clean  = ~(w_val & w_dir);
  wire [1:0] cln_way  = w_clean[victim_way] ? victim_way : w_clean[0] ? 2'd0 : w_clean[1] ? 2'd1 : w_clean[2] ? 2'd2 : 2'd3;
  assign     new_way  = s2_dem ? victim_way : cln_way;

  function automatic logic [2:0] next_plru(input logic [2:0] old_p, input logic [1:0] used_w);
    logic [2:0] n;
    n = old_p;
    n[0] = ~used_w[1];
    if (!used_w[1]) n[1] = ~used_w[0];
    else            n[2] = ~used_w[0];
    return n;
  endfunction

  // --------------------------------------------------------------------------
  // S3: act
  // --------------------------------------------------------------------------
  wire s3_rhit  = s3_q.v && s3_q.rd && s3_hit_q && !fill_dm_q && !fill_im_q;                    // (one way for the data: a fill for the other L1 goes first)
  wire s3_pfm   = s3_q.v && s3_q.rd && s3_q.l1pf && !s3_hit_q;
  wire s3_bg    = !s3_q.rd || s3_q.l1pf;                                                        // nobody waits for it
  wire rs_t s3_who = s3_q.wr ? RS_W : s3_q.i ? RS_I : RS_D;
  wire s3_turn  = (rs_q == RS_NONE) || (rs_q == s3_who);
  wire s3_alloc = s3_f && !s3_hit_q && (s3_bg ? (s3_cln_q && (f_cnt_q <= 3'd2)) : (s3_turn && (f_cnt_q <= 3'd3) && (!s3_vd_q || !wb_v_q)));
  wire s3_wdo   = s3_q.v && s3_q.wr && (s3_hit_q || !s3_vd_q || (s3_turn && !wb_v_q));
  wire s3_dem   = s3_q.v && (s3_q.wr || (s3_q.rd && !s3_q.l1pf));
  wire s3_ref   = s3_dem && !s3_hit_q && !s3_alloc && !s3_wdo;                                  // refused
  wire pw_wr    = (s3_wdo || pw_go_q) && !rdv_c;                                                // (rdv_c: the write port of the URAM is taken in the next clock)
  wire s3_evict = s3_vd_q && !s3_hit_q && ((s3_alloc && !s3_bg) || s3_wdo);

  always_comb begin
    tag_we     = scrub_q || s3_alloc || s3_wdo;
    tag_widx   = scrub_q ? scrub_cnt : s3_q.a[17:5];
    tag_wdata  = s3_tags_q;
    tag_wdata[s3_way_q*16 +: 16] = {1'b1, s3_q.wr, s3_q.a[31:18]};
    if (scrub_q) tag_wdata = 64'd0;
    plru_we    = scrub_q || s3_alloc || s3_wdo || (s3_q.v && s3_q.rd && s3_hit_q);
    plru_wdata = scrub_q ? 3'd0 : next_plru(s3_plru_q, s3_way_q);
  end

  // The line that arrives answers the L1 that waits for it, unless a newer version waits in the posted write (then the request is looked up behind it)
  wire [31:5] f_ha    = f_a_q[f_hd_q[1:0]];
  wire        f_newer = (pw_v_q && (pw_a_q == f_ha)) || (d_req && d_wr && (d_addr == f_ha));
  wire        fill_dm_c = rdv_c && d_rq && (d_addr == f_ha) && !f_newer;
  wire        fill_im_c = rdv_c && i_rq && (i_addr == f_ha) && !f_newer;
  assign d_ack     = d_wack_q || fill_dm_q || (!s3_q.i && (s3_rhit || s3_pfm));
  assign d_ack_may = fill_dm_q || (s3_q.v && s3_q.rd && !s3_q.i);
  assign d_pf_miss = s3_pfm;
  assign i_ack     = fill_im_q || (s3_q.i && s3_rhit);
  (* max_fanout = 64 *) logic fill_sel_q;                                                       // fill_dm_q || fill_im_q
  wire [255:0] rdata_c = fill_sel_q ? uram_wd_q : dout_sel;
  assign d_rdata   = rdata_c;
  assign i_rdata   = rdata_c;
  assign pmu_l2_miss_cyc = |(f_v_q & f_dem_q);

  // Commands to the memory: fills in the order of the queue, then the write-back. The first one goes out in the clock in which it is found in S3.
  wire f_uns  = (f_sn_q != f_tl_q);
  wire wb_uns = wb_v_q && !wb_sn_q;
  wire mc_wb  = wb_uns && (!f_uns || (&wb_age_q));      // the next command is the write-back
  wire mc_dir = s3_alloc && !mc_v_q && !f_uns && !mc_wb_c;
  wire mc_wb_c = wb_uns && (&wb_age_q);
  assign mem_req   = mc_v_q || mc_dir;
  assign mem_wr    = mc_v_q && mc_wr_q;
  assign mem_addr  = mc_v_q ? mc_a_q : s3_q.a;
  assign mem_wdata = wb_d_q;

  // --------------------------------------------------------------------------
  // Prefetch: hints of the L1D, streams
  // --------------------------------------------------------------------------
  logic [1:0]          hum_v_q;
  logic                hum_hd_q;
  logic [31:5]         hum_addr_q [0:1];
  wire                 hum_any_v    = |hum_v_q;
  wire                 hum_rd_slot  = hum_v_q[hum_hd_q] ? hum_hd_q : ~hum_hd_q;

  // str_pf_addr_q = farthest line requested so far. The match (S1) is registered, the decision falls in S2 with 10-bit sums within the page.
  logic [31:5]         str_last_q   [0:3];
  logic signed [7:0]   str_stride_q [0:3];
  logic [1:0]          str_conf_q   [0:3];
  logic [3:0]          str_pf_v_q;
  logic [31:5]         str_pf_addr_q[0:3];
  logic [1:0]          str_rr_q;
  logic                str_match_q, str_dup_q;
  logic                str_win_q;       // matched stream is active and its far pointer lies in the page of this request
  logic [11:5]         str_far_q;       // far pointer of the matched stream
  logic [1:0]          str_ms_q;
  logic signed [7:0]   str_st8_q;

  logic [3:0]          pf_v_q;
  logic [1:0]          pf_hd_q, pf_tl_q;
  logic [31:5]         pf_addr_q [0:3];
  wire                 pf_any_v    = |pf_v_q;
  wire [1:0]           pf_rd_slot  = pf_v_q[pf_hd_q] ? pf_hd_q :
                                     pf_v_q[pf_hd_q + 2'd1] ? (pf_hd_q + 2'd1) :
                                     pf_v_q[pf_hd_q + 2'd2] ? (pf_hd_q + 2'd2) : (pf_hd_q + 2'd3);

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < SETS; i++) begin
      l2_tags[i] = 64'd0;
      l2_plru[i] = 3'd0;
    end
  end
  always_ff @(posedge clk) if (!rst) begin
    if (rdv_c && !f_v_q[f_hd_q[1:0]])              $fatal(1, "L2: data without a request");
    if (s3_alloc && f_v_q[f_tl_q[1:0]])            $fatal(1, "L2: fill queue overflow");
    if (s3_alloc && in_fill(s3_q.a[17:5]))         $fatal(1, "L2: two fills for the set of %h", {s3_q.a, 5'd0});
    if ((w_hit & (w_hit - 4'd1)) != 4'd0 && s2_q.v && !s2_q.tch) $fatal(1, "L2: line %h is in two ways", {s2_q.a, 5'd0});
    if (fill_dm_q && !(d_req && !d_wr))            $fatal(1, "L2: a line for the L1D, which does not wait");
    if (fill_im_q && !i_req)                       $fatal(1, "L2: a line for the L1I, which does not wait");
  end
`endif

  always_ff @(posedge clk) begin
    // Data and addresses without reset
    uram_ra0_q <= s0_a[17:5];
    uram_ra1_q <= s0_a[17:5];
    uram_ra2_q <= s0_a[17:5];
    uram_ra3_q <= s0_a[17:5];
    uram_wa0_q <= rdv_c ? f_ha[17:5] : pw_a_q[17:5];
    uram_wa1_q <= rdv_c ? f_ha[17:5] : pw_a_q[17:5];
    uram_wa2_q <= rdv_c ? f_ha[17:5] : pw_a_q[17:5];
    uram_wa3_q <= rdv_c ? f_ha[17:5] : pw_a_q[17:5];
    uram_wd_q  <= rdv_c ? mem_rdata : pw_d_q;
    if (!pw_v_q) begin                   // (whether it is one is decided by pw_v_q)
      pw_a_q <= d_addr;
      pw_d_q <= d_wdata;
    end
    if (s3_evict) begin
      wb_a_q <= {s3_vtag_q, s3_q.a[17:5]};
      wb_d_q <= dout_sel;
    end
    if (s3_alloc) begin
      f_a_q[f_tl_q[1:0]] <= s3_q.a;
      f_w_q[f_tl_q[1:0]] <= s3_way_q;
    end

    if (rst) begin
`ifdef SIMULATION
      scrub_q       <= 1'b0;
`else
      scrub_q       <= 1'b1;
`endif
      scrub_cnt     <= '0;
      s1_q          <= '0;
      s2_q          <= '0;
      s3_q          <= '0;
      s3_hit_q      <= 1'b0;
      s3_vd_q       <= 1'b0;
      s3_cln_q      <= 1'b0;
      s3_way_q      <= 2'd0;
      s3_vtag_q     <= '0;
      s3_tags_q     <= '0;
      s3_plru_q     <= '0;
      d_wack_q      <= 1'b0;
      i_age_q       <= 7'd0;
      d_bsy_q       <= 1'b0;
      i_bsy_q       <= 1'b0;
      w_bsy_q       <= 1'b0;
      d_lk_q        <= 1'b0;
      i_lk_q        <= 1'b0;
      w_lk_q        <= 1'b0;
      d_fl_q        <= 1'b0;
      i_fl_q        <= 1'b0;
      d_tr_q        <= 1'b0;
      i_tr_q        <= 1'b0;
      pw_v_q        <= 1'b0;
      pw_go_q       <= 1'b0;
      pw_way_q      <= 2'd0;
      rs_q          <= RS_NONE;
      p_v_q         <= 1'b0;
      p_str_q       <= 1'b0;
      p_a_q         <= '0;
      f_v_q         <= 4'd0;
      f_dem_q       <= 4'd0;
      f_hd_q        <= 3'd0;
      f_sn_q        <= 3'd0;
      f_tl_q        <= 3'd0;
      f_cnt_q       <= 3'd0;
      fill_dm_q     <= 1'b0;
      fill_im_q     <= 1'b0;
      fill_sel_q    <= 1'b0;
      wb_v_q        <= 1'b0;
      wb_sn_q       <= 1'b0;
      wb_age_q      <= 3'd0;
      mc_v_q        <= 1'b0;
      mc_wr_q       <= 1'b0;
      mc_a_q        <= '0;
      uram_re_q     <= 1'b0;
      uram_we_q     <= 4'd0;
      hum_v_q       <= 2'd0;
      hum_hd_q      <= 1'b0;
      hum_addr_q[0] <= '0;
      hum_addr_q[1] <= '0;
      for (int s = 0; s < 4; s++) begin
        str_last_q[s]    <= '0;
        str_stride_q[s]  <= 8'sd1;
        str_conf_q[s]    <= 2'd0;
        str_pf_addr_q[s] <= '0;
        pf_addr_q[s]     <= '0;
      end
      str_pf_v_q    <= 4'd0;
      str_rr_q      <= 2'd0;
      str_match_q   <= 1'b0;
      str_dup_q     <= 1'b0;
      str_win_q     <= 1'b0;
      str_far_q     <= 7'd0;
      str_ms_q      <= 2'd0;
      str_st8_q     <= 8'sd0;
      pf_v_q        <= 4'd0;
      pf_hd_q       <= 2'd0;
      pf_tl_q       <= 2'd0;
      cnt_l2_hits   <= 32'd0;
      cnt_l2_misses <= 32'd0;
    end else begin
      if (scrub_q) begin
        scrub_cnt <= scrub_cnt + 1'b1;
        if (scrub_cnt == IDX_BITS'(SETS - 1)) scrub_q <= 1'b0;
      end

      // ---- S0 -> S1 ----
      s1_q.v    <= go_d ? (d_lk_q || !d_lk) : go_i ? (i_lk_q || !i_lk) : go_w ? !w_lk : (go_p && !p_lk);
      s1_q.rd   <= (go_d && !d_lk_q) || (go_i && !i_lk_q);
      s1_q.i    <= go_i;
      s1_q.l1pf <= go_d && d_is_pf && !d_lk_q;
      s1_q.tch  <= (go_d && d_lk_q) || (go_i && i_lk_q);
      s1_q.wr   <= go_w;
      s1_q.str  <= go_p && p_str_q;
      s1_q.a    <= s0_a;
      uram_re_q <= go_d || go_i || go_w;
      if (!i_rq || i_ack) i_age_q <= 7'd0; else if (!i_first) i_age_q <= i_age_q + 7'd1;
      d_lk_q    <= d_rq && d_lk;
      i_lk_q    <= i_rq && i_lk;
      w_lk_q    <= pw_v_q && w_lk;
      d_fl_q    <= d_flk;
      i_fl_q    <= i_flk;
      if (d_ack)     d_tr_q <= 1'b0;
      else if (go_d && (d_lk_q || !d_lk)) d_tr_q <= 1'b1;
      if (i_ack)     i_tr_q <= 1'b0;
      else if (go_i && (i_lk_q || !i_lk)) i_tr_q <= 1'b1;
      if (in_d) d_bsy_q <= 1'b1; else if (s3_q.v && s3_q.rd && !s3_q.i) d_bsy_q <= 1'b0;
      if (in_i) i_bsy_q <= 1'b1; else if (s3_q.v && s3_q.rd &&  s3_q.i) i_bsy_q <= 1'b0;
      if (in_w) w_bsy_q <= 1'b1; else if (pw_wr || (s3_q.v && s3_q.wr && !s3_wdo)) w_bsy_q <= 1'b0;

      // ---- S1 -> S2 -> S3 ----
      s2_q      <= s1_q;
      s3_q      <= s2_q;
      s3_hit_q  <= any_hit;
      s3_way_q  <= any_hit ? hit_way : new_way;
      s3_vd_q   <= w_val[victim_way] && w_dir[victim_way];
      s3_cln_q  <= |w_clean;
      s3_vtag_q <= w_tag[victim_way];
      s3_tags_q <= tag_rd_r2;
      s3_plru_q <= plru_rd_q;

      // ---- Posted write ----
      d_wack_q <= pw_new;
      if (pw_new)     pw_v_q <= 1'b1;
      else if (pw_wr) pw_v_q <= 1'b0;
      pw_go_q <= (s3_wdo || pw_go_q) && rdv_c;
      if (s3_wdo) pw_way_q <= s3_way_q;
      if (rs_q == RS_NONE) begin
        if (s3_ref) rs_q <= s3_who;
      end else if ((s3_dem && (s3_who == rs_q) && !s3_ref) ||                                    // served
                   ((rs_q == RS_D) ? d_lk_q : (rs_q == RS_I) ? i_lk_q : w_lk_q)) rs_q <= RS_NONE;   // or it waits for something else now

      // ---- Fill queue, data into the URAM ----
      if (s3_alloc) begin
        f_v_q[f_tl_q[1:0]]   <= 1'b1;
        f_dem_q[f_tl_q[1:0]] <= !s3_bg;
        f_tl_q               <= f_tl_q + 3'd1;
      end
      if (rdv_c) begin
        f_v_q[f_hd_q[1:0]] <= 1'b0;
        f_hd_q             <= f_hd_q + 3'd1;
      end
      f_cnt_q    <= f_cnt_q + {2'd0, s3_alloc} - {2'd0, rdv_c};
      fill_dm_q  <= fill_dm_c;
      fill_im_q  <= fill_im_c;
      fill_sel_q <= fill_dm_c || fill_im_c;
      uram_we_q  <= rdv_c ? (4'b0001 << f_w_q[f_hd_q[1:0]]) : pw_wr ? (4'b0001 << (pw_go_q ? pw_way_q : s3_way_q)) : 4'd0;

      // ---- Commands ----
      if (mc_v_q && mc_wr_q && cack_c) begin
        wb_v_q  <= 1'b0;
        wb_sn_q <= 1'b0;
      end
      if (mc_dir) begin
        f_sn_q  <= f_sn_q + 3'd1;
        mc_v_q  <= !cack_c;              // (a ROM line is answered in the same clock)
        mc_wr_q <= 1'b0;
        mc_a_q  <= s3_q.a;
      end else if (!mc_v_q || cack_c) begin
        mc_v_q  <= f_uns || wb_uns;
        mc_wr_q <= mc_wb;
        mc_a_q  <= mc_wb ? wb_a_q : f_a_q[f_sn_q[1:0]];
        if (mc_wb)      wb_sn_q <= 1'b1;
        else if (f_uns) f_sn_q  <= f_sn_q + 3'd1;
      end
      wb_age_q <= !wb_uns ? 3'd0 : (wb_age_q == 3'd7) ? 3'd7 : wb_age_q + 3'd1;
      if (s3_evict) begin
        wb_v_q  <= 1'b1;
        wb_sn_q <= 1'b0;
      end

      // ---- Prefetch candidate ----
      if (!p_v_q || go_p) begin
        p_v_q   <= hum_any_v || pf_any_v;
        p_str_q <= !hum_any_v;
        p_a_q   <= hum_any_v ? hum_addr_q[hum_rd_slot] : pf_addr_q[pf_rd_slot];
        if (hum_any_v) begin
          hum_v_q[hum_rd_slot] <= 1'b0;
          hum_hd_q             <= ~hum_rd_slot;
        end else if (pf_any_v) begin
          pf_v_q[pf_rd_slot]   <= 1'b0;
          pf_hd_q              <= pf_rd_slot + 2'd1;
        end
      end
      if (hum_pf_valid) begin
        logic dup;
        dup = (hum_v_q[0] && (hum_addr_q[0] == hum_pf_addr)) ||
              (hum_v_q[1] && (hum_addr_q[1] == hum_pf_addr));
        if (!dup) begin
          if (!hum_v_q[0])      begin hum_v_q[0] <= 1'b1; hum_addr_q[0] <= hum_pf_addr; end
          else if (!hum_v_q[1]) begin hum_v_q[1] <= 1'b1; hum_addr_q[1] <= hum_pf_addr; end
          else begin
            hum_v_q[hum_hd_q]    <= 1'b1;
            hum_addr_q[hum_hd_q] <= hum_pf_addr;
            hum_hd_q             <= ~hum_hd_q;
          end
        end
      end

      // ---- S1: which stream? ----
      begin
        logic               matched;
        logic [1:0]         m_s;
        logic signed [27:0] diff_s;
        matched = 1'b0;
        m_s     = 2'd0;
        diff_s  = 28'sd0;
        for (int s = 0; s < 4; s++) begin
          logic signed [27:0] d_try;
          d_try = $signed({1'b0, s1_q.a}) - $signed({1'b0, str_last_q[s]});
          if (!matched && (d_try >= -28'sd64) && (d_try <= 28'sd63) && (d_try != 28'sd0)) begin
            matched = 1'b1;
            m_s     = 2'(s);
            diff_s  = d_try;
          end
        end
        str_match_q <= matched;
        str_ms_q    <= m_s;
        str_st8_q   <= diff_s[7:0];
        str_win_q   <= matched && str_pf_v_q[m_s] && (str_pf_addr_q[m_s][31:12] == s1_q.a[31:12]);
        str_far_q   <= str_pf_addr_q[m_s][11:5];
        str_dup_q   <= (s1_q.a == str_last_q[0]) || (s1_q.a == str_last_q[1]) ||
                       (s1_q.a == str_last_q[2]) || (s1_q.a == str_last_q[3]);
      end

      // ---- S2: a read of an L1 trains the streams ----
      if (s2_q.v && (s2_q.rd || s2_q.tch)) begin
        if (str_match_q) begin
          logic [1:0]         nconf;
          logic signed [9:0]  o1, o2;
          logic [26:0]        c1, c2;
          logic               c1_ok, c2_ok, trig, jump, neg;
          str_last_q[str_ms_q] <= s2_q.a;
          jump = 1'b0;
          if (str_st8_q == str_stride_q[str_ms_q]) begin
            nconf = (str_conf_q[str_ms_q] == 2'd3) ? 2'd3 : (str_conf_q[str_ms_q] + 2'd1);
          end else if ((str_conf_q[str_ms_q] == 2'd3) && ((str_stride_q[str_ms_q] == 8'sd1) || (str_stride_q[str_ms_q] == -8'sd1))) begin
            nconf = 2'd2;                   // a long run of consecutive lines goes on elsewhere (next row of a picture)
            jump  = 1'b1;
          end else begin
            str_stride_q[str_ms_q] <= str_st8_q;
            nconf = ((str_st8_q == 8'sd1) || (str_st8_q == -8'sd1)) ? 2'd1 : 2'd0;
          end
          str_conf_q[str_ms_q] <= nconf;
          trig  = (!any_hit || (str_pf_v_q[str_ms_q] && (s2_q.a == str_pf_addr_q[str_ms_q]))) && (nconf >= 2'd1);
          o1    = $signed({3'b0, s2_q.a[11:5]}) + $signed({{2{str_st8_q[7]}}, str_st8_q});
          o2    = $signed({3'b0, s2_q.a[11:5]}) + $signed({str_st8_q[7], str_st8_q, 1'b0});
          c1    = {s2_q.a[31:12], o1[6:0]};
          c2    = {s2_q.a[31:12], o2[6:0]};
          c1_ok = (o1[9:7] == 3'b000); // still in the page of 4 KiB
          c2_ok = (o2[9:7] == 3'b000) && (nconf >= 2'd2);
          neg = jump ? str_stride_q[str_ms_q][7] : str_st8_q[7];
          if ((nconf >= 2'd2) && (jump || (str_st8_q == 8'sd1) || (str_st8_q == -8'sd1))) begin
            // Sequential stream: continue from the far pointer, never more than 3 lines ahead of this request
            logic              win, p1, p2;
            logic signed [8:0] fd;          // how far the pointer is ahead of the request
            logic signed [8:0] n1, n2;
            fd  = neg ? ($signed({2'b0, s2_q.a[11:5]}) - $signed({2'b0, str_far_q}))
                               : ($signed({2'b0, str_far_q}) - $signed({2'b0, s2_q.a[11:5]}));
            win = !jump && str_win_q && !fd[8] && (fd <= 9'sd3);
            n1  = $signed({2'b0, win ? str_far_q : s2_q.a[11:5]}) + (neg ? -9'sd1 : 9'sd1);
            n2  = $signed({2'b0, win ? str_far_q : s2_q.a[11:5]}) + (neg ? -9'sd2 : 9'sd2);
            p1  = (n1[8:7] == 2'b00) && (!win || (fd <= 9'sd2));
            p2  = (n2[8:7] == 2'b00) && (!win || (fd <= 9'sd1));
            if (!any_hit || (str_win_q && !jump)) begin
              str_pf_v_q[str_ms_q] <= 1'b1;
              str_pf_addr_q[str_ms_q] <= {s2_q.a[31:12], p2 ? n2[6:0] : p1 ? n1[6:0] :
                                                             win ? str_far_q : s2_q.a[11:5]};
              if (p1) begin
                pf_v_q[pf_tl_q]    <= 1'b1;
                pf_addr_q[pf_tl_q] <= {s2_q.a[31:12], n1[6:0]};
              end
              if (p2) begin
                pf_v_q[pf_tl_q + 2'd1]    <= 1'b1;
                pf_addr_q[pf_tl_q + 2'd1] <= {s2_q.a[31:12], n2[6:0]};
              end
              pf_tl_q <= pf_tl_q + (p2 ? 2'd2 : p1 ? 2'd1 : 2'd0);
            end else begin
              str_pf_v_q[str_ms_q] <= 1'b0;
            end
          end else if (trig && c1_ok) begin
            str_pf_v_q[str_ms_q]    <= 1'b1;
            str_pf_addr_q[str_ms_q] <= c1;
            pf_v_q[pf_tl_q]         <= 1'b1;
            pf_addr_q[pf_tl_q]      <= c1;
            if (c2_ok) begin
              pf_v_q[pf_tl_q + 2'd1]    <= 1'b1;
              pf_addr_q[pf_tl_q + 2'd1] <= c2;
              pf_tl_q                   <= pf_tl_q + 2'd2;
            end else begin
              pf_tl_q <= pf_tl_q + 2'd1;
            end
          end else begin
            str_pf_v_q[str_ms_q] <= 1'b0;
          end
        end else if (!str_dup_q) begin
          str_last_q[str_rr_q]   <= s2_q.a;
          str_stride_q[str_rr_q] <= 8'sd1;
          str_conf_q[str_rr_q]   <= 2'd0;
          str_pf_v_q[str_rr_q]   <= 1'b0;
          str_rr_q               <= str_rr_q + 2'd1;
        end
      end
      // A candidate of a stream that is already in the L2: the stream runs through cached lines, stop until the next miss
      if (s2_q.v && s2_q.str && any_hit) for (int s = 0; s < 4; s++) begin
        if (str_pf_v_q[s] && (s2_q.a == str_pf_addr_q[s])) str_pf_v_q[s] <= 1'b0;
      end

      // ---- Counters ----
      cnt_l2_hits   <= cnt_l2_hits + 32'((s3_rhit || (s3_wdo && s3_hit_q)) ? 1 : 0) + 32'(((fill_dm_q || fill_im_q) && !fill_dem_q) ? 1 : 0);
      if ((s3_alloc && !s3_bg) || (s3_wdo && !s3_hit_q)) cnt_l2_misses <= cnt_l2_misses + 32'd1;
    end
  end

  logic fill_dem_q;                      // the fill in uram_wd_q was asked for by an L1 (its wait has been counted as a miss)
  always_ff @(posedge clk) fill_dem_q <= f_dem_q[f_hd_q[1:0]];

endmodule
