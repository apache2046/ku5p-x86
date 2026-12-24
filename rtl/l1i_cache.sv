// ============================================================================
// l1i_cache.sv — 64 KiB 4-Way Set-Associative BRAM L1 Instruction Cache (v6.3)
// - 512 sets x 4 ways x 32-byte lines, with three predecode bits for every byte (20 RAMB36E2 data)
// - Pure TDP BRAM tag arrays (4 x 512x18b = 2 RAMB36E2, ZERO tag LUTRAMs!)
//   Moves 18-bit tag compare from F1 (after I-TLB!) into F2 (pure BRAM OREGs),
//   eliminating C9 (-0.224 ns) AND freeing 768 LUTRAMs while doubling L1I size!
// - 3-bit Tree-PLRU replacement + 512x4b valid LUTRAM (32 LUTs)
// - Exact tag-matched SMC snoop + 4-way shadow tag & eviction exports -> LSU.
// ============================================================================
module tdp_bram_l1i_tag (
  input  logic        clk,
  input  logic        en_a,
  input  logic [8:0]  addr_a,
  output logic [17:0] dout_a,
  input  logic        we_b,
  input  logic [8:0]  addr_b,
  input  logic [17:0] din_b,
  output logic [17:0] dout_b
);
  (* ram_style = "block" *) logic [17:0] mem [0:511];
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < 512; i++) mem[i] = 18'd0;
  end
`endif
  always_ff @(posedge clk) begin
    if (en_a) dout_a <= mem[addr_a];
  end
  always_ff @(posedge clk) begin
    if (we_b) mem[addr_b] <= din_b;
    dout_b <= mem[addr_b];
  end
endmodule

// Way of the line in F2 as a number (way 3 if none of the others hits), one instance with dont_touch for each group of bytes. (Nets with dont_touch are not copies: synthesis made the
// one-hot selects once and put a LUT1 for each of the eight nets behind them. The number needs one LUT6 for the four ways of a bit, the one-hot select two LUTs.)
module l1i_way_sel (
  input  logic [2:0] v,                  // valid bits of ways 0..2
  input  logic [2:0] eq,                 // their tags are equal
  output logic [1:0] way
);
  wire [2:0] h = v & eq;
  assign way = h[0] ? 2'd0 : h[1] ? 2'd1 : h[2] ? 2'd2 : 2'd3;
endmodule

module l1i_cache (
  input  logic         clk,
  input  logic         rst,

  // F1 -> F2 Fetch Interface
  input  logic         f1_req,
  input  logic [31:0]  f1_addr,
  output logic         f2_valid,
  output logic         f2_hit,
  output logic [255:0] f2_line,
  output logic [95:0]  f2_pd,             // predecode bits of the 32 bytes: {opcode with ModRM, 0Fh, prefix}, 32 bits each
  output logic [31:0]  f2_addr,
  output logic         miss_busy,
  output logic         refill_busy,       // the same without a miss that F2 finds in this clock (from flip-flops)

  // Self-Modifying Code Snoop from L1D Store Commit (registered)
  input  logic         snoop_valid,
  input  logic [31:5]  snoop_line_addr,
  output logic         smc_inval_pulse,   // a line with code was written: the micro-op cache is stale
  output logic         smc_hot_pulse,     // the same for a marked line: only its micro-ops are stale
  output logic         f2_hot,            // the line in F2 is marked
  output logic         evict_inval_pulse, // 1-cycle pulse on L1I victim eviction
  // Exact 4-Way L1I Shadow Tag Mirror & Eviction Exports -> LSU (0% false-positive SMC!)
  output logic [3:0]   meta_we_out,
  output logic [8:0]   meta_wi_out,
  output logic [18:0]  meta_wd_out,
  output logic         miss_active_out,
  output logic [31:5]  miss_line_out,
  output logic [31:5]  evict_line_out,

  // Refill: the L2 is read while the L1D is probed for a newer copy of the line
  output logic         l2_req,
  output logic [31:5]  l2_addr,
  input  logic         l2_ack,
  input  logic [255:0] l2_rdata,
  output logic         dc_req,        // probe L1D (level, for the whole miss)
  input  logic         dc_checked,    // probe finished (level); no copy unless dc_hit_ack was seen
  input  logic         dc_hit_ack,    // pulse: dc_rdata is the line
  input  logic [255:0] dc_rdata,
  input  logic         dc_wb_line,    // pulse: L1D has just written this line back to L2 (an L2 copy read before is stale)

  // Performance Counters
  output logic [31:0]  cnt_hits,
  output logic [31:0]  cnt_misses
);
  localparam int SETS     = 512;
  localparam int IDX_BITS = 9;
  localparam int TAG_BITS = 18; // [31:14]

  // Data arrays (SDP BRAM: 512 x 352 -> 5 RAMB36E2 per way = 20 RAMB36E2 total). A word is the line and its predecode bits: they are written together and nothing else
  // writes them, so the bits always belong to the bytes, whatever happens to the line (snoops, refills, resets).
  localparam int DATA_W   = 256 + 96;
  (* ram_style = "block" *)       logic [DATA_W-1:0] data_w0 [0:SETS-1];
  (* ram_style = "block" *)       logic [DATA_W-1:0] data_w1 [0:SETS-1];
  (* ram_style = "block" *)       logic [DATA_W-1:0] data_w2 [0:SETS-1];
  (* ram_style = "block" *)       logic [DATA_W-1:0] data_w3 [0:SETS-1];
  // Compact valid (512x4b = 32 LUTs) & 3-bit Tree-PLRU (512x3b = 24 LUTs) in 1W2R LUTRAM
  (* ram_style = "distributed" *) logic [3:0]   val_mem  [0:SETS-1];
  (* ram_style = "distributed" *) logic [2:0]   plru_mem [0:SETS-1];

  typedef enum logic [1:0] { IC_RESET_SCRUB, IC_IDLE, IC_MISS_REQ, IC_REFILL } state_t;
  state_t state;
  logic [IDX_BITS-1:0] scrub_cnt;

  logic                f2_req_q;
  logic [31:0]         f2_addr_q;
  logic [DATA_W-1:0]   r_data0, r_data1, r_data2, r_data3;
  logic [3:0]          r_val_q;
  logic [2:0]          r_plru_q;
  logic [TAG_BITS-1:0] r_tag0, r_tag1, r_tag2, r_tag3;
  logic [TAG_BITS-1:0] miss_evict_tag_q;

  // Miss state + 4-entry lossless snoop FIFO + 1-stage BRAM snoop pipeline
  logic [31:5]         miss_line_q;
  logic [1:0]          miss_way_q;
  logic                miss_evict_q;
  logic                miss_snooped_q;
  logic                l2_got_q, dc_got_q, l2_stale_q;
  logic [255:0]        refill_buf;
  logic                just_refilled;
  logic [31:5]         sn_fifo [0:3];
  logic [2:0]          sn_head, sn_tail;
  wire                 sn_empty = (sn_head == sn_tail);
  wire                 sn_full  = ((sn_tail[1:0] == sn_head[1:0]) && (sn_tail[2] != sn_head[2]));
  // The refill and an invalidation use the same write ports (valid bits, tags, mirror of the LSU). A snoop that compares its tags in the first clock of
  // IC_REFILL goes first, the refill waits this clock; no snoop starts in IC_REFILL, so it is one clock at most. (Not starting snoops with the answer
  // of the L2 is not enough: the refill may also wait for the end of the L1D probe.)
  wire                 sn_can_run = (state == IC_IDLE) || ((state == IC_MISS_REQ) && !l2_ack);
  wire                 sn_pop     = sn_can_run && !sn_empty;

  // Local input register on snoop port (breaks cross-chip u_l1d -> u_l1i!)
  logic                snoop_v_q;
  logic [31:5]         snoop_addr_q;
  // Snoop Stage 1 (aligned with TDP BRAM Port-B tag read outputs!)
  logic                sn_s1_v_q;
  logic [IDX_BITS-1:0] sn_s1_idx_q;
  logic [TAG_BITS-1:0] sn_s1_tag_q;
  logic [3:0]          sn_s1_val_q;
  logic [TAG_BITS-1:0] sn_tag0_q, sn_tag1_q, sn_tag2_q, sn_tag3_q;

  wire [IDX_BITS-1:0]  f1_idx = f1_addr[13:5];
  wire [IDX_BITS-1:0]  f2_idx = f2_addr_q[13:5];
  wire [TAG_BITS-1:0]  f2_tag = f2_addr_q[31:14];

  wire [IDX_BITS-1:0]  wr_idx = miss_line_q[13:5];
  wire [TAG_BITS-1:0]  wr_tag = miss_line_q[31:14];

  // Effective snoop launch (drains 4-entry FIFO first, else 0-latency bypass from snoop_v_q)
  wire                 eff_snoop_v    = sn_can_run && (!sn_empty || snoop_v_q);
  wire [31:5]          eff_snoop_addr = !sn_empty ? sn_fifo[sn_head[1:0]] : snoop_addr_q;
  wire [IDX_BITS-1:0]  snoop_idx      = eff_snoop_addr[13:5];
  wire [TAG_BITS-1:0]  snoop_tag      = eff_snoop_addr[31:14];

  // Marked lines: code that patches itself, data next to code. The micro-op cache keeps a list of the places with micro-ops of marked lines, so that a
  // store into a marked line clears only these. A mark is set only together with a wipe of the whole micro-op cache, that is all the correctness needs;
  // it may be taken away at any time (the next store into the line wipes again). A line is marked when it is changed twice within 2,048 clocks (its
  // first change is remembered in cand_m), for 260,000 clocks: marking every line that is ever changed makes the list long for nothing.
  localparam int HOT_BITS = 9;
  (* ram_style = "distributed" *) logic hot_m  [0:(1<<HOT_BITS)-1];
  (* ram_style = "distributed" *) logic cand_m [0:(1<<HOT_BITS)-1];
`ifdef SIMULATION
  initial for (int i = 0; i < (1 << HOT_BITS); i++) begin hot_m[i] = 1'b0; cand_m[i] = 1'b0; end
`endif
  function automatic logic [HOT_BITS-1:0] hot_idx(input logic [31:5] l);
    return l[13:5] ^ l[22:14] ^ l[31:23];
  endfunction
  logic [HOT_BITS+8:0] hot_age_q;

  // Snoop Stage 1 exact 4-way tag compare from pure BRAM OREGs!
  wire [3:0] snoop_hit_w = {
    sn_s1_v_q && sn_s1_val_q[3] && (sn_tag3_q == sn_s1_tag_q),
    sn_s1_v_q && sn_s1_val_q[2] && (sn_tag2_q == sn_s1_tag_q),
    sn_s1_v_q && sn_s1_val_q[1] && (sn_tag1_q == sn_s1_tag_q),
    sn_s1_v_q && sn_s1_val_q[0] && (sn_tag0_q == sn_s1_tag_q)
  };

  wire [HOT_BITS-1:0] sn_hidx  = hot_idx({sn_s1_tag_q, sn_s1_idx_q});
  wire                sn_hot   = hot_m[sn_hidx];
  wire                sn_mark  = (|snoop_hit_w) && cand_m[sn_hidx];
  assign              f2_hot   = hot_m[hot_idx(f2_addr_q[31:5])];
  always_ff @(posedge clk) begin
    hot_age_q <= rst ? '0 : hot_age_q + 1'b1;
    if (|snoop_hit_w)                            cand_m[sn_hidx] <= 1'b1;
    else if (hot_age_q[1:0] == 2'd0)             cand_m[hot_age_q[HOT_BITS+1:2]] <= 1'b0;
    if (sn_mark)                                 hot_m[sn_hidx] <= 1'b1;
    else if (hot_age_q[8:0] == 9'd0)             hot_m[hot_age_q[HOT_BITS+8:9]] <= 1'b0;
  end

  // F2 exact 4-way tag compare from pure BRAM OREGs (ZERO F1 tag-LUTRAM path!)
  wire [3:0] tag_eq = {
    (r_tag3 == f2_tag),
    (r_tag2 == f2_tag),
    (r_tag1 == f2_tag),
    (r_tag0 == f2_tag)
  };
  wire [3:0] hit_w = r_val_q & tag_eq;
  wire any_hit      = |hit_w;
  // The line in F2 is being invalidated: tags and valid bits of both ports were read in the same clock, so for a hit it is enough to compare the two
  // addresses, which are in flip-flops (the ways' compares behind the block RAMs came one after the other)
  wire f2_snoop_hit = sn_s1_v_q && ({sn_s1_tag_q, sn_s1_idx_q} == f2_addr_q[31:5]);
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && f2_req_q && !just_refilled && (state == IC_IDLE) && any_hit && (f2_snoop_hit != (sn_s1_v_q && (sn_s1_idx_q == f2_idx) && (|(snoop_hit_w & hit_w)))))
    $fatal(1, "l1i_cache: snoop of line %h, fetch of %h", {sn_s1_tag_q, sn_s1_idx_q}, f2_addr_q[31:5]);
`endif
  wire is_hit       = f2_req_q && any_hit && !f2_snoop_hit && (state == IC_IDLE);

  // Port-A BRAM read enable decoupled from f1_req (cuts u_bpu/d_override -> u_l1i/ENARDEN!)
  wire f1_bram_en   = (state == IC_IDLE) && !miss_busy;

  // TDP BRAM Tag Arrays (4 x 512x18b = 4 RAMB18E2 = 2.0 RAMB36E2 total!)
  wire                tag_we_en = (state == IC_REFILL) && !sn_s1_v_q;     // refill_go
  wire [IDX_BITS-1:0] tag_pb_idx = tag_we_en ? wr_idx : snoop_idx;
  tdp_bram_l1i_tag u_tag0 (.clk(clk), .en_a(f1_bram_en), .addr_a(f1_idx), .dout_a(r_tag0),
                           .we_b(tag_we_en && (miss_way_q == 2'd0)), .addr_b(tag_pb_idx), .din_b(wr_tag), .dout_b(sn_tag0_q));
  tdp_bram_l1i_tag u_tag1 (.clk(clk), .en_a(f1_bram_en), .addr_a(f1_idx), .dout_a(r_tag1),
                           .we_b(tag_we_en && (miss_way_q == 2'd1)), .addr_b(tag_pb_idx), .din_b(wr_tag), .dout_b(sn_tag1_q));
  tdp_bram_l1i_tag u_tag2 (.clk(clk), .en_a(f1_bram_en), .addr_a(f1_idx), .dout_a(r_tag2),
                           .we_b(tag_we_en && (miss_way_q == 2'd2)), .addr_b(tag_pb_idx), .din_b(wr_tag), .dout_b(sn_tag2_q));
  tdp_bram_l1i_tag u_tag3 (.clk(clk), .en_a(f1_bram_en), .addr_a(f1_idx), .dout_a(r_tag3),
                           .we_b(tag_we_en && (miss_way_q == 2'd3)), .addr_b(tag_pb_idx), .din_b(wr_tag), .dout_b(sn_tag3_q));

  // Same-cycle forwarding of snoop invalidation into F1 & next snoop valid reads
  wire [3:0] f1_val_raw = val_mem[f1_idx];
  wire [3:0] f1_val_c   = f1_val_raw & ~(((|snoop_hit_w) && (sn_s1_idx_q == f1_idx)) ? snoop_hit_w : 4'b0000);
  wire [3:0] sn_val_raw = val_mem[snoop_idx];
  wire [3:0] sn_val_c   = sn_val_raw & ~(((|snoop_hit_w) && (sn_s1_idx_q == snoop_idx)) ? snoop_hit_w : 4'b0000);
  wire [2:0] f1_plru    = plru_mem[f1_idx];

  // Tree-PLRU helper functions
  function automatic logic [1:0] plru_victim(input logic [2:0] p);
    return p[0] ? (p[2] ? 2'd3 : 2'd2) : (p[1] ? 2'd1 : 2'd0);
  endfunction

  function automatic logic [2:0] plru_update(input logic [2:0] p, input logic [1:0] w);
    case (w)
      2'd0:    return {p[2], 1'b1, 1'b1};
      2'd1:    return {p[2], 1'b0, 1'b1};
      2'd2:    return {1'b1, p[1], 1'b0};
      default: return {1'b0, p[1], 1'b0};
    endcase
  endfunction

  wire [1:0] hit_way_enc = hit_w[0] ? 2'd0 : hit_w[1] ? 2'd1 : hit_w[2] ? 2'd2 : 2'd3;
  wire [1:0] plru_vic_w  = plru_victim(r_plru_q);

  wire refill_go = (state == IC_REFILL) && !sn_s1_v_q;
  wire snoop_matches_refill = miss_snooped_q ||
                              (snoop_v_q && (snoop_addr_q == miss_line_q)) ||
                              (!sn_empty && (sn_fifo[sn_head[1:0]] == miss_line_q)) ||
                              (sn_s1_v_q && ({sn_s1_tag_q, sn_s1_idx_q} == miss_line_q));

  // Single-write-port control for val_mem, plru_mem & 4-way LSU shadow tag mirror
  logic                v_we;
  logic [IDX_BITS-1:0] v_wi;
  logic [3:0]          v_wd;
  logic                p_we;
  logic [IDX_BITS-1:0] p_wi;
  logic [2:0]          p_wd;
  logic [3:0]          m_we;
  logic [IDX_BITS-1:0] m_wi;
  logic [TAG_BITS:0]   m_wd;

  wire [3:0] val_at_wr = val_mem[wr_idx];

  always_comb begin
    v_we = 1'b0; v_wi = wr_idx; v_wd = 4'd0;
    p_we = 1'b0; p_wi = f2_idx; p_wd = 3'd0;
    m_we = 4'd0; m_wi = wr_idx; m_wd = {1'b1, wr_tag};
    if (state == IC_RESET_SCRUB) begin
      v_we = 1'b1; v_wi = scrub_cnt; v_wd = 4'd0;
      p_we = 1'b1; p_wi = scrub_cnt; p_wd = 3'd0;
      m_we = 4'hF; m_wi = scrub_cnt; m_wd = '0;
    end else if (refill_go) begin
      v_we = 1'b1;
      v_wi = wr_idx;
      v_wd = val_at_wr;
      v_wd[miss_way_q] = !snoop_matches_refill;
      p_we = 1'b1;
      p_wi = wr_idx;
      p_wd = plru_update(r_plru_q, miss_way_q);
      m_we = (4'd1 << miss_way_q);
      m_wi = wr_idx;
      m_wd = {!snoop_matches_refill, wr_tag};
    end else begin
      if (|snoop_hit_w) begin
        v_we = 1'b1;
        v_wi = sn_s1_idx_q;
        v_wd = sn_s1_val_q & ~snoop_hit_w;
        m_we = snoop_hit_w;
        m_wi = sn_s1_idx_q;
        m_wd = '0;
      end
      if ((state == IC_IDLE) && f2_req_q && !just_refilled && any_hit && !f2_snoop_hit) begin
        p_we = 1'b1;
        p_wi = f2_idx;
        p_wd = plru_update(r_plru_q, hit_way_enc);
      end
    end
  end

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < SETS; i++) begin
      val_mem[i]  = 4'd0;
      plru_mem[i] = 3'd0;
    end
  end
`endif

  // Predecode bits of a byte. They depend on nothing but the byte, so they are made when the line is written: in F2 the byte comes late (way, alignment), and the
  // decoding behind it was the end of the longest path of the fetch.
  function automatic logic is_pfx_byte(input logic [7:0] x);
    return (x == 8'h66) || (x == 8'h67) || (x == 8'hF3) || (x == 8'hF2) ||
           (x == 8'h2E) || (x == 8'h3E) || (x == 8'h26) ||
           (x == 8'h36) || (x == 8'h64) || (x == 8'h65) || (x == 8'hF0);
  endfunction

  // NOTE: Avoid mixing '?' wildcards and exact literals in the same comma-separated
  // casez item — Vivado 2025.2 synth_design silently drops '?' wildcards in mixed lists!
  function automatic logic byte_has_modrm_1b(input logic [7:0] x);
    return ((x[7:6] == 2'b00) && !x[2]) ||              // 00..03, 08..0B, ..., 38..3B (8'b00??_?0??)
           (x[7:4] == 4'h8) ||                          // 80..8F
           (x[7:3] == 5'b1101_1) ||                     // D8..DF (x87 FPU, 8'b1101_1???)
           (x == 8'h62) || (x == 8'h63) || (x == 8'h69) || (x == 8'h6B) ||
           (x == 8'hC0) || (x == 8'hC1) || (x == 8'hC4) || (x == 8'hC5) || (x == 8'hC6) || (x == 8'hC7) ||
           (x == 8'hD0) || (x == 8'hD1) || (x == 8'hD2) || (x == 8'hD3) ||
           (x == 8'hF6) || (x == 8'hF7) || (x == 8'hFE) || (x == 8'hFF);
  endfunction
  logic [DATA_W-1:0] refill_w;
  always_comb begin
    refill_w[255:0] = refill_buf;
    for (int i = 0; i < 32; i++) begin
      refill_w[256 + i] = is_pfx_byte(refill_buf[i*8 +: 8]);
      refill_w[288 + i] = (refill_buf[i*8 +: 8] == 8'h0F);
      refill_w[320 + i] = byte_has_modrm_1b(refill_buf[i*8 +: 8]);
    end
  end

  // Synchronous BRAM data ports + single-write LUTRAM val/plru
  always_ff @(posedge clk) begin
    if (refill_go) begin
      case (miss_way_q)
        2'd0:    data_w0[wr_idx] <= refill_w;
        2'd1:    data_w1[wr_idx] <= refill_w;
        2'd2:    data_w2[wr_idx] <= refill_w;
        default: data_w3[wr_idx] <= refill_w;
      endcase
    end
    if (v_we) val_mem[v_wi]  <= v_wd;
    if (p_we) plru_mem[p_wi] <= p_wd;

    if (f1_bram_en) begin
      r_data0  <= data_w0[f1_idx];
      r_data1  <= data_w1[f1_idx];
      r_data2  <= data_w2[f1_idx];
      r_data3  <= data_w3[f1_idx];
      r_plru_q <= f1_plru;
    end
  end

  // Way multiplexer: 8 groups of 4 bytes with their predecode bits, each with its own select (44 loads)
  logic [DATA_W-1:0] f2_w;
  genvar gi, gj;
  generate
    for (gi = 0; gi < 8; gi++) begin : g_l1i_mux
      wire [1:0] way;
      (* dont_touch = "true" *) l1i_way_sel u_way (.v(r_val_q[2:0]), .eq(tag_eq[2:0]), .way(way));
      wire [31:0] m_b = (way == 2'd0) ? r_data0[gi*32 +: 32] : (way == 2'd1) ? r_data1[gi*32 +: 32] : (way == 2'd2) ? r_data2[gi*32 +: 32] : r_data3[gi*32 +: 32];
      assign f2_w[gi*32 +: 32] = m_b;
      for (gj = 0; gj < 3; gj++) begin : g_pd
        localparam int P = 256 + gj*32 + gi*4;
        assign f2_w[P +: 4] = (way == 2'd0) ? r_data0[P +: 4] : (way == 2'd1) ? r_data1[P +: 4] : (way == 2'd2) ? r_data2[P +: 4] : r_data3[P +: 4];
      end
    end
  endgenerate

  assign f2_valid          = f2_req_q && (state == IC_IDLE) && !just_refilled;
  assign f2_hit            = is_hit;
  assign f2_line           = f2_w[255:0];
  assign f2_pd             = f2_w[256 +: 96];
  assign f2_addr           = f2_addr_q;
  assign miss_busy         = (state != IC_IDLE) || (f2_req_q && !is_hit && !just_refilled);
  assign refill_busy       = (state != IC_IDLE);
  assign evict_inval_pulse = refill_go && miss_evict_q;
  assign meta_we_out       = m_we;
  assign meta_wi_out       = m_wi;
  assign meta_wd_out       = m_wd;
  assign miss_active_out   = (state == IC_MISS_REQ) || (state == IC_REFILL) || just_refilled;
  assign miss_line_out     = miss_line_q;
  assign evict_line_out    = {miss_evict_tag_q, wr_idx};
  assign l2_req            = (state == IC_MISS_REQ) && !l2_got_q;
  assign dc_req            = (state == IC_MISS_REQ);
  assign l2_addr           = miss_line_q;

  always_ff @(posedge clk) begin
    if (rst) begin
`ifdef SIMULATION
      state         <= IC_IDLE;
`else
      state         <= IC_RESET_SCRUB;
`endif
      scrub_cnt        <= '0;
      f2_req_q         <= 1'b0;
      f2_addr_q        <= 32'd0;
      r_val_q          <= 4'd0;
      just_refilled    <= 1'b0;
      miss_line_q      <= '0;
      miss_way_q       <= 2'd0;
      miss_evict_q     <= 1'b0;
      miss_evict_tag_q <= '0;
      miss_snooped_q   <= 1'b0;
      l2_got_q         <= 1'b0;
      dc_got_q         <= 1'b0;
      l2_stale_q       <= 1'b0;
      sn_head          <= 3'd0;
      sn_tail          <= 3'd0;
      snoop_v_q        <= 1'b0;
      snoop_addr_q     <= '0;
      sn_s1_v_q        <= 1'b0;
      sn_s1_idx_q      <= '0;
      sn_s1_tag_q      <= '0;
      sn_s1_val_q      <= 4'd0;
      smc_inval_pulse  <= 1'b0;
      smc_hot_pulse    <= 1'b0;
      cnt_hits         <= 32'd0;
      cnt_misses       <= 32'd0;
    end else begin
      just_refilled <= 1'b0;
      snoop_v_q     <= snoop_valid;
      snoop_addr_q  <= snoop_line_addr;

      // Snoop Stage 0 -> Stage 1 (aligned with Port-B BRAM tag read!)
      sn_s1_v_q     <= eff_snoop_v;
      sn_s1_idx_q   <= snoop_idx;
      sn_s1_tag_q   <= snoop_tag;
      sn_s1_val_q   <= sn_val_c;

      smc_inval_pulse <= ((|snoop_hit_w) && !sn_hot) || (refill_go && snoop_matches_refill);
      smc_hot_pulse   <= (|snoop_hit_w) && sn_hot;

      // Lossless 4-entry snoop FIFO: push whenever snoop_v_q is NOT directly bypassed!
      if (snoop_v_q && (!sn_can_run || !sn_empty) && !sn_full) begin
        sn_fifo[sn_tail[1:0]] <= snoop_addr_q;
        sn_tail               <= sn_tail + 3'd1;
      end
      if (sn_pop) begin
        sn_head <= sn_head + 3'd1;
      end

      // Track any snoop hitting miss_line_q while L1I miss is in flight (prevents stale L2 refill!)
      if (((state == IC_MISS_REQ) || (state == IC_REFILL)) &&
          ((eff_snoop_v && (eff_snoop_addr == miss_line_q)) ||
           (snoop_v_q   && (snoop_addr_q   == miss_line_q)) ||
           (sn_s1_v_q   && ({sn_s1_tag_q, sn_s1_idx_q} == miss_line_q)))) begin
        miss_snooped_q <= 1'b1;
      end

      case (state)
        IC_RESET_SCRUB: begin
          if (scrub_cnt == IDX_BITS'(SETS - 1)) state <= IC_IDLE;
          else scrub_cnt <= scrub_cnt + 1'b1;
        end

        IC_IDLE: begin
          if (f2_req_q && !just_refilled) begin
            if (any_hit && !f2_snoop_hit) begin
              cnt_hits  <= cnt_hits + 32'd1;
              f2_req_q  <= f1_req;
              f2_addr_q <= f1_addr;
              r_val_q   <= f1_val_c;
            end else begin
              logic [1:0] vic;
              vic = !r_val_q[0] ? 2'd0 :
                    !r_val_q[1] ? 2'd1 :
                    !r_val_q[2] ? 2'd2 :
                    !r_val_q[3] ? 2'd3 : plru_vic_w;
              cnt_misses       <= cnt_misses + 32'd1;
              miss_line_q      <= f2_addr_q[31:5];
              miss_way_q       <= vic;
              miss_evict_q     <= &r_val_q;
              miss_evict_tag_q <= (vic == 2'd0) ? r_tag0 :
                                  (vic == 2'd1) ? r_tag1 :
                                  (vic == 2'd2) ? r_tag2 : r_tag3;
              miss_snooped_q   <= (eff_snoop_v && (eff_snoop_addr == f2_addr_q[31:5])) ||
                                  (snoop_v_q   && (snoop_addr_q   == f2_addr_q[31:5])) ||
                                  (sn_s1_v_q   && ({sn_s1_tag_q, sn_s1_idx_q} == f2_addr_q[31:5]));
              l2_got_q         <= 1'b0;
              dc_got_q         <= 1'b0;
              l2_stale_q       <= 1'b0;
              state            <= IC_MISS_REQ;
            end
          end else begin
            f2_req_q  <= f1_req;
            f2_addr_q <= f1_addr;
            r_val_q   <= f1_val_c;
          end
        end

        IC_MISS_REQ: begin
          if (dc_hit_ack)               refill_buf <= dc_rdata;
          else if (l2_ack && !dc_got_q) refill_buf <= l2_rdata;
          if (dc_hit_ack) dc_got_q   <= 1'b1;
          if (l2_ack)     l2_got_q   <= 1'b1;
          if (dc_wb_line) l2_stale_q <= 1'b1;
          if (l2_got_q || l2_ack) begin
            if (dc_got_q || dc_hit_ack) begin
              state      <= IC_REFILL;
            end else if (dc_checked) begin
              if (l2_stale_q || dc_wb_line) begin
                l2_got_q   <= 1'b0;     // written back behind our L2 read: read it again
                l2_stale_q <= 1'b0;
              end else begin
                state      <= IC_REFILL;
              end
            end
          end
        end

        IC_REFILL: if (!sn_s1_v_q) begin
          f2_req_q      <= 1'b0;
          just_refilled <= 1'b1;
          state         <= IC_IDLE;
        end

        default: state <= IC_IDLE;
      endcase
    end
  end

endmodule
