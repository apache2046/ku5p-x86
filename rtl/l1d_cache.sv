// ============================================================================
// l1d_cache.sv — v6.4 128 KiB 4-Way BRAM L1D + 1-Entry WB + Full Store-HUM + L2-Hit Prefetcher
// - 1024 sets x 4 ways x 32-byte lines = 128 KiB (32 RAMB36E2 data + 8 RAMB18E2 tags!)
// - v6.4 LUTRAM Reclaim: dirty_w0..3 + plru_mem moved to 2x 1024x7b RAMB18E2 w/ 1-entry RAW bypass (-384 LUTRAMs!)
// - v6.4 Full-L1D Store-HUM: uses idle u_mst0..3 tag BRAMs to commit ANY L1D-hitting store during refills!
// - v6.4 L1D 2-Stream (+/-1) L2-Hit-Only Prefetcher: probes u_mst0..3 on free cycles, fetches clean-way
//   lines from L2 URAM while serving full Load-HUM & Store-HUM, and aborts immediately on L2 miss (0 DDR4 stall)!
// - v7 Store-gather buffer (SGB): every store miss is acknowledged into one 32-byte gather line. A completely
//   written line never reads L2: sequential streams (REP MOVS/STOS, blits) go straight to L2 through the WB buffer,
//   other full lines are installed in L1D; partially written lines are fetched and merged (as a store miss before).
// - 1-Entry Victim WB Buffer overlaps dirty evictions w/ 1-cycle Posted L2 WB ack (kills DC_WB_WAIT!).
// ============================================================================
module sdp_bram_64_be #(
  parameter int DEPTH     = 1024,
  parameter int ADDR_BITS = 10
) (
  input  logic                 clk,
  input  logic [7:0]           we,
  input  logic [ADDR_BITS-1:0] waddr,
  input  logic [63:0]          wdata,
  input  logic [ADDR_BITS-1:0] raddr,
  output logic [63:0]          rdata
);
  (* ram_style = "block" *) logic [63:0] mem [0:DEPTH-1];
  always_ff @(posedge clk) begin
    for (int b = 0; b < 8; b++) begin
      if (we[b]) mem[waddr][b*8 +: 8] <= wdata[b*8 +: 8];
    end
    rdata <= mem[raddr];
  end
endmodule

module sdp_bram_18 #(
  parameter int DEPTH     = 1024,
  parameter int ADDR_BITS = 10,
  parameter int DATA_W    = 18
) (
  input  logic                 clk,
  input  logic                 we,
  input  logic [ADDR_BITS-1:0] waddr,
  input  logic [DATA_W-1:0]    wdata,
  input  logic [ADDR_BITS-1:0] raddr,
  output logic [DATA_W-1:0]    rdata
);
  (* ram_style = "block" *) logic [DATA_W-1:0] mem [0:DEPTH-1];
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < DEPTH; i++) mem[i] = '0;
  end
`endif
  always_ff @(posedge clk) begin
    if (we) mem[waddr] <= wdata;
    rdata <= mem[raddr];
  end
endmodule

module l1d_cache (
  input  logic         clk,
  input  logic         rst,

  // Load Port (from LSU, speculative)
  input  logic         ld_req,
  input  logic [31:0]  ld_addr,
  output logic         ld_resp_valid,
  output logic         ld_resp_hit,
  output logic [31:0]  ld_resp_rdata,
  output logic [63:0]  ld_resp_rdata64,

  // Store Commit Port (from LSU SQ head, non-speculative)
  input  logic         st_req,
  input  logic [31:0]  st_addr,
  input  logic [31:0]  st_wdata,
  input  logic [3:0]   st_be,
  input  logic [31:0]  st_hi_wdata,
  input  logic [3:0]   st_hi_be,
  output logic         st_ack,

  // Cache busy indicator + Non-Blocking Hit-Under-Miss (Load-HUM + Full Store-HUM!)
  input  logic         sys_use_l1d_in,
  output logic         busy,
  output logic         lsu_busy,
  output logic         quiet_busy, // 100% pure-FF quiescence busy (cuts u_mld BRAM -> u_be/rob_done_v!)
  output logic         hum_ready,
  output logic [9:0]   hum_miss_set,
  output logic         refill_done,
  output logic         hum_pf_valid,
  output logic [31:5]  hum_pf_addr,

  // Registered SMC snoop to L1I + L1I-miss dirty-line coherence probe
  output logic         snoop_valid,
  output logic [31:5]  snoop_line_addr,
  input  logic         sq_empty_in,
  input  logic         ic_snoop_req,
  input  logic [31:5]  ic_snoop_addr,
  output logic         ic_snoop_checked,
  output logic         ic_snoop_hit_ack,
  output logic [255:0] ic_snoop_rdata,

  // L2 Cache Backing Interface (32-byte lines + L1D L2-hit-only prefetch abort!)
  output logic         l2_req,
  output logic         l2_wr,
  output logic         l2_is_pf,
  output logic [31:5]  l2_addr,
  output logic [255:0] l2_wdata,
  input  logic         l2_ack,
  input  logic         l2_ack_may,      // from registers: this clock may bring the answer to a read
  input  logic         l2_pf_miss,
  input  logic [255:0] l2_rdata,

  // Performance Counters & Hardware PMU
  output logic [31:0]  cnt_ld_hits,
  output logic [31:0]  cnt_ld_misses,
  output logic [31:0]  cnt_st_hits,
  output logic [31:0]  cnt_st_misses,
  output logic         pmu_l1d_miss_cyc,
  output logic         pmu_hum_hit
);
  localparam int SETS     = 1024;
  localparam int IDX_BITS = 10; // addr[14:5]
  localparam int TAG_BITS = 17; // addr[31:15]

  function automatic logic [2:0] next_plru(input logic [2:0] old_p, input logic [1:0] used_w);
    logic [2:0] n;
    n    = old_p;
    n[0] = ~used_w[1];
    if (!used_w[1]) n[1] = ~used_w[0];
    else            n[2] = ~used_w[0];
    return n;
  endfunction

  function automatic logic [1:0] pick_victim(
    input logic v0, input logic v1, input logic v2, input logic v3, input logic [2:0] p
  );
    if (!v0)      return 2'd0;
    else if (!v1) return 2'd1;
    else if (!v2) return 2'd2;
    else if (!v3) return 2'd3;
    else          return p[0] ? {1'b1, p[2]} : {1'b0, p[1]};
  endfunction

  typedef enum logic [3:0] {
    DC_RESET_SCRUB,
    DC_IDLE,
    DC_WB_WAIT,
    DC_EVICT_RD,
    DC_EVICT_CAP,
    DC_REFILL_REQ,
    DC_PF_REQ,      // v6.4: L1D L2-hit-only prefetch (serves full Load-HUM & Store-HUM!)
    DC_REFILL_WR,
    DC_IC_PROBE,
    DC_IC_PROBE2,
    DC_IC_READ,
    DC_IC_WB_HIT
  } state_t;
  state_t state;
  logic [IDX_BITS-1:0] scrub_cnt;
  logic                ic_checked_q;

  // Miss / Prefetch tracking
  logic                miss_is_pf_q;    // 1 -> current DC_PF_REQ / DC_REFILL_WR is speculative L1D prefetch
  logic                miss_is_sys_q;
  logic                miss_evict_q;
  logic                miss_wb_dirty_q;
  logic [31:0]         miss_addr_q;
  logic                miss_is_sgb_q;   // current miss installs the SGB line (its bytes are merged in DC_REFILL_WR)
  logic                miss_nofetch_q;  // ... and all 32 bytes are known: skip the L2 read
  logic [1:0]          miss_way_q;
  logic [TAG_BITS-1:0] evict_tag_q;
  logic [255:0]        refill_buf;
  logic [6:0]          miss_dp_q;       // saved {dirty[3:0], plru[2:0]} for DC_REFILL_WR!
  logic                hum_ready_q;     // C5 timing win: pure-FF hum_ready!

  // 1-Entry Victim Writeback Buffer
  logic                wb_v_q;
  logic                wb_inflight_q;
  logic [31:5]         wb_addr_q;
  logic [255:0]        wb_data_q;

  // Store-gather buffer. Invariant: the SGB line is never valid in L1D (it was allocated by a store miss, and every path
  // that could bring the line in - load miss, prefetch, IC probe - resolves or avoids the SGB first).
  // Three lines in a ring: allocated at the tail, resolved from the head (a load that misses on a line takes it out of the middle).
  // Their data: distributed RAM, a write and a read port (a line is installed or written back, never both at once).
  localparam int SGN = 3;
  function automatic logic [1:0] sgnx(input logic [1:0] i); return (i == 2'(SGN - 1)) ? 2'd0 : i + 2'd1; endfunction
  logic [SGN-1:0]      sg_v_q, sg_full_q;   // full: registered &sg_be_q
  logic [SGN-1:0]      sg_strm_q;           // two or more completely written lines directly before it: a stream
  logic [31:5]         sg_line_q [0:SGN-1];
  logic [255:0]        sg_rdata;
  logic [31:0]         sg_be_q   [0:SGN-1];
  logic [1:0]          sg_hd_q, sg_tl_q, sg_la_q;   // oldest line, next free place, line allocated last
  logic [1:0]          miss_sg_q;       // line that the current miss installs
  logic [31:5]         sgb_last_q;
  logic                sgb_force_q;     // resolve the oldest line although not full (needed elsewhere / idle for long)
  logic [1:0]          sgb_run_q;       // number of directly preceding, completely written lines (>=2: stream)
  logic [SGN-1:0]      sg_hint_q;       // its old contents were asked for (hum_pf_*)
  logic                hint2_v_q;       // ask for this line when the port to the L2 is free: the last line of a run that ended is only partly written
  logic [31:5]         hint2_a_q;
  wire                 sgb_v_q    = sg_v_q[sg_hd_q];
  wire                 sgb_full_q = sg_full_q[sg_hd_q];
  wire [31:5]          sgb_line_q = sg_line_q[sg_hd_q];
  logic [2:0]          sg_cnt;
  always_comb begin sg_cnt = 3'd0; for (int i = 0; i < SGN; i++) sg_cnt = sg_cnt + {2'd0, sg_v_q[i]}; end
  logic [5:0]          sgb_age_q;
  logic                sgb_s1_v_q;      // store-side tags of the SGB set are valid this cycle
  logic                st_rep_q;        // sys/DMA store (1-cycle request) waiting for the SGB to become free

  // v6.4: 2-Stream (+/-1) L1D L2-Hit-Only Prefetcher (trained on misses + chained prefetch hits!)
  logic [31:5]         l1pf_last_q [0:1];
  logic [1:0]          l1pf_dir_q;      // 0=+1 line, 1=-1 line
  logic                l1pf_lru_q;
  logic [1:0]          l1pf_tag_v_q;    // lines recently prefetched into L1D (for chained trigger!)
  logic [31:5]         l1pf_tag_addr_q [0:1];
  logic                l1pf_pend_v_q;
  logic [31:5]         l1pf_pend_addr_q;
  logic                l1pf_pend_str_q;
  logic                pf_s1_v_q;
  logic [31:5]         pf_s1_addr_q;
  logic                pf_s1_str_q;

  // 4-Entry Fast Store-Line-Way Micro-Cache + 1-Stage Pipelined BRAM Store Tag Probe (`u_mst0..3`)
  logic [3:0]          st_lc_v_q;
  logic [31:5]         st_lc_line_q [0:3];
  logic [1:0]          st_lc_way_q  [0:3];
  logic [1:0]          st_lc_rr_q;
  logic                st_s1_v_q;
  logic                st_s1_hum_pf_sent_q; // emit HUM hint once if store misses during refill!
  logic [31:0]         st_s1_addr_q;
  logic [31:0]         st_s1_wdata_q, st_s1_hi_wdata_q;
  logic [3:0]          st_s1_be_q,    st_s1_hi_be_q;
  logic [TAG_BITS:0]   r_st_m0, r_st_m1, r_st_m2, r_st_m3;

  wire [3:0]           st_lc_m_c   = {st_lc_v_q[3] && (st_addr[31:5] == st_lc_line_q[3]),
                                      st_lc_v_q[2] && (st_addr[31:5] == st_lc_line_q[2]),
                                      st_lc_v_q[1] && (st_addr[31:5] == st_lc_line_q[1]),
                                      st_lc_v_q[0] && (st_addr[31:5] == st_lc_line_q[0])};
  wire                 st_lc_hit_c  = |st_lc_m_c;
  wire [1:0]           st_lc_hway_c = (st_lc_m_c[0] ? st_lc_way_q[0] : 2'd0) |
                                      (st_lc_m_c[1] ? st_lc_way_q[1] : 2'd0) |
                                      (st_lc_m_c[2] ? st_lc_way_q[2] : 2'd0) |
                                      (st_lc_m_c[3] ? st_lc_way_q[3] : 2'd0);

  wire in_hum_st       = (state == DC_REFILL_REQ) || (state == DC_PF_REQ);
  logic rf_q;
  // A line from the L2 is written into the arrays in the clock of its answer (rf_fast); only a line that is merged with bytes of the store-gather buffer
  // takes the way through DC_REFILL_WR. When an answer is possible (rf_slot, from registers) the write port belongs to the refill, stores wait for one clock.
  wire rf_slot         = in_hum_st && l2_ack_may && !miss_is_sgb_q;
  wire rf_fast         = rf_slot && l2_ack && !l2_pf_miss;
  wire rf_sel          = rf_slot || (state == DC_REFILL_WR);
  wire rf_now          = rf_fast || (state == DC_REFILL_WR);
  always_ff @(posedge clk) rf_q <= !rst && rf_fast;

  // Store-side tag port (u_mst0..3 & u_dp_st): SGB install probe > prefetch probe > store probe, selected by pure FFs.
  // Guard against same-set READ_FIRST collision with DC_REFILL_WR meta_we!
  logic [SGN-1:0]      st_sg_m;
  always_comb for (int i = 0; i < SGN; i++) st_sg_m[i] = sg_v_q[i] && (st_addr[31:5] == sg_line_q[i]);
  wire                 st_sgb_m_c  = |st_sg_m;
  wire                 sgb_want    = sgb_v_q && !sgb_s1_v_q && (sgb_full_q ? !sg_strm_q[sg_hd_q] : (sgb_force_q || (sg_cnt >= 3'd3)));
  // The sys/PTW/DMA master issues 1-cycle requests, and only while !quiet_busy. While it owns L1D the SGB may move only
  // when no such request can arrive: its store is being replayed, or an L1I probe holds quiet_busy (it may need the SGB line!)
  wire                 ic_wait     = ic_snoop_req && !ic_checked_q && sq_empty_in;
  wire                 sgb_sys_ok  = !sys_use_l1d_in || st_rep_q || ic_wait;
  // In the slot of the refill the SGB takes the port even from a store in S1 (which is then presented again): it is the place where it cannot be passed by
  // the next load miss. What is read there counts only if the line has come (rf_fast).
  wire                 sgb_probe_s0 = sgb_want && (!st_s1_v_q || rf_slot) && !pf_s1_v_q && sgb_sys_ok &&
                                      ((state == DC_IDLE) || (rf_slot && (sgb_line_q[14:5] != miss_addr_q[14:5])) ||
                                       ((state == DC_REFILL_WR) && !(miss_is_sgb_q && (miss_sg_q == sg_hd_q)) &&
                                        (sgb_line_q[14:5] != miss_addr_q[14:5])));
  // (not while the port reads the tags for the oldest line of the SGB: the replayed store would be compared with the tags of another set)
  wire                 st_rep_s0   = st_rep_q && !sg_v_q[sg_tl_q] && !st_s1_v_q && (state == DC_IDLE) && !sgb_probe_s0;
  wire                 pf_probe_s0 = l1pf_pend_v_q && !sys_use_l1d_in && !pf_s1_v_q && !sgb_want &&
                                     (((state == DC_REFILL_WR) && !miss_is_pf_q &&
                                       (l1pf_pend_addr_q[14:5] != miss_addr_q[14:5])) ||
                                      (rf_slot && !miss_is_pf_q && !st_s1_v_q && (l1pf_pend_addr_q[14:5] != miss_addr_q[14:5])) ||
                                      ((state == DC_IDLE) && !st_s1_v_q && !wb_inflight_q));
  wire [IDX_BITS-1:0]  st_idx      = sgb_probe_s0 ? sgb_line_q[14:5] :
                                     pf_probe_s0  ? l1pf_pend_addr_q[14:5] :
                                     st_rep_q     ? st_s1_addr_q[14:5] : st_addr[14:5];
  wire [IDX_BITS-1:0]  st_s1_idx   = sgb_s1_v_q  ? sgb_line_q[14:5]       :
                                     pf_s1_v_q   ? pf_s1_addr_q[14:5]     : st_s1_addr_q[14:5];
  wire [TAG_BITS-1:0]  st_s1_tag   = pf_s1_v_q   ? pf_s1_addr_q[31:15]    : st_s1_addr_q[31:15];
  wire                 st_s1_h0    = r_st_m0[TAG_BITS] && (r_st_m0[TAG_BITS-1:0] == st_s1_tag);
  wire                 st_s1_h1    = r_st_m1[TAG_BITS] && (r_st_m1[TAG_BITS-1:0] == st_s1_tag);
  wire                 st_s1_h2    = r_st_m2[TAG_BITS] && (r_st_m2[TAG_BITS-1:0] == st_s1_tag);
  wire                 st_s1_h3    = r_st_m3[TAG_BITS] && (r_st_m3[TAG_BITS-1:0] == st_s1_tag);
  wire                 st_s1_any_h = st_s1_h0 || st_s1_h1 || st_s1_h2 || st_s1_h3;
  wire [1:0]           st_s1_hway  = st_s1_h0 ? 2'd0 : st_s1_h1 ? 2'd1 : st_s1_h2 ? 2'd2 : 2'd3;

  // Load / IC-Probe SDP BRAM read index
  wire [IDX_BITS-1:0] ld_idx = (state == DC_IC_PROBE || state == DC_IC_PROBE2)
                               ? ic_snoop_addr[14:5] : ld_addr[14:5];

  // Load stage 1 pipeline registers & synchronous shadow tag BRAM outputs
  logic                ld_s1_valid;
  logic [31:0]         ld_s1_addr;
  logic [TAG_BITS:0]   r_ld_m0, r_ld_m1, r_ld_m2, r_ld_m3;
  logic [255:0]        ld_s1_data0, ld_s1_data1, ld_s1_data2, ld_s1_data3;
  logic [31:0]         ld_s1_byp_lo_data_q, ld_s1_byp_hi_data_q;
  logic [3:0]          ld_s1_byp_lo_be_q,   ld_s1_byp_hi_be_q;
  // A store wrote this load's set in the cycle in which the load read all 4 ways: the bypass above repairs only the load's
  // own line, so a victim line copied from this read could lack the store (it would be lost) -> read the victim again.
  logic                ld_s1_st_col_q;

  wire [IDX_BITS-1:0] s1_idx        = ld_s1_addr[14:5];
  wire [TAG_BITS-1:0] s1_cmp_tag    = (state == DC_IC_PROBE2) ? ic_snoop_addr[31:15] : ld_s1_addr[31:15];
  wire                ld_s1_h0      = r_ld_m0[TAG_BITS] && (r_ld_m0[TAG_BITS-1:0] == s1_cmp_tag);
  wire                ld_s1_h1      = r_ld_m1[TAG_BITS] && (r_ld_m1[TAG_BITS-1:0] == s1_cmp_tag);
  wire                ld_s1_h2      = r_ld_m2[TAG_BITS] && (r_ld_m2[TAG_BITS-1:0] == s1_cmp_tag);
  wire                ld_s1_h3      = r_ld_m3[TAG_BITS] && (r_ld_m3[TAG_BITS-1:0] == s1_cmp_tag);
  wire [3:0]          ld_s1_hit_oh  = {ld_s1_h3, ld_s1_h2, ld_s1_h1, ld_s1_h0};
  wire                ld_s1_any_hit = |ld_s1_hit_oh;
  // The hit selects 64 bits of data and wakes up what waits for the load: copies of the comparison for each half of the data and for the answer
  // (for loads only, so without the address of the probe for the instruction cache)
  genvar gh;
  wire [3:0]          ld_h_c [0:2];
  generate
    for (gh = 0; gh < 3; gh++) begin : g_ld_h
      (* dont_touch = "true" *) wire [3:0] h = {r_ld_m3[TAG_BITS] && (r_ld_m3[TAG_BITS-1:0] == ld_s1_addr[31:15]), r_ld_m2[TAG_BITS] && (r_ld_m2[TAG_BITS-1:0] == ld_s1_addr[31:15]),
                                                r_ld_m1[TAG_BITS] && (r_ld_m1[TAG_BITS-1:0] == ld_s1_addr[31:15]), r_ld_m0[TAG_BITS] && (r_ld_m0[TAG_BITS-1:0] == ld_s1_addr[31:15])};
      assign ld_h_c[gh] = h;
    end
  endgenerate
  wire [1:0]          ld_s1_hway    = ld_s1_h0 ? 2'd0 : ld_s1_h1 ? 2'd1 : ld_s1_h2 ? 2'd2 : 2'd3;
  // The clock behind a refill (rf_q) starts no miss of a load that was let through under the last one: with a miss in each such clock the probes for the
  // instruction cache, the stores and the store-gather buffer would never get their turn. The LSU sends the load again.
  wire                ld_s1_miss    = ld_s1_valid && !ld_s1_any_hit && (state == DC_IDLE) && !rf_q;
  logic [SGN-1:0]     ld_sg_m, ic_sg_m, pf_sg_m;
  always_comb for (int i = 0; i < SGN; i++) begin
    ld_sg_m[i] = sg_v_q[i] && (ld_s1_addr[31:5]  == sg_line_q[i]);
    ic_sg_m[i] = sg_v_q[i] && (ic_snoop_addr     == sg_line_q[i]);
    pf_sg_m[i] = sg_v_q[i] && (pf_s1_addr_q      == sg_line_q[i]);
  end
  wire                ld_sgb_m      = |ld_sg_m;
  wire                ld_sg_full    = |(ld_sg_m & sg_full_q);

  // Store Fast-Hit, Full-L1D Store-HUM (during DC_REFILL_REQ & DC_PF_REQ!), and S1 Store Hit/Miss
  wire hum_st_ok       = in_hum_st && !miss_is_sys_q;
  wire st_fast_hit     = st_req && (state == DC_IDLE) && !st_s1_v_q && !ld_s1_miss && st_lc_hit_c;
  wire st_hum_fast_hit = st_req && hum_st_ok && !rf_slot && !st_s1_v_q &&
                         (st_addr[14:5] != miss_addr_q[14:5]) && st_lc_hit_c;
  wire st_s1_hit       = st_s1_v_q && (state == DC_IDLE) && !ld_s1_miss && st_s1_any_h;
  wire st_s1_hum_hit   = st_s1_v_q && hum_st_ok && !rf_slot && (st_s1_addr_q[14:5] != miss_addr_q[14:5]) && st_s1_any_h;
  wire st_s0_probe     = st_req && (state == DC_IDLE) && !st_s1_v_q && !ld_s1_miss && !st_lc_hit_c && !st_sgb_m_c &&
                         !sgb_probe_s0 && !pf_probe_s0;
  wire st_s0_hum_probe = st_req && hum_st_ok && !st_s1_v_q &&
                         (st_addr[14:5] != miss_addr_q[14:5]) && !st_lc_hit_c && !st_sgb_m_c && !(l2_ack && miss_is_sgb_q) &&
                         !sgb_probe_s0 && !pf_probe_s0;
  // Store miss: take the free SGB (acknowledged at once), or wait until the current SGB line has been resolved
  wire st_s1_nohit     = st_s1_v_q && !st_s1_any_h &&
                         (((state == DC_IDLE) && !ld_s1_miss) ||
                          (hum_st_ok && (st_s1_addr_q[14:5] != miss_addr_q[14:5])));
  wire st_sgb_alloc    = st_s1_nohit && !sg_v_q[sg_tl_q];
  wire st_sgb_wait     = st_s1_nohit &&  sg_v_q[sg_tl_q];
  // A complete line of a sequential stream moves into the free WB buffer (-> L2) without touching L1D
  wire sgb_to_wb       = sgb_v_q && sgb_full_q && sg_strm_q[sg_hd_q] && !sgb_s1_v_q && !wb_v_q && sgb_sys_ok &&
                         (((state == DC_IDLE) && !ld_s1_miss) || (in_hum_st && !(miss_is_sgb_q && (miss_sg_q == sg_hd_q))));
  wire st_sgb_hit      = st_req && !st_s1_v_q && !st_rep_q && st_sgb_m_c && !(sgb_to_wb && st_sg_m[sg_hd_q]) &&
                         (state != DC_RESET_SCRUB) && !((state == DC_REFILL_WR) && miss_is_sgb_q && st_sg_m[miss_sg_q]);
  wire sgb_ic_match    = |ic_sg_m;
  wire st_eff_hit      = st_fast_hit || st_s1_hit || st_hum_fast_hit || st_s1_hum_hit;

  // Data of the store-gather buffer
  wire       sg_we  = !rst && (st_sgb_hit || st_sgb_alloc);
  wire [1:0] sg_wix = st_sgb_hit ? (st_sg_m[0] ? 2'd0 : st_sg_m[1] ? 2'd1 : 2'd2) : sg_tl_q;
  wire [1:0] sg_rix = (state == DC_REFILL_WR) ? miss_sg_q : sg_hd_q;
  generate
    for (genvar b = 0; b < 32; b++) begin : gen_sg
      (* ram_style = "distributed" *) logic [7:0] m [0:3];
      always_ff @(posedge clk) if (sg_we && st_eff_wbe[b]) m[sg_wix] <= st_eff_line[b*8 +: 8];
      assign sg_rdata[b*8 +: 8] = m[sg_rix];
    end
  endgenerate

  // v6.4 BRAM Dirty + PLRU Arrays (2x 1024x7b RAMB18E2 w/ 1-entry RAW bypass -> saves 384 LUTRAMs!)
  logic                dp_we;
  logic [IDX_BITS-1:0] dp_wi;
  logic [6:0]          dp_wd; // {d3, d2, d1, d0, plru[2:0]}
  logic [6:0]          r_ld_dp_q, r_st_dp_q;
  logic                dp_fwd_v_q;
  logic [IDX_BITS-1:0] dp_fwd_idx_q;
  logic [6:0]          dp_fwd_val_q;

  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(7)) u_dp_ld (
    .clk(clk), .we(dp_we), .waddr(dp_wi), .wdata(dp_wd), .raddr(ld_idx), .rdata(r_ld_dp_q)
  );
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(7)) u_dp_st (
    .clk(clk), .we(dp_we), .waddr(dp_wi), .wdata(dp_wd), .raddr(st_idx), .rdata(r_st_dp_q)
  );

  wire [6:0] ld_dp_eff = (dp_fwd_v_q && (dp_fwd_idx_q == s1_idx))    ? dp_fwd_val_q : r_ld_dp_q;
  wire [6:0] st_dp_eff = (dp_fwd_v_q && (dp_fwd_idx_q == st_s1_idx)) ? dp_fwd_val_q : r_st_dp_q;

  wire [3:0] ld_d_bits = ld_dp_eff[6:3];
  wire [2:0] ld_plru   = ld_dp_eff[2:0];
  wire [3:0] st_d_bits = st_dp_eff[6:3];
  wire [2:0] st_plru   = st_dp_eff[2:0];

  wire [1:0]          ld_s1_mway  = pick_victim(r_ld_m0[TAG_BITS], r_ld_m1[TAG_BITS],
                                                r_ld_m2[TAG_BITS], r_ld_m3[TAG_BITS], ld_plru);
  wire                ld_s1_evict = (ld_s1_mway == 2'd0) ? (r_ld_m0[TAG_BITS] && ld_d_bits[0]) :
                                    (ld_s1_mway == 2'd1) ? (r_ld_m1[TAG_BITS] && ld_d_bits[1]) :
                                    (ld_s1_mway == 2'd2) ? (r_ld_m2[TAG_BITS] && ld_d_bits[2]) :
                                                           (r_ld_m3[TAG_BITS] && ld_d_bits[3]);
  wire [TAG_BITS-1:0] ld_s1_etag  = (ld_s1_mway == 2'd0) ? r_ld_m0[TAG_BITS-1:0] :
                                    (ld_s1_mway == 2'd1) ? r_ld_m1[TAG_BITS-1:0] :
                                    (ld_s1_mway == 2'd2) ? r_ld_m2[TAG_BITS-1:0] :
                                                           r_ld_m3[TAG_BITS-1:0];

  // Prefetch clean-way victim selection (when pf_s1_v_q == 1 in DC_IDLE)
  wire [3:0] pf_val_bits   = {r_st_m3[TAG_BITS], r_st_m2[TAG_BITS], r_st_m1[TAG_BITS], r_st_m0[TAG_BITS]};
  wire [3:0] pf_clean_mask = ~(pf_val_bits & st_d_bits);
  wire [1:0] pf_plru_vic   = pick_victim(pf_val_bits[0], pf_val_bits[1], pf_val_bits[2], pf_val_bits[3], st_plru);
  wire [1:0] pf_clean_way  = pf_clean_mask[pf_plru_vic] ? pf_plru_vic :
                             pf_clean_mask[0] ? 2'd0 : pf_clean_mask[1] ? 2'd1 : pf_clean_mask[2] ? 2'd2 : 2'd3;

  // Forward declarations for tag BRAM writes
  logic                meta_we0, meta_we1, meta_we2, meta_we3;
  logic [IDX_BITS-1:0] meta_wi;
  logic [TAG_BITS:0]   meta_wd;

  // 4 x 1024x18 SDP BRAM Load/IC-Probe tag arrays (2 RAMB36E2)
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mld0 (
    .clk(clk), .we(meta_we0), .waddr(meta_wi), .wdata(meta_wd), .raddr(ld_idx), .rdata(r_ld_m0)
  );
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mld1 (
    .clk(clk), .we(meta_we1), .waddr(meta_wi), .wdata(meta_wd), .raddr(ld_idx), .rdata(r_ld_m1)
  );
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mld2 (
    .clk(clk), .we(meta_we2), .waddr(meta_wi), .wdata(meta_wd), .raddr(ld_idx), .rdata(r_ld_m2)
  );
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mld3 (
    .clk(clk), .we(meta_we3), .waddr(meta_wi), .wdata(meta_wd), .raddr(ld_idx), .rdata(r_ld_m3)
  );

  // 4 x 1024x18 SDP BRAM Store / Prefetch tag arrays (2 RAMB36E2)
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mst0 (
    .clk(clk), .we(meta_we0), .waddr(meta_wi), .wdata(meta_wd), .raddr(st_idx), .rdata(r_st_m0)
  );
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mst1 (
    .clk(clk), .we(meta_we1), .waddr(meta_wi), .wdata(meta_wd), .raddr(st_idx), .rdata(r_st_m1)
  );
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mst2 (
    .clk(clk), .we(meta_we2), .waddr(meta_wi), .wdata(meta_wd), .raddr(st_idx), .rdata(r_st_m2)
  );
  sdp_bram_18 #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS), .DATA_W(TAG_BITS+1)) u_mst3 (
    .clk(clk), .we(meta_we3), .waddr(meta_wi), .wdata(meta_wd), .raddr(st_idx), .rdata(r_st_m3)
  );

  // BRAM write port control
  logic [31:0]         bram_wbe0, bram_wbe1, bram_wbe2, bram_wbe3;
  logic [IDX_BITS-1:0] bram_widx;
  logic [255:0]        bram_wdata;
  wire [31:0]          st_eff_addr = st_s1_v_q ? st_s1_addr_q     : st_addr;
  wire [31:0]          st_eff_wd   = st_s1_v_q ? st_s1_wdata_q    : st_wdata;
  wire [3:0]           st_eff_be   = st_s1_v_q ? st_s1_be_q       : st_be;
  wire [31:0]          st_eff_hwd  = st_s1_v_q ? st_s1_hi_wdata_q : st_hi_wdata;
  wire [3:0]           st_eff_hbe  = st_s1_v_q ? st_s1_hi_be_q    : st_hi_be;
  wire [1:0]           st_eff_way  = st_s1_v_q ? st_s1_hway       : st_lc_hway_c;

  wire [31:0]          st_eff_wbe  = ({28'd0, st_eff_be}  << {st_eff_addr[4:2], 2'b00}) |
                                     ({28'd0, st_eff_hbe} << {(st_eff_addr[4:2] + 3'd1), 2'b00});
  wire [255:0]         st_eff_line = st_eff_addr[2] ? {4{st_eff_wd, st_eff_hwd}}
                                                    : {4{st_eff_hwd, st_eff_wd}};

  always_comb begin
    bram_wbe0  = 32'd0;
    bram_wbe1  = 32'd0;
    bram_wbe2  = 32'd0;
    bram_wbe3  = 32'd0;
    bram_widx  = st_eff_addr[14:5];
    bram_wdata = st_eff_line;
    if (rf_sel) begin
      bram_wbe0  = {32{rf_now && (miss_way_q == 2'd0)}};
      bram_wbe1  = {32{rf_now && (miss_way_q == 2'd1)}};
      bram_wbe2  = {32{rf_now && (miss_way_q == 2'd2)}};
      bram_wbe3  = {32{rf_now && (miss_way_q == 2'd3)}};
      bram_widx  = miss_addr_q[14:5];
      for (int b = 0; b < 32; b++)
        bram_wdata[b*8 +: 8] = rf_slot                                  ? l2_rdata[b*8 +: 8] :
                               (miss_is_sgb_q && sg_be_q[miss_sg_q][b]) ? sg_rdata[b*8 +: 8] :
                               miss_wb_dirty_q                ? wb_data_q[b*8 +: 8]  : refill_buf[b*8 +: 8];
    end else if (st_eff_hit) begin
      bram_wbe0  = (st_eff_way == 2'd0) ? st_eff_wbe : 32'd0;
      bram_wbe1  = (st_eff_way == 2'd1) ? st_eff_wbe : 32'd0;
      bram_wbe2  = (st_eff_way == 2'd2) ? st_eff_wbe : 32'd0;
      bram_wbe3  = (st_eff_way == 2'd3) ? st_eff_wbe : 32'd0;
    end
  end

  // Same-cycle store -> load bypass for a load that reads the arrays while a store hit writes them
  logic [31:0] byp_lo_d_c, byp_hi_d_c;
  logic [3:0]  byp_lo_be_c, byp_hi_be_c;
  always_comb begin
    logic       byp_line;
    logic [2:0] w_ld, w_st;
    byp_line    = ld_req && st_eff_hit && (ld_addr[31:5] == st_eff_addr[31:5]);
    w_ld        = ld_addr[4:2];
    w_st        = st_eff_addr[4:2];
    byp_lo_d_c  = (w_st == w_ld) ? st_eff_wd  : st_eff_hwd;
    byp_hi_d_c  = (w_st == w_ld) ? st_eff_hwd : st_eff_wd;
    byp_lo_be_c = 4'd0;
    byp_hi_be_c = 4'd0;
    if (byp_line && (w_st == w_ld)) begin
      byp_lo_be_c = st_eff_be;
      byp_hi_be_c = st_eff_hbe;
    end else if (byp_line && (w_ld != 3'd7) && (w_st == (w_ld + 3'd1))) begin
      byp_hi_be_c = st_eff_be;
    end else if (byp_line && (|st_eff_hbe) && ((w_st + 3'd1) == w_ld)) begin
      byp_lo_be_c = st_eff_hbe;
    end
  end

  wire [IDX_BITS-1:0] bram_ridx = (state == DC_EVICT_RD || state == DC_EVICT_CAP)
                                  ? miss_addr_q[14:5] : ld_idx;

  genvar bk;
  generate
    for (bk = 0; bk < 4; bk = bk + 1) begin : gen_banks
      sdp_bram_64_be #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS)) u_w0 (
        .clk(clk), .we(bram_wbe0[bk*8 +: 8]), .waddr(bram_widx),
        .wdata(bram_wdata[bk*64 +: 64]), .raddr(bram_ridx), .rdata(ld_s1_data0[bk*64 +: 64])
      );
      sdp_bram_64_be #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS)) u_w1 (
        .clk(clk), .we(bram_wbe1[bk*8 +: 8]), .waddr(bram_widx),
        .wdata(bram_wdata[bk*64 +: 64]), .raddr(bram_ridx), .rdata(ld_s1_data1[bk*64 +: 64])
      );
      sdp_bram_64_be #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS)) u_w2 (
        .clk(clk), .we(bram_wbe2[bk*8 +: 8]), .waddr(bram_widx),
        .wdata(bram_wdata[bk*64 +: 64]), .raddr(bram_ridx), .rdata(ld_s1_data2[bk*64 +: 64])
      );
      sdp_bram_64_be #(.DEPTH(SETS), .ADDR_BITS(IDX_BITS)) u_w3 (
        .clk(clk), .we(bram_wbe3[bk*8 +: 8]), .waddr(bram_widx),
        .wdata(bram_wdata[bk*64 +: 64]), .raddr(bram_ridx), .rdata(ld_s1_data3[bk*64 +: 64])
      );
    end
  endgenerate

  logic [255:0] miss_line_sel, ld_vic_data_c;
  function automatic logic [63:0] pick_q64(input logic [255:0] line, input logic [2:0] wi);
    case (wi)
      3'd0:    return {line[ 63: 32], line[ 31:  0]};
      3'd1:    return {line[ 95: 64], line[ 63: 32]};
      3'd2:    return {line[127: 96], line[ 95: 64]};
      3'd3:    return {line[159:128], line[127: 96]};
      3'd4:    return {line[191:160], line[159:128]};
      3'd5:    return {line[223:192], line[191:160]};
      3'd6:    return {line[255:224], line[223:192]};
      default: return {32'd0,         line[255:224]};
    endcase
  endfunction

  // 1-hot OR-mux for Path #10 timing relief (replaces priority chain on ld_s1_h0..3!)
  always_comb begin
    logic [63:0] q0, q1, q2, q3;
    logic [31:0] w_lo, w_hi;
    logic [2:0]  widx;
    case (miss_way_q)
      2'd0:    miss_line_sel = ld_s1_data0;
      2'd1:    miss_line_sel = ld_s1_data1;
      2'd2:    miss_line_sel = ld_s1_data2;
      default: miss_line_sel = ld_s1_data3;
    endcase
    case (ld_s1_mway)
      2'd0:    ld_vic_data_c = ld_s1_data0;
      2'd1:    ld_vic_data_c = ld_s1_data1;
      2'd2:    ld_vic_data_c = ld_s1_data2;
      default: ld_vic_data_c = ld_s1_data3;
    endcase

    widx = ld_s1_addr[4:2];
    q0   = pick_q64(ld_s1_data0, widx);
    q1   = pick_q64(ld_s1_data1, widx);
    q2   = pick_q64(ld_s1_data2, widx);
    q3   = pick_q64(ld_s1_data3, widx);

    w_lo = (ld_h_c[0][0] ? q0[31:0]  : 32'd0) | (ld_h_c[0][1] ? q1[31:0]  : 32'd0) |
           (ld_h_c[0][2] ? q2[31:0]  : 32'd0) | (ld_h_c[0][3] ? q3[31:0]  : 32'd0);
    w_hi = (ld_h_c[1][0] ? q0[63:32] : 32'd0) | (ld_h_c[1][1] ? q1[63:32] : 32'd0) |
           (ld_h_c[1][2] ? q2[63:32] : 32'd0) | (ld_h_c[1][3] ? q3[63:32] : 32'd0);
    for (int b = 0; b < 4; b++) begin
      if (ld_s1_byp_lo_be_q[b]) w_lo[b*8 +: 8] = ld_s1_byp_lo_data_q[b*8 +: 8];
      if (ld_s1_byp_hi_be_q[b]) w_hi[b*8 +: 8] = ld_s1_byp_hi_data_q[b*8 +: 8];
    end
    ld_resp_rdata   = w_lo;
    ld_resp_rdata64 = {w_hi, w_lo};
  end

  assign ld_resp_valid    = ld_s1_valid && ((state == DC_IDLE) || in_hum_st || (state == DC_REFILL_WR) || (state == DC_WB_WAIT) || (state == DC_EVICT_RD));
  assign ld_resp_hit      = |ld_h_c[2];
  assign st_ack           = st_eff_hit || st_sgb_hit || st_sgb_alloc;
  assign lsu_busy         = (state != DC_IDLE) || ld_s1_miss || ic_wait;
  assign busy             = lsu_busy || st_s1_v_q || st_rep_q || sgb_s1_v_q;
  assign quiet_busy       = (state != DC_IDLE) || ld_s1_valid || st_s1_v_q || st_rep_q || sgb_s1_v_q || ic_wait;
  assign hum_ready        = hum_ready_q; // pure FF!
  assign hum_miss_set     = miss_addr_q[14:5];
  assign refill_done      = rf_now || ((state == DC_PF_REQ) && l2_ack && l2_pf_miss);
  assign pmu_l1d_miss_cyc = (state != DC_IDLE) && (state != DC_RESET_SCRUB) && !miss_is_pf_q;
  assign pmu_hum_hit      = (in_hum_st || (state == DC_REFILL_WR)) && !miss_is_pf_q && ld_s1_valid && ld_s1_any_hit;
  assign ic_snoop_checked = ic_checked_q;
  assign ic_snoop_hit_ack = (state == DC_IC_READ) || (state == DC_IC_WB_HIT);
  assign ic_snoop_rdata   = (state == DC_IC_WB_HIT) ? wb_data_q : miss_line_sel;

  // L2 port: background WB drain (wb_inflight_q) is mutually exclusive with DC_REFILL_REQ / DC_PF_REQ!
  assign l2_req   = wb_inflight_q || (state == DC_REFILL_REQ) || (state == DC_PF_REQ);
  assign l2_wr    = wb_inflight_q;
  assign l2_is_pf = !wb_inflight_q && (state == DC_PF_REQ);
  assign l2_addr  = wb_inflight_q ? wb_addr_q : miss_addr_q[31:5];
  assign l2_wdata = wb_data_q;

  // Clean Single-Write-Port Tag & BRAM Dirty/PLRU Updates
  always_comb begin
    logic [3:0] new_d;
    meta_we0 = 1'b0; meta_we1 = 1'b0; meta_we2 = 1'b0; meta_we3 = 1'b0;
    meta_wi  = miss_addr_q[14:5];
    meta_wd  = {1'b1, miss_addr_q[31:15]};

    dp_we    = 1'b0;
    dp_wi    = st_s1_idx;
    dp_wd    = 7'd0;
    new_d    = 4'd0;

    if (state == DC_RESET_SCRUB) begin
      meta_we0 = 1'b1; meta_we1 = 1'b1; meta_we2 = 1'b1; meta_we3 = 1'b1;
      meta_wi  = scrub_cnt; meta_wd = '0;
      dp_we    = 1'b1; dp_wi = scrub_cnt; dp_wd = 7'd0;
    end else if (rf_sel) begin
      meta_we0 = rf_now && (miss_way_q == 2'd0);
      meta_we1 = rf_now && (miss_way_q == 2'd1);
      meta_we2 = rf_now && (miss_way_q == 2'd2);
      meta_we3 = rf_now && (miss_way_q == 2'd3);
      meta_wi  = miss_addr_q[14:5];
      meta_wd  = {1'b1, miss_addr_q[31:15]};
      new_d    = miss_dp_q[6:3];
      new_d[miss_way_q] = miss_is_sgb_q || miss_wb_dirty_q;
      dp_we    = rf_now;
      dp_wi    = miss_addr_q[14:5];
      dp_wd    = {new_d, next_plru(miss_dp_q[2:0], miss_way_q)};
    end else if (st_s1_hit || st_s1_hum_hit) begin
      new_d = st_d_bits | {st_s1_h3, st_s1_h2, st_s1_h1, st_s1_h0};
      dp_we = 1'b1;
      dp_wi = st_s1_addr_q[14:5];
      dp_wd = {new_d, next_plru(st_plru, st_s1_hway)};
    end else if ((state == DC_IDLE) && ld_s1_valid && ld_s1_any_hit && !st_s1_v_q) begin
      dp_we = 1'b1;
      dp_wi = ld_s1_addr[14:5];
      dp_wd = {ld_d_bits, next_plru(ld_plru, ld_s1_hway)};
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
`ifdef SIMULATION
      state         <= DC_IDLE;
`else
      state         <= DC_RESET_SCRUB;
`endif
      scrub_cnt       <= '0;
      ic_checked_q    <= 1'b0;
      hum_ready_q     <= 1'b0;
      dp_fwd_v_q      <= 1'b0;
      dp_fwd_idx_q    <= '0;
      dp_fwd_val_q    <= 7'd0;
      st_lc_v_q       <= 4'b0;
      for (int k = 0; k < 4; k++) begin
        st_lc_line_q[k] <= '0;
        st_lc_way_q[k]  <= 2'd0;
      end
      st_lc_rr_q          <= 2'd0;
      st_s1_v_q           <= 1'b0;
      st_s1_hum_pf_sent_q <= 1'b0;
      st_s1_addr_q        <= 32'd0;
      st_s1_wdata_q       <= 32'd0;
      st_s1_hi_wdata_q    <= 32'd0;
      st_s1_be_q          <= 4'd0;
      st_s1_hi_be_q       <= 4'd0;
      ld_s1_valid         <= 1'b0;
      ld_s1_addr          <= 32'd0;
      ld_s1_byp_lo_be_q   <= 4'd0;
      ld_s1_byp_hi_be_q   <= 4'd0;
      ld_s1_st_col_q      <= 1'b0;
      ld_s1_byp_lo_data_q <= 32'd0;
      ld_s1_byp_hi_data_q <= 32'd0;
      miss_is_sgb_q       <= 1'b0;
      miss_nofetch_q      <= 1'b0;
      sg_v_q              <= '0;
      sg_full_q           <= '0;
      sg_strm_q           <= '0;
      sg_hd_q             <= 2'd0;
      sg_tl_q             <= 2'd0;
      sg_la_q             <= 2'd0;
      miss_sg_q           <= 2'd0;
      for (int i = 0; i < SGN; i++) begin
        sg_line_q[i] <= '0;
        sg_be_q[i]   <= 32'd0;
      end
      sgb_last_q          <= '0;
      sgb_force_q         <= 1'b0;
      sgb_run_q           <= 2'd0;
      sg_hint_q           <= '0;
      hint2_v_q           <= 1'b0;
      hint2_a_q           <= '0;
      sgb_age_q           <= 6'd0;
      sgb_s1_v_q          <= 1'b0;
      st_rep_q            <= 1'b0;
      miss_is_pf_q        <= 1'b0;
      miss_is_sys_q       <= 1'b0;
      miss_evict_q        <= 1'b0;
      miss_wb_dirty_q     <= 1'b0;
      miss_dp_q           <= 7'd0;
      wb_v_q              <= 1'b0;
      wb_inflight_q       <= 1'b0;
      wb_addr_q           <= '0;
      l1pf_last_q[0]      <= '0;
      l1pf_last_q[1]      <= '0;
      l1pf_dir_q          <= 2'b00;
      l1pf_lru_q          <= 1'b0;
      l1pf_tag_v_q        <= 2'b00;
      l1pf_tag_addr_q[0]  <= '0;
      l1pf_tag_addr_q[1]  <= '0;
      l1pf_pend_v_q       <= 1'b0;
      l1pf_pend_addr_q    <= '0;
      l1pf_pend_str_q     <= 1'b0;
      pf_s1_v_q           <= 1'b0;
      pf_s1_addr_q        <= '0;
      pf_s1_str_q         <= 1'b0;
      snoop_valid         <= 1'b0;
      snoop_line_addr     <= '0;
      hum_pf_valid        <= 1'b0;
      hum_pf_addr         <= '0;
      cnt_ld_hits         <= 32'd0;
      cnt_ld_misses       <= 32'd0;
      cnt_st_hits         <= 32'd0;
      cnt_st_misses       <= 32'd0;
    end else begin
      logic hint_now;                    // hum_pf_valid is set in this clock
      hint_now     = 1'b0;
      hum_pf_valid <= 1'b0;
      sgb_s1_v_q   <= 1'b0;
      dp_fwd_v_q   <= dp_we;
      dp_fwd_idx_q <= dp_wi;
      dp_fwd_val_q <= dp_wd;

      // The store and the prefetch that may be probed are taken along in every clock while S1 has none (and none waits there to be replayed); only the valid
      // bits wait for the state machine. (Not pf_s1_str_q: it is read again when the prefetched line has come.)
      if (!st_s1_v_q && !st_rep_q) begin
        st_s1_addr_q     <= st_addr;
        st_s1_wdata_q    <= st_wdata;
        st_s1_be_q       <= st_be;
        st_s1_hi_wdata_q <= st_hi_wdata;
        st_s1_hi_be_q    <= st_hi_be;
      end
      if (!pf_s1_v_q) pf_s1_addr_q <= l1pf_pend_addr_q;

      if (wb_inflight_q && l2_ack) begin
        wb_inflight_q <= 1'b0;
        wb_v_q        <= 1'b0;
      end

      if (!ic_snoop_req) ic_checked_q <= 1'b0;

      // Free-running load bypass capture (only looked at while ld_s1_valid)
      ld_s1_byp_lo_data_q <= byp_lo_d_c;
      ld_s1_byp_hi_data_q <= byp_hi_d_c;
      ld_s1_byp_lo_be_q   <= byp_lo_be_c;
      ld_s1_byp_hi_be_q   <= byp_hi_be_c;
      ld_s1_st_col_q      <= st_eff_hit && (st_eff_addr[14:5] == ld_addr[14:5]);

      snoop_valid     <= st_ack;
      snoop_line_addr <= st_eff_addr[31:5];

      // Chained prefetch-hit trigger: demand load hits a prefetched line -> immediately queue next line!
      if (((state == DC_IDLE) || in_hum_st) && ld_s1_valid && ld_s1_any_hit && !sys_use_l1d_in) begin
        for (int s = 0; s < 2; s++) begin
          if (l1pf_tag_v_q[s] && (ld_s1_addr[31:5] == l1pf_tag_addr_q[s])) begin
            logic [31:5] nxt_l;
            logic        same_pg;
            nxt_l   = l1pf_dir_q[s] ? (ld_s1_addr[31:5] - 27'd1) : (ld_s1_addr[31:5] + 27'd1);
            same_pg = l1pf_dir_q[s] ? (ld_s1_addr[11:5] != 7'h00) : (ld_s1_addr[11:5] != 7'h7F);
            l1pf_tag_v_q[s] <= 1'b0;
            l1pf_last_q[s]  <= ld_s1_addr[31:5];
            if (same_pg && !l1pf_pend_v_q) begin
              l1pf_pend_v_q    <= 1'b1;
              l1pf_pend_addr_q <= nxt_l;
              l1pf_pend_str_q  <= s[0];
            end
          end
        end
      end

      case (state)
        DC_RESET_SCRUB: begin
          hum_ready_q <= 1'b0;
          st_lc_v_q   <= 4'b0;
          st_s1_v_q   <= 1'b0;
          pf_s1_v_q   <= 1'b0;
          if (scrub_cnt == IDX_BITS'(SETS - 1)) state <= DC_IDLE;
          else scrub_cnt <= scrub_cnt + 1'b1;
        end

        DC_IDLE: begin
          logic wb_done_now, wb_still_v;
          wb_done_now = wb_inflight_q && l2_ack;
          wb_still_v  = wb_v_q && !wb_done_now;

          if (ld_s1_valid && ld_s1_any_hit) begin
            cnt_ld_hits <= cnt_ld_hits + 32'd1;
          end

          if (ld_s1_miss) begin
            // Train 2-stream (+/-1) L1D prefetcher on demand load miss
            if (!sys_use_l1d_in) begin
              logic [31:5] la;
              la = ld_s1_addr[31:5];
              if (l1pf_pend_v_q && (l1pf_pend_addr_q == la)) l1pf_pend_v_q <= 1'b0;
              if (la == (l1pf_last_q[0] + 27'd1)) begin
                l1pf_last_q[0] <= la; l1pf_dir_q[0] <= 1'b0; l1pf_lru_q <= 1'b1;
                if (la[11:5] != 7'h7F) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= la + 27'd1; l1pf_pend_str_q <= 1'b0; end
              end else if (la == (l1pf_last_q[0] - 27'd1)) begin
                l1pf_last_q[0] <= la; l1pf_dir_q[0] <= 1'b1; l1pf_lru_q <= 1'b1;
                if (la[11:5] != 7'h00) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= la - 27'd1; l1pf_pend_str_q <= 1'b0; end
              end else if (la == (l1pf_last_q[1] + 27'd1)) begin
                l1pf_last_q[1] <= la; l1pf_dir_q[1] <= 1'b0; l1pf_lru_q <= 1'b0;
                if (la[11:5] != 7'h7F) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= la + 27'd1; l1pf_pend_str_q <= 1'b1; end
              end else if (la == (l1pf_last_q[1] - 27'd1)) begin
                l1pf_last_q[1] <= la; l1pf_dir_q[1] <= 1'b1; l1pf_lru_q <= 1'b0;
                if (la[11:5] != 7'h00) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= la - 27'd1; l1pf_pend_str_q <= 1'b1; end
              end else if ((la != l1pf_last_q[0]) && (la != l1pf_last_q[1])) begin
                if (!l1pf_lru_q) l1pf_last_q[0] <= la;
                else             l1pf_last_q[1] <= la;
                l1pf_lru_q <= ~l1pf_lru_q;
                // No stream: the next line is asked for too (it comes only if the L2 has it)
                l1pf_dir_q[l1pf_lru_q] <= 1'b0;
                if (la[11:5] != 7'h7F) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= la + 27'd1; l1pf_pend_str_q <= l1pf_lru_q; end
              end
            end

            cnt_ld_misses   <= cnt_ld_misses + 32'd1;
            miss_is_sgb_q   <= ld_sgb_m;
            miss_nofetch_q  <= ld_sgb_m && ld_sg_full;
            miss_sg_q       <= ld_sg_m[0] ? 2'd0 : ld_sg_m[1] ? 2'd1 : 2'd2;
            miss_is_pf_q    <= 1'b0;
            miss_is_sys_q   <= sys_use_l1d_in;
            miss_addr_q     <= ld_s1_addr;
            miss_way_q      <= ld_s1_mway;
            miss_evict_q    <= ld_s1_evict;
            miss_wb_dirty_q <= 1'b0;
            miss_dp_q       <= ld_dp_eff;
            evict_tag_q     <= ld_s1_etag;
            ld_s1_valid     <= 1'b0;
            st_s1_v_q       <= 1'b0;
            pf_s1_v_q       <= 1'b0;
            if (wb_still_v && !wb_inflight_q && !ld_s1_evict && (wb_addr_q == ld_s1_addr[31:5])) begin
              wb_v_q          <= 1'b0;
              miss_wb_dirty_q <= 1'b1;
              hum_ready_q     <= 1'b0;
              state           <= DC_REFILL_WR;
            end else if (wb_inflight_q && !wb_done_now) begin
              hum_ready_q     <= 1'b0;
              state           <= DC_WB_WAIT;
            end else if (wb_still_v && (ld_s1_evict || (wb_addr_q == ld_s1_addr[31:5]))) begin
              wb_inflight_q   <= 1'b1;
              hum_ready_q     <= 1'b0;
              state           <= DC_WB_WAIT;
            end else begin
              if (ld_s1_evict && !ld_s1_st_col_q) begin
                wb_v_q        <= 1'b1;
                wb_addr_q     <= {ld_s1_etag, ld_s1_addr[14:5]};
                wb_data_q     <= ld_vic_data_c;
              end
              hum_ready_q     <= !sys_use_l1d_in && !(ld_sgb_m && ld_sg_full) && !(ld_s1_evict && ld_s1_st_col_q);
              state           <= (ld_s1_evict && ld_s1_st_col_q) ? DC_EVICT_RD :
                                 (ld_sgb_m && ld_sg_full)        ? DC_REFILL_WR : DC_REFILL_REQ;
            end
          end else if (sgb_s1_v_q) begin
            // Install the SGB line: complete -> no L2 read; partial -> fetch and merge
            logic [1:0] mway;
            logic       need_evict;
            mway       = pick_victim(r_st_m0[TAG_BITS], r_st_m1[TAG_BITS],
                                     r_st_m2[TAG_BITS], r_st_m3[TAG_BITS], st_plru);
            need_evict = (mway == 2'd0) ? (r_st_m0[TAG_BITS] && st_d_bits[0]) :
                         (mway == 2'd1) ? (r_st_m1[TAG_BITS] && st_d_bits[1]) :
                         (mway == 2'd2) ? (r_st_m2[TAG_BITS] && st_d_bits[2]) :
                                          (r_st_m3[TAG_BITS] && st_d_bits[3]);
            // Train 2-stream (+/-1) L1D prefetcher on partially written lines only
            if (!sys_use_l1d_in && !sgb_full_q) begin
              logic [31:5] sa;
              sa = sgb_line_q;
              if (l1pf_pend_v_q && (l1pf_pend_addr_q == sa)) l1pf_pend_v_q <= 1'b0;
              if (sa == (l1pf_last_q[0] + 27'd1)) begin
                l1pf_last_q[0] <= sa; l1pf_dir_q[0] <= 1'b0; l1pf_lru_q <= 1'b1;
                if (sa[11:5] != 7'h7F) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= sa + 27'd1; l1pf_pend_str_q <= 1'b0; end
              end else if (sa == (l1pf_last_q[0] - 27'd1)) begin
                l1pf_last_q[0] <= sa; l1pf_dir_q[0] <= 1'b1; l1pf_lru_q <= 1'b1;
                if (sa[11:5] != 7'h00) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= sa - 27'd1; l1pf_pend_str_q <= 1'b0; end
              end else if (sa == (l1pf_last_q[1] + 27'd1)) begin
                l1pf_last_q[1] <= sa; l1pf_dir_q[1] <= 1'b0; l1pf_lru_q <= 1'b0;
                if (sa[11:5] != 7'h7F) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= sa + 27'd1; l1pf_pend_str_q <= 1'b1; end
              end else if (sa == (l1pf_last_q[1] - 27'd1)) begin
                l1pf_last_q[1] <= sa; l1pf_dir_q[1] <= 1'b1; l1pf_lru_q <= 1'b0;
                if (sa[11:5] != 7'h00) begin l1pf_pend_v_q <= 1'b1; l1pf_pend_addr_q <= sa - 27'd1; l1pf_pend_str_q <= 1'b1; end
              end else if ((sa != l1pf_last_q[0]) && (sa != l1pf_last_q[1])) begin
                if (!l1pf_lru_q) l1pf_last_q[0] <= sa;
                else             l1pf_last_q[1] <= sa;
                l1pf_lru_q <= ~l1pf_lru_q;
              end
            end

            miss_is_sgb_q   <= 1'b1;
            miss_sg_q       <= sg_hd_q;
            miss_nofetch_q  <= sgb_full_q;
            miss_is_pf_q    <= 1'b0;
            miss_is_sys_q   <= sys_use_l1d_in;
            miss_addr_q     <= {sgb_line_q, 5'd0};
            miss_way_q      <= mway;
            miss_evict_q    <= need_evict;
            miss_wb_dirty_q <= 1'b0;
            miss_dp_q       <= st_dp_eff;
            evict_tag_q     <= (mway == 2'd0) ? r_st_m0[TAG_BITS-1:0] :
                               (mway == 2'd1) ? r_st_m1[TAG_BITS-1:0] :
                               (mway == 2'd2) ? r_st_m2[TAG_BITS-1:0] :
                                                r_st_m3[TAG_BITS-1:0];
            ld_s1_valid     <= ld_req;           // (a load sent in this clock has read the arrays: it is answered in the next state, whichever it is)
            ld_s1_addr      <= ld_addr;
            st_s1_v_q       <= 1'b0;
            pf_s1_v_q       <= 1'b0;
            if (wb_still_v && !wb_inflight_q && !need_evict && (wb_addr_q == sgb_line_q)) begin
              wb_v_q          <= 1'b0;
              miss_wb_dirty_q <= 1'b1;
              hum_ready_q     <= 1'b0;
              state           <= DC_REFILL_WR;
            end else if (sgb_full_q && !need_evict) begin
              hum_ready_q     <= 1'b0;
              state           <= DC_REFILL_WR;
            end else if (wb_inflight_q && !wb_done_now) begin
              hum_ready_q     <= 1'b0;
              state           <= DC_WB_WAIT;
            end else if (wb_still_v && (need_evict || (wb_addr_q == sgb_line_q))) begin
              wb_inflight_q   <= 1'b1;
              hum_ready_q     <= 1'b0;
              state           <= DC_WB_WAIT;
            end else begin
              hum_ready_q     <= !need_evict && !sys_use_l1d_in;
              state           <= need_evict ? DC_EVICT_RD : DC_REFILL_REQ;
            end
          end else if (ic_snoop_req && !ic_checked_q && !st_s1_v_q && !st_rep_q && sq_empty_in &&
                       !sgb_ic_match) begin
            if (st_eff_hit) cnt_st_hits <= cnt_st_hits + 32'd1;
            ld_s1_valid <= 1'b0;
            pf_s1_v_q   <= 1'b0;
            hum_ready_q <= 1'b0;
            if (wb_v_q && (wb_addr_q == ic_snoop_addr))
              state <= DC_IC_WB_HIT;
            else
              state <= DC_IC_PROBE;
          end else if (pf_s1_v_q && !st_s1_v_q && !wb_inflight_q && !sys_use_l1d_in &&
                       !(wb_still_v && (wb_addr_q == pf_s1_addr_q)) &&
                       !(|pf_sg_m)) begin
            // Evaluate 1-cycle L1D prefetch tag check (never steals a cycle from active loads or stores!)
            pf_s1_v_q     <= 1'b0;
            l1pf_pend_v_q <= 1'b0;
            // Keep any same-cycle ld_req alive into DC_PF_REQ so LSU never drops a load response!
            ld_s1_valid         <= ld_req;
            ld_s1_addr          <= ld_addr;
            if (st_eff_hit) cnt_st_hits <= cnt_st_hits + 32'd1;
            if (!st_s1_any_h && (|pf_clean_mask)) begin
              miss_is_sgb_q   <= 1'b0;
              miss_nofetch_q  <= 1'b0;
              miss_is_pf_q    <= 1'b1;
              miss_is_sys_q   <= 1'b0;
              miss_addr_q     <= {pf_s1_addr_q, 5'd0};
              miss_way_q      <= pf_clean_way;
              miss_evict_q    <= 1'b0;
              miss_wb_dirty_q <= 1'b0;
              miss_dp_q       <= st_dp_eff;
              hum_ready_q     <= 1'b1;
              state           <= DC_PF_REQ;
            end else if (wb_still_v && !wb_inflight_q) begin
              wb_inflight_q <= 1'b1;
            end
          end else begin
            // If pf_s1_v_q couldn't launch due to st_req/wb_inflight, drop probe (l1pf_pend_v_q stays pending!)
            pf_s1_v_q <= 1'b0;
            if (wb_still_v && !wb_inflight_q) wb_inflight_q <= 1'b1;
            if (st_eff_hit) cnt_st_hits <= cnt_st_hits + 32'd1;
            if (st_s1_hit) begin
              logic [1:0] lc_ins;
              logic       lc_dup;
              st_s1_v_q <= 1'b0;
              lc_dup    = 1'b0;
              lc_ins    = st_lc_rr_q;
              for (int k = 0; k < 4; k++) begin
                if (st_lc_v_q[k] && (st_lc_line_q[k] == st_s1_addr_q[31:5])) begin
                  lc_dup = 1'b1;
                  lc_ins = 2'(k);
                end
              end
              st_lc_v_q[lc_ins]    <= 1'b1;
              st_lc_line_q[lc_ins] <= st_s1_addr_q[31:5];
              st_lc_way_q[lc_ins]  <= st_s1_hway;
              if (!lc_dup) st_lc_rr_q <= st_lc_rr_q + 2'd1;
            end else if (st_s1_nohit) begin
              // Allocated into the SGB (below), or SGB busy: the LSU presents its store again, a sys store is replayed
              st_s1_v_q <= 1'b0;
              st_rep_q  <= sg_v_q[sg_tl_q] && sys_use_l1d_in;
            end else if (st_rep_s0) begin
              st_s1_v_q <= 1'b1;
              st_rep_q  <= 1'b0;
            end else if (st_s0_probe) begin
              st_s1_v_q           <= 1'b1;
              st_s1_hum_pf_sent_q <= 1'b0;
            end else if (pf_probe_s0) begin
              pf_s1_v_q    <= 1'b1;
              pf_s1_str_q  <= l1pf_pend_str_q;
            end
            if (sgb_probe_s0) sgb_s1_v_q <= 1'b1;
            ld_s1_valid <= ld_req;
            ld_s1_addr  <= ld_addr;
          end
        end

        DC_WB_WAIT: begin
          ld_s1_valid <= 1'b0;
          if (!wb_inflight_q || l2_ack) begin
            hum_ready_q <= !miss_evict_q && !miss_is_sys_q && !miss_nofetch_q;
            state       <= miss_evict_q ? DC_EVICT_RD : miss_nofetch_q ? DC_REFILL_WR : DC_REFILL_REQ;
          end
        end

        DC_EVICT_RD: begin
          ld_s1_valid <= 1'b0;
          state       <= DC_EVICT_CAP;
        end

        DC_EVICT_CAP: begin
          wb_v_q      <= 1'b1;
          wb_addr_q   <= {evict_tag_q, miss_addr_q[14:5]};
          wb_data_q   <= miss_line_sel;
          hum_ready_q <= !miss_is_sys_q && !miss_nofetch_q;
          state       <= miss_nofetch_q ? DC_REFILL_WR : DC_REFILL_REQ;
        end

        DC_REFILL_REQ, DC_PF_REQ: begin
          // Full Load-HUM + Full-L1D Store-HUM (both st_lc fast hits AND u_mst0..3 S1 hits!)
          if (st_hum_fast_hit || st_s1_hum_hit) cnt_st_hits <= cnt_st_hits + 32'd1;
          if (st_s1_hum_hit) begin
            logic [1:0] lc_ins;
            logic       lc_dup;
            st_s1_v_q <= 1'b0;
            lc_dup    = 1'b0;
            lc_ins    = st_lc_rr_q;
            for (int k = 0; k < 4; k++) begin
              if (st_lc_v_q[k] && (st_lc_line_q[k] == st_s1_addr_q[31:5])) begin
                lc_dup = 1'b1;
                lc_ins = 2'(k);
              end
            end
            st_lc_v_q[lc_ins]    <= 1'b1;
            st_lc_line_q[lc_ins] <= st_s1_addr_q[31:5];
            st_lc_way_q[lc_ins]  <= st_s1_hway;
            if (!lc_dup) st_lc_rr_q <= st_lc_rr_q + 2'd1;
          end else if (st_sgb_alloc) begin
            st_s1_v_q <= 1'b0;
          end else if (st_sgb_wait) begin
            // SGB busy: warm the L2 for a store miss that does not simply continue the SGB stream
            if (!l2_ack && !st_s1_hum_pf_sent_q && (st_s1_addr_q[31:5] != (sgb_last_q + 27'd1)) &&
                !(wb_v_q && (wb_addr_q == st_s1_addr_q[31:5]))) begin
              hint_now            = 1'b1;
              hum_pf_valid        <= 1'b1;
              hum_pf_addr         <= st_s1_addr_q[31:5];
              st_s1_hum_pf_sent_q <= 1'b1;
            end
          end else if (st_s0_hum_probe) begin
            st_s1_v_q           <= 1'b1;
            st_s1_hum_pf_sent_q <= 1'b0;
          end

          if (ld_s1_valid) begin
            if (ld_s1_any_hit) begin
              cnt_ld_hits <= cnt_ld_hits + 32'd1;
            end else if (!l2_ack && !(wb_v_q && (wb_addr_q == ld_s1_addr[31:5])) &&
                         (ld_s1_addr[31:5] != miss_addr_q[31:5])) begin
              hint_now     = 1'b1;
              hum_pf_valid <= 1'b1;
              hum_pf_addr  <= ld_s1_addr[31:5];
            end
          end

          if (sgb_probe_s0) st_s1_v_q <= 1'b0;                 // (slot of the refill: the tags of the store in S1 are not read again)

          // Accept HUM load even on l2_ack cycle because hum_ready_q is pure-FF (BRAM output valid on DC_REFILL_WR!)
          ld_s1_valid <= ld_req && (ld_addr[14:5] != miss_addr_q[14:5]);
          ld_s1_addr  <= ld_addr;
          if (l2_ack) begin
            hum_ready_q <= 1'b0;
            // A store in S1 (always of another set) goes on in DC_IDLE; not behind a merge, where the tag port reads for others: the LSU presents it again
            if (miss_is_sgb_q) st_s1_v_q <= 1'b0;
            if (rf_fast && sgb_probe_s0) sgb_s1_v_q <= 1'b1;
            if (rf_fast && pf_probe_s0) begin
              pf_s1_v_q    <= 1'b1;
              pf_s1_str_q  <= l1pf_pend_str_q;
            end
            if ((state == DC_PF_REQ) && l2_pf_miss) begin
              // L2 miss on speculative L1D prefetch: abort immediately (0 DDR4 stall!)
              miss_is_pf_q <= 1'b0;
              state        <= DC_IDLE;
            end else if (miss_is_sgb_q) begin
              refill_buf <= l2_rdata;
              state      <= DC_REFILL_WR;
            end else begin
              // Written in this clock (rf_fast): the line that was there leaves the store micro-cache
              for (int k = 0; k < 4; k++)
                if (st_lc_v_q[k] && (st_lc_line_q[k][14:5] == miss_addr_q[14:5]) && (st_lc_way_q[k] == miss_way_q)) st_lc_v_q[k] <= 1'b0;
              if (miss_is_pf_q) begin                          // (trigger for the next line)
                l1pf_tag_v_q[pf_s1_str_q]    <= 1'b1;
                l1pf_tag_addr_q[pf_s1_str_q] <= miss_addr_q[31:5];
                miss_is_pf_q                 <= 1'b0;
              end
              state <= DC_IDLE;
            end
          end
        end

        DC_REFILL_WR: begin
          hum_ready_q <= 1'b0;
          if (ld_s1_valid && ld_s1_any_hit) begin
            cnt_ld_hits <= cnt_ld_hits + 32'd1;
          end
          ld_s1_valid <= 1'b0;
          // Invalidate any evicted {set, way} in the 4-entry store micro-cache, then install the merged SGB line!
          for (int k = 0; k < 4; k++) begin
            if (st_lc_v_q[k] && (st_lc_line_q[k][14:5] == miss_addr_q[14:5]) &&
                (st_lc_way_q[k] == miss_way_q)) begin
              st_lc_v_q[k] <= 1'b0;
            end
          end
          if (miss_is_sgb_q) begin
            st_lc_v_q[st_lc_rr_q]    <= 1'b1;
            st_lc_line_q[st_lc_rr_q] <= miss_addr_q[31:5];
            st_lc_way_q[st_lc_rr_q]  <= miss_way_q;
            st_lc_rr_q               <= st_lc_rr_q + 2'd1;
          end
          miss_is_sgb_q  <= 1'b0;
          miss_nofetch_q <= 1'b0;
          if (sgb_probe_s0) sgb_s1_v_q <= 1'b1;
          if (miss_is_pf_q) begin
            // Record prefetched line for chained next-line prefetch trigger on hit!
            l1pf_tag_v_q[pf_s1_str_q]    <= 1'b1;
            l1pf_tag_addr_q[pf_s1_str_q] <= miss_addr_q[31:5];
            miss_is_pf_q                 <= 1'b0;
          end else if (pf_probe_s0) begin
            // Free u_mst0..3 probe on DC_REFILL_WR -> next cycle DC_IDLE launches L2-hit prefetch with 0 bubbles!
            pf_s1_v_q    <= 1'b1;
            pf_s1_str_q  <= l1pf_pend_str_q;
          end
          state <= DC_IDLE;
        end

        DC_IC_PROBE: begin
          state <= DC_IC_PROBE2;
        end

        DC_IC_PROBE2: begin
          if (ld_s1_any_hit) begin
            miss_way_q <= ld_s1_hway;
            state      <= DC_IC_READ;
          end else begin
            ic_checked_q <= 1'b1;
            state        <= DC_IDLE;
          end
        end

        DC_IC_READ, DC_IC_WB_HIT: begin
          ic_checked_q <= 1'b1;
          state        <= DC_IDLE;
        end

        default: state <= DC_IDLE;
      endcase

      // ---- Store-gather buffer ----
      for (int i = 0; i < SGN; i++) begin
        sg_full_q[i] <= sg_v_q[i] && (&sg_be_q[i]);
        if (st_sgb_hit && st_sg_m[i]) sg_be_q[i] <= sg_be_q[i] | st_eff_wbe;
      end
      if (st_sgb_hit || st_sgb_alloc || !sgb_v_q) sgb_age_q <= 6'd0;
      else if (sgb_age_q != 6'd63)                sgb_age_q <= sgb_age_q + 6'd1;
      if (sgb_v_q && (st_sgb_wait || (sgb_age_q == 6'd63) || (ic_snoop_req && !ic_checked_q && sgb_ic_match))) sgb_force_q <= 1'b1;
      if (sgb_s1_v_q && !sgb_full_q) sgb_run_q <= 2'd0;        // partially written: not a block-write stream
      if (sgb_to_wb) begin
        wb_v_q    <= 1'b1;
        wb_addr_q <= sgb_line_q;
        wb_data_q <= sg_rdata;
      end
      if ((state == DC_REFILL_WR) && miss_is_sgb_q) begin
        sg_v_q[miss_sg_q]    <= 1'b0;
        sg_full_q[miss_sg_q] <= 1'b0;
        if (miss_sg_q == sg_hd_q) begin sg_hd_q <= sgnx(sg_hd_q); sgb_force_q <= 1'b0; end
      end else if (sgb_to_wb) begin
        sg_v_q[sg_hd_q]    <= 1'b0;
        sg_full_q[sg_hd_q] <= 1'b0;
        sg_hd_q            <= sgnx(sg_hd_q);
        sgb_force_q        <= 1'b0;
      end else if (!sgb_v_q && (sg_hd_q != sg_tl_q)) begin
        sg_hd_q <= sgnx(sg_hd_q);                             // the oldest one was taken out by a load
      end
      if (st_sgb_alloc) begin
        cnt_st_misses       <= cnt_st_misses + 32'd1;
        if (((st_s1_addr_q[31:5] != (sgb_last_q + 27'd1)) || (sgb_run_q == 2'd0)) && (st_eff_wbe != 32'hFFFF_FFFF) && !st_s1_hum_pf_sent_q && !(wb_v_q && (wb_addr_q == st_s1_addr_q[31:5]))) begin   // it will be merged with its old contents: fetch them into the L2 now
          hint_now     = 1'b1;
          hum_pf_valid <= 1'b1;
          hum_pf_addr  <= st_s1_addr_q[31:5];
        end
        sg_hint_q[sg_tl_q] <= hint_now || st_s1_hum_pf_sent_q;
        // The run ends with a line that is only partly written: it will be merged with its old contents
        if ((st_s1_addr_q[31:5] != (sgb_last_q + 27'd1)) && sg_v_q[sg_la_q] && !sg_full_q[sg_la_q] && !sg_hint_q[sg_la_q]) begin
          hint2_v_q <= 1'b1;
          hint2_a_q <= sg_line_q[sg_la_q];
          sg_hint_q[sg_la_q] <= 1'b1;
        end
        sg_v_q[sg_tl_q]     <= 1'b1;
        sg_line_q[sg_tl_q]  <= st_s1_addr_q[31:5];
        sg_be_q[sg_tl_q]    <= st_eff_wbe;
        sg_full_q[sg_tl_q]  <= 1'b0;
        sgb_last_q          <= st_s1_addr_q[31:5];
        sg_la_q             <= sg_tl_q;
        sg_tl_q             <= sgnx(sg_tl_q);
        // the line before counts when it has been written completely (still here, or gone as a complete line)
        if ((st_s1_addr_q[31:5] != (sgb_last_q + 27'd1)) || (sg_v_q[sg_la_q] && !sg_full_q[sg_la_q])) begin
          sgb_run_q          <= 2'd0;
          sg_strm_q[sg_tl_q] <= 1'b0;
        end else begin
          if (sgb_run_q != 2'd3) sgb_run_q <= sgb_run_q + 2'd1;
          sg_strm_q[sg_tl_q] <= (sgb_run_q != 2'd0);
        end
      end
      if (hint2_v_q && !hint_now) begin
        hint2_v_q    <= 1'b0;
        hum_pf_valid <= !(wb_v_q && (wb_addr_q == hint2_a_q));
        hum_pf_addr  <= hint2_a_q;
      end
    end
  end

`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst) begin
    if (in_hum_st && l2_ack && !miss_is_sgb_q && !rf_slot) $fatal(1, "l1d_cache: an answer of the L2 that was not announced");
    if (in_hum_st && l2_ack && st_s1_v_q && (st_s1_addr_q[14:5] == miss_addr_q[14:5])) $fatal(1, "l1d_cache: a store of the set of the miss is in S1");
    if ((st_s0_probe || st_s0_hum_probe) && st_rep_q) $fatal(1, "l1d_cache: a store is probed while another one waits to be replayed");
    if (rf_slot && st_eff_hit) $fatal(1, "l1d_cache: a store writes in the slot of the refill");
  end
`endif
endmodule
