// ============================================================================
// uop_cache.sv — 2048-Line 4-Way Set-Associative 4-Wide BRAM Micro-Op Cache
// v6.4 Wave 2B Architecture:
//   - 1024 sets x 2 ways = 2,048 lines x 4 uops = 8,192 pre-decoded/fused uops!
//   - Factored base_pc (32b) + single fuse_imm (16b) + 7b pc/next_pc offsets
//     shrinks uc_data_t 767b -> 551b (31 RAMB36E2 @ 2048x18b SDP!).
//   - Compressed 20-bit uc_meta (down from 69b -> -464 LUTRAMs even at 2x sets!).
//   - Folded JMP rel targets share unused uc_pred.tgt (zero 32b fall_pc LUTRAM!).
// v7: 4-way tree-PLRU (512 sets x 4 ways) and code-context generation tags (uc_ctx below) instead of
//     whole-cache wipes on every CS/SS/mode switch.
// ============================================================================
// ----------------------------------------------------------------------------
// uc_ctx — code-context generation allocator
//   Decoded uops depend on {CS.base, CS.limit, CS.D, SS.B, VM, TSD, NM traps}. Win98 switches
//   that context thousands of times per second (16/32-bit thunks, VMM <-> ring 3), so instead of
//   wiping the UC/FTB on every switch each context owns a generation number that is part of the
//   UC tag and of the FTB tag. Returning to a known context re-enables its lines at once.
//     - ctx_switch : sys_unit completed with a pipeline flush (context may have changed)
//     - hard_inval : SMC / CR0 / CR3 / CR4 / INVLPG -> every cached line is stale
//   key_in must be stable >= 2 cycles before ctx_switch (sys_unit: state FF -> S_FINISH -> done -> pulse).
// ----------------------------------------------------------------------------
module uc_ctx #(
  parameter int GEN_W    = 7,
  parameter int CTX_BITS = 5,
  parameter int KEY_W    = 70
) (
  input  logic                clk,
  input  logic                rst,
  input  logic                hard_inval,
  input  logic                ctx_switch,
  input  logic                uc_fill,       // a line was written with the current generation
  input  logic [KEY_W-1:0]    key_in,
  input  logic [CTX_BITS-1:0] idx_in,
  output logic [GEN_W-1:0]    gen,           // current generation (1..2^GEN_W-1)
  output logic                dirty,         // decode mode bits changed, switch pulse still pending -> no UC fills
  output logic                scrub_start    // generation counter wrapped -> clear every UC tag
);
  localparam int CTX_N = (1 << CTX_BITS);
  (* ram_style = "distributed" *) logic [GEN_W+KEY_W-1:0] ctx_mem [0:CTX_N-1];
  logic [CTX_N-1:0]    ctx_val;
  logic [KEY_W-1:0]    key_q;
  logic [CTX_BITS-1:0] idx_q;
  logic                hit_q, pulse_q, fresh_q;
  logic [GEN_W-1:0]    hgen_q, next_gen_q;
`ifdef SIMULATION
  initial for (int i = 0; i < CTX_N; i++) ctx_mem[i] = '0;
`endif
  wire [GEN_W+KEY_W-1:0] rd = ctx_mem[idx_q];
  wire sw_hit  = ctx_switch && !hard_inval && hit_q && !pulse_q;
  wire alloc   = (hard_inval && !(fresh_q && !ctx_switch)) || (ctx_switch && !sw_hit);
  wire wrap    = alloc && (next_gen_q == '0);
  wire [GEN_W-1:0] new_gen = wrap ? GEN_W'(1) : next_gen_q;

  always_ff @(posedge clk) begin
    key_q  <= key_in;
    idx_q  <= idx_in;
    hgen_q <= rd[KEY_W +: GEN_W];
    if (alloc) ctx_mem[idx_q] <= {new_gen, key_q};
    if (rst) begin
      ctx_val     <= '0;
      hit_q       <= 1'b0;
      pulse_q     <= 1'b0;
      fresh_q     <= 1'b0;
      dirty       <= 1'b0;
      scrub_start <= 1'b0;
      gen         <= GEN_W'(1);
      next_gen_q  <= GEN_W'(2);
    end else begin
      hit_q       <= ctx_val[idx_q] && (rd[KEY_W-1:0] == key_q);
      pulse_q     <= hard_inval || ctx_switch;
      scrub_start <= wrap;
      dirty       <= ctx_switch ? 1'b0 : (dirty || (key_in != key_q));
      if (sw_hit) gen <= hgen_q;
      if (alloc) begin
        gen        <= new_gen;
        next_gen_q <= new_gen + GEN_W'(1);
        if (hard_inval || wrap) ctx_val <= CTX_N'(1) << idx_q;
        else                    ctx_val[idx_q] <= 1'b1;
      end
      fresh_q <= (alloc && (hard_inval || wrap)) ? 1'b1 : (uc_fill || ctx_switch) ? 1'b0 : fresh_q;
    end
  end
endmodule

// ----------------------------------------------------------------------------
// uc_dir — direction of the conditional branch that ends a uop cache line, in time for the address of the next line (F1)
//   TAGE answers one stage later (F2) and every difference costs a fetch bubble. The line used to repeat its last prediction, which is wrong twice
//   per loop and always for alternating branches. Now: 2-bit counters by address, 2-bit counters by address and the last HIST conditional branches,
//   and a 2-bit chooser by address. They learn the final prediction of F2, not the outcome, because that is what F1 has to anticipate.
// ----------------------------------------------------------------------------
module uc_dir #(
  parameter int BITS = 11,
  parameter int HIST = 8
) (
  input  logic            clk,
  input  logic [31:0]     f1_pc,
  input  logic [HIST-1:0] f1_hist,     // directions of the last conditional branches, [0] = newest, including the one in F2
  output logic            f1_dir,
  input  logic            f2_v,        // the line read in the last cycle is in F2 and ends with a conditional branch
  input  logic            f2_tkn,      // its final prediction
  input  logic            fill_v,      // a line with a conditional branch was built: start with its prediction
  input  logic [31:0]     fill_pc,
  input  logic            fill_tkn
);
  (* ram_style = "distributed" *) logic [3:0] tba [0:(1 << BITS)-1];   // {chooser, counter by address}
  (* ram_style = "distributed" *) logic [1:0] tbh [0:(1 << BITS)-1];   // counter by address and history
`ifdef SIMULATION
  initial for (int i = 0; i < (1 << BITS); i++) begin tba[i] = 4'b01_01; tbh[i] = 2'b01; end
`endif
  function automatic logic [BITS-1:0] ah(input logic [31:0] p); return p[BITS-1:0] ^ BITS'(p[21:BITS]); endfunction
  function automatic logic [1:0] cnt(input logic [1:0] c, input logic up); return up ? {c[1] | c[0], c[1] | ~c[0]} : {c[1] & c[0], c[1] & ~c[0]}; endfunction

  wire  [BITS-1:0] ia = ah(f1_pc);
  logic [BITS-1:0] ih;
  always_comb begin
    ih = ia;
    for (int k = 0; k < HIST; k++) ih[BITS-1-k] = ia[BITS-1-k] ^ f1_hist[k];
  end
  wire [3:0] ra = tba[ia];
  wire [1:0] rh = tbh[ih];
  assign f1_dir = ra[3] ? rh[1] : ra[1];

  // F2: the final prediction arrives; the write is one cycle later (counters may be two cycles old, which is harmless)
  logic [BITS-1:0] ia_q, ih_q, ia_qq, ih_qq;
  logic [3:0]      ra_q, ra_qq;
  logic [1:0]      rh_q, rh_qq;
  logic            v_q, t_q, new_q;
  always_ff @(posedge clk) begin
    ia_q  <= ia;   ih_q  <= ih;   ra_q  <= ra;   rh_q  <= rh;
    ia_qq <= f2_v ? ia_q : ah(fill_pc);
    ih_qq <= ih_q; rh_qq <= rh_q;
    ra_qq <= ra_q;
    v_q   <= f2_v || fill_v;
    new_q <= !f2_v;
    t_q   <= f2_v ? f2_tkn : fill_tkn;
    if (v_q) begin
      tba[ia_qq] <= new_q ? {2'b01, t_q, ~t_q}                          // new line: weakly in the predicted direction, chooser weakly on the address
                          : {(ra_qq[1] != rh_qq[1]) ? cnt(ra_qq[3:2], rh_qq[1] == t_q) : ra_qq[3:2], cnt(ra_qq[1:0], t_q)};
      if (!new_q) tbh[ih_qq] <= cnt(rh_qq, t_q);
    end
  end
endmodule

module uop_cache #(
  parameter int UC_BITS = 11, // 2048 lines = 512 sets x 4 ways x 4 uops (31 RAMB36E2 @ 2048x18b)
  parameter int GEN_W   = 7
) (
  input  logic                      clk,
  input  logic                      rst,
  input  logic                      smc_inval,   // 1-cycle pulse: all lines stale (uc_ctx moves to a new generation)
  input  logic [GEN_W-1:0]          gen,         // current code-context generation
  input  logic                      scrub_start, // generation counter wrapped -> clear all tags
  input  logic                      list_reset,  // every line is stale: the list below starts again
  input  logic                      list_clear,  // changing code was changed: clear the lines of the list
  output logic                      list_ovf,    // the list is not complete

  // F1 Lookup Port (combinational 2-way meta hit/next_pc/br_meta + 1-cycle sync BRAM data!)
  input  logic                      f1_read_en,     // this line is taken
  input  logic                      f1_data_en,     // read the data (at least when f1_read_en; they are used in the next clock only)
  input  logic [31:0]               f1_pc,
  input  logic [UC_BITS-3:0]        f1_set,         // its set (hash_set)
  input  logic [UC_BITS-3:0]        nx_set,         // the set of the next address (the arrays are block RAMs, read one clock ahead) ...
  input  logic [UC_BITS-3:0]        alt_set,        // ... and of the one after a branch that is finally predicted otherwise
  input  logic                      nx_alt,         // the next address is that one
  input  logic                      alt_bad,        // ... but alt_set is not its set
  input  logic                      nx_bad,         // nx_set is not the set of the next address, that was known too late (looked at only if the next address is not that of alt_set)
  output logic                      f1_stale,       // the arrays do not show the set of f1_pc: keep the address, it is read again
  output logic [UC_BITS-3:0]        f1_next_set,    // set of f1_next_pc
  output logic                      f1_hit,
  output logic [31:0]               f1_next_pc,
  output logic                      f1_pred_tkn,
  output logic [31:0]               f1_pred_tgt,
  output logic [31:0]               f1_fall_pc,
  output logic [UC_BITS-1:0]        f1_idx, // {way[1:0], set}
  output logic                      f1_has_br,
  output logic                      f1_xpage,      // line continues on the next 4 KiB page
  output logic                      f1_br_is_cond,
  output logic                      f1_br_is_call,
  output logic                      f1_br_is_ret,
  output logic                      f1_br_is_ind,
  output logic [31:0]               f1_br_pc,
  input  logic                      f1_br_sel,     // the predictor gets this address in this clock
  output x86_k62_pkg::bpu_x_t       f1_br_xa,      // bpu_x(f1_br_pc) = f1_br_xa | f1_br_xb (ways 0 and 1 | ways 2 and 3); both 0 if the predictor gets another address
  output x86_k62_pkg::bpu_x_t       f1_br_xb,
  input  logic                      f1_dir,        // direction of the conditional branch at the end of the line (uc_dir)
  input  logic [31:0]               f1_ras,        // top of the return stack, including the call / return in F2

  // F2 Registered Data Output (arrives 1 cycle after f1_read_en!)
  output x86_k62_pkg::dec_uop_t     f2_u [0:3],
  output logic [2:0]                f2_cnt,        // 1..4
  output logic [31:0]               f2_br_imm,

  // F2 update of the stored target: only indirect jumps and calls need it (conditional: fixed target + uc_dir, returns: f1_ras)
  input  logic                      pred_upd_en,
  input  logic [UC_BITS-1:0]        pred_upd_idx,
  input  logic                      pred_upd_tkn,
  input  logic [31:0]               pred_upd_tgt,

  // Fill Port (from DEC_MODE Line Builder — mutually exclusive with UC_F2!)
  input  logic                      wr_en,
  input  logic [31:0]               wr_pre_pc,     // wr_start_pc of the next clock (the tag copy of the fill side is block RAM)
  input  logic [31:0]               wr_start_pc,
  input  logic [31:0]               wr_fall_pc,
  input  logic                      wr_is_jmp_fold,
  input  logic [2:0]                wr_cnt,        // 1..4
  input  logic                      wr_hot,        // has micro-ops of changing code (l1i_cache: marked lines)
  input  x86_k62_pkg::dec_uop_t     wr_u [0:3],
  input  logic                      wr_has_br,
  input  logic                      wr_xpage,
  input  logic                      wr_br_is_cond,
  input  logic                      wr_br_is_call,
  input  logic                      wr_br_is_ret,
  input  logic                      wr_br_is_ind,
  input  logic [31:0]               wr_br_pc,
  input  logic                      wr_pred_tkn,
  input  logic [31:0]               wr_pred_tgt
);
  import x86_k62_pkg::*;

  localparam int WAY_BITS   = 2;                 // 4 ways, tree-PLRU
  localparam int WAYS       = (1 << WAY_BITS);
  localparam int SET_BITS   = UC_BITS - WAY_BITS;
  localparam int UC_SETS    = (1 << SET_BITS);
  localparam int UC_ENTRIES = (1 << UC_BITS);
  localparam int TAG_BITS   = 32 - SET_BITS;     // 22-bit exact tag
  localparam int TAG_W      = GEN_W + TAG_BITS;  // context generation + exact PC tag

  typedef struct packed {
    uop_op_t     op;
    fu_t         fu;
    width_t      width;
    logic [3:0]  rs1;
    logic [3:0]  rs2;
    logic [3:0]  rd;
    logic        rs1_hi8;
    logic        rs2_hi8;
    logic        rd_hi8;
    logic        use_imm;
    logic        reads_flags;
    logic        writes_flags;
    logic        reads_cf;
    logic        writes_cf;
    logic [3:0]  cc;
    logic [1:0]  scale;
    logic        has_base;
    logic        has_idx;
    logic [31:0] imm;
    logic        fp_src1_en;
    logic        fp_src2_en;
    logic        fp_dst_en;
    logic [2:0]  fp_src1_st;
    logic [2:0]  fp_src2_st;
    logic [2:0]  fp_dst_st;
    logic        fp_src1_tmp;
    logic        fp_src2_tmp;
    logic        fp_dst_tmp;
    logic        fp_push;
    logic [1:0]  fp_pop;
    logic        fp_xchg;
    logic        fp_writes_cc;
    logic        fp_reads_cc;
    logic        is_branch;
    logic        is_call;
    logic        is_ret;
    logic [6:0]  pc_off;      // offset from line base_pc (0..127)
    logic [6:0]  npc_off;     // next_pc offset from line base_pc (0..127)
    logic        is_last_uop;
    logic        is_fused;
    logic        is_pred;
    logic [2:0]  seg_id;
    logic        addr16;
  } uc_uop_t;

  typedef struct packed {
    uc_uop_t     u0;
    uc_uop_t     u1;
    uc_uop_t     u2;
    uc_uop_t     u3;
    logic [31:0] base_pc;
    logic [15:0] fuse_imm;    // at most 1 fused ALU+Jcc uop per line (u[cnt-1])!
    logic [2:0]  cnt;
    logic [31:0] br_imm;
  } uc_data_t;

  localparam int UC_DATA_W = $bits(uc_data_t);

  // Compressed 20-bit per-line F1 metadata (1W1R LUTRAM; folded JMP target stored in uc_pred!)
  typedef struct packed {
    logic [SET_BITS-1:0] fall_set;  // set of the line behind this one (hash_set)
    logic [6:0] fall_off;
    logic [6:0] br_lo;              // address of the branch: low bits, and whether they are those of the next 128 bytes
    logic       br_cy;
    logic       has_br;
    logic       is_jmp_fold;
    logic       br_is_cond;
    logic       br_is_call;
    logic       br_is_ret;
    logic       br_is_ind;
    logic       xpage;
  } uc_meta_t;

  // Only the low bits of a target are kept, the others are those of the line. A target further away is wrong in F1; F2 compares it with the target of
  // the branch predictor and corrects it (one clock). Lines whose folded jump goes that far are not kept: nothing would correct them.
  localparam int PT_BITS = 22;
  typedef struct packed {
    logic               tkn;
    logic [PT_BITS-1:0] tgt;
  } uc_pred_t;

  localparam int UC_META_W = $bits(uc_meta_t);
  localparam int UC_PRED_W = $bits(uc_pred_t);

  function automatic uc_uop_t pack_uop(input dec_uop_t d, input logic [31:0] base_pc);
    uc_uop_t c;
    c.op           = d.op;
    c.fu           = d.fu;
    c.width        = d.width;
    c.rs1          = d.rs1;
    c.rs2          = d.rs2;
    c.rd           = d.rd;
    c.rs1_hi8      = d.rs1_hi8;
    c.rs2_hi8      = d.rs2_hi8;
    c.rd_hi8       = d.rd_hi8;
    c.use_imm      = d.use_imm;
    c.reads_flags  = d.reads_flags;
    c.writes_flags = d.writes_flags;
    c.reads_cf     = d.reads_cf;
    c.writes_cf    = d.writes_cf;
    c.cc           = d.cc;
    c.scale        = d.scale;
    c.has_base     = d.has_base;
    c.has_idx      = d.has_idx;
    c.imm          = d.imm;
    c.fp_src1_en   = d.fp_src1_en;
    c.fp_src2_en   = d.fp_src2_en;
    c.fp_dst_en    = d.fp_dst_en;
    c.fp_src1_st   = d.fp_src1_st;
    c.fp_src2_st   = d.fp_src2_st;
    c.fp_dst_st    = d.fp_dst_st;
    c.fp_src1_tmp  = d.fp_src1_tmp;
    c.fp_src2_tmp  = d.fp_src2_tmp;
    c.fp_dst_tmp   = d.fp_dst_tmp;
    c.fp_push      = d.fp_push;
    c.fp_pop       = d.fp_pop;
    c.fp_xchg      = d.fp_xchg;
    c.fp_writes_cc = d.fp_writes_cc;
    c.fp_reads_cc  = d.fp_reads_cc;
    c.is_branch    = d.is_branch;
    c.is_call      = d.is_call;
    c.is_ret       = d.is_ret;
    c.pc_off       = 7'(d.pc - base_pc);
    c.npc_off      = 7'(d.next_pc - base_pc);
    c.is_last_uop  = d.is_last_uop;
    c.is_fused     = d.is_fused;
    c.is_pred      = d.is_pred;
    c.seg_id       = d.seg_id;
    c.addr16       = d.addr16;
    return c;
  endfunction

  function automatic dec_uop_t unpack_uop(
    input uc_uop_t c, input logic v, input logic [31:0] base_pc, input logic [15:0] line_fuse_imm
  );
    dec_uop_t d;
    d              = '0;
    d.valid        = v;
    d.op           = c.op;
    d.fu           = c.fu;
    d.width        = c.width;
    d.rs1          = c.rs1;
    d.rs2          = c.rs2;
    d.rd           = c.rd;
    d.rs1_hi8      = c.rs1_hi8;
    d.rs2_hi8      = c.rs2_hi8;
    d.rd_hi8       = c.rd_hi8;
    d.use_imm      = c.use_imm;
    d.reads_flags  = c.reads_flags;
    d.writes_flags = c.writes_flags;
    d.reads_cf     = c.reads_cf;
    d.writes_cf    = c.writes_cf;
    d.cc           = c.cc;
    d.scale        = c.scale;
    d.has_base     = c.has_base;
    d.has_idx      = c.has_idx;
    d.imm          = c.imm;
    d.fp_src1_en   = c.fp_src1_en;
    d.fp_src2_en   = c.fp_src2_en;
    d.fp_dst_en    = c.fp_dst_en;
    d.fp_src1_st   = c.fp_src1_st;
    d.fp_src2_st   = c.fp_src2_st;
    d.fp_dst_st    = c.fp_dst_st;
    d.fp_src1_tmp  = c.fp_src1_tmp;
    d.fp_src2_tmp  = c.fp_src2_tmp;
    d.fp_dst_tmp   = c.fp_dst_tmp;
    d.fp_push      = c.fp_push;
    d.fp_pop       = c.fp_pop;
    d.fp_xchg      = c.fp_xchg;
    d.fp_writes_cc = c.fp_writes_cc;
    d.fp_reads_cc  = c.fp_reads_cc;
    d.is_branch    = c.is_branch;
    d.is_call      = c.is_call;
    d.is_ret       = c.is_ret;
    d.pc           = base_pc + {25'd0, c.pc_off};
    d.next_pc      = base_pc + {25'd0, c.npc_off};
    d.is_last_uop  = c.is_last_uop;
    d.is_fused     = c.is_fused;
    d.is_pred      = c.is_pred;
    d.fuse_imm     = c.is_fused ? line_fuse_imm : 16'd0;
    d.seg_id       = c.seg_id;
    d.addr16       = c.addr16;
    d.pred_taken   = 1'b0;
    d.pred_target  = d.next_pc;
    d.pred_br_tag  = '0;
    return d;
  endfunction

  function automatic logic [SET_BITS-1:0] hash_set(input logic [31:0] pc);
    return pc[SET_BITS-1:0] ^ pc[2*SET_BITS-1:SET_BITS];
  endfunction

  // Generation-tag valid (0=invalid, else code-context generation) + scrub on rst/wrap
  // + 1-Cycle Deferred Hit-LRU Pipeline into 1-bit LUTRAM uc_lru!
  logic                uc_scrub_q;
  logic [SET_BITS-1:0] uc_scrub_idx_q;
  logic [WAYS-1:0]     uc_scrub_we_q;
  logic                uc_f2_lru_en_q;
  logic [SET_BITS-1:0] uc_f2_lru_set_q;
  logic [WAY_BITS-1:0] uc_f2_lru_way_q;
  (* ram_style = "block" *)       logic [UC_DATA_W-1:0] uc_data  [0:UC_ENTRIES-1];
  (* ram_style = "distributed" *) logic [2:0]           uc_lru   [0:UC_SETS-1];

  function automatic logic [2:0] plru_upd(input logic [2:0] p, input logic [1:0] w);
    return w[1] ? {~w[0], p[1], 1'b0} : {p[2], ~w[0], 1'b1};  // p[0]=1 -> victim in ways 2/3
  endfunction

  // Combinational 4-Way F1 Lookup: per-way {tag, meta, pred} LUTRAM -> 1-hot AND-OR way mux
  wire [SET_BITS-1:0] r_set  = f1_set;
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && (f1_set != hash_set(f1_pc))) $fatal(1, "uop_cache: set %h is not that of address %h", f1_set, f1_pc);
`endif
  wire [TAG_BITS-1:0] r_tag  = f1_pc[31:SET_BITS];
  wire [SET_BITS-1:0] w_set  = hash_set(wr_start_pc);
  wire [TAG_BITS-1:0] w_tag  = wr_start_pc[31:SET_BITS];
  localparam int WTAG_W = 18;                    // {valid, hash of 17 bits}: a wrong match (it costs a line) is rare
  wire [33:0]         w_tag34 = 34'({gen, w_tag});
  wire [WTAG_W-1:0]   w_hash = {1'b1, w_tag34[16:0] ^ w_tag34[33:17]};
  // The copy is read one clock ahead; what is written in that clock to the same set goes around it
  wire [SET_BITS-1:0] w_pset = hash_set(wr_pre_pc);
  logic               wf_v_q;                    // this set was written in the last clock
  logic [WAYS-1:0]    wf_we_q;
  logic [WTAG_W-1:0]  wf_d_q;                    // (a way gets this, or 0 if it is only invalidated)
  logic [WAYS-1:0]    wf_m_q;
  logic [WAYS-1:0]    rh, wh, wv;
  logic [WAYS-1:0]    t_we, p_we, m_we;
  uc_meta_t           rm [0:WAYS-1];
  uc_pred_t           rp [0:WAYS-1];
  wire  [SET_BITS-1:0] t_wset;
  wire  [SET_BITS-1:0] p_wset;
  uc_pred_t            p_wdat;
  uc_meta_t            w_meta;
  wire                wr_far = wr_is_jmp_fold && (wr_fall_pc[31:PT_BITS] != wr_start_pc[31:PT_BITS]);
  wire                wr_ok  = wr_en && !wr_far && !smc_inval && !scrub_start && !uc_scrub_q;
  // Port B of the block RAMs: a write, or the set for a branch that is finally predicted otherwise. What a port reads from a set that is written in the
  // same clock is not used: the set is read again.
  wire                 t_any = uc_scrub_q || wr_ok;                // (the writes below, of whichever way)
  wire                 p_any = pred_upd_en || wr_ok;
  wire  [SET_BITS-1:0] tm_ab = t_any ? t_wset : alt_set;
  wire  [SET_BITS-1:0] pm_ab = p_any ? p_wset : alt_set;
  logic                alt_q, redo_q, t_any_q, p_any_q;
  logic [SET_BITS-1:0] t_wset_q, p_wset_q;
  always_ff @(posedge clk) begin
    alt_q    <= !rst && nx_alt;
    redo_q   <= rst || (nx_alt && (t_any || p_any || alt_bad));
    if (nx_bad && !nx_alt) redo_q <= 1'b1;
    t_any_q  <= t_any;
    p_any_q  <= p_any;
    t_wset_q <= t_wset;
    p_wset_q <= p_wset;
  end
  assign f1_stale = redo_q || (t_any_q && (t_wset_q == r_set)) || (p_any_q && (p_wset_q == r_set));
  for (genvar w = 0; w < WAYS; w++) begin : g_way
    (* ram_style = "block" *) logic [TAG_W-1:0]     tag_m  [0:UC_SETS-1];
    (* ram_style = "block" *) logic [WTAG_W-1:0]    tagw_m [0:UC_SETS-1]; // fill-side {valid, hash} copy
    logic [WTAG_W-1:0] tw_q;
    wire  [WTAG_W-1:0] tw = (wf_v_q && wf_we_q[w]) ? (wf_m_q[w] ? wf_d_q : '0) : tw_q;
    (* ram_style = "block" *) logic [UC_META_W-1:0] meta_m [0:UC_SETS-1];
    (* ram_style = "block" *) logic [UC_PRED_W-1:0] pred_m [0:UC_SETS-1];
    logic [TAG_W-1:0]     ta, tb;                 // port A, port B
    logic [UC_META_W-1:0] ma, mb;
    logic [UC_PRED_W-1:0] pa, pb;
`ifdef SIMULATION
    initial for (int i = 0; i < UC_SETS; i++) begin
      tag_m[i] = '0; tagw_m[i] = '0; meta_m[i] = '0; pred_m[i] = '0;
    end
`endif
    always_ff @(posedge clk) begin ta <= tag_m[nx_set]; ma <= meta_m[nx_set]; pa <= pred_m[nx_set]; end
    always_ff @(posedge clk) begin if (t_we[w]) tag_m[tm_ab]  <= m_we[w] ? {gen, w_tag} : '0; tb <= tag_m[tm_ab]; end
    always_ff @(posedge clk) begin if (m_we[w]) meta_m[tm_ab] <= UC_META_W'(w_meta);          mb <= meta_m[tm_ab]; end
    always_ff @(posedge clk) begin if (p_we[w]) pred_m[pm_ab] <= UC_PRED_W'(p_wdat);          pb <= pred_m[pm_ab]; end
    assign rh[w] = ((alt_q ? tb : ta) == {gen, r_tag});
    assign rm[w] = uc_meta_t'(alt_q ? mb : ma);
    assign rp[w] = uc_pred_t'(alt_q ? pb : pa);
`ifdef SIMULATION
    always_ff @(posedge clk) if (!rst && !f1_stale && (((alt_q ? tb : ta) != tag_m[r_set]) || ((alt_q ? mb : ma) != meta_m[r_set]) || ((alt_q ? pb : pa) != pred_m[r_set])))
      $fatal(1, "uop_cache: way %0d of set %h was read wrong", w, r_set);
`endif
    // Lines of other (still live) contexts are kept: only never-written/scrubbed ways are free
    assign wv[w] = tw[WTAG_W-1];
    assign wh[w] = (tw == w_hash);
    always_ff @(posedge clk) begin
      // A way whose hash also matches but is not the chosen one is invalidated -> never two ways with one PC
      if (t_we[w]) tagw_m[t_wset] <= m_we[w] ? w_hash : '0;
      tw_q <= tagw_m[w_pset];
    end
  end
  always_ff @(posedge clk) begin
    wf_v_q  <= !uc_scrub_q && (t_wset == w_pset);
    wf_we_q <= t_we;
    wf_m_q  <= m_we;
    wf_d_q  <= w_hash;
  end
  wire                r_hit  = (|rh) && !uc_scrub_q && !scrub_start && !f1_stale;
  wire [WAY_BITS-1:0] r_way  = {rh[3] | rh[2], rh[3] | rh[1]};   // at most one way can match {gen, pc}
  uc_meta_t           r_meta;
  uc_pred_t           r_pred;
  always_comb begin
    r_meta = '0;
    r_pred = '0;
    for (int w = 0; w < WAYS; w++) begin
      r_meta |= rh[w] ? rm[w] : '0;
      r_pred |= rh[w] ? rp[w] : '0;
    end
  end
  wire [31:0]         r_fall = f1_pc + {25'd0, r_meta.fall_off};

  assign f1_idx        = {r_way, r_set};
  assign f1_hit        = !smc_inval && r_hit;
  assign f1_fall_pc    = r_fall;
  assign f1_pred_tkn   = r_meta.has_br && (r_meta.br_is_cond ? f1_dir : r_pred.tkn);
  assign f1_pred_tgt   = (r_meta.has_br && r_meta.br_is_ret) ? f1_ras : {f1_pc[31:PT_BITS], r_pred.tgt};
  assign f1_next_pc    = (f1_pred_tkn || r_meta.is_jmp_fold) ? f1_pred_tgt : r_fall;
  // The set of the next line goes to the block RAMs in this clock: made for every way while the tags are compared, the way comes last
  logic [SET_BITS-1:0] nset_c [0:WAYS-1];
  wire  [SET_BITS-1:0] ras_set = hash_set(f1_ras);
  logic [SET_BITS-1:0] nset_or;
  always_comb begin
    nset_or = '0;
    for (int w = 0; w < WAYS; w++) begin
      nset_c[w] = ((rm[w].has_br && (rm[w].br_is_cond ? f1_dir : rp[w].tkn)) || rm[w].is_jmp_fold)
                  ? ((rm[w].has_br && rm[w].br_is_ret) ? ras_set : rp[w].tgt[SET_BITS-1:0] ^ rp[w].tgt[2*SET_BITS-1:SET_BITS]) : rm[w].fall_set;
      nset_or  |= rh[w] ? nset_c[w] : '0;
    end
  end
  assign f1_next_set   = nset_or;
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && f1_hit && (f1_next_set != hash_set(f1_next_pc))) $fatal(1, "uop_cache: set %h of the next address %h", f1_next_set, f1_next_pc);
`endif
  assign f1_has_br     = r_meta.has_br;
  assign f1_xpage      = r_meta.xpage;
  assign f1_br_is_cond = r_meta.br_is_cond;
  assign f1_br_is_call = r_meta.br_is_call;
  assign f1_br_is_ret  = r_meta.br_is_ret;
  assign f1_br_is_ind  = r_meta.br_is_ind;
  // The branch's address goes on through the hash functions to the block RAMs of the predictor in this clock. So the line holds its low bits, not an offset to
  // add; the upper part is that of the line or the next one. (Without a hit nobody looks at it.)
  // (dont_touch: synthesis made "the line or the next one" into one adder with br_cy as its carry input, behind the choice of the way)
  (* dont_touch = "true" *) wire [31:7] f1_hi1 = f1_pc[31:7] + 25'd1;
  assign f1_br_pc      = {r_meta.br_cy ? f1_hi1 : f1_pc[31:7], r_meta.br_lo};
  // What the indices of the tables need of this address (bpu_x) is made for every way beside the comparison of the tags; the hit selects it in two halves, and the predictor joins
  // them in the LUT that adds the histories. The hit gets there through a LUT of its own (rhx, dont_touch): its 46 more loads would slow down the address of the next line.
  (* dont_touch = "true" *) wire [WAYS-1:0] rhx = rh & {WAYS{f1_br_sel}};
  logic [$bits(bpu_x_t)-1:0] br_xw [0:WAYS-1];
  for (genvar w = 0; w < WAYS; w++) begin : g_brx
    (* dont_touch = "true" *) wire [$bits(bpu_x_t)-1:0] br_x = bpu_x({rm[w].br_cy ? f1_hi1 : f1_pc[31:7], rm[w].br_lo});
    assign br_xw[w] = br_x;
  end
  assign f1_br_xa      = (rhx[0] ? br_xw[0] : '0) | (rhx[1] ? br_xw[1] : '0);
  assign f1_br_xb      = (rhx[2] ? br_xw[2] : '0) | (rhx[3] ? br_xw[3] : '0);
`ifdef SIMULATION
  logic [31:0]         sim_br_pc [0:WAYS-1][0:UC_SETS-1];
  always_ff @(posedge clk) begin
    for (int w = 0; w < WAYS; w++) if (m_we[w]) sim_br_pc[w][tm_ab] <= wr_br_pc;
    if (!rst && f1_hit && r_meta.has_br && (f1_br_pc != sim_br_pc[r_way][r_set])) $fatal(1, "uop_cache: address of the branch %h, not %h", f1_br_pc, sim_br_pc[r_way][r_set]);
  end
`endif

`ifdef SIMULATION
  logic [31:0] wr_pre_q;
  always_ff @(posedge clk) begin
    wr_pre_q <= wr_pre_pc;
    if (!rst && wr_en && (wr_pre_q != wr_start_pc)) $fatal(1, "uop_cache: the tag copy was read for another line");
    if (!rst && (rh != (rh & (~rh + 4'd1)))) $fatal(1, "uop_cache: two ways with one address %h", f1_pc);
    if (!rst && list_clear && uc_scrub_q && !scrub_list_q && (list_n != '0)) $fatal(1, "uop_cache: a list during the scrub of everything");
  end
`endif

  // Pack fill write payload & pick the target way (same-tag > free > tree-PLRU)
  wire [2:0]          w_plru = uc_lru[w_set];
  logic [WAY_BITS-1:0] w_way;
  always_comb begin
    if      (wh[0]) w_way = 2'd0;
    else if (wh[1]) w_way = 2'd1;
    else if (wh[2]) w_way = 2'd2;
    else if (wh[3]) w_way = 2'd3;
    else if (!wv[0]) w_way = 2'd0;
    else if (!wv[1]) w_way = 2'd1;
    else if (!wv[2]) w_way = 2'd2;
    else if (!wv[3]) w_way = 2'd3;
    else             w_way = w_plru[0] ? {1'b1, w_plru[2]} : {1'b0, w_plru[1]};
  end
  wire [UC_BITS-1:0]  w_idx  = {w_way, w_set};

  uc_data_t w_data;
  always_comb begin
    dec_uop_t br_u;
    br_u               = (wr_cnt == 3'd4) ? wr_u[3] :
                         (wr_cnt == 3'd3) ? wr_u[2] :
                         (wr_cnt == 3'd2) ? wr_u[1] : wr_u[0];
    w_data.u0          = pack_uop(wr_u[0], wr_start_pc);
    w_data.u1          = pack_uop(wr_u[1], wr_start_pc);
    w_data.u2          = pack_uop(wr_u[2], wr_start_pc);
    w_data.u3          = pack_uop(wr_u[3], wr_start_pc);
    w_data.base_pc     = wr_start_pc;
    w_data.fuse_imm    = br_u.fuse_imm;
    w_data.cnt         = wr_cnt;
    w_data.br_imm      = br_u.imm;

    w_meta.fall_set    = hash_set(wr_fall_pc);
    w_meta.fall_off    = 7'(wr_fall_pc - wr_start_pc);
    w_meta.br_lo       = wr_br_pc[6:0];
    w_meta.br_cy       = wr_br_pc[7] ^ wr_start_pc[7];        // (at most 127 bytes behind the start)
    w_meta.has_br      = wr_has_br;
    w_meta.is_jmp_fold = wr_is_jmp_fold;
    w_meta.br_is_cond  = wr_br_is_cond;
    w_meta.br_is_call  = wr_br_is_call;
    w_meta.br_is_ret   = wr_br_is_ret;
    w_meta.br_is_ind   = wr_br_is_ind;
    w_meta.xpage       = wr_xpage;
  end

  // Single 1W port per way on tag/meta/pred + one on the PLRU bits
  always_comb begin
    for (int w = 0; w < WAYS; w++) begin
      m_we[w] = wr_ok && (w_way == WAY_BITS'(w));
      t_we[w] = uc_scrub_q ? uc_scrub_we_q[w] : (m_we[w] || (wr_ok && wh[w]));
      p_we[w] = pred_upd_en ? (pred_upd_idx[UC_BITS-1 -: WAY_BITS] == WAY_BITS'(w)) : m_we[w];
    end
  end
  assign t_wset = uc_scrub_q ? uc_scrub_idx_q : w_set;
  assign p_wset = pred_upd_en ? pred_upd_idx[SET_BITS-1:0] : w_set;
  assign p_wdat = pred_upd_en ? '{tkn: pred_upd_tkn, tgt: PT_BITS'(pred_upd_tgt)}
                              : (wr_is_jmp_fold ? '{tkn: 1'b1, tgt: PT_BITS'(wr_fall_pc)}
                                                : '{tkn: wr_pred_tkn, tgt: PT_BITS'(wr_br_is_cond ? w_data.br_imm : wr_pred_tgt)});   // conditional: always the taken target

  wire                lru_we   = uc_scrub_q || wr_ok || (uc_f2_lru_en_q && !smc_inval);
  wire [SET_BITS-1:0] lru_wset = uc_scrub_q ? uc_scrub_idx_q : wr_ok ? w_set : uc_f2_lru_set_q;
  wire [2:0]          lru_cur  = uc_lru[lru_wset];
  wire [2:0]          lru_wdat = uc_scrub_q ? 3'd0 : plru_upd(lru_cur, wr_ok ? w_way : uc_f2_lru_way_q);

  // Places with micro-ops of changing code. list_clear takes them out of the cache, one in a clock, through the port of the scrub; nothing hits and
  // nothing is filled meanwhile. A place may be in the list twice or hold another line by now: that only costs a line.
  localparam int LIST_BITS = 5;
  (* ram_style = "distributed" *) logic [UC_BITS-1:0] list_m [0:(1<<LIST_BITS)-1];
  logic [LIST_BITS:0]  list_n;
  logic                scrub_list_q;             // the scrub works on the list
  wire  [UC_BITS-1:0]  list_rd  = list_m[LIST_BITS'(list_n - 1'b1)];
  wire                 list_add = wr_ok && wr_hot;
`ifdef SIMULATION
  initial for (int i = 0; i < (1 << LIST_BITS); i++) list_m[i] = '0;
`endif
  always_ff @(posedge clk) if (list_add && !list_n[LIST_BITS]) list_m[list_n[LIST_BITS-1:0]] <= w_idx;

  // Synchronous BRAM Read Output Register & Flat LUTRAM Tag/Meta/Pred/LRU Writes
  logic [UC_DATA_W-1:0] r_data_raw_q;
  always_ff @(posedge clk) begin
    if (wr_ok) begin
      uc_data[w_idx] <= UC_DATA_W'(w_data);
`ifdef SIMULATION
      for (int k = 0; k < 4; k++) begin
        if (3'(k) < wr_cnt) begin
          if ((wr_u[k].pc - wr_start_pc) >= 32'd128 || (wr_u[k].next_pc - wr_start_pc) >= 32'd128)
            $fatal(1, "uop_cache: pc/next_pc offset >= 128 base=%h pc=%h npc=%h", wr_start_pc, wr_u[k].pc, wr_u[k].next_pc);
          if (wr_u[k].is_fused && (3'(k) != (wr_cnt - 3'd1)))
            $fatal(1, "uop_cache: non-last uop is_fused k=%0d cnt=%0d", k, wr_cnt);
        end
      end
      if (!wr_is_jmp_fold && ((wr_fall_pc - wr_start_pc) >= 32'd128))
        $fatal(1, "uop_cache: fall_off >= 128 base=%h fall=%h", wr_start_pc, wr_fall_pc);
      if (wr_has_br && ((wr_br_pc - wr_start_pc) >= 32'd128))
        $fatal(1, "uop_cache: br_off >= 128 base=%h br=%h", wr_start_pc, wr_br_pc);
`endif
    end
    if (lru_we) uc_lru[lru_wset] <= lru_wdat;
    if (f1_data_en) begin
      r_data_raw_q <= uc_data[{r_way, r_set}];
    end
`ifdef SIMULATION
    if (!rst && f1_read_en && !f1_data_en) $fatal(1, "uop_cache: a line is taken but its data are not read");
`endif
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      uc_scrub_q      <= 1'b1;
      uc_scrub_idx_q  <= '0;
      uc_scrub_we_q   <= '1;
      scrub_list_q    <= 1'b0;
      list_n          <= '0;
      list_ovf        <= 1'b0;
      uc_f2_lru_en_q  <= 1'b0;
      uc_f2_lru_set_q <= '0;
      uc_f2_lru_way_q <= '0;
    end else if (scrub_start) begin
      uc_f2_lru_en_q  <= 1'b0;
      uc_scrub_q      <= 1'b1;
      uc_scrub_idx_q  <= '0;
      uc_scrub_we_q   <= '1;
      scrub_list_q    <= 1'b0;
      list_n          <= '0;
      list_ovf        <= 1'b0;
    end else begin
      uc_f2_lru_en_q  <= f1_read_en && r_hit;
      uc_f2_lru_set_q <= r_set;
      uc_f2_lru_way_q <= r_way;
      if (list_reset) begin
        list_n   <= '0;
        list_ovf <= 1'b0;
      end else if (list_add) begin
        if (list_n[LIST_BITS]) list_ovf <= 1'b1;
        else                   list_n   <= list_n + 1'b1;
      end
      if (scrub_list_q || (list_clear && !uc_scrub_q)) begin
        uc_scrub_q     <= (list_n != '0);
        scrub_list_q   <= (list_n != '0);
        uc_scrub_idx_q <= (list_n != '0) ? list_rd[SET_BITS-1:0] : '0;
        uc_scrub_we_q  <= (list_n != '0) ? (WAYS'(1) << list_rd[UC_BITS-1 -: WAY_BITS]) : '1;
        if (!list_reset && (list_n != '0)) list_n <= list_n - 1'b1;
      end else if (uc_scrub_q) begin
        if (uc_scrub_idx_q == {SET_BITS{1'b1}}) begin
          uc_scrub_q     <= 1'b0;
          uc_scrub_idx_q <= '0;
        end else begin
          uc_scrub_idx_q <= uc_scrub_idx_q + {{(SET_BITS-1){1'b0}}, 1'b1};
        end
      end
    end
  end

  // Unpack F2 Registered BRAM Output into dec_uop_t[0:3]
  uc_data_t r_data_q;
  assign r_data_q = uc_data_t'(r_data_raw_q);
  always_comb begin
    f2_u[0]   = unpack_uop(r_data_q.u0, (r_data_q.cnt >= 3'd1), r_data_q.base_pc, r_data_q.fuse_imm);
    f2_u[1]   = unpack_uop(r_data_q.u1, (r_data_q.cnt >= 3'd2), r_data_q.base_pc, r_data_q.fuse_imm);
    f2_u[2]   = unpack_uop(r_data_q.u2, (r_data_q.cnt >= 3'd3), r_data_q.base_pc, r_data_q.fuse_imm);
    f2_u[3]   = unpack_uop(r_data_q.u3, (r_data_q.cnt >= 3'd4), r_data_q.base_pc, r_data_q.fuse_imm);
    f2_cnt    = r_data_q.cnt;
    f2_br_imm = r_data_q.br_imm;
  end

endmodule
