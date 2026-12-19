// ============================================================================
// l1i_cache.sv — 32 KiB 2-Way Set-Associative BRAM L1 Instruction Cache
// - 512 sets x 2 ways x 32-byte lines (8 RAMB36E2 data)
// - v3.3: Tag+Valid and LRU in 1W2R distributed LUTRAM + hardware reset scrub
//   (eliminates 1,536 FFs / ~6K LUTs and kills 1,025-fanout snoop_hit nets!).
// - Exact tag-matched SMC snoop from registered L1D store commit.
// ============================================================================
module l1i_cache (
  input  logic         clk,
  input  logic         rst,

  // F1 -> F2 Fetch Interface
  input  logic         f1_req,
  input  logic [31:0]  f1_addr,
  output logic         f2_valid,
  output logic         f2_hit,
  output logic [255:0] f2_line,
  output logic [31:0]  f2_addr,
  output logic         miss_busy,

  // Self-Modifying Code Snoop from L1D Store Commit (registered)
  input  logic         snoop_valid,
  input  logic [31:5]  snoop_line_addr,
  output logic         smc_inval_pulse,
  output logic         evict_inval_pulse, // 1-cycle pulse on L1I victim eviction
  // Exact L1I Shadow Tag Mirror & Eviction Exports -> LSU (0% false-positive SMC!)
  output logic         meta_we0_out,
  output logic         meta_we1_out,
  output logic [8:0]   meta_wi_out,
  output logic [18:0]  meta_wd_out,
  output logic         miss_active_out,
  output logic [31:5]  miss_line_out,
  output logic [31:5]  evict_line_out,

  // Refill Interface to L2 Cache
  output logic         l2_req,
  output logic [31:5]  l2_addr,
  input  logic         l2_ack,
  input  logic [255:0] l2_rdata,

  // Performance Counters
  output logic [31:0]  cnt_hits,
  output logic [31:0]  cnt_misses
);
  localparam int SETS     = 512;
  localparam int IDX_BITS = 9;
  localparam int TAG_BITS = 18; // [31:14]

  // Data arrays (SDP BRAM: 512 x 256 -> 4 RAMB36E2 per way = 8 RAMB36E2 total)
  (* ram_style = "block" *)       logic [255:0]     data_w0 [0:SETS-1];
  (* ram_style = "block" *)       logic [255:0]     data_w1 [0:SETS-1];
  // Tag+Valid ({valid, tag}) and LRU in 1W2R distributed LUTRAM
  (* ram_style = "distributed" *) logic [TAG_BITS:0] meta_w0 [0:SETS-1];
  (* ram_style = "distributed" *) logic [TAG_BITS:0] meta_w1 [0:SETS-1];
  (* ram_style = "distributed" *) logic              lru_mem [0:SETS-1];

  typedef enum logic [1:0] { IC_RESET_SCRUB, IC_IDLE, IC_MISS_REQ, IC_REFILL } state_t;
  state_t state;
  logic [IDX_BITS-1:0] scrub_cnt;

  logic                f2_req_q;
  logic [31:0]         f2_addr_q;
  logic [255:0]        r_data0, r_data1;
  logic                r_val0, r_val1, r_hit0_q, r_hit1_q, r_lru;
  logic [TAG_BITS-1:0] r_tag0, r_tag1, miss_evict_tag_q;

  // Miss state + 4-entry lossless snoop FIFO + in-flight miss snoop tracker (zero dropped SMC snoops!)
  logic [31:5]         miss_line_q;
  logic                miss_way_q;
  logic                miss_evict_q;
  logic                miss_snooped_q;
  logic [255:0]        refill_buf;
  logic                just_refilled;
  logic [31:5]         sn_fifo [0:3];
  logic [2:0]          sn_head, sn_tail;
  wire                 sn_empty = (sn_head == sn_tail);
  wire                 sn_full  = ((sn_tail[1:0] == sn_head[1:0]) && (sn_tail[2] != sn_head[2]));
  wire                 sn_can_run = (state != IC_REFILL) && (state != IC_RESET_SCRUB);
  wire                 sn_pop     = sn_can_run && !sn_empty;
  // Local input register on snoop port (breaks cross-chip u_l1d -> u_l1i/meta_w0!)
  logic                snoop_v_q;
  logic [31:5]         snoop_addr_q;
  // 1-cycle pipelined snoop invalidation (breaks meta_w -> tag_cmp -> meta_w/WE loop!)
  logic                snoop_inv0_q, snoop_inv1_q;
  logic [IDX_BITS-1:0] snoop_inv_idx_q;

  wire [IDX_BITS-1:0]  f1_idx = f1_addr[13:5];
  wire [TAG_BITS-1:0]  f1_tag = f1_addr[31:14];
  wire [IDX_BITS-1:0]  f2_idx = f2_addr_q[13:5];

  wire [TAG_BITS:0]    f1_m0  = meta_w0[f1_idx];
  wire [TAG_BITS:0]    f1_m1  = meta_w1[f1_idx];
  wire                 f1_lru = lru_mem[f1_idx];

  // Pure-FF F2 hit bits pre-computed in F1 -> ZERO 18-bit tag compare on u_l1i -> u_fe/fb_q!
  wire hit0   = r_hit0_q;
  wire hit1   = r_hit1_q;

  wire wr_w0 = (state == IC_REFILL) && !miss_way_q;
  wire wr_w1 = (state == IC_REFILL) &&  miss_way_q;
  wire [IDX_BITS-1:0] wr_idx = miss_line_q[13:5];
  wire [TAG_BITS-1:0] wr_tag = miss_line_q[31:14];

  // Effective snoop port: drains 4-entry FIFO first, else 0-latency bypass from snoop_v_q!
  wire                eff_snoop_v    = sn_can_run && (!sn_empty || snoop_v_q);
  wire [31:5]         eff_snoop_addr = !sn_empty ? sn_fifo[sn_head[1:0]] : snoop_addr_q;
  wire [IDX_BITS-1:0] snoop_idx      = eff_snoop_addr[13:5];
  wire [TAG_BITS-1:0] snoop_tag      = eff_snoop_addr[31:14];
  wire [TAG_BITS:0]   sn_m0          = meta_w0[snoop_idx];
  wire [TAG_BITS:0]   sn_m1          = meta_w1[snoop_idx];
  wire                snoop_hit0     = eff_snoop_v && sn_m0[TAG_BITS] && (sn_m0[TAG_BITS-1:0] == snoop_tag);
  wire                snoop_hit1     = eff_snoop_v && sn_m1[TAG_BITS] && (sn_m1[TAG_BITS-1:0] == snoop_tag);
  // Squash F2 hit if a same-cycle snoop invalidates the exact line being returned in F2!
  wire                f2_snoop_hit   = (snoop_hit0 && hit0 && (snoop_idx == f2_idx)) ||
                                       (snoop_hit1 && hit1 && (snoop_idx == f2_idx));
  wire                is_hit         = f2_req_q && (hit0 || hit1) && !f2_snoop_hit && (state == IC_IDLE);

  // F1 pre-computed valid + tag-match bits (100% cycle-identical to F2 compare, cuts -1.2 ns!)
  wire f1_val0_c = f1_m0[TAG_BITS] && !(snoop_hit0 && (snoop_idx == f1_idx)) && !(snoop_inv0_q && (snoop_inv_idx_q == f1_idx));
  wire f1_val1_c = f1_m1[TAG_BITS] && !(snoop_hit1 && (snoop_idx == f1_idx)) && !(snoop_inv1_q && (snoop_inv_idx_q == f1_idx));
  wire f1_hit0_c = f1_val0_c && (f1_m0[TAG_BITS-1:0] == f1_tag);
  wire f1_hit1_c = f1_val1_c && (f1_m1[TAG_BITS-1:0] == f1_tag);

  // Clean Single-Write-Port LUTRAM control for meta_w0/1 & lru_mem
  logic                m_we0, m_we1;
  logic [IDX_BITS-1:0] m_wi;
  logic [TAG_BITS:0]   m_wd;
  logic                l_we;
  logic [IDX_BITS-1:0] l_wi;
  logic                l_wd;

  wire snoop_matches_refill = miss_snooped_q ||
                              (snoop_v_q && (snoop_addr_q == miss_line_q)) ||
                              (!sn_empty && (sn_fifo[sn_head[1:0]] == miss_line_q));

  always_comb begin
    m_we0 = 1'b0; m_we1 = 1'b0; m_wi = wr_idx; m_wd = {1'b1, wr_tag};
    l_we  = 1'b0; l_wi  = f2_idx; l_wd = 1'b0;
    if (state == IC_RESET_SCRUB) begin
      m_we0 = 1'b1; m_we1 = 1'b1; m_wi = scrub_cnt; m_wd = '0;
      l_we  = 1'b1;               l_wi = scrub_cnt; l_wd = 1'b0;
    end else if (state == IC_REFILL) begin
      // If a snoop matches the exact line being refilled right now, install as invalid
      m_we0 = !miss_way_q;
      m_we1 =  miss_way_q;
      m_wi  = wr_idx;
      m_wd  = {!snoop_matches_refill, wr_tag};
      l_we  = 1'b1;
      l_wi  = wr_idx;
      l_wd  = !miss_way_q;
    end else begin
      if (snoop_inv0_q) begin m_we0 = 1'b1; m_wi = snoop_inv_idx_q; m_wd = '0; end
      if (snoop_inv1_q) begin m_we1 = 1'b1; m_wi = snoop_inv_idx_q; m_wd = '0; end
      if ((state == IC_IDLE) && f2_req_q && !just_refilled && (hit0 || hit1) && !f2_snoop_hit) begin
        l_we = 1'b1;
        l_wi = f2_idx;
        l_wd = hit0 ? 1'b1 : 1'b0;
      end
    end
  end

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < SETS; i++) begin
      meta_w0[i] = '0;
      meta_w1[i] = '0;
      lru_mem[i] = 1'b0;
    end
  end
`endif

  // Synchronous BRAM data ports + single-write LUTRAM meta/lru
  always_ff @(posedge clk) begin
    if (wr_w0) data_w0[wr_idx] <= refill_buf;
    if (wr_w1) data_w1[wr_idx] <= refill_buf;
    if (m_we0) meta_w0[m_wi]   <= m_wd;
    if (m_we1) meta_w1[m_wi]   <= m_wd;
    if (l_we)  lru_mem[l_wi]   <= l_wd;

    // Decouple BRAM read enable from f1_req (u_bpu/d_override -> u_l1i/ENARDEN cut!)
    if ((state == IC_IDLE) && !miss_busy) begin
      r_data0 <= data_w0[f1_idx];
      r_data1 <= data_w1[f1_idx];
      r_lru   <= f1_lru;
    end
  end

  assign f2_valid  = f2_req_q && (state == IC_IDLE) && !just_refilled;
  assign f2_hit    = is_hit;
  assign f2_line   = hit0 ? r_data0 : r_data1;
  assign f2_addr   = f2_addr_q;
  assign miss_busy         = (state != IC_IDLE) || (f2_req_q && !is_hit && !just_refilled);
  assign evict_inval_pulse = (state == IC_REFILL) && miss_evict_q;
  assign meta_we0_out      = m_we0;
  assign meta_we1_out      = m_we1;
  assign meta_wi_out       = m_wi;
  assign meta_wd_out       = m_wd;
  assign miss_active_out   = (state == IC_MISS_REQ) || (state == IC_REFILL) || just_refilled;
  assign miss_line_out     = miss_line_q;
  assign evict_line_out    = {miss_evict_tag_q, wr_idx};
  assign l2_req            = (state == IC_MISS_REQ);
  assign l2_addr   = miss_line_q;

  always_ff @(posedge clk) begin
    if (rst) begin
`ifdef SIMULATION
      state         <= IC_IDLE;
`else
      state         <= IC_RESET_SCRUB;
`endif
      scrub_cnt     <= '0;
      f2_req_q      <= 1'b0;
      f2_addr_q     <= 32'd0;
      r_val0          <= 1'b0;
      r_val1          <= 1'b0;
      r_tag0          <= '0;
      r_tag1          <= '0;
      r_hit0_q        <= 1'b0;
      r_hit1_q        <= 1'b0;
      just_refilled   <= 1'b0;
      miss_line_q     <= '0;
      miss_evict_q    <= 1'b0;
      miss_evict_tag_q<= '0;
      miss_snooped_q  <= 1'b0;
      sn_head         <= 3'd0;
      sn_tail         <= 3'd0;
      snoop_v_q       <= 1'b0;
      snoop_addr_q    <= '0;
      snoop_inv0_q    <= 1'b0;
      snoop_inv1_q    <= 1'b0;
      snoop_inv_idx_q <= '0;
      smc_inval_pulse <= 1'b0;
      cnt_hits        <= 32'd0;
      cnt_misses      <= 32'd0;
    end else begin
      just_refilled   <= 1'b0;
      snoop_v_q       <= snoop_valid;
      snoop_addr_q    <= snoop_line_addr;
      // Pipeline snoop tag-hit invalidation into pure FFs (cuts LUTRAM->cmp->WE loop!)
      if (state != IC_REFILL) begin
        snoop_inv0_q    <= snoop_hit0;
        snoop_inv1_q    <= snoop_hit1;
        snoop_inv_idx_q <= snoop_idx;
      end
      smc_inval_pulse <= snoop_hit0 || snoop_hit1 ||
                         ((state == IC_REFILL) && snoop_matches_refill);

      // Lossless 4-entry snoop FIFO: push whenever snoop_v_q is NOT directly bypassed!
      if (snoop_v_q && (!sn_can_run || !sn_empty) && !sn_full) begin
        sn_fifo[sn_tail[1:0]] <= snoop_addr_q;
        sn_tail               <= sn_tail + 3'd1;
      end
      if (sn_pop) begin
        sn_head <= sn_head + 3'd1;
      end

      // Track any snoop hitting miss_line_q while L1I miss is in flight (prevents stale L2 refill!)
      if ((state == IC_MISS_REQ) &&
          ((eff_snoop_v && (eff_snoop_addr == miss_line_q)) ||
           (snoop_v_q   && (snoop_addr_q   == miss_line_q)))) begin
        miss_snooped_q <= 1'b1;
      end

      case (state)
        IC_RESET_SCRUB: begin
          if (scrub_cnt == IDX_BITS'(SETS - 1)) state <= IC_IDLE;
          else scrub_cnt <= scrub_cnt + 1'b1;
        end

        IC_IDLE: begin
          if (f2_req_q && !just_refilled) begin
            if ((hit0 || hit1) && !f2_snoop_hit) begin
              cnt_hits  <= cnt_hits + 32'd1;
              f2_req_q  <= f1_req;
              f2_addr_q <= f1_addr;
              r_val0    <= f1_val0_c;
              r_val1    <= f1_val1_c;
              r_tag0    <= f1_m0[TAG_BITS-1:0];
              r_tag1    <= f1_m1[TAG_BITS-1:0];
              r_hit0_q  <= f1_hit0_c;
              r_hit1_q  <= f1_hit1_c;
            end else begin
              cnt_misses       <= cnt_misses + 32'd1;
              miss_line_q      <= f2_addr_q[31:5];
              miss_way_q       <= !r_val0 ? 1'b0 :
                                  !r_val1 ? 1'b1 : r_lru;
              miss_evict_q     <= r_val0 && r_val1;
              miss_evict_tag_q <= r_lru ? r_tag1 : r_tag0;
              miss_snooped_q   <= (eff_snoop_v && (eff_snoop_addr == f2_addr_q[31:5])) ||
                                  (snoop_v_q   && (snoop_addr_q   == f2_addr_q[31:5]));
              state            <= IC_MISS_REQ;
            end
          end else begin
            f2_req_q  <= f1_req;
            f2_addr_q <= f1_addr;
            r_val0    <= f1_val0_c;
            r_val1    <= f1_val1_c;
            r_tag0    <= f1_m0[TAG_BITS-1:0];
            r_tag1    <= f1_m1[TAG_BITS-1:0];
            r_hit0_q  <= f1_hit0_c;
            r_hit1_q  <= f1_hit1_c;
          end
        end

        IC_MISS_REQ: begin
          if (l2_ack) begin
            refill_buf <= l2_rdata;
            state      <= IC_REFILL;
          end
        end

        IC_REFILL: begin
          f2_req_q      <= 1'b0;
          just_refilled <= 1'b1;
          state         <= IC_IDLE;
        end

        default: state <= IC_IDLE;
      endcase
    end
  end

endmodule
