// ============================================================================
// l1d_cache.sv — 128 KiB 4-Way Set-Associative BRAM L1D + 1-Entry Victim WB Buffer
// - 1024 sets x 4 ways x 32-byte lines = 128 KiB (32 RAMB36E2 data -> 100% BRAM!)
// - Pure distributed LUTRAM metadata (1W2R: ld_idx & st_idx) + 3-bit Tree-PLRU.
// - 1-Entry Victim Writeback Buffer overlaps dirty L1D evictions with refills
//   and drains to L2 in the background during DC_IDLE; coherent with both L1D
//   refill hits and L1I SMC coherence probes (`DC_IC_WB_HIT`).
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
  // Canonical Xilinx UG901 Byte-Write-Enable Simple Dual-Port BRAM Template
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
  output logic [31:0]  ld_resp_rdata,   // aligned 32-bit word at ld_addr[4:2]
  output logic [63:0]  ld_resp_rdata64, // 4-byte-aligned 64-bit qword at ld_addr[4:2] (when != 7)

  // Store Commit Port (from LSU SQ head, non-speculative; supports 1-cyc dual-word same-line unaligned stores!)
  input  logic         st_req,
  input  logic [31:0]  st_addr,
  input  logic [31:0]  st_wdata,
  input  logic [3:0]   st_be,
  input  logic [31:0]  st_hi_wdata,
  input  logic [3:0]   st_hi_be,
  output logic         st_ack,          // 1 -> store committed into L1D

  // Cache busy indicator (during scrub/refill/eviction) + Non-Blocking Hit-Under-Miss (v6.3)
  input  logic         sys_use_l1d_in,  // C5: latched into miss_is_sys_q on miss launch!
  output logic         busy,            // Full busy (incl. st_s1_v_q, for u_be/u_sys/DMA/PTW)
  output logic         lsu_busy,        // LSU-facing busy (excludes st_s1_v_q -> concurrent loads!)
  output logic         hum_ready,       // 1 -> L1D in DC_REFILL_REQ & !miss_is_sys_q (pure FF!)
  output logic [9:0]   hum_miss_set,    // set index currently being refilled (block same-set HUM)
  output logic         refill_done,     // 1-cycle pulse on DC_REFILL_WR -> clear LQ miss_wait!
  output logic         hum_pf_valid,    // 1-cycle registered 2nd-miss MLP prefetch hint -> u_l2!
  output logic [31:5]  hum_pf_addr,

  // Registered SMC snoop to L1I + L1I-miss dirty-line coherence probe
  output logic         snoop_valid,
  output logic [31:5]  snoop_line_addr,
  input  logic         sq_empty_in,     // 1 -> all committed SQ stores drained to L1D before IC probe
  input  logic         ic_snoop_req,
  input  logic [31:5]  ic_snoop_addr,
  output logic         ic_snoop_checked,
  output logic         ic_snoop_hit_ack,
  output logic [255:0] ic_snoop_rdata,

  // L2 Cache Backing Interface (32-byte lines)
  output logic         l2_req,
  output logic         l2_wr,
  output logic [31:5]  l2_addr,
  output logic [255:0] l2_wdata,
  input  logic         l2_ack,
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

  // 100% BRAM Tag Metadata (u_mld0..3 for Loads, u_mst0..3 for Stores -> 0 tag LUTRAMs!)
  // + Single-Read-Port Distributed LUTRAM dirty & Tree-PLRU (pure-FF S1 read index!)
  (* ram_style = "distributed" *) logic              dirty_w0 [0:SETS-1];
  (* ram_style = "distributed" *) logic              dirty_w1 [0:SETS-1];
  (* ram_style = "distributed" *) logic              dirty_w2 [0:SETS-1];
  (* ram_style = "distributed" *) logic              dirty_w3 [0:SETS-1];
  (* ram_style = "distributed" *) logic [2:0]        plru_mem [0:SETS-1];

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
    DC_REFILL_WR,
    DC_IC_PROBE,
    DC_IC_PROBE2,
    DC_IC_READ,
    DC_IC_WB_HIT
  } state_t;
  state_t state;
  logic [IDX_BITS-1:0] scrub_cnt;
  logic                ic_checked_q;

  // Miss tracking
  logic                miss_is_st;
  logic                miss_is_sys_q;   // C5: pure-FF ownership bit for hum_ready & Store-HUM
  logic                miss_evict_q;
  logic                miss_wb_dirty_q; // 1 when refilled directly from dirty WB buffer!
  logic [31:0]         miss_addr_q;
  logic [31:0]         miss_wdata_q, miss_hi_wdata_q;
  logic [3:0]          miss_be_q,    miss_hi_be_q;
  logic [1:0]          miss_way_q;
  logic [TAG_BITS-1:0] evict_tag_q;
  logic [255:0]        refill_buf;

  // 1-Entry Victim Writeback Buffer (drains to L2 in background during DC_IDLE!)
  logic                wb_v_q;
  logic                wb_inflight_q;
  logic [31:5]         wb_addr_q;
  logic [255:0]        wb_data_q;

  // 4-Entry Fast Store-Line-Way Micro-Cache (1-cyc store hits across 4 concurrent streams + Store-HUM!)
  // + 1-Stage Pipelined BRAM Store Tag Probe (`u_mst0..3`, kills fo=1,463 meta_w0..3 path!)
  logic [3:0]          st_lc_v_q;
  logic [31:5]         st_lc_line_q [0:3];
  logic [1:0]          st_lc_way_q  [0:3];
  logic [1:0]          st_lc_rr_q;
  logic                st_s1_v_q;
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

  wire [IDX_BITS-1:0] st_idx      = st_addr[14:5];
  wire [IDX_BITS-1:0] st_s1_idx   = st_s1_addr_q[14:5];
  wire [TAG_BITS-1:0] st_s1_tag   = st_s1_addr_q[31:15];
  wire                st_s1_h0    = r_st_m0[TAG_BITS] && (r_st_m0[TAG_BITS-1:0] == st_s1_tag);
  wire                st_s1_h1    = r_st_m1[TAG_BITS] && (r_st_m1[TAG_BITS-1:0] == st_s1_tag);
  wire                st_s1_h2    = r_st_m2[TAG_BITS] && (r_st_m2[TAG_BITS-1:0] == st_s1_tag);
  wire                st_s1_h3    = r_st_m3[TAG_BITS] && (r_st_m3[TAG_BITS-1:0] == st_s1_tag);
  wire                st_s1_any_h = st_s1_h0 || st_s1_h1 || st_s1_h2 || st_s1_h3;
  wire [1:0]          st_s1_hway  = st_s1_h0 ? 2'd0 : st_s1_h1 ? 2'd1 : st_s1_h2 ? 2'd2 : 2'd3;

  // Load / IC-Probe SDP BRAM read index (4x RAMB18E2 shadow tag BRAMs -> ZERO S0 LUTRAM/tag-cmp!)
  wire [IDX_BITS-1:0] ld_idx = (state == DC_IC_PROBE || state == DC_IC_PROBE2)
                               ? ic_snoop_addr[14:5] : ld_addr[14:5];

  // Load stage 1 pipeline registers & synchronous shadow tag BRAM outputs (pure BRAM OREGs!)
  logic                ld_s1_valid;
  logic [31:0]         ld_s1_addr;
  logic [TAG_BITS:0]   r_ld_m0, r_ld_m1, r_ld_m2, r_ld_m3;
  logic [255:0]        ld_s1_data0, ld_s1_data1, ld_s1_data2, ld_s1_data3;
  logic [31:0]         ld_s1_byp_lo_data_q, ld_s1_byp_hi_data_q;
  logic [3:0]          ld_s1_byp_lo_be_q,   ld_s1_byp_hi_be_q;

  // S1 tag compare from pure BRAM OREGs r_ld_m0..3 + pure FF ld_s1_addr (1.2 ns vs 5.95 ns!)
  wire [IDX_BITS-1:0] s1_idx        = ld_s1_addr[14:5];
  wire [TAG_BITS-1:0] s1_cmp_tag    = (state == DC_IC_PROBE2) ? ic_snoop_addr[31:15] : ld_s1_addr[31:15];
  wire                ld_s1_h0      = r_ld_m0[TAG_BITS] && (r_ld_m0[TAG_BITS-1:0] == s1_cmp_tag);
  wire                ld_s1_h1      = r_ld_m1[TAG_BITS] && (r_ld_m1[TAG_BITS-1:0] == s1_cmp_tag);
  wire                ld_s1_h2      = r_ld_m2[TAG_BITS] && (r_ld_m2[TAG_BITS-1:0] == s1_cmp_tag);
  wire                ld_s1_h3      = r_ld_m3[TAG_BITS] && (r_ld_m3[TAG_BITS-1:0] == s1_cmp_tag);
  wire [3:0]          ld_s1_hit_oh  = {ld_s1_h3, ld_s1_h2, ld_s1_h1, ld_s1_h0};
  wire                ld_s1_any_hit = |ld_s1_hit_oh;
  wire [1:0]          ld_s1_hway    = ld_s1_h0 ? 2'd0 : ld_s1_h1 ? 2'd1 : ld_s1_h2 ? 2'd2 : 2'd3;
  wire                ld_s1_miss    = ld_s1_valid && !ld_s1_any_hit && (state == DC_IDLE);

  // Store Fast-Hit (4-entry micro-cache), Store-HUM (during DC_REFILL_REQ!), vs Pipelined S1 Store Hit/Miss
  wire st_fast_hit = st_req && (state == DC_IDLE) && !st_s1_v_q && !ld_s1_miss && st_lc_hit_c;
  wire st_hum_hit  = st_req && (state == DC_REFILL_REQ) && !miss_is_sys_q &&
                     (st_addr[14:5] != miss_addr_q[14:5]) && st_lc_hit_c;
  wire st_s1_hit   = st_s1_v_q && (state == DC_IDLE) && !ld_s1_miss && st_s1_any_h;
  wire st_s1_miss  = st_s1_v_q && (state == DC_IDLE) && !ld_s1_miss && !st_s1_any_h;
  wire st_s0_probe = st_req && (state == DC_IDLE) && !st_s1_v_q && !ld_s1_miss && !st_lc_hit_c;
  wire st_eff_hit  = st_fast_hit || st_s1_hit || st_hum_hit;

  // C1a: Independent pure-FF Load & Store read ports on dirty_w0..3 & plru_mem (kills ld_s1_miss->LUTRAM mux!)
  wire                ld_d0         = dirty_w0[s1_idx];
  wire                ld_d1         = dirty_w1[s1_idx];
  wire                ld_d2         = dirty_w2[s1_idx];
  wire                ld_d3         = dirty_w3[s1_idx];
  wire [2:0]          ld_plru       = plru_mem[s1_idx];
  wire                st_d0         = dirty_w0[st_s1_idx];
  wire                st_d1         = dirty_w1[st_s1_idx];
  wire                st_d2         = dirty_w2[st_s1_idx];
  wire                st_d3         = dirty_w3[st_s1_idx];
  wire [2:0]          st_plru       = plru_mem[st_s1_idx];
  wire [1:0]          ld_s1_mway    = pick_victim(r_ld_m0[TAG_BITS], r_ld_m1[TAG_BITS],
                                                  r_ld_m2[TAG_BITS], r_ld_m3[TAG_BITS], ld_plru);
  wire                ld_s1_evict   = (ld_s1_mway == 2'd0) ? (r_ld_m0[TAG_BITS] && ld_d0) :
                                      (ld_s1_mway == 2'd1) ? (r_ld_m1[TAG_BITS] && ld_d1) :
                                      (ld_s1_mway == 2'd2) ? (r_ld_m2[TAG_BITS] && ld_d2) :
                                                             (r_ld_m3[TAG_BITS] && ld_d3);
  wire [TAG_BITS-1:0] ld_s1_etag    = (ld_s1_mway == 2'd0) ? r_ld_m0[TAG_BITS-1:0] :
                                      (ld_s1_mway == 2'd1) ? r_ld_m1[TAG_BITS-1:0] :
                                      (ld_s1_mway == 2'd2) ? r_ld_m2[TAG_BITS-1:0] :
                                                             r_ld_m3[TAG_BITS-1:0];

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

  // 4 x 1024x18 SDP BRAM Store tag arrays (2 RAMB36E2 -> deletes 4x 1024x18 meta_w0..3 LUTRAMs, -3K LUTs!)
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

  // BRAM write port control (Store fast-hit / S1-hit OR Refill install across 4 ways)
  // Decouple bram_wdata & bram_widx from hit flags (only WEA needs hit gate -> clean DINADIN timing!)
  logic [31:0]         bram_wbe0, bram_wbe1, bram_wbe2, bram_wbe3;
  logic [IDX_BITS-1:0] bram_widx;
  logic [255:0]        bram_wdata;
  wire [31:0]          st_eff_addr = st_s1_v_q ? st_s1_addr_q     : st_addr;
  wire [31:0]          st_eff_wd   = st_s1_v_q ? st_s1_wdata_q    : st_wdata;
  wire [3:0]           st_eff_be   = st_s1_v_q ? st_s1_be_q       : st_be;
  wire [31:0]          st_eff_hwd  = st_s1_v_q ? st_s1_hi_wdata_q : st_hi_wdata;
  wire [3:0]           st_eff_hbe  = st_s1_v_q ? st_s1_hi_be_q    : st_hi_be;
  wire [1:0]           st_eff_way  = st_s1_v_q ? st_s1_hway       : st_lc_hway_c;

  always_comb begin
    logic [31:0] wbe_c;
    bram_wbe0  = 32'd0;
    bram_wbe1  = 32'd0;
    bram_wbe2  = 32'd0;
    bram_wbe3  = 32'd0;
    bram_widx  = st_eff_addr[14:5];
    bram_wdata = st_eff_addr[2] ? {4{st_eff_wd, st_eff_hwd}}
                                : {4{st_eff_hwd, st_eff_wd}};
    wbe_c      = 32'd0;
    if (state == DC_REFILL_WR) begin
      bram_wbe0  = (miss_way_q == 2'd0) ? 32'hFFFF_FFFF : 32'd0;
      bram_wbe1  = (miss_way_q == 2'd1) ? 32'hFFFF_FFFF : 32'd0;
      bram_wbe2  = (miss_way_q == 2'd2) ? 32'hFFFF_FFFF : 32'd0;
      bram_wbe3  = (miss_way_q == 2'd3) ? 32'hFFFF_FFFF : 32'd0;
      bram_widx  = miss_addr_q[14:5];
      // C1a: Mux wb_data_q directly here instead of copying wb_data_q -> refill_buf (+2.5 ns on WNS #1!)
      bram_wdata = miss_wb_dirty_q ? wb_data_q : refill_buf;
      if (miss_is_st) begin
        for (int w = 0; w < 8; w++) begin
          if (miss_addr_q[4:2] == 3'(w)) begin
            for (int b = 0; b < 4; b++) begin
              if (miss_be_q[b])
                bram_wdata[w*32 + b*8 +: 8] = miss_wdata_q[b*8 +: 8];
            end
          end else if ((|miss_hi_be_q) && ((miss_addr_q[4:2] + 3'd1) == 3'(w))) begin
            for (int b = 0; b < 4; b++) begin
              if (miss_hi_be_q[b])
                bram_wdata[w*32 + b*8 +: 8] = miss_hi_wdata_q[b*8 +: 8];
            end
          end
        end
      end
    end else if (st_eff_hit) begin
      wbe_c      = ({28'd0, st_eff_be}  << {st_eff_addr[4:2], 2'b00}) |
                   ({28'd0, st_eff_hbe} << {(st_eff_addr[4:2] + 3'd1), 2'b00});
      bram_wbe0  = (st_eff_way == 2'd0) ? wbe_c : 32'd0;
      bram_wbe1  = (st_eff_way == 2'd1) ? wbe_c : 32'd0;
      bram_wbe2  = (st_eff_way == 2'd2) ? wbe_c : 32'd0;
      bram_wbe3  = (st_eff_way == 2'd3) ? wbe_c : 32'd0;
    end
  end

  // BRAM read port address (Evict read takes priority over Load read)
  wire [IDX_BITS-1:0] bram_ridx = (state == DC_EVICT_RD || state == DC_EVICT_CAP)
                                  ? miss_addr_q[14:5] : ld_idx;

  // Instantiate 4 x 64-bit canonical UG901 SDP BRAMs per way x 4 ways = 32 RAMB36E2!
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

  // Construct final load data: 8:1 word select per way IN PARALLEL with u_mld0..3 tag compare,
  // then a single 64-bit 4:1 way mux on late ld_s1_hit_oh (kills 256-bit fo=128 way mux -> -0.75 ns!)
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

  // Replicated low-fanout 2-bit way selects for lo32 & hi32 (cuts fo=68 net in half -> -0.35 ns!)
  (* max_fanout = 16 *) wire [1:0] ld_way_lo = ld_s1_h0 ? 2'd0 : ld_s1_h1 ? 2'd1 : ld_s1_h2 ? 2'd2 : 2'd3;
  (* max_fanout = 16 *) wire [1:0] ld_way_hi = ld_s1_h0 ? 2'd0 : ld_s1_h1 ? 2'd1 : ld_s1_h2 ? 2'd2 : 2'd3;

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

    case (ld_way_lo)
      2'd0:    w_lo = q0[31:0];
      2'd1:    w_lo = q1[31:0];
      2'd2:    w_lo = q2[31:0];
      default: w_lo = q3[31:0];
    endcase
    case (ld_way_hi)
      2'd0:    w_hi = q0[63:32];
      2'd1:    w_hi = q1[63:32];
      2'd2:    w_hi = q2[63:32];
      default: w_hi = q3[63:32];
    endcase
    for (int b = 0; b < 4; b++) begin
      if (ld_s1_byp_lo_be_q[b]) w_lo[b*8 +: 8] = ld_s1_byp_lo_data_q[b*8 +: 8];
      if (ld_s1_byp_hi_be_q[b]) w_hi[b*8 +: 8] = ld_s1_byp_hi_data_q[b*8 +: 8];
    end
    ld_resp_rdata   = w_lo;
    ld_resp_rdata64 = {w_hi, w_lo};
  end

  assign ld_resp_valid    = ld_s1_valid && ((state == DC_IDLE) || (state == DC_REFILL_REQ) || (state == DC_REFILL_WR));
  assign ld_resp_hit      = ld_s1_any_hit;
  assign st_ack           = st_eff_hit || ((state == DC_REFILL_WR) && miss_is_st);
  // Only gate busy on ic_snoop_req once SQ is drained (sq_empty_in), preventing ABBA deadlock
  // where DMA/PTW holds sys_use_l1d=1 (masking SQ drain) while waiting in SM_IDLE for !l1d_busy!
  // v6.3: lsu_busy drops st_s1_v_q so LSU issues concurrent loads during pipelined store probes!
  assign lsu_busy         = (state != DC_IDLE) || ld_s1_miss ||
                            (ic_snoop_req && !ic_checked_q && sq_empty_in);
  assign busy             = lsu_busy || st_s1_v_q;
  assign hum_ready        = (state == DC_REFILL_REQ) && !miss_is_sys_q;
  assign hum_miss_set     = miss_addr_q[14:5];
  assign refill_done      = (state == DC_REFILL_WR);
  assign pmu_l1d_miss_cyc = (state != DC_IDLE) && (state != DC_RESET_SCRUB);
  assign pmu_hum_hit      = ((state == DC_REFILL_REQ) || (state == DC_REFILL_WR)) && ld_s1_valid && ld_s1_any_hit;
  assign ic_snoop_checked = ic_checked_q;
  assign ic_snoop_hit_ack = (state == DC_IC_READ) || (state == DC_IC_WB_HIT);
  assign ic_snoop_rdata   = (state == DC_IC_WB_HIT) ? wb_data_q : miss_line_sel;

  // L2 port: background WB drain (wb_inflight_q) is 100% mutually exclusive with DC_REFILL_REQ!
  assign l2_req   = wb_inflight_q || (state == DC_REFILL_REQ);
  assign l2_wr    = wb_inflight_q;
  assign l2_addr  = wb_inflight_q ? wb_addr_q : miss_addr_q[31:5];
  assign l2_wdata = wb_data_q;

  // Clean Single-Write-Port LUTRAM + Shadow BRAM updates (meta_w0..3, dirty_w0..3, plru_mem)
  logic                dir_we0, dir_we1, dir_we2, dir_we3;
  logic [IDX_BITS-1:0] dir_wi;
  logic                dir_wd;

  logic                plru_we;
  logic [IDX_BITS-1:0] plru_wi;
  logic [2:0]          plru_wd;
  logic [2:0]          miss_plru_q;

  always_comb begin
    meta_we0 = 1'b0; meta_we1 = 1'b0; meta_we2 = 1'b0; meta_we3 = 1'b0;
    meta_wi  = miss_addr_q[14:5];
    meta_wd  = {1'b1, miss_addr_q[31:15]};

    dir_we0  = 1'b0; dir_we1  = 1'b0; dir_we2  = 1'b0; dir_we3  = 1'b0;
    dir_wi   = st_s1_idx;
    dir_wd   = 1'b1;

    plru_we  = 1'b0;
    plru_wi  = st_s1_idx;
    plru_wd  = 3'd0;

    if (state == DC_RESET_SCRUB) begin
      meta_we0 = 1'b1; meta_we1 = 1'b1; meta_we2 = 1'b1; meta_we3 = 1'b1;
      meta_wi  = scrub_cnt; meta_wd = '0;
      dir_we0  = 1'b1; dir_we1  = 1'b1; dir_we2  = 1'b1; dir_we3  = 1'b1;
      dir_wi   = scrub_cnt; dir_wd  = 1'b0;
      plru_we  = 1'b1; plru_wi  = scrub_cnt; plru_wd = 3'd0;
    end else if (state == DC_REFILL_WR) begin
      meta_we0 = (miss_way_q == 2'd0);
      meta_we1 = (miss_way_q == 2'd1);
      meta_we2 = (miss_way_q == 2'd2);
      meta_we3 = (miss_way_q == 2'd3);
      meta_wi  = miss_addr_q[14:5];
      meta_wd  = {1'b1, miss_addr_q[31:15]};
      dir_we0  = meta_we0; dir_we1 = meta_we1; dir_we2 = meta_we2; dir_we3 = meta_we3;
      dir_wi   = miss_addr_q[14:5];
      dir_wd   = miss_is_st || miss_wb_dirty_q;
      plru_we  = 1'b1;
      plru_wi  = miss_addr_q[14:5];
      plru_wd  = next_plru(miss_plru_q, miss_way_q);
    end else if (state == DC_IDLE) begin
      if (st_s1_hit) begin
        dir_we0 = st_s1_h0; dir_we1 = st_s1_h1; dir_we2 = st_s1_h2; dir_we3 = st_s1_h3;
        dir_wi  = st_s1_idx;
        dir_wd  = 1'b1;
        plru_we = 1'b1;
        plru_wi = st_s1_idx;
        plru_wd = next_plru(st_plru, st_s1_hway);
      end else if (ld_s1_valid && ld_s1_any_hit && !st_s1_v_q) begin
        plru_we = 1'b1;
        plru_wi = ld_s1_addr[14:5];
        plru_wd = next_plru(ld_plru, ld_s1_hway);
      end
    end
  end

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < SETS; i++) begin
      dirty_w0[i] = 1'b0; dirty_w1[i] = 1'b0; dirty_w2[i] = 1'b0; dirty_w3[i] = 1'b0;
      plru_mem[i] = 3'd0;
    end
  end
`endif

  always_ff @(posedge clk) begin
    if (dir_we0)  dirty_w0[dir_wi]  <= dir_wd;
    if (dir_we1)  dirty_w1[dir_wi]  <= dir_wd;
    if (dir_we2)  dirty_w2[dir_wi]  <= dir_wd;
    if (dir_we3)  dirty_w3[dir_wi]  <= dir_wd;
    if (plru_we)  plru_mem[plru_wi] <= plru_wd;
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
      st_lc_v_q       <= 4'b0;
      for (int k = 0; k < 4; k++) begin
        st_lc_line_q[k] <= '0;
        st_lc_way_q[k]  <= 2'd0;
      end
      st_lc_rr_q      <= 2'd0;
      st_s1_v_q       <= 1'b0;
      st_s1_addr_q    <= 32'd0;
      st_s1_wdata_q   <= 32'd0;
      st_s1_hi_wdata_q <= 32'd0;
      st_s1_be_q      <= 4'd0;
      st_s1_hi_be_q   <= 4'd0;
      ld_s1_valid     <= 1'b0;
      ld_s1_addr      <= 32'd0;
      ld_s1_byp_lo_be_q   <= 4'd0;
      ld_s1_byp_hi_be_q   <= 4'd0;
      ld_s1_byp_lo_data_q <= 32'd0;
      ld_s1_byp_hi_data_q <= 32'd0;
      miss_is_st      <= 1'b0;
      miss_is_sys_q   <= 1'b0;
      miss_evict_q    <= 1'b0;
      miss_wb_dirty_q <= 1'b0;
      miss_plru_q     <= 3'd0;
      wb_v_q          <= 1'b0;
      wb_inflight_q   <= 1'b0;
      wb_addr_q       <= '0;
      snoop_valid     <= 1'b0;
      snoop_line_addr <= '0;
      hum_pf_valid    <= 1'b0;
      hum_pf_addr     <= '0;
      cnt_ld_hits     <= 32'd0;
      cnt_ld_misses   <= 32'd0;
      cnt_st_hits     <= 32'd0;
      cnt_st_misses   <= 32'd0;
    end else begin
      // Clear 1-cycle HUM secondary-miss MLP prefetch hint
      hum_pf_valid <= 1'b0;

      // Unconditionally complete in-flight background WB drain when L2 acks!
      if (wb_inflight_q && l2_ack) begin
        wb_inflight_q <= 1'b0;
        wb_v_q        <= 1'b0;
      end

      // Reset L1I miss-probe flag once L1I finishes refill
      if (!ic_snoop_req) ic_checked_q <= 1'b0;

      // Registered SMC snoop output to L1I
      snoop_valid     <= st_ack;
      snoop_line_addr <= (state == DC_REFILL_WR) ? miss_addr_q[31:5] : st_eff_addr[31:5];

      case (state)
        DC_RESET_SCRUB: begin
          st_lc_v_q   <= 4'b0;
          st_s1_v_q   <= 1'b0;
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
            cnt_ld_misses   <= cnt_ld_misses + 32'd1;
            miss_is_st      <= 1'b0;
            miss_is_sys_q   <= sys_use_l1d_in;
            miss_addr_q     <= ld_s1_addr;
            miss_way_q      <= ld_s1_mway;
            miss_evict_q    <= ld_s1_evict;
            miss_wb_dirty_q <= 1'b0;
            miss_plru_q     <= ld_plru;
            evict_tag_q     <= ld_s1_etag;
            ld_s1_valid     <= 1'b0;
            st_s1_v_q       <= 1'b0;
            if (wb_still_v && !wb_inflight_q && !ld_s1_evict && (wb_addr_q == ld_s1_addr[31:5])) begin
              // C1a: Direct 1-cycle hit in Victim WB Buffer (mux wb_data_q in DC_REFILL_WR, 0 refill_buf copy!)
              wb_v_q          <= 1'b0;
              miss_wb_dirty_q <= 1'b1;
              state           <= DC_REFILL_WR;
            end else if (wb_inflight_q && !wb_done_now) begin
              state           <= DC_WB_WAIT;
            end else if (wb_still_v && (ld_s1_evict || (wb_addr_q == ld_s1_addr[31:5]))) begin
              wb_inflight_q   <= 1'b1;
              state           <= DC_WB_WAIT;
            end else if (ld_s1_evict) begin
              // v6.3: 0-bubble dirty victim capture directly from live ld_s1_data0..3 (skips DC_EVICT_RD/CAP!)
              wb_v_q          <= 1'b1;
              wb_addr_q       <= {ld_s1_etag, ld_s1_addr[14:5]};
              wb_data_q       <= ld_vic_data_c;
              state           <= DC_REFILL_REQ;
            end else begin
              state           <= DC_REFILL_REQ;
            end
          end else if (st_s1_miss) begin
            logic [1:0] mway;
            logic       need_evict;
            mway       = pick_victim(r_st_m0[TAG_BITS], r_st_m1[TAG_BITS],
                                     r_st_m2[TAG_BITS], r_st_m3[TAG_BITS], st_plru);
            need_evict = (mway == 2'd0) ? (r_st_m0[TAG_BITS] && st_d0) :
                         (mway == 2'd1) ? (r_st_m1[TAG_BITS] && st_d1) :
                         (mway == 2'd2) ? (r_st_m2[TAG_BITS] && st_d2) :
                                          (r_st_m3[TAG_BITS] && st_d3);
            cnt_st_misses   <= cnt_st_misses + 32'd1;
            miss_is_st      <= 1'b1;
            miss_is_sys_q   <= sys_use_l1d_in;
            miss_addr_q     <= st_s1_addr_q;
            miss_wdata_q    <= st_s1_wdata_q;
            miss_be_q       <= st_s1_be_q;
            miss_hi_wdata_q <= st_s1_hi_wdata_q;
            miss_hi_be_q    <= st_s1_hi_be_q;
            miss_way_q      <= mway;
            miss_evict_q    <= need_evict;
            miss_wb_dirty_q <= 1'b0;
            miss_plru_q     <= st_plru;
            evict_tag_q     <= (mway == 2'd0) ? r_st_m0[TAG_BITS-1:0] :
                               (mway == 2'd1) ? r_st_m1[TAG_BITS-1:0] :
                               (mway == 2'd2) ? r_st_m2[TAG_BITS-1:0] :
                                                r_st_m3[TAG_BITS-1:0];
            ld_s1_valid     <= 1'b0;
            st_s1_v_q       <= 1'b0;
            if (wb_still_v && !wb_inflight_q && !need_evict && (wb_addr_q == st_s1_addr_q[31:5])) begin
              wb_v_q          <= 1'b0;
              miss_wb_dirty_q <= 1'b1;
              state           <= DC_REFILL_WR;
            end else if (wb_inflight_q && !wb_done_now) begin
              state           <= DC_WB_WAIT;
            end else if (wb_still_v && (need_evict || (wb_addr_q == st_s1_addr_q[31:5]))) begin
              wb_inflight_q   <= 1'b1;
              state           <= DC_WB_WAIT;
            end else begin
              state           <= need_evict ? DC_EVICT_RD : DC_REFILL_REQ;
            end
          end else if (ic_snoop_req && !ic_checked_q && !st_req && !st_s1_v_q && sq_empty_in) begin
            // L1I missed: wait until committed SQ drained, then probe Victim WB & all 4 L1D ways!
            ld_s1_valid <= 1'b0;
            if (wb_v_q && (wb_addr_q == ic_snoop_addr))
              state <= DC_IC_WB_HIT;
            else
              state <= DC_IC_PROBE;
          end else begin
            // Launch background WB drain to L2 whenever idle and buffer occupied!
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
            end else if (st_s0_probe) begin
              st_s1_v_q        <= 1'b1;
              st_s1_addr_q     <= st_addr;
              st_s1_wdata_q    <= st_wdata;
              st_s1_be_q       <= st_be;
              st_s1_hi_wdata_q <= st_hi_wdata;
              st_s1_hi_be_q    <= st_hi_be;
            end
            ld_s1_valid    <= ld_req;
            ld_s1_addr     <= ld_addr;
            begin
              logic        byp_line;
              logic [2:0]  w_ld, w_st;
              byp_line = ld_req && st_eff_hit && (ld_addr[31:5] == st_eff_addr[31:5]);
              w_ld     = ld_addr[4:2];
              w_st     = st_eff_addr[4:2];
              // Unconditional data latch (ZERO st_eff_hit/u_sys CE on 64 data FFs -> kills Path #2!)
              ld_s1_byp_lo_data_q <= (w_st == w_ld) ? st_eff_wd  : st_eff_hwd;
              ld_s1_byp_hi_data_q <= (w_st == w_ld) ? st_eff_hwd : st_eff_wd;
              if (byp_line && (w_st == w_ld)) begin
                ld_s1_byp_lo_be_q <= st_eff_be;
                ld_s1_byp_hi_be_q <= st_eff_hbe;
              end else if (byp_line && (w_ld != 3'd7) && (w_st == (w_ld + 3'd1))) begin
                ld_s1_byp_lo_be_q <= 4'd0;
                ld_s1_byp_hi_be_q <= st_eff_be;
              end else if (byp_line && (|st_eff_hbe) && ((w_st + 3'd1) == w_ld)) begin
                ld_s1_byp_lo_be_q <= st_eff_hbe;
                ld_s1_byp_hi_be_q <= 4'd0;
              end else begin
                ld_s1_byp_lo_be_q <= 4'd0;
                ld_s1_byp_hi_be_q <= 4'd0;
              end
            end
          end
        end

        DC_WB_WAIT: begin
          // Wait for in-flight WB buffer drain to complete before proceeding with miss!
          if (!wb_inflight_q || l2_ack) begin
            state <= miss_evict_q ? DC_EVICT_RD : DC_REFILL_REQ;
          end
        end

        DC_EVICT_RD: state <= DC_EVICT_CAP;

        DC_EVICT_CAP: begin
          // Park dirty victim in WB buffer -> immediately issue critical L2 refill FIRST!
          wb_v_q    <= 1'b1;
          wb_addr_q <= {evict_tag_q, miss_addr_q[14:5]};
          wb_data_q <= miss_line_sel;
          state     <= DC_REFILL_REQ;
        end

        DC_REFILL_REQ: begin
          // Non-Blocking Load-HUM + Store-HUM (v6.3): BRAM read & write ports are 100% idle during L2/DDR4 wait!
          // Service younger out-of-order loads AND committed store micro-cache hits to other sets!
          if (st_hum_hit) cnt_st_hits <= cnt_st_hits + 32'd1;
          if (ld_s1_valid) begin
            if (ld_s1_any_hit) begin
              cnt_ld_hits <= cnt_ld_hits + 32'd1;
            end else if (!l2_ack && !(wb_v_q && (wb_addr_q == ld_s1_addr[31:5]))) begin
              hum_pf_valid <= 1'b1;
              hum_pf_addr  <= ld_s1_addr[31:5];
            end
          end
          ld_s1_valid <= ld_req && (ld_addr[14:5] != miss_addr_q[14:5]);
          ld_s1_addr  <= ld_addr;
          begin
            logic       byp_line;
            logic [2:0] w_ld, w_st;
            byp_line = ld_req && (ld_addr[14:5] != miss_addr_q[14:5]) && st_hum_hit &&
                       (ld_addr[31:5] == st_addr[31:5]);
            w_ld     = ld_addr[4:2];
            w_st     = st_addr[4:2];
            ld_s1_byp_lo_data_q <= (w_st == w_ld) ? st_wdata    : st_hi_wdata;
            ld_s1_byp_hi_data_q <= (w_st == w_ld) ? st_hi_wdata : st_wdata;
            if (byp_line && (w_st == w_ld)) begin
              ld_s1_byp_lo_be_q <= st_be;
              ld_s1_byp_hi_be_q <= st_hi_be;
            end else if (byp_line && (w_ld != 3'd7) && (w_st == (w_ld + 3'd1))) begin
              ld_s1_byp_lo_be_q <= 4'd0;
              ld_s1_byp_hi_be_q <= st_be;
            end else if (byp_line && (|st_hi_be) && ((w_st + 3'd1) == w_ld)) begin
              ld_s1_byp_lo_be_q <= st_hi_be;
              ld_s1_byp_hi_be_q <= 4'd0;
            end else begin
              ld_s1_byp_lo_be_q <= 4'd0;
              ld_s1_byp_hi_be_q <= 4'd0;
            end
          end
          if (l2_ack) begin
            refill_buf <= l2_rdata;
            state      <= DC_REFILL_WR;
          end
        end

        DC_REFILL_WR: begin
          if (ld_s1_valid && ld_s1_any_hit) begin
            cnt_ld_hits <= cnt_ld_hits + 32'd1;
          end
          ld_s1_valid <= 1'b0;
          // Invalidate any evicted {set, way} in the 4-entry store micro-cache, then install if miss_is_st!
          for (int k = 0; k < 4; k++) begin
            if (st_lc_v_q[k] && (st_lc_line_q[k][14:5] == miss_addr_q[14:5]) &&
                (st_lc_way_q[k] == miss_way_q)) begin
              st_lc_v_q[k] <= 1'b0;
            end
          end
          if (miss_is_st) begin
            st_lc_v_q[st_lc_rr_q]    <= 1'b1;
            st_lc_line_q[st_lc_rr_q] <= miss_addr_q[31:5];
            st_lc_way_q[st_lc_rr_q]  <= miss_way_q;
            st_lc_rr_q               <= st_lc_rr_q + 2'd1;
          end
          state <= DC_IDLE;
        end

        DC_IC_PROBE: begin
          // Shadow BRAM u_mld0..3 & data_w0..3 read ic_snoop_addr[14:5] on this edge!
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
    end
  end

endmodule
