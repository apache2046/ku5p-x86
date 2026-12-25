// ============================================================================
// ooo_backend.sv — True 3-Wide Superscalar Out-of-Order Execution Engine
// - 3-wide Rename/Dispatch + 3-wide In-Order Retirement (32-entry ROB)
// - Physical Register Files: 64x32 Int, 64x6 EFLAGS, 32x80 x87 FP, 16x4 FPCC
// - 8 Branch Checkpoints -> 1-cycle EX mispredict recovery (zero leaked regs!)
// - Zero-cycle rename-only FXCH & NOP retirement
// - 4 Split Out-of-Order Issue Queues (8 entries each -> 250+ MHz on XCKU5P):
//     * IQ_ALU0[8] -> Port 0: Int ALU0 + Branch Resolution
//     * IQ_ALU1[8] -> Port 1: Int ALU1 + Pipelined DSP48E2 Mul / Radix-4 Div
//     * IQ_MEM[8]  -> Port 2: AGU -> Non-Blocking OoO LSU (LQ[8]/SQ[8])
//     * IQ_FP[8]   -> Port 3: Full-Clock ext80 x87 FPU (non-blocking)
// - 2-stage Issue/RR -> EX/WB with Speculative Wakeup & Registered EX->EX Bypass
//   (1-cycle back-to-back ALU/BR/AGU chains AND <= 8 LUT levels per stage!)
// - Zero-flush FLDCW synchronization; ROB-head FU_SYS for HLT/IN/OUT/CLD/STD
// ============================================================================
// ----------------------------------------------------------------------------
// iq_age_pick — oldest-first issue select with an age matrix (no ROB-index comparators)
//   old_q[i][j] (i<j) = 1 -> entry i is older than entry j. A slot's row/column is rewritten while it is
//   free and targeted by a dispatch lane, whether or not that lane is finally accepted (bits of a free
//   slot are don't-care), so the matrix has no timing path from the dispatch-accept logic.
// ----------------------------------------------------------------------------
module iq_age_pick #(
  parameter int N  = 8,
  parameter int IB = 3
) (
  input  logic          clk,
  input  logic [N-1:0]  valid,
  input  logic [N-1:0]  mw,           // slot of what comes out of a waiting room (older than the dispatch lanes)
  input  logic [N-1:0]  m0, m1, m2,   // slot targeted by dispatch lane 0 / 1 / 2 (lane 0 oldest)
  input  logic [N-1:0]  cand,
  output logic          v,
  output logic [IB-1:0] idx,
  // Optional in-order class (divides share one unit with internal state): ser_old[i] = no older member is waiting, ser_nxt[i] = none but the oldest one
  input  logic [N-1:0]  ser,
  output logic [N-1:0]  ser_old, ser_nxt
);
  logic [N-1:0][N-1:0] old_q;
  logic [N-1:0]        tgt, gnt;
  always_comb begin
    tgt = (mw | m0 | m1 | m2) & ~valid;
    for (int i = 0; i < N; i++) begin
      gnt[i] = cand[i];
      for (int j = 0; j < N; j++) begin
        if (j < i)      gnt[i] = gnt[i] && !(cand[j] &&  old_q[j][i]);
        else if (j > i) gnt[i] = gnt[i] && !(cand[j] && !old_q[i][j]);
      end
    end
    v   = |cand;
    idx = '0;
    for (int i = 0; i < N; i++) idx |= gnt[i] ? IB'(i) : '0;
  end
  always_comb begin
    for (int i = 0; i < N; i++) begin
      ser_old[i] = 1'b1;
      for (int j = 0; j < N; j++) begin
        if (j < i)      ser_old[i] = ser_old[i] && !(ser[j] &&  old_q[j][i]);
        else if (j > i) ser_old[i] = ser_old[i] && !(ser[j] && !old_q[i][j]);
      end
    end
    for (int i = 0; i < N; i++) begin
      ser_nxt[i] = 1'b1;
      for (int j = 0; j < N; j++) begin
        if (j < i)      ser_nxt[i] = ser_nxt[i] && !(ser[j] && !ser_old[j] &&  old_q[j][i]);
        else if (j > i) ser_nxt[i] = ser_nxt[i] && !(ser[j] && !ser_old[j] && !old_q[i][j]);
      end
    end
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < N; i++) begin
      for (int j = 0; j < N; j++) begin
        if (j <= i)                old_q[i][j] <= 1'b0;
        else if (tgt[i] && tgt[j]) old_q[i][j] <= mw[i] || (!mw[j] && (m0[i] || (m1[i] && !m0[j])));
        else if (tgt[i])           old_q[i][j] <= 1'b0;
        else if (tgt[j])           old_q[i][j] <= 1'b1;
      end
    end
  end
endmodule

// ----------------------------------------------------------------------------
// fp_release — which physical FP registers come free when micro-ops retire
//   After a copy (MOVQ mm, mm) two registers of the program stand in one physical register. It is free when the last of them gets another one. No counters: a clock after
//   the retirement the commit map holds what these micro-ops have written, and a register that they have replaced is free if the map does not name it any more. (Whoever
//   could still name it later would have to copy it from a register in the map.) Two lanes that replace the same register give it back once. The answer is in registers,
//   two clocks after the retirement; the ring is long enough.
// ----------------------------------------------------------------------------
module fp_release #(
  parameter int B = 6,
  parameter int A = 8                    // registers that can share: R0..R7. The temporary register never does
) (
  input  logic         clk,
  input  logic         rst,
  input  logic [B-1:0] map [0:A-1],      // commit map, without this clock's micro-ops
  input  logic [2:0]   v,                // lane k replaces the register old[k]
  input  logic [B-1:0] old [0:2],
`ifdef SIMULATION
  output logic [2:0]   fr_c,             // (what will be in fr_v)
`endif
  output logic [2:0]   fr_v,
  output logic [B-1:0] fr_p [0:2]
);
  logic [2:0]   v_q, named;
  logic [B-1:0] p_q [0:2];
  always_ff @(posedge clk) begin
    v_q[0] <= !rst && v[0];
    v_q[1] <= !rst && v[1] && !(v[0] && (old[0] == old[1]));
    v_q[2] <= !rst && v[2] && !(v[0] && (old[0] == old[2])) && !(v[1] && (old[1] == old[2]));
    p_q    <= old;
    fr_v   <= rst ? 3'd0 : (v_q & ~named);
    fr_p   <= p_q;
  end
  always_comb begin
    named = 3'd0;
    for (int k = 0; k < 3; k++)
      for (int r = 0; r < A; r++) if (map[r] == p_q[k]) named[k] = 1'b1;
  end
`ifdef SIMULATION
  assign fr_c = v_q & ~named;
`endif
endmodule

// ----------------------------------------------------------------------------
// iq_wait_ctl — waiting room in front of an issue queue: positions, level, and the way that new micro-ops take
//   Direct: from dispatch into the queue, up to 3 a clock, as long as there are free entries. The first free entry belongs to the oldest one in the waiting room, if
//   there is one; so what comes later may stand in the queue earlier, but never without the other one getting in as well, and an old one cannot be locked out.
//   If there is no entry for it, one a clock goes into the waiting room (a RAM of the caller). So a full queue does not hold up what stands behind it in the
//   program, above all the loads; only the entries of the queue are compared with results and chosen from. How many micro-ops may come (cap) is in flip-flops:
//   counted without the entry that becomes free in the same clock, and not dependent on the queue in the clock of the dispatch.
//   pos counts all micro-ops that ever came into the room, modulo 2^PB. A branch keeps the position behind it; a misprediction cuts the room off there, or at
//   the head if the queue has taken more than that already.
// ----------------------------------------------------------------------------
module iq_wait_ctl #(
  parameter int AW = 4,                  // the room has 2^AW places
  parameter int PB = 7                   // one bit more than a ROB index: so far behind the head a branch may lie
) (
  input  logic          clk,
  input  logic          rst,
  input  logic [3:0]    free,            // free entries of the queue
  input  logic [1:0]    cum [0:2],       // micro-ops for this queue in the dispatch lanes 0..k
  input  logic [1:0]    cnt,             // accepted lanes
  input  logic          fl,              // flush: all, or what came behind fl_pos (dispatch accepts nothing in this clock)
  input  logic          fl_all,
  input  logic [PB-1:0] fl_pos,
  output logic [1:0]    cap,             // so many may come in this clock
  output logic          direct,          // ... into the queue; otherwise into the room
  output logic          some,            // somebody waits: the first free entry is for him
  output logic          push,            // one comes into the room, at the place pos
  output logic          xfer,            // the oldest one leaves the room, for the first free entry
  output logic [PB-1:0] pos,
  output logic [AW-1:0] ra               // place of the oldest one
);
  logic [PB-1:0] head_q;
  logic [AW:0]   lvl_q;
  wire           many = (lvl_q > (AW+1)'(1));
  wire  [PB-1:0] back = fl_pos - head_q; // what stays after a flush; negative: nothing
  // Next state for 0..3 accepted lanes. Their number is the last signal of the dispatch to come: it only selects.
  // Entries for the direct way in the next clock: the free ones without the one that somebody takes out of the room now and the one for the next in the room
  // (at least 1..6: ge), less what comes in this clock
  typedef struct packed {
    logic       push;
    logic       some;
    logic       direct;
    logic [1:0] cap;
  } next_t;
  logic [6:1] ge;
  (* keep = "true" *) next_t nx [0:3];
  next_t      nxt;
  always_comb begin
    for (int i = 1; i < 7; i++) ge[i] = free >= (4'(i) + {3'd0, some} + {3'd0, many});
    for (int j = 0; j < 4; j++) begin
      logic [1:0] n, less;
      logic [2:0] dc;                    // at least 1, 2, 3 for dispatch
      n             = (j == 0) ? 2'd0 : cum[(j == 0) ? 0 : j - 1];
      nx[j].push    = !direct && (n != 2'd0);
      nx[j].some    = many || nx[j].push || (some && (free == 4'd0));
      less          = direct ? n : {1'b0, nx[j].push && !many};
      for (int i = 0; i < 3; i++)
        case (less)
          2'd0:    dc[i] = ge[i + 1];
          2'd1:    dc[i] = ge[i + 2];
          2'd2:    dc[i] = ge[i + 3];
          default: dc[i] = ge[i + 4];
        endcase
      nx[j].direct  = dc[0];
      nx[j].cap     = (dc[2] && !nx[j].some) ? 2'd3 : dc[1] ? 2'd2 : {1'b0, dc[0] || (lvl_q < (AW+1)'((1 << AW) - 1))};
    end
    nxt = nx[cnt];
  end
  assign push = nxt.push;
  assign xfer = some && (free != 4'd0) && !fl;
  assign ra   = head_q[AW-1:0];
  always_ff @(posedge clk) begin
    if (rst) begin
      head_q <= '0;
      pos    <= '0;
      lvl_q  <= '0;
      some   <= 1'b0;
      direct <= 1'b0;
      cap    <= 2'd0;
    end else if (fl) begin
      pos    <= (fl_all || back[PB-1]) ? head_q : fl_pos;
      lvl_q  <= (fl_all || back[PB-1]) ? '0     : back[AW:0];
      some   <= !(fl_all || back[PB-1]) && (back[AW:0] != '0);
      direct <= 1'b0;
      cap    <= 2'd0;
    end else begin
      if (push) pos    <= pos + 1'b1;
      if (xfer) head_q <= head_q + 1'b1;
      lvl_q  <= lvl_q + (AW+1)'(push) - (AW+1)'(xfer);
      some   <= nxt.some;
      direct <= nxt.direct;
      cap    <= nxt.cap;
    end
`ifdef SIMULATION
    if (!rst) begin
      if ((cnt != 2'd0) && (cum[cnt - 2'd1] > cap))  $fatal(1, "waiting room: %0d micro-ops come, %0d may", cum[cnt - 2'd1], cap);
      if (direct && ({2'd0, cap} + {3'd0, some} > free)) $fatal(1, "waiting room: %0d direct, somebody waits: %b, %0d free entries", cap, some, free);
      if (some != (lvl_q != '0))                     $fatal(1, "waiting room: level %0d, somebody waits: %b", lvl_q, some);
      if (pos != (head_q + PB'(lvl_q)))              $fatal(1, "waiting room: level %0d, positions %0d and %0d", lvl_q, head_q, pos);
      if (lvl_q > (AW+1)'(1 << AW))                  $fatal(1, "waiting room: overflow");
      if (fl && !fl_all && !back[PB-1] && (back > PB'(lvl_q))) $fatal(1, "waiting room: a flush to position %0d behind the end", fl_pos);
    end
`endif
  end
endmodule

module ooo_backend #(
  parameter bit SYS_MODE_CONST  = 1'b0,
  parameter bit SYS_MODE_VAL    = 1'b0,
  parameter bit ENABLE_INIT_DBG = 1'b1
) (
  input  logic                             clk,
  input  logic                             rst,
  input  logic [31:0]                      init_esp,
  input  logic                             init_gpr_en_in,
  input  logic [31:0]                      init_gpr [0:7],
  input  logic                             init_we_in,
  input  logic [31:0]                      init_entry_pc,
  input  logic                             dbg_step_mode_in, // 1=retire exactly 1 x86 insn (or 1 REP/fault) after init_we
  input  logic                             sys_mode_in,
  input  logic                             cr0_pe,
  input  logic                             vm_mode,
  input  x86_k62_pkg::seg_desc_t           seg_desc [0:5],
  // Segment loads: lookup in the descriptor cache of the system unit, commit, and registers changed by the system unit itself
  output logic [15:0]                      sl_sel,
  output logic                             sl_is_ss,
  input  logic                             sl_ok,
  input  x86_k62_pkg::seg_desc_t           sl_desc,
  input  logic                             seg_kill,
  output logic                             seg_ci_valid,
  output logic [2:0]                       seg_ci_idx,
  output x86_k62_pkg::seg_desc_t           seg_ci_desc,
  input  logic [5:0]                       seg_dirty,
  output logic [5:0]                       seg_sync_ack,

  // From Fetch/Decode Uop Queue (3 uops/cycle + pre-decoded static dispatch metadata!)
  input  x86_k62_pkg::dec_uop_t            uq_in [0:2],
  input  x86_k62_pkg::uq_meta_t            uq_meta_in [0:2],
  output logic [1:0]                       uq_pop_cnt,

  // Redirect & Branch Resolution -> Frontend + BPU
  output logic                             redirect_valid,
  output logic [31:0]                      redirect_pc,
  output logic                             redirect_rep_1x_out,
  output logic                             redirect_rep_bypass_out,
  output logic                             redirect_rep_rem_v_out,
  output logic [1:0]                       redirect_rep_rem_out,
  output logic                             rep_train_v,
  output logic [31:0]                      rep_train_pc,
  output logic [8:0]                       rep_train_cnt,
  output x86_k62_pkg::br_res_t             ex_br_out,
  output logic                             df_flag_out,

  // LSU Allocation, AGU Issue, Retirement & Writebacks
  output logic                             lsu_flush,
  output logic                             smc_full_flush_out,
  output logic                             smc_uc_inval_out,
  output logic                             uc_ctx_switch_out,
  output logic                             bpu_mode_flush_out,
  output logic                             bpu_arch_restore_out,
  output logic                             sys_redir_out,      // the flush comes from the system unit and goes to a new address (RETF, IRET, ...)
  output logic                             ret_br_valid_out,
  output logic [x86_k62_pkg::BR_TAG_BITS-1:0] ret_br_tag_out,
  output x86_k62_pkg::flush_rng_t          lsu_flush_rng,
  output x86_k62_pkg::flush_rng_t          fpu_flush_rng,
  output logic [x86_k62_pkg::LQ_PB-1:0]    lsu_ckpt_lq_tail,
  output logic [x86_k62_pkg::SQ_BITS:0]    lsu_ckpt_sq_tail,

  output logic [2:0]                       alloc_ld_en,
  output logic [x86_k62_pkg::ROB_BITS-1:0] alloc_ld_rob   [0:2],
  output logic [7:0]                       alloc_ld_pc_hash [0:2],
  output x86_k62_pkg::uop_op_t             alloc_ld_op    [0:2],
  output x86_k62_pkg::width_t              alloc_ld_w     [0:2],
  output logic [3:0]                       alloc_ld_cc    [0:2],
  output logic [x86_k62_pkg::PRF_BITS-1:0] alloc_ld_prd   [0:2],
  output logic                             alloc_ld_prd_en[0:2],
  output logic [x86_k62_pkg::FPRF_BITS-1:0]alloc_ld_fprd  [0:2],
  output logic                             alloc_ld_fprd_en[0:2],
  input  logic [x86_k62_pkg::LQ_BITS-1:0]  alloc_lq_idx   [0:2],
  input  logic [x86_k62_pkg::LQ_PB-1:0]    cur_lq_tail,
  input  logic [x86_k62_pkg::LQ_BITS:0]    lq_free_cnt,

  output logic [2:0]                       alloc_st_en,
  output logic [x86_k62_pkg::ROB_BITS-1:0] alloc_st_rob   [0:2],
  output x86_k62_pkg::width_t              alloc_st_w     [0:2],
  input  logic [x86_k62_pkg::SQ_BITS-1:0]  alloc_sq_idx   [0:2],
  input  logic [x86_k62_pkg::SQ_BITS:0]    cur_sq_tail,
  input  logic [x86_k62_pkg::SQ_BITS:0]    sq_free_cnt,

  // Dual AGU ports (Load AGU + Store AGU in parallel, w/ early pure-FF CE enables & 0 post-TLB CARRY8!)
  output logic                             agu_ld_en,
  output logic                             agu_ld_valid,
  output logic [x86_k62_pkg::LQ_BITS-1:0]  agu_ld_lq_idx,
  output logic [31:0]                      agu_ld_addr,
  output logic [27:0]                      agu_ld_addr_hi_p1,
  output logic                             agu_ld_cross_out,
  output logic [19:0]                      agu_ld_pfn1,

  output logic                             agu_st_en,
  output logic                             agu_st_valid,
  output logic [x86_k62_pkg::SQ_BITS-1:0]  agu_st_sq_idx,
  output logic [31:0]                      agu_st_addr,
  output logic [31:0]                      agu_st_addr_px,
  output logic                             agu_st_fpd,       // the data comes from the FPU
  output logic                             agu_st_cross_out,
  output logic [19:0]                      agu_st_pfn1,
  output logic [31:0]                      agu_st_wdata,

  output logic [1:0]                       ret_st_cnt,
  output logic [1:0]                       ret_ld_cnt,
  input  logic                             st_ready_valid,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] st_ready_rob,
  input  logic [2:0]                       sq_smc_next,
  input  logic                             viol_chk_busy,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] viol_chk_rob,
  input  logic                             mem_viol_valid,
  input  logic [x86_k62_pkg::ROB_BITS-1:0] mem_viol_rob,
  input  logic                             smc_inval_in,
  input  logic                             smc_hot_in,        // the written line is marked: nothing of it in the micro-op cache
  input  logic                             l1d_busy_in,
  input  logic                             ld_wake_v,
  input  logic [x86_k62_pkg::PRF_BITS-1:0] ld_wake_prd,
  input  logic                             ld_s1_will_wb,
  input  logic [x86_k62_pkg::PRF_BITS-1:0] ld_s1_prd,
  input  logic                             ld_s1_cancel,
  input  x86_k62_pkg::cdb_t                ld_int_wb,
  input  logic                             fps_v,         // the FPU writes the data of a store into the store queue: its PACK is done
  input  logic [x86_k62_pkg::ROB_BITS-1:0] fps_rob,
  input  x86_k62_pkg::fp_cdb_t             ld_fp_wb,
  input  logic                             ld_fpw_v,      // early wake-up of a floating point load; ld_fpw_ok in the next clock: it is on ld_fp_wb
  input  logic [x86_k62_pkg::FPRF_BITS-1:0] ld_fpw_fprd,
  input  logic                             ld_fpw_ok,
  input  logic                             sq_empty,

  // MulDiv Execution Unit Interface (Port 1)
  output logic                             muldiv_req_valid,
  output x86_k62_pkg::uop_op_t             muldiv_req_op,
  output x86_k62_pkg::width_t              muldiv_req_width,
  output logic [x86_k62_pkg::ROB_BITS-1:0] muldiv_req_rob_idx,
  output logic [x86_k62_pkg::PRF_BITS-1:0] muldiv_req_prd,
  output logic                             muldiv_req_prd_en,
  output logic [x86_k62_pkg::FLG_BITS-1:0] muldiv_req_pflg_dst,
  output logic                             muldiv_req_writes_flags,
  output logic [x86_k62_pkg::CF_BITS-1:0]  muldiv_req_pcf_dst,
  output logic                             muldiv_req_writes_cf,
  output logic [31:0]                      muldiv_req_src1,
  output logic [31:0]                      muldiv_req_src2,
  output logic [5:0]                       muldiv_req_old_flags,
  input  logic                             muldiv_div_busy,
  input  logic                             muldiv_prep_busy,
  input  x86_k62_pkg::cdb_t                muldiv_wb,

  // Dual-Issue Full-Clock x87 FPU Interface (Port 3A: ADD/MISC, Port 3B: MUL/DIV/SQRT/PACK)
  output logic                             fpu0_req_valid,
  output x86_k62_pkg::uop_op_t             fpu0_req_op,
  output logic [3:0]                       fpu0_req_cc,
  output logic [3:0]                       fpu0_req_fpcw_mode,
  output logic [x86_k62_pkg::ROB_BITS-1:0] fpu0_req_rob_idx,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fpu0_req_fprd,
  output logic                             fpu0_req_fprd_en,
  output logic [x86_k62_pkg::FPCC_BITS-1:0]fpu0_req_fpcc_dst,
  output logic                             fpu0_req_fp_writes_cc,
  output logic [x86_k62_pkg::PRF_BITS-1:0] fpu0_req_prd,
  output logic                             fpu0_req_prd_en,
  output logic [2:0]                       fpu0_req_fp_top,
  output logic [3:0]                       fpu0_req_fpcc_in,
  output logic [31:0]                      fpu0_req_int_old,
  output logic [1:0]                       fpu0_req_width,
  output logic                             fpu0_req_fnx,
  output logic                             fpu0_req_use_imm,
  output logic [7:0]                       fpu0_req_imm8,
  output logic [79:0]                      fpu0_req_fa,
  output logic [79:0]                      fpu0_req_fb,
  output logic [1:0]                       fpu0_req_bypa,
  output logic [1:0]                       fpu0_req_bypb,

  output logic                             fpu1_req_valid,
  output x86_k62_pkg::uop_op_t             fpu1_req_op,
  output logic [3:0]                       fpu1_req_cc,
  output logic [3:0]                       fpu1_req_fpcw_mode,
  output logic [x86_k62_pkg::ROB_BITS-1:0] fpu1_req_rob_idx,
  output logic [x86_k62_pkg::FPRF_BITS-1:0]fpu1_req_fprd,
  output logic                             fpu1_req_fprd_en,
  output logic [x86_k62_pkg::FPCC_BITS-1:0]fpu1_req_fpcc_dst,
  output logic                             fpu1_req_fp_writes_cc,
  output logic [x86_k62_pkg::PRF_BITS-1:0] fpu1_req_prd,
  output logic                             fpu1_req_prd_en,
  output logic [x86_k62_pkg::SQ_BITS-1:0]  fpu1_req_sq,
  output logic                             fpu1_req_pks,  // a PACK for the store queue is in the first stage (not flushed or flushed): pure FF
  output logic [1:0]                       fpu1_req_width,
  output logic                             fpu1_req_fnx,
  output logic                             fpu1_req_use_imm,
  output logic [7:0]                       fpu1_req_imm8,
  output logic [79:0]                      fpu1_req_fa,
  output logic [79:0]                      fpu1_req_fb,
  output logic [1:0]                       fpu1_req_bypa,
  output logic [1:0]                       fpu1_req_bypb,

  input  logic                             fpu_divsqrt_busy,
  input  logic                             fpu_wb0_stall,
  input  logic                             fpu_wb1_stall,
  input  logic                             fpu_fp0_int_pend,
  input  logic [3:0]                       fpu_fp1_int_pend,
  input  logic                             fp_wake0_v,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake0_fprd,
  input  logic                             fp_wake0m_v,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake0m_fprd,
  input  logic                             fp_wake_cc_v,
  input  logic [x86_k62_pkg::FPCC_BITS-1:0]fp_wake_cc_dst,
  input  logic                             fp_wake1_v,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake1_fprd,
  input  logic                             fp_wake1m_v,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake1m_fprd,
  input  logic                             fp_wake1d_v,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]fp_wake1d_fprd,
  input  logic                             fp_s1_will_wb0,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]fp_s1_fprd0,
  input  logic                             fp_s1_will_wb1,
  input  logic [x86_k62_pkg::FPRF_BITS-1:0]fp_s1_fprd1,
  input  x86_k62_pkg::fp_cdb_t             fp_wb0,
  input  x86_k62_pkg::fp_cdb_t             fp_wb1,
  input  x86_k62_pkg::fp_cdb_t             fp_int1,
  input  logic                             fp1_raw_v,
  input  logic [31:0]                      fp1_raw32,

  // Simple Port I/O (ROB head, sys_mode == 0 fast path)
  output logic                             io_rd,
  output logic                             io_wr,
  output logic [15:0]                      io_port,
  output logic [31:0]                      io_wdata,
  input  logic [31:0]                      io_rdata,

  // ROB-Head System / Protected-Mode / Exception / Interrupt Unit (`u_sys`) Interface
  output logic                             sys_req_valid,
  output x86_k62_pkg::sys_subop_t          sys_req_subop,
  output x86_k62_pkg::width_t              sys_req_width,
  output logic [3:0]                       sys_req_cc,
  output logic [2:0]                       sys_req_seg_id,
  output logic                             sys_req_addr16,
  output logic [31:0]                      sys_req_v1,
  output logic [31:0]                      sys_req_v2,
  output logic [31:0]                      sys_req_imm,
  output logic [31:0]                      sys_req_pc,
  output logic [31:0]                      sys_req_next_pc,
  output logic [4:0]                       sys_req_exc_vec,
  output logic [15:0]                      sys_req_exc_err,
  output logic                             sys_req_exc_has_err,
  output logic [31:0]                      sys_req_pf_cr2,
  // MMU Paging Interface (0-cycle bypass when pg_en == 0)
  input  logic                             pg_en,
  output logic [31:0]                      mmu_d_ld_vaddr,
  output logic                             mmu_d_ld_cross,
  input  logic                             mmu_d_ld_ok,
  input  logic [31:0]                      mmu_d_ld_paddr,
  input  logic [19:0]                      mmu_d_ld_pfn1,
  input  logic [19:0]                      mmu_d_ld_pfn_p1,
  output logic [31:0]                      mmu_d_st_vaddr,
  output logic                             mmu_d_st_cross,
  input  logic                             mmu_d_st_ok,
  input  logic [31:0]                      mmu_d_st_paddr,
  input  logic [19:0]                      mmu_d_st_pfn1,
  input  logic [19:0]                      mmu_d_st_pfn_p1,
  output logic                             mmu_spec_d_req,
  output logic [31:0]                      mmu_spec_d_vaddr,
  output logic                             mmu_spec_d_wr,
  input  logic                             mmu_spec_d_done,
  input  logic                             mmu_spec_d_hit,
  input  logic                             mmio_ext_block,
  output logic                             mmu_dw_req,
  output logic [31:0]                      mmu_dw_vaddr,
  output logic                             mmu_dw_is_wr,
  output logic                             mmu_dw_is_cross,
  input  logic                             mmu_dw_busy,
  input  logic                             mmu_dw_done,
  input  logic                             mmu_dw_fault,
  input  logic [31:0]                      mmu_dw_pf_cr2,
  input  logic [15:0]                      mmu_dw_pf_err,
  input  logic                             mmu_if_pf_pulse,
  input  logic [31:0]                      mmu_if_pf_cr2,
  input  logic [15:0]                      mmu_if_pf_err,
  input  logic [31:0]                      fe_pf_eip,
  input  logic                             fe_pf_straddle,
  output logic                             be_if_drained,
  output logic [x86_k62_pkg::ROB_BITS-1:0] mmio_rob_head,
  output logic                             mmio_rob_head_v,
  input  logic                             dev_ld_go,      // pulse: the device read of the instruction at the ROB head has left for the bus
  output logic                             rob_has_sys,     // an instruction for the system unit is in the ROB (one clock late)
  output logic [5:0]                       arch_spazo_cf,
  output logic [15:0]                      arch_fpcw,
  output logic [3:0]                       arch_fpcc,
  output logic [2:0]                       arch_fp_top,
  output logic [7:0]                       arch_fp_tag,    // the x87 registers that hold a value
  input  logic [2:0]                       sys_fp_ridx,
  output logic [79:0]                      arch_fp_rdata,
`ifdef SIMULATION
  output logic [79:0]                      arch_fp_rdata_c,
`endif
  output logic                             ret_insn_pulse,
  output logic                             sys_unit_hold_l1d,
  input  logic                             sys_unit_busy,
  input  logic                             sys_unit_done,
  input  logic                             sys_done_redirect,
  input  logic                             sys_done_rep_1x,     // ... to the same REP INS / OUTS again, one element at a time (only with done)
  input  logic [31:0]                      sys_done_eip,
  input  logic                             sys_done_inval_uc,
  input  logic                             sys_done_flush_bpu,
  input  logic                             sys_done_set_halt,
  input  logic                             sys_done_faulted,
  input  logic [31:0]                      sys_eflags_in,
  input  logic [63:0]                      sys_tsc_in,
  input  logic                             sys_int_shadow,
  input  logic                             sys_intr_ready,
  input  logic                             sys_tf,          // EFLAGS.TF
  input  logic                             sys_ss_ld,       // the instruction the system unit has just finished loaded SS
  input  logic [31:0]                      sys_io_in_data,
  input  logic                             sys_wb_gpr_we,
  input  logic [2:0]                       sys_wb_gpr_idx,
  input  logic [31:0]                      sys_wb_gpr_data,
  input  logic                             sys_wb_flg_we,
  input  logic                             sys_wb_cf_we,
  input  logic [5:0]                       sys_wb_flg_data,
  input  logic                             sys_wb_df_we,
  input  logic                             sys_wb_df_data,
  input  logic                             sys_wb_fpcw_we,
  input  logic [15:0]                      sys_wb_fpcw_data,
  input  logic                             sys_wb_fp_we,
  input  logic [2:0]                       sys_wb_fp_idx,
  input  logic [79:0]                      sys_wb_fp_data,
  input  logic                             sys_wb_fp_st_we,
  input  logic [2:0]                       sys_wb_fp_top,
  input  logic                             sys_wb_fp_tag_we,
  input  logic [7:0]                       sys_wb_fp_tag,
  input  logic [3:0]                       sys_wb_fp_cc,

  // Status, Architectural State & Performance Counters
  output logic                             halted,
  output logic [31:0]                      arch_regs [0:7],
  output logic [31:0]                      cnt_cycles,
  output logic [31:0]                      cnt_retired_insns,
  output logic [31:0]                      cnt_retired_uops,
  output logic [31:0]                      cnt_branches,
  output logic [31:0]                      cnt_mispredicts,
  output logic [31:0]                      cnt_fp_ops,
  // Trace / Debug Retire Ports (for Unicorn lockstep verification)
  output logic [2:0]                       dbg_ret_insn_v,
  output logic [31:0]                      dbg_ret_insn_pc [0:2],
  output logic [x86_k62_pkg::ROB_BITS:0]   dbg_rob_cnt,
  output logic [31:0]                      dbg_rob_head_pc,
  output logic [6:0]                       dbg_rob_head_op,
  output logic [31:0]                      dbg_last_ret_next_pc,
  output logic                             dbg_step_done,
  output logic                             pmu_flush_cyc,
  output logic [6:0]                       pmu_flush_vec
);
  import x86_k62_pkg::*;

  // Parameter-folded mode/debug wires (Vivado folds dead !sys_mode / init_we / dbg_step across keep_hierarchy!)
  wire init_gpr_en   = ENABLE_INIT_DBG ? init_gpr_en_in   : 1'b0;
  wire init_we       = ENABLE_INIT_DBG ? init_we_in       : 1'b0;
  wire dbg_step_mode = ENABLE_INIT_DBG ? dbg_step_mode_in : 1'b0;
  wire sys_mode      = SYS_MODE_CONST  ? SYS_MODE_VAL     : sys_mode_in;

  function automatic logic [4:0] dec_exc_code(input logic [1:0] c);
    case (c)
      2'd0:    return EXC_DE;
      2'd1:    return EXC_SS;
      2'd2:    return EXC_GP;
      default: return EXC_TLB_WALK;
    endcase
  endfunction

  // --------------------------------------------------------------------------
  // 1. Physical Register Files & Ready Bitvectors
  //    Int PRF: 5-Bank LVT RAM64M8 LUTRAM split into 3 locality clusters (<=7R each -> 100% RAM64M8!)
  //      Cluster A (7R): ex0(2R), ex1(2R), ex2(2R), exf0(1R)
  //      Cluster B (4R): exm_ld(2R), exm_st(2R)
  //      Cluster C (5R): arch_rf(3R), sys_q(2R)
  //    FP  PRF: 3-Bank LVT RAM64M8 LUTRAM
  // --------------------------------------------------------------------------
  (* ram_style = "distributed" *) logic [31:0] int_prf_a0 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_a1 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_a2 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_a3 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_a4 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_b0 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_b1 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_b2 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_b3 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_b4 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_c0 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_c1 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_c2 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_c3 [0:PRF_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] int_prf_c4 [0:PRF_SIZE-1];
  logic [2:0]  int_prf_lvt [0:PRF_SIZE-1]; // 0..4=bank, 5=reset arch value (r4=init_esp, else 0)
  logic [4:0]  flg_prf  [0:FLG_SIZE-1];    // SPAZO = {OF, SF, ZF, AF, PF}
  logic [CF_SIZE-1:0] cf_prf;              // Independent Carry Flag PRF (breaks INC/DEC chains!)
  (* ram_style = "distributed" *) logic [79:0] fp_prf_w0 [0:FPRF_SIZE-1]; // ld_fp_wb
  (* ram_style = "distributed" *) logic [79:0] fp_prf_w1 [0:FPRF_SIZE-1]; // fp_wb0
  (* ram_style = "distributed" *) logic [79:0] fp_prf_w2 [0:FPRF_SIZE-1]; // fp_wb1
  logic [1:0]  fp_prf_lvt [0:FPRF_SIZE-1];
  logic [3:0]  fpcc_prf [0:FPCC_SIZE-1];
  (* ram_style = "distributed" *) logic [15:0] fpcw_prf [0:FPCW_SIZE-1]; // renamed x87 FPCW (OoO FLDCW/FNSTCW!)
  logic                 fcw_we;                               // (its only write port)
  logic [FPCW_BITS-1:0] fcw_wa;
  logic [15:0]          fcw_wd;
  // Segment file, indexed like fpcw_prf: 0..29 renamed, 30 = CS, 31 = no segment. One write port (segment loads; registers changed by the
  // system unit are copied while nothing is in flight), one copy with the needed fields per reader.
  typedef struct packed {
    logic [31:0] base;
    logic [31:0] base_px;  // base + 16 (loads), base + 3 (stores)
    logic [15:0] hi_p1;    // base[31:16] + 1
    logic [31:0] lim;      // limit in bytes
    logic        bad;      // protected mode: this kind of access is not allowed
    logic        ed;       // protected mode: expand-down data segment
    logic        big;      // D/B: upper bound of an expand-down segment
  } segf_m_t;
  localparam logic [FPCW_BITS-1:0] CWP_CS   = 5'd30;
  localparam logic [FPCW_BITS-1:0] CWP_NONE = 5'd31;
  (* ram_style = "distributed" *) logic [$bits(segf_m_t)-1:0]   segf_ld [0:FPCW_SIZE-1];  // load AGU
  (* ram_style = "distributed" *) logic [$bits(segf_m_t)-1:0]   segf_st [0:FPCW_SIZE-1];  // store AGU
  (* ram_style = "distributed" *) logic [$bits(seg_desc_t)-1:0] segf_x2 [0:FPCW_SIZE-1];  // ALU2: old value of a segment load, MOV r, Sreg, base
  (* ram_style = "distributed" *) logic [$bits(seg_desc_t)-1:0] segf_ci [0:FPCW_SIZE-1];  // commit
  logic                 segw_v_q;
  logic [FPCW_BITS-1:0] segw_p_q;
  seg_desc_t            segw_d_q;
`ifdef SIMULATION
  logic [15:0] fpcw_reset /*verilator public_flat_rw*/ = 16'h037F;   // checkpoint runs start with the program's control word
`else
  localparam logic [15:0] fpcw_reset = 16'h037F;                     // ext80, nearest-even
`endif
  logic [31:0] init_regs_q [0:7];        // reset/injected initial architectural GPR values (LVT=5)

`ifdef SIMULATION
  initial begin
    for (int i = 0; i < PRF_SIZE; i++) begin
      int_prf_a0[i] = 32'd0; int_prf_a1[i] = 32'd0; int_prf_a2[i] = 32'd0; int_prf_a3[i] = 32'd0; int_prf_a4[i] = 32'd0;
      int_prf_b0[i] = 32'd0; int_prf_b1[i] = 32'd0; int_prf_b2[i] = 32'd0; int_prf_b3[i] = 32'd0; int_prf_b4[i] = 32'd0;
      int_prf_c0[i] = 32'd0; int_prf_c1[i] = 32'd0; int_prf_c2[i] = 32'd0; int_prf_c3[i] = 32'd0; int_prf_c4[i] = 32'd0;
    end
    for (int i = 0; i < FPRF_SIZE; i++) begin
      fp_prf_w0[i] = 80'd0; fp_prf_w1[i] = 80'd0; fp_prf_w2[i] = 80'd0;
    end
    for (int i = 0; i < FPCW_SIZE; i++) begin
      fpcw_prf[i] = 16'd0; segf_ld[i] = '0; segf_st[i] = '0; segf_x2[i] = '0; segf_ci[i] = '0;
    end
  end
`endif

  function automatic logic [31:0] rd_int_prf_a(input logic [PRF_BITS-1:0] p);
    case (int_prf_lvt[p])
      3'd0:    return int_prf_a0[p];
      3'd1:    return int_prf_a1[p];
      3'd2:    return int_prf_a2[p];
      3'd3:    return int_prf_a3[p];
      3'd4:    return int_prf_a4[p];
      default: return (p < PRF_BITS'(8)) ? init_regs_q[p[2:0]] : 32'd0;
    endcase
  endfunction

  function automatic logic [31:0] rd_int_prf_b(input logic [PRF_BITS-1:0] p);
    case (int_prf_lvt[p])
      3'd0:    return int_prf_b0[p];
      3'd1:    return int_prf_b1[p];
      3'd2:    return int_prf_b2[p];
      3'd3:    return int_prf_b3[p];
      3'd4:    return int_prf_b4[p];
      default: return (p < PRF_BITS'(8)) ? init_regs_q[p[2:0]] : 32'd0;
    endcase
  endfunction

  function automatic logic [31:0] rd_int_prf_c(input logic [PRF_BITS-1:0] p);
    case (int_prf_lvt[p])
      3'd0:    return int_prf_c0[p];
      3'd1:    return int_prf_c1[p];
      3'd2:    return int_prf_c2[p];
      3'd3:    return int_prf_c3[p];
      3'd4:    return int_prf_c4[p];
      default: return (p < PRF_BITS'(8)) ? init_regs_q[p[2:0]] : 32'd0;
    endcase
  endfunction

  function automatic logic [79:0] rd_fp_prf(input logic [FPRF_BITS-1:0] p);
    case (fp_prf_lvt[p])
      2'd1:    return fp_prf_w1[p];
      2'd2:    return fp_prf_w2[p];
      default: return fp_prf_w0[p];
    endcase
  endfunction

  // int_spec_ready: set 1 cycle early on ALU0/ALU1 IS/RR for 1-cyc back-to-back chains
  // int_ready:      set on actual writeback (used by ROB-head FU_SYS reads)
  logic [PRF_SIZE-1:0]  int_spec_ready, int_ready;
  logic [FLG_SIZE-1:0]  flg_spec_ready;
  logic [CF_SIZE-1:0]   cf_spec_ready;
  logic [FPRF_SIZE-1:0] fp_ready;
  logic [FPCC_SIZE-1:0] fpcc_ready;
  logic [FPCW_SIZE-1:0] fpcw_ready;

  // Architectural & Speculative Rename Tables
  logic [PRF_BITS-1:0]  int_rat      [0:ARCH_REGS-1];
  logic [31:0]          arch_rf      [0:7]; // Committed EAX..EDI shadow RF (0-delay outputs, -3K LUTs!)
  logic [FLG_BITS-1:0]  flg_rat;
  logic [CF_BITS-1:0]   cf_rat;
  logic [FPRF_BITS-1:0] fp_rat       [0:ARCH_FPREGS-1];
  logic [FPCC_BITS-1:0] fpcc_rat;
  logic [FPCW_BITS-1:0] fpcw_rat;
  logic [FPCW_BITS-1:0] seg_rat      [0:4];    // ES, SS, DS, FS, GS (CS is not renamed)
  logic [2:0]           fp_top;
  logic                 df_flag;

  function automatic logic [2:0] seg_slot(input logic [2:0] s);
    return (s == SEG_ES) ? 3'd0 : (s - 3'd1);
  endfunction
  function automatic logic [FPCW_BITS-1:0] seg_prn(input logic [2:0] s);
    case (s)
      SEG_ES:  return seg_rat[0];
      SEG_CS:  return CWP_CS;
      SEG_SS:  return seg_rat[1];
      SEG_DS:  return seg_rat[2];
      SEG_FS:  return seg_rat[3];
      SEG_GS:  return seg_rat[4];
      default: return CWP_NONE;
    endcase
  endfunction

  assign df_flag_out = df_flag;

  always_comb begin
    for (int r = 0; r < 8; r++)
      arch_regs[r] = arch_rf[r];
  end

  // Rings of free physical registers (free_ring.sv, the small one for the control words here), heads and tails
  // & C6: Pre-registered pure-FF *_cap_q counters (kills tail-head subtractors on dispatch->SQ path!)
  logic [PRF_BITS:0]    int_fl_head, int_fl_tail;
  logic [2:0]           ifl_cap_q;

  logic [FLG_BITS:0]    flg_fl_head, flg_fl_tail;
  logic [1:0]           ffl_cap_q;

  logic [CF_BITS:0]     cf_fl_head, cf_fl_tail;
  logic [1:0]           cffl_cap_q;

  logic [FPRF_BITS:0]   fp_fl_head, fp_fl_tail;
  logic [FPRF_BITS:0]   fp_fl_chead;      // the head for the commit map: all micro-ops that took a register up to here have retired
  logic [1:0]           fpfl_cap_q;

  logic [FPCC_BITS:0]   fpcc_fl_head, fpcc_fl_tail;
  logic [1:0]           fpccfl_cap_q;

  logic [FPCW_BITS-1:0] fpcw_fl [0:FPCW_SIZE-1];
  logic [FPCW_BITS:0]   fpcw_fl_head, fpcw_fl_tail;
  logic                 fpcwfl_cap_q;   // at most one allocation per cycle

  // --------------------------------------------------------------------------
  // 2. Branch / System Checkpoints (8 entries)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic                              valid;
    logic [ROB_BITS-1:0]               rob_idx;
    logic [ROB_BITS:0]                 rob_tail; // post-branch ROB tail
    logic [ARCH_REGS-1:0][PRF_BITS-1:0]  int_rat;
    logic [FLG_BITS-1:0]               flg_rat;
    logic [CF_BITS-1:0]                cf_rat;
    logic [ARCH_FPREGS-1:0][FPRF_BITS-1:0] fp_rat;
    logic [FPCC_BITS-1:0]              fpcc_rat;
    logic [FPCW_BITS-1:0]              fpcw_rat;
    logic [4:0][FPCW_BITS-1:0]         seg_rat;
    logic [2:0]                        fp_top;
    logic [7:0]                        mmxr;
    logic [PRF_BITS:0]                 int_fl_head;
    logic [FLG_BITS:0]                 flg_fl_head;
    logic [CF_BITS:0]                  cf_fl_head;
    logic [FPRF_BITS:0]                fp_fl_head;
    logic [FPCC_BITS:0]                fpcc_fl_head;
    logic [FPCW_BITS:0]                fpcw_fl_head;
    logic [LQ_PB-1:0]                  lq_tail;
    logic [SQ_BITS:0]                  sq_tail;
    logic [ROB_BITS:0]                 wf0_pos;  // waiting rooms of the FP queues: position behind the branch
    logic [ROB_BITS:0]                 wf1_pos;
  } ckpt_t;

  localparam int CKPT_W = $bits(ckpt_t);
  logic [CKPT_NUM-1:0]                  ckpt_valid;
  logic [ROB_BITS-1:0]                  ckpt_rob [0:CKPT_NUM-1];
  (* ram_style = "distributed" *) logic [CKPT_W-1:0] ckpt_mem [0:CKPT_NUM-1];
`ifdef SIMULATION
  initial begin
    for (int c = 0; c < CKPT_NUM; c++) ckpt_mem[c] = '0;
  end
`endif
  logic                 ckpt_free_found;
  logic [CKPT_BITS-1:0] ckpt_free_id;
  // Two trees over groups of four, the group bits kept. Written as a search from place to place, "is there one" came out of the synthesis as the end of a chain of 12 LUTs, and it goes
  // into lane_ok: 27 levels from ckpt_valid to the ready bits of the FP queues in the trial s34b (17 in s33, by luck).
  (* keep = "true" *) logic [3:0] ckpt_fr_g;
  logic [1:0]                     ckpt_fr_i [0:3];
  always_comb begin
    for (int g = 0; g < 4; g++) begin
      ckpt_fr_g[g] = !(&ckpt_valid[4*g +: 4]);
      ckpt_fr_i[g] = !ckpt_valid[4*g] ? 2'd0 : !ckpt_valid[4*g+1] ? 2'd1 : !ckpt_valid[4*g+2] ? 2'd2 : 2'd3;
    end
    ckpt_free_found = |ckpt_fr_g;
    ckpt_free_id    = ckpt_fr_g[0] ? {2'd0, ckpt_fr_i[0]} : ckpt_fr_g[1] ? {2'd1, ckpt_fr_i[1]} : ckpt_fr_g[2] ? {2'd2, ckpt_fr_i[2]} : ckpt_fr_g[3] ? {2'd3, ckpt_fr_i[3]} : 4'd0;
  end
`ifdef SIMULATION
  always @(posedge clk) if (!rst) begin
    logic f; logic [CKPT_BITS-1:0] i;
    f = 1'b0; i = '0;
    for (int c = 0; c < CKPT_NUM; c++) if (!f && !ckpt_valid[c]) begin f = 1'b1; i = CKPT_BITS'(c); end
    if ((f != ckpt_free_found) || (i != ckpt_free_id)) $fatal(1, "free checkpoint: %b %0d, not %b %0d", ckpt_free_found, ckpt_free_id, f, i);
  end
`endif

  // --------------------------------------------------------------------------
  // 3. Reorder Buffer (64 entries: 64-bit valid/done FFs + 4-bank 1R1W LUTRAM!)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic                 is_last_uop;
    logic                 is_fused;
    logic                 is_ld;
    logic                 is_st;
    logic                 is_branch;
    logic [BR_TAG_BITS-1:0] br_tag;
    logic                 has_ckpt;
    logic [CKPT_BITS-1:0] ckpt_id;
    logic                 is_sys;
    uop_op_t              op;
    width_t               width;
    logic [3:0]           arch_rd;
    logic [PRF_BITS-1:0]  prd;
    logic [PRF_BITS-1:0]  old_prd;
    logic                 prd_en;
    logic [FLG_BITS-1:0]  pflg_dst;
    logic [FLG_BITS-1:0]  old_pflg;
    logic                 writes_flags;
    logic [CF_BITS-1:0]   pcf_dst;
    logic [CF_BITS-1:0]   old_pcf;
    logic                 writes_cf;
    logic [FPRF_BITS-1:0] fprd;
    logic [FPRF_BITS-1:0] old_fprd;
    logic                 fprd_en;
    logic [3:0]           fp_dst_a;
    logic                 fp_alloc;       // ... a new one, not the one of another register (copy)
    logic                 fp_xchg;
    logic [2:0]           fp_xchg_si;
    logic [2:0]           fp_new_top;
    logic [2:0]           fp_tg;          // x87 tags: registers popped (0..2), 3 = MMX: all valid, 4 = EMMS: all empty, 5 = FFREE: fp_xchg_si
    logic [FPCC_BITS-1:0] fpcc_dst;
    logic [FPCC_BITS-1:0] old_fpcc;
    logic                 fp_writes_cc;
    logic [FPCW_BITS-1:0] pfpcw_dst;
    logic [FPCW_BITS-1:0] old_pfpcw;
    logic                 writes_fpcw;
    logic [PRF_BITS-1:0]  prs1;
    logic                 prs1_en;
    logic [PRF_BITS-1:0]  prs2;
    logic                 prs2_en;
    logic                 use_imm;
    logic [31:0]          imm;
    logic [2:0]           seg_id;
    logic                 addr16;
    logic [3:0]           cc;
    logic [31:0]          pc;
    logic [31:0]          next_pc;
  } rob_info_t;

  localparam int ROB_INFO_W = $bits(rob_info_t);
  logic [ROB_SIZE-1:0] rob_valid_v;
  logic [ROB_SIZE-1:0] rob_done_v;
  logic [ROB_SIZE-1:0] rob_last_v;// 1 -> final uop of x86 instruction (atomic multi-uop commit)
  logic [ROB_SIZE-1:0] rob_sys_v; // 1 -> FU_SYS uop (stops pre-sys atomic scan)
  logic [ROB_SIZE-1:0] rob_exc_v; // 1 -> precise exception captured for this uop
  logic [ROB_SIZE-1:0] rob_if_mod_v; // 1 -> non-flushing CLI/STI/POPF in ROB (serializes younger OoO PUSHFD!)
  logic [1:0]          rob_exc_code [0:ROB_SIZE-1]; // 0=DE, 1=SS, 2=GP, 3=TLB_WALK (saves 192 FFs + 64:1 mux!)
  (* ram_style = "distributed" *) logic [ROB_INFO_W-1:0] rob_b0 [0:(ROB_SIZE/4)-1];
  (* ram_style = "distributed" *) logic [ROB_INFO_W-1:0] rob_b1 [0:(ROB_SIZE/4)-1];
  (* ram_style = "distributed" *) logic [ROB_INFO_W-1:0] rob_b2 [0:(ROB_SIZE/4)-1];
  (* ram_style = "distributed" *) logic [ROB_INFO_W-1:0] rob_b3 [0:(ROB_SIZE/4)-1];
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < (ROB_SIZE/4); i++) begin
      rob_b0[i] = '0; rob_b1[i] = '0; rob_b2[i] = '0; rob_b3[i] = '0;
    end
  end
`endif
  logic [ROB_BITS:0] rob_head, rob_tail;
  logic              sys_wb_pending_q;
  // Replicated local rob_head copies (equivalent_register_removal=no lets phys_opt replicate!)
  (* equivalent_register_removal = "no" *) logic [ROB_BITS-1:0] rob_head_iq1_q;
  (* equivalent_register_removal = "no" *) logic [ROB_BITS-1:0] rob_head_iqm_q;
  wire  [ROB_BITS:0] rob_cnt  = rob_tail - rob_head;
`ifdef SIMULATION
  // An entry is valid exactly while it is between head and tail: the retirement relies on it
  always_ff @(posedge clk) if (!rst) for (int i = 0; i < ROB_SIZE; i++)
    if (rob_valid_v[i] != ({1'b0, ROB_BITS'(ROB_BITS'(i) - rob_head[ROB_BITS-1:0])} < rob_cnt)) $fatal(1, "ROB entry %0d: valid %b, head %0d, %0d entries", i, rob_valid_v[i], rob_head, rob_cnt);
`endif
  // C6 (v6.4): Pure-FF clamped ROB free count (0 subtractors on dispatch->SQ path!)
  logic [2:0]        rob_cap_q;

  // 4-bank 1R1W LUTRAM parallel read for rob_head + 0/1/2 (1 LUT6 mux, ZERO 64:1 mux!)
  wire [ROB_BITS-3:0] rh_hi    = rob_head[ROB_BITS-1:2];
  wire [ROB_BITS-3:0] rh_hi_p1 = rh_hi + 1'b1;
  wire [1:0]          rh_lo    = rob_head[1:0];
  wire [ROB_BITS-3:0] rb_ra0   = (2'd0 < rh_lo) ? rh_hi_p1 : rh_hi;
  wire [ROB_BITS-3:0] rb_ra1   = (2'd1 < rh_lo) ? rh_hi_p1 : rh_hi;
  wire [ROB_BITS-3:0] rb_ra2   = (2'd2 < rh_lo) ? rh_hi_p1 : rh_hi;
  rob_info_t          rb_rd    [0:3];
  assign rb_rd[0] = rob_info_t'(rob_b0[rb_ra0]);
  assign rb_rd[1] = rob_info_t'(rob_b1[rb_ra1]);
  assign rb_rd[2] = rob_info_t'(rob_b2[rb_ra2]);
  assign rb_rd[3] = rob_info_t'(rob_b3[rh_hi]);
  rob_info_t          ret_info [0:2];
  assign ret_info[0] = rb_rd[rh_lo];
  assign ret_info[1] = rb_rd[rh_lo + 2'd1];
  assign ret_info[2] = rb_rd[rh_lo + 2'd2];

  // --------------------------------------------------------------------------
  // 4. Split Out-of-Order Issue Queues (7 queues: ALU0, ALU1, ALU2, LD, ST, FP0, FP1)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic     valid;
    ren_uop_t u;
    logic     rdy1;
    logic     rdy2;
    logic     rdy_flg;
    logic     rdy_cf;
    logic     rdy_cw;  // used on IQ_ALU2 for OoO FNSTCW
    logic     spec1;   // gen-1 tag: woken speculatively by S0 load (cancel on ld_s1_cancel!)
    logic     spec2;
    logic     g2_1;    // gen-2 tag: woken by gen-1 spec ALU (cancel on pure-FF ld_s2_cancel_q!)
    logic     g2_2;
    logic     g2_flg;
    logic     g2_cf;
    logic [1:0] ln;    // dispatch lane it came from: the payload bank
    logic     nw;      // dispatched in the last cycle: late_*[ln] applies
    logic     is_div;
    logic     div_light; // IQ_ALU1: DIV_PREP / DIV_R do not need a free divider
    logic     div_prep;  // IQ_ALU1: DIV_PREP does not occupy it either
  } iq_int_t;

  typedef struct packed {
    logic     valid;
    ren_uop_t u;
    logic     rdy_fa;
    logic     rdy_fb;
    logic     spec_fa; // woken in the last clock by a load that had not delivered yet: only right with ld_fpw_ok
    logic     spec_fb;
    logic     rdy_cc;
    logic     rdy_int;
    logic     spec_int;
    logic     g2_int;
    logic     rdy_cw;  // renamed FPCW readiness (replaces serializing wait_fldcw!)
    logic [1:0] ln;    // dispatch lane it came from, 3 = waiting room: the payload bank
    logic     nw;      // came in the last cycle: lf*_*[ln] applies
    logic     is_ds;
    logic     is_pks;  // IQ_FP1: PACK whose result goes into the store queue
  } iq_fp_t;

  iq_int_t iq_alu0 [0:IQ_ALU0_SZ-1];
  iq_int_t iq_alu1 [0:IQ_ALU1_SZ-1];
  iq_int_t iq_alu2 [0:IQ_ALU2_SZ-1];
  iq_int_t iq_ld   [0:7];
  iq_int_t iq_st   [0:7];
  iq_fp_t  iq_fp0  [0:IQ_FP_SZ-1];
  iq_fp_t  iq_fp1  [0:IQ_FP_SZ-1];

  // --------------------------------------------------------------------------
  // 5. Execution Pipeline Registers (IS/RR -> EX/WB) & Registered EX Bypass
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic        valid;
    ren_uop_t    u;
    logic [31:0] v1;
    logic [31:0] v2;
    logic [4:0]  vflg;
    logic        vcf;
    logic [2:0]  byp1; // pre-decoded in IS/RR: 0=RF, 1=wb0, 2=wb1, 3=wb2, 4=ld_int_wb
    logic [2:0]  byp2;
    logic [1:0]  bypf; // 0=RF, 1=wb0, 2=wb1, 3=wb2 (SPAZO)
    logic [1:0]  bypc; // 0=RF, 1=wb0, 2=wb1, 3=wb2 (CF)
  } ex_int_t;

  typedef struct packed {
    logic        valid;
    ren_uop_t    u;
    logic [79:0] fa;
    logic [79:0] fb;
    logic [1:0]  bypa; // pre-decoded in IS/RR: 0=RF/rr_fp, 1=fp_wb0, 2=fp_wb1
    logic [1:0]  bypb;
    logic [3:0]  fpcc;
    logic [31:0] vint;
    logic [2:0]  byp_int;
  } ex_fp_t;

  // Auxiliary slow-path WB FIFO (merges muldiv, fp int writes, and sys_wb into 1 FF port!)
  typedef struct packed {
    logic                 valid;
    logic                 is_sys;
    logic                 set_rob_done;
    logic [ROB_BITS-1:0]  rob_idx;
    logic [PRF_BITS-1:0]  prd;
    logic                 prd_en;
    logic [31:0]          data;
    logic [FLG_BITS-1:0]  pflg_dst;
    logic                 writes_flags;
    logic [CF_BITS-1:0]   pcf_dst;
    logic                 writes_cf;
    logic [5:0]           flags;
  } aux_wb_t;

  // 1-cycle pipelined ROB retirement packet (decouples rob_head -> int_fl free list!)
  typedef struct packed {
    logic                 valid;
    logic                 is_last_uop;
    logic                 is_fused;
    logic                 prd_en;
    logic [3:0]           arch_rd;
    logic [PRF_BITS-1:0]  prd;
    logic [PRF_BITS-1:0]  old_prd;
    logic                 writes_flags;
    logic [FLG_BITS-1:0]  pflg_dst;
    logic [FLG_BITS-1:0]  old_pflg;
    logic                 writes_cf;
    logic [CF_BITS-1:0]   pcf_dst;
    logic [CF_BITS-1:0]   old_pcf;
    logic                 fprd_en;
    logic [FPRF_BITS-1:0] fprd;
    logic [FPRF_BITS-1:0] old_fprd;
    logic [3:0]           fp_dst_a;
    logic                 fp_alloc;       // ... a new one, not the one of another register (copy)
    logic                 fp_xchg;
    logic [2:0]           fp_xchg_si;
    logic [2:0]           fp_new_top;
    logic [2:0]           fp_tg;          // x87 tags: registers popped (0..2), 3 = MMX: all valid, 4 = EMMS: all empty, 5 = FFREE: fp_xchg_si
    logic                 fp_writes_cc;
    logic [FPCC_BITS-1:0] fpcc_dst;
    logic [FPCC_BITS-1:0] old_fpcc;
    logic                 writes_fpcw;     // control register: FPCW, or (is_seg) segment register seg_id
    logic                 is_seg;
    logic [2:0]           seg_id;
    logic [FPCW_BITS-1:0] pfpcw_dst;
    logic [FPCW_BITS-1:0] old_pfpcw;
    logic                 has_ckpt;
    logic [CKPT_BITS-1:0] ckpt_id;
    logic                 is_branch;
    logic [BR_TAG_BITS-1:0] br_tag;
  } ret_pkt_t;

  ex_int_t ex0_q;    // Port 0: ALU0 + Branch
  ex_int_t ex1_q;    // Port 1: ALU1 + MulDiv
  ex_int_t ex2_q;    // Port 4: ALU2 (3rd parallel 1-cycle Integer ALU + OoO FLDCW/FNSTCW/Sreg/PUSHF/RDTSC!)
  logic [15:0] ex2_vfpcw_q; // 16-bit FPCW read on IS/RR2 for UOP_FP_FNSTCW
  logic [31:0] tsc_hi_snap_q; // atomic upper-32b TSC snapshot latched by RDTSC lo uop (cc=3 -> cc=4)
  ex_int_t exm_ld_q; // Port 2A: Load AGU
  ex_int_t exm_st_q; // Port 2B: Store AGU + Data
  logic [31:0] exm_ld_imm_p16_q;   // pre-added imm(+sbase) + 16 at IS/RR -> parallel agu_ld_addr_hi_p1!
  logic [31:0] exm_st_imm_p3_q;    // pre-added imm(+sbase) + 3  at IS/RR -> parallel agu_st_addr_px!
  logic [31:0] exm_ld_sbase_q;     // segment base for addr16 post-wrap addition
  logic [15:0] exm_ld_sbase_hi_p1_q;
  logic [31:0] exm_ld_sbase_p16_q;
  logic [31:0] exm_st_sbase_q;
  logic [15:0] exm_st_sbase_hi_p1_q;
  logic [31:0] exm_st_sbase_p3_q;
  // 1-cycle pipeline FFs for rare AGU fault / TLB-miss ROB completion (kills 29-level rob_done_v path!)
  logic                agu_ld_exc_v_q, agu_ld_exc_tlb_q, agu_ld_exc_cross_q;
  logic [ROB_BITS-1:0] agu_ld_exc_rob_q;
  logic [1:0]          agu_ld_exc_code_q;
  logic [31:0]         agu_ld_exc_va_q;
  logic                agu_st_exc_v_q, agu_st_exc_is_exc_q, agu_st_exc_tlb_q, agu_st_exc_cross_q;
  logic [ROB_BITS-1:0] agu_st_exc_rob_q;
  logic [1:0]          agu_st_exc_code_q;
  logic [31:0]         agu_st_exc_va_q;
  // v6.3: Non-Flushing 1-Entry Speculative D-TLB S-TLB Refill & Replay Buffer
  // v6.4: Collision-Free Dual-Pipe Speculative L2 S-TLB -> L1 D-TLB Refill Controller
  // Handles simultaneous LD+ST misses (spec_ld_q + spec_st_q) with 100% pure-FF replay_ld/st_go
  // while pure-FF spec_any_active pauses IQ_LD/IQ_ST -> kills 60-75% of avoidable mmu flushes
  // with ZERO u_mmu->exm_ld/st_q timing feedback!
  logic        spec_ld_v_q, spec_ld_rdy_q, spec_ld_miss_q;
  logic        spec_st_v_q, spec_st_rdy_q, spec_st_miss_q;
  logic        spec_mmu_busy_q, spec_mmu_killed_q;
  logic        spec_mmu_src_q; // 0=spec_ld, 1=spec_st
  logic        mmu_spec_d_req_q, mmu_spec_d_wr_q;
  logic [31:0] mmu_spec_d_va_q;
  ex_int_t     spec_ld_q, spec_st_q;
  logic [31:0] spec_ld_va_q, spec_ld_imm_px_q, spec_ld_sbase_q, spec_ld_sbase_px_q;
  logic [15:0] spec_ld_sbase_hi_p1_q;
  logic [3:0]  spec_ld_len_m1_q;
  logic [31:0] spec_st_va_q, spec_st_imm_px_q, spec_st_sbase_q, spec_st_sbase_px_q;
  logic [15:0] spec_st_sbase_hi_p1_q;
  logic [3:0]  spec_st_len_m1_q;
  logic        exm_ld_from_spec_q, exm_st_from_spec_q;
  // Second parking slot for loads: when a load misses the D-TLB, one more load may already be in the AGU behind it, very
  // often to the same page (list walks, structure copies). It waits here instead of flushing at the ROB head.
  logic        spec_ld2_v_q;
  ex_int_t     spec_ld2_q;
  logic [31:0] spec_ld2_va_q, spec_ld2_imm_px_q, spec_ld2_sbase_q, spec_ld2_sbase_px_q;
  logic [15:0] spec_ld2_sbase_hi_p1_q;
  logic [3:0]  spec_ld2_len_m1_q;
  wire         spec_ld2_same_pg = (spec_ld2_va_q[31:12] == spec_ld_va_q[31:12]);
  wire         spec_any_active = spec_ld_v_q || spec_ld2_v_q || spec_st_v_q || spec_mmu_busy_q;
  assign mmu_spec_d_req   = mmu_spec_d_req_q;
  assign mmu_spec_d_vaddr = mmu_spec_d_va_q;
  assign mmu_spec_d_wr    = mmu_spec_d_wr_q;
  // Segment load pipe: ALU2 EX (selector from the bypass network) -> sl1 (descriptor cache lookup and checks) -> sl2 / segw (segment file
  // write, wake-up, ROB). A load that cannot be done here (not cached, any fault) sets rob_sys_v: the complete instruction then
  // runs in the system unit at the ROB head and everything younger is flushed. The same happens if a store hits a cached descriptor while
  // segment loads are in flight (seg_stale_q).
  seg_desc_t            ex2_segr_q;                 // segment file read port of ALU2
  logic                 sl1_v_q, sl1_ss_q, sl2_v_q, sl2_ok_q;
  logic [ROB_BITS-1:0]  sl1_rob_q, sl2_rob_q;
  logic [FPCW_BITS-1:0] sl1_dst_q;
  logic [15:0]          sl1_sel_q;
  seg_desc_t            sl1_old_q;
  logic                 seg_stale_q, cwp_idle_q;
  logic                 seg_none_q;                 // entry "no segment" not written yet (reset)
  // The stack segment decides how PUSH / POP / CALL / RET are decoded (SS.B). Behind a load of SS the retirement stops for a cycle; if B has
  // changed, everything younger is flushed and fetched again.
  logic                 ss_seen_q, ss_hold_q, ssb_pend_q, ssb_rdy_q;   // ssb_rdy_q: uc_ctx needs the new SS.B two cycles before ctx_switch
  logic                 ret_ss_seen_c, ret_ss_end_c;
  wire   ssb_chg = seg_ci_valid && (seg_ci_idx == SEG_SS) && (seg_ci_desc.flags[7] != seg_desc[SEG_SS].flags[7]);
  wire   ss_block = ss_hold_q || ssb_pend_q;
  assign sl_sel   = sl1_sel_q;
  assign sl_is_ss = sl1_ss_q;
  wire   sl1_rm   = !cr0_pe || vm_mode;             // real / V86 mode: base = selector * 16, limit and flags stay
  // Copy of registers changed by the system unit; dispatch waits until it is done (seg_sync_busy)
  wire   seg_sync_busy = (|seg_dirty) || seg_none_q;
  logic [5:0]           sync_sel_c;
  logic [FPCW_BITS-1:0] sync_prn_c;
  seg_desc_t            sync_d_c;
  always_comb begin
    sync_sel_c = seg_dirty & (~seg_dirty + 6'd1);
    sync_prn_c = CWP_NONE;
    sync_d_c   = '0;
    for (int s = 0; s < 6; s++)
      if (sync_sel_c[s]) begin
        sync_prn_c = (3'(s) == SEG_CS) ? CWP_CS : aret_seg_rat[seg_slot(3'(s))];
        sync_d_c   = seg_desc[s];
      end
  end
  assign seg_sync_ack = sl1_v_q ? 6'd0 : sync_sel_c;

  // Pre-decoded IS/RR -> EX segment limit protection metadata (0 LUTs added to agu_*_addr!)
  logic [31:0] exm_ld_raw_imm_q, exm_ld_seg_lim_q, exm_ld_seg_max_q;
  logic [3:0]  exm_ld_len_m1_q;
  logic        exm_ld_seg_chk_q, exm_ld_seg_sflt_q, exm_ld_seg_ed_q, exm_ld_is_ss_q;
  logic [31:0] exm_st_raw_imm_q, exm_st_seg_lim_q, exm_st_seg_max_q;
  logic [3:0]  exm_st_len_m1_q;
  logic        exm_st_seg_chk_q, exm_st_seg_sflt_q, exm_st_seg_ed_q, exm_st_is_ss_q;
  ex_fp_t  exf0_q;   // Port 3A: x87 FPU Pipe 0 (ADD/SUB/MISC/CMP/FNSTSW)
  ex_fp_t  exf1_q;   // Port 3B: x87 FPU Pipe 1 (MUL/DIV/SQRT/PACK)
  logic [3:0] exf0_fpcw_q, exf1_fpcw_q; // per-uop {rc[1:0], pc[1:0]} from renamed fpcw_prf!

  // Registered WB stage flops for ALU0, ALU1, ALU2 (PRF writes happen in WB stage -> 2-LUT write!)
  cdb_t     wb0_q, wb1_q, wb2_q;
  // Dedicated low-fanout EX->EX bypass shadow copies (phys_opt can freely optimize & replicate!)
  (* equivalent_register_removal = "no" *) logic [31:0] wb0_byp_data_q, wb1_byp_data_q, wb2_byp_data_q;
  (* equivalent_register_removal = "no" *) logic [4:0]  wb0_byp_flg_q,  wb1_byp_flg_q,  wb2_byp_flg_q;
  (* equivalent_register_removal = "no" *) logic        wb0_byp_cf_q,   wb1_byp_cf_q,   wb2_byp_cf_q;
  // Combinational writebacks from EX stage (latch ONLY into wb0_q/wb1_q/wb2_q!)
  cdb_t     wb0_c, wb1_c, wb2_c;
  // Slow-path auxiliary WB queue (v6.4 C8: shrunk 16->8 entries -> halves mux + 5-way write crossbar!)
  // The queue for them: three results can arrive in one clock, so there is one RAM for each source; the entry remembers its source
  typedef struct packed {
    logic                 valid;
    logic                 is_sys;
    logic [1:0]           src;             // 0 = multiplier / divider, 1 = FP pipe 0, 2 = system operations
    logic [ROB_BITS-1:0]  rob_idx;
  } aux_ent_t;
  typedef struct packed {
    logic [PRF_BITS-1:0]  prd;
    logic                 prd_en;
    logic [31:0]          data;
    logic [FLG_BITS-1:0]  pflg_dst;
    logic                 writes_flags;
    logic [CF_BITS-1:0]   pcf_dst;
    logic                 writes_cf;
    logic [5:0]           flags;
  } aux_pl_t;
  localparam int AUX_PLW = $bits(aux_pl_t);
  aux_ent_t   aux_e [0:7];
  (* ram_style = "distributed" *) logic [AUX_PLW-1:0]     aux_md  [0:7];
  (* ram_style = "distributed" *) logic [PRF_BITS+31:0]   aux_fp  [0:7];
  (* ram_style = "distributed" *) logic [AUX_PLW-1:0]     aux_sys [0:7];
`ifdef SIMULATION
  initial for (int i = 0; i < 8; i++) begin aux_md[i] = '0; aux_fp[i] = '0; aux_sys[i] = '0; end
`endif
  logic [2:0] aux_head, aux_tail;
  logic [3:0] aux_cnt;
  logic       aux_hi_q;
  // Forward declarations for flush control (zero Vivado Synth 8-6901 declaration-order warnings!)
  logic                 do_flush;
  logic [ROB_BITS-1:0]  flush_br_rob;
  logic [CKPT_BITS-1:0] flush_ckpt_id;
  logic [31:0]          flush_target;
  flush_rng_t           flush_rng;

  // Suppress combinational bypass on rare do_flush or sys_wb Bank-4 collision (pushed into aux_q!)
  wire sys_wb_any   = sys_wb_gpr_we || sys_wb_flg_we || sys_wb_cf_we;
  wire muldiv_byp_v = (aux_cnt == 4'd0) && !do_flush && !sys_wb_any && muldiv_wb.valid;
  wire fp0_byp_v    = (aux_cnt == 4'd0) && !do_flush && !sys_wb_any && !muldiv_wb.valid && fp_wb0.valid && fp_wb0.prd_en;
  // Integer results of FP pipe 1 (MOVD r32, mm) have their own FIFO and output register. fp1_int_stall_q throttles the issue with the exact number of results
  // on the way, so it cannot overflow. (They used to share aux_q: a burst together with FNSTSW/FCOMI/IMUL results could overflow it and lose a write.)
  // Lowest priority on the write port. (What the FPU stores goes straight into the store queue.)
  typedef struct packed {
    logic [ROB_BITS-1:0] rob_idx;
    logic [PRF_BITS-1:0] prd;
    logic [31:0]         data;
  } fpi_t;
  localparam int unsigned FPI_W = $bits(fpi_t);
  (* ram_style = "distributed" *) logic [FPI_W-1:0] fpi_mem [0:7];
`ifdef SIMULATION
  initial for (int i = 0; i < 8; i++) fpi_mem[i] = '0;
`endif
  logic [7:0]          fpi_val;                // entry not flushed
  logic [ROB_BITS-1:0] fpi_rob [0:7];
  logic [2:0]          fpi_head, fpi_tail;
  logic [3:0]          fpi_cnt;
  logic                fpo_v_q;                // output register: result that is written next
  fpi_t                fpo_q;
  logic                fp0_int_stall_q, fp1_int_stall_q;
  wire  fpi_t          fpi_in      = '{rob_idx: fp_int1.rob_idx, prd: fp_int1.prd, data: fp_int1.idata};
  logic                movd_fast_q;
  wire                 fpi_arr     = fp_int1.valid && !movd_fast_q;
  wire                 fpi_ok      = !(do_flush && rob_fl(flush_rng, fp_int1.rob_idx));
  wire                 fpo_go      = fpo_v_q && (aux_cnt == 4'd0) && !muldiv_wb.valid && !(fp_wb0.valid && fp_wb0.prd_en) && !sys_wb_any && !do_flush;
  wire                 fpo_free    = !fpo_v_q || fpo_go;
  wire                 fpi_pop     = fpo_free && (fpi_cnt != 4'd0);
  wire                 fpi_push    = fpi_arr && !(fpo_free && (fpi_cnt == 4'd0));
  wire                 aux_idle    = (aux_cnt == 4'd0) && (fpi_cnt == 4'd0) && !fpo_v_q;
  // MOVD r32, mm: the number is an operand of the first stage of pipe 1, so it goes straight into the output register if that is free and nothing older is on its
  // way: one clock less. The FPU delivers it a clock later like every other result; then nobody looks at it
  wire                 movd_fast   = fp1_raw_v && fpo_free && (fpi_cnt == 4'd0) && !fpi_arr;
  aux_wb_t wb_aux_q;
  always_comb begin
    aux_pl_t p;
    p = '0;
    if (aux_cnt != 4'd0) begin
      p = (aux_e[aux_head].src == 2'd0) ? aux_pl_t'(aux_md[aux_head]) : aux_pl_t'(aux_sys[aux_head]);
      if (aux_e[aux_head].src == 2'd1) begin
        p              = '0;
        {p.prd, p.data} = aux_fp[aux_head];
        p.prd_en       = 1'b1;
      end
      wb_aux_q = '{
        valid: aux_e[aux_head].valid, is_sys: aux_e[aux_head].is_sys, set_rob_done: 1'b1,
        rob_idx: aux_e[aux_head].rob_idx, prd: p.prd, prd_en: p.prd_en, data: p.data,
        pflg_dst: p.pflg_dst, writes_flags: p.writes_flags, pcf_dst: p.pcf_dst, writes_cf: p.writes_cf, flags: p.flags
      };
    end else if (muldiv_wb.valid) begin
      wb_aux_q = '{
        valid: 1'b1, is_sys: 1'b0, set_rob_done: 1'b1,
        rob_idx: muldiv_wb.rob_idx, prd: muldiv_wb.prd, prd_en: muldiv_wb.prd_en,
        data: muldiv_wb.data, pflg_dst: muldiv_wb.pflg_dst,
        writes_flags: muldiv_wb.writes_flags,
        pcf_dst: muldiv_wb.pcf_dst, writes_cf: muldiv_wb.writes_cf,
        flags: muldiv_wb.flags
      };
    end else if (fp_wb0.valid && fp_wb0.prd_en) begin
      wb_aux_q = '{
        valid: 1'b1, is_sys: 1'b0, set_rob_done: 1'b1,
        rob_idx: fp_wb0.rob_idx, prd: fp_wb0.prd, prd_en: 1'b1,
        data: fp_wb0.idata, pflg_dst: '0, writes_flags: 1'b0,
        pcf_dst: '0, writes_cf: 1'b0, flags: 6'd0
      };
    end else if (fpo_v_q) begin
      wb_aux_q = '{
        valid: 1'b1, is_sys: 1'b0, set_rob_done: 1'b1,
        rob_idx: fpo_q.rob_idx, prd: fpo_q.prd, prd_en: 1'b1,
        data: fpo_q.data, pflg_dst: '0, writes_flags: 1'b0,
        pcf_dst: '0, writes_cf: 1'b0, flags: 6'd0
      };
    end else begin
      wb_aux_q = '0;
    end
  end
  // 1-cycle pipelined ROB retire queue + Architectural Commit RAT (for exact SMC/exception flush!)
  ret_pkt_t             ret_q [0:2];
  logic [PRF_BITS-1:0]  aret_int_rat  [0:ARCH_REGS-1];
  logic [FLG_BITS-1:0]  aret_flg_rat;
  logic [CF_BITS-1:0]   aret_cf_rat;
  logic [FPRF_BITS-1:0] aret_fp_rat   [0:ARCH_FPREGS-1];
  logic [FPCC_BITS-1:0] aret_fpcc_rat;
  logic [FPCW_BITS-1:0] aret_fpcw_rat;
  logic [FPCW_BITS-1:0] aret_seg_rat  [0:4];
  logic [2:0]           aret_fp_top;
  logic [7:0]           aret_fp_tag;
  logic [31:0]          last_ret_next_pc_q;

  // The next free registers, and what comes back at retirement (stage D2)
  logic [PRF_BITS-1:0]  int_fl_win  [0:2];
  logic [FLG_BITS-1:0]  flg_fl_win  [0:2];
  logic [CF_BITS-1:0]   cf_fl_win   [0:2];
  logic [FPRF_BITS-1:0] fp_fl_win   [0:2];
  logic [FPCC_BITS-1:0] fpcc_fl_win [0:2];
  logic [4:0]           fl_busy;
  logic [PRF_BITS-1:0]  int_fl_wd   [0:2];
  logic [FLG_BITS-1:0]  flg_fl_wd   [0:2];
  logic [CF_BITS-1:0]   cf_fl_wd    [0:2];
  logic [FPRF_BITS-1:0] fp_fl_wd    [0:2];
  logic [FPCC_BITS-1:0] fpcc_fl_wd  [0:2];
  logic [2:0]           int_fl_we, flg_fl_we, cf_fl_we, fp_fl_we, fpcc_fl_we;
  // FP registers that the commit map gets: from the retiring micro-ops, and in lane 0 from the system unit (FRSTOR, FBLD, a copy it has to do; no micro-op retires then).
  // A register may stand for two, so the system unit does not write into it but takes a new one like everybody else. All that is younger than its instruction will be
  // flushed: when it starts, the head of the ring goes back to where the retired micro-ops have left it, and the next free register is fp_sys_p_q. Perhaps a younger
  // micro-op has it as its destination and is still in an FP pipe or in the load queue (when a load misses just as the system unit starts, others may hit under this miss): until the flush no
  // result but that of the system unit gets into the registers
  logic                 sys_fpw_q;       // the system unit works on an operation that writes FP registers (up to the flush behind it)
  logic [FPRF_BITS-1:0] fp_sys_p_q;
  logic                 sys_fv_q;
  logic [2:0]           ret_fv;
  logic [2:0]           fpr_v;
  logic [FPRF_BITS-1:0] fpr_p [0:2];
  logic [FPRF_BITS-1:0] ret_fold [0:2];
  logic [FPRF_BITS-1:0] aret_fp_r [0:7];
  always_comb begin
    for (int k = 0; k < 3; k++) begin
      ret_fv[k]   = (ret_q[k].valid && ret_q[k].fprd_en) || ((k == 0) && sys_fv_q);
      ret_fold[k] = ret_q[k].old_fprd;
    end
    for (int r = 0; r < 8; r++) aret_fp_r[r] = aret_fp_rat[r];
  end
  always_ff @(posedge clk) fp_sys_p_q <= fp_fl_win[0];
`ifdef SIMULATION
  logic [2:0] fpr_c;
`endif
  fp_release #(.B(FPRF_BITS)) u_fp_rel (.clk(clk), .rst(rst), .map(aret_fp_r), .v(ret_fv), .old(ret_fold),
`ifdef SIMULATION
    .fr_c(fpr_c),
`endif
    .fr_v(fpr_v), .fr_p(fpr_p));
`ifdef SIMULATION
  logic [79:0] sim_sfp_d [0:7];             // what the system unit has written
  logic [7:0]  sim_sfp_v;
  // Every register is in the ring, taken by a micro-op that has not retired, or named by the commit map
  always_ff @(posedge clk) if (!rst && !(|fl_busy)) begin
    int n, w;
    n = 0;
    w = $countones(fpr_v) + $countones(fpr_c);           // on the way back
    for (int r = 0; r < ARCH_FPREGS; r++) begin
      logic first;
      first = 1'b1;
      for (int q = 0; q < r; q++) if (aret_fp_rat[q] == aret_fp_rat[r]) first = 1'b0;
      if (first) n = n + 1;
      for (int k = 0; k < 3; k++) if (fpr_v[k] && (aret_fp_rat[r] == fpr_p[k])) $fatal(1, "FP register %0d comes free, but R%0d stands in it", fpr_p[k], r);
      if ((r < 8) && (aret_fp_rat[r] == aret_fp_rat[8])) $fatal(1, "FP temporary register and R%0d in one register", r);
    end
    if (int'((FPRF_BITS+1)'(fp_fl_tail - fp_fl_chead)) + w != FPRF_SIZE - n)
      $fatal(1, "FP registers: %0d free for the commit map, %0d on the way back, %0d in use", (FPRF_BITS+1)'(fp_fl_tail - fp_fl_chead), w, n);
    if (do_flush && smc_flush_q && (|ret_fv)) $fatal(1, "a flush of everything while the commit map changes");
    if (sys_wb_fp_we && ((ret_cnt != 2'd0) || (|ret_fv))) $fatal(1, "the system unit writes an FP register while the commit map changes");
    if (sys_wb_fp_we && (!sys_fpw_q || (fp_fl_head != fp_fl_chead) || (fp_sys_p_q != fp_fl_win[0]))) $fatal(1, "the system unit has no FP register to write into");
    if (rst || do_flush) sim_sfp_v <= 8'd0;
    else if (sys_wb_fp_we) begin
      sim_sfp_v[sys_wb_fp_idx] <= 1'b1;
      sim_sfp_d[sys_wb_fp_idx] <= sys_wb_fp_data;
    end
    for (int r = 0; r < 8; r++)
      if (do_flush && sim_sfp_v[r] && (rd_fp_prf(aret_fp_rat[r]) != sim_sfp_d[r])) $fatal(1, "R%0d: the system unit has written %h, the register holds %h", r, sim_sfp_d[r], rd_fp_prf(aret_fp_rat[r]));
    // What an MMX instruction has written has ones in the upper bits, and so has every copy of it
    for (int k = 0; k < 3; k++)
      if (ret_fv[k] && ret_q[k].valid && (ret_q[k].fp_tg == 3'd3) && (rd_fp_prf(ret_q[k].fprd) >> 64 != 80'hFFFF))
        $fatal(1, "MMX register %0d holds %h", ret_q[k].fp_dst_a, rd_fp_prf(ret_q[k].fprd));
  end
`endif

  always_comb begin
    for (int k = 0; k < 3; k++) begin
      int_fl_we[k]  = ret_q[k].valid && ret_q[k].prd_en;
      int_fl_wd[k]  = ret_q[k].old_prd;
      flg_fl_we[k]  = ret_q[k].valid && ret_q[k].writes_flags;
      cf_fl_we[k]   = ret_q[k].valid && ret_q[k].writes_cf;
      fp_fl_we[k]   = fpr_v[k];
      fpcc_fl_we[k] = ret_q[k].valid && ret_q[k].fp_writes_cc;
      flg_fl_wd[k]  = ret_q[k].old_pflg;
      cf_fl_wd[k]   = ret_q[k].old_pcf;
      fp_fl_wd[k]   = fpr_p[k];
      fpcc_fl_wd[k] = ret_q[k].old_fpcc;
    end
  end
  free_ring #(.BITS(PRF_BITS))                 u_int_fl  (.clk(clk), .rst(rst), .busy(fl_busy[0]), .head(int_fl_head[PRF_BITS-1:0]),   .rd(int_fl_win),  .tail(int_fl_tail[PRF_BITS-1:0]),   .we(int_fl_we),  .wd(int_fl_wd));
  free_ring #(.BITS(FLG_BITS))                 u_flg_fl  (.clk(clk), .rst(rst), .busy(fl_busy[1]), .head(flg_fl_head[FLG_BITS-1:0]),   .rd(flg_fl_win),  .tail(flg_fl_tail[FLG_BITS-1:0]),   .we(flg_fl_we),  .wd(flg_fl_wd));
  free_ring #(.BITS(CF_BITS))                  u_cf_fl   (.clk(clk), .rst(rst), .busy(fl_busy[2]), .head(cf_fl_head[CF_BITS-1:0]),     .rd(cf_fl_win),   .tail(cf_fl_tail[CF_BITS-1:0]),     .we(cf_fl_we),   .wd(cf_fl_wd));
  free_ring #(.BITS(FPRF_BITS))                u_fp_fl   (.clk(clk), .rst(rst), .busy(fl_busy[3]), .head(fp_fl_head[FPRF_BITS-1:0]),   .rd(fp_fl_win),   .tail(fp_fl_tail[FPRF_BITS-1:0]),   .we(fp_fl_we),   .wd(fp_fl_wd));
  free_ring #(.BITS(FPCC_BITS))                u_fpcc_fl (.clk(clk), .rst(rst), .busy(fl_busy[4]), .head(fpcc_fl_head[FPCC_BITS-1:0]), .rd(fpcc_fl_win), .tail(fpcc_fl_tail[FPCC_BITS-1:0]), .we(fpcc_fl_we), .wd(fpcc_fl_wd));

  // Hardware Self-Modifying Code (SMC) ROB-Head Drain & Refetch FSM
  typedef enum logic [1:0] { SMC_IDLE = 2'd0, SMC_DRAIN = 2'd1, SMC_SNOOP = 2'd2 } smc_st_t;
  smc_st_t              smc_st;
  logic [1:0]           smc_wait_cnt;
  logic [31:0]          smc_redir_pc_q;
  logic                 smc_inval_pend_q;
  logic                 smc_hot_q;
  logic                 mid_insn_q;
  // A device read cannot be taken back: once it has left for the bus its instruction counts as begun and retires before an interrupt is taken
  // or changed code is fetched again; otherwise the instruction would start again and read the device twice.
  // A REP INS / OUTS that the system unit has sent back counts as begun, too (from the clock of its flush, rio_1x_q): it does its element, or the fault is
  // delivered, before the next interrupt. Otherwise interrupts at a short distance could keep it between the two forms for ever.
  logic                 dev_rd_q, rio_1x_q;
  wire                  begun_insn = mid_insn_q || dev_rd_q;
  logic                 smc_insn_pend_q;
  logic                 smc_flush_q;
  logic                 sys_inval_uc_q;
  logic                 uc_ctx_sw_q;
  logic [2:0]           init_we_dly_q;   // simulation-only state injection: re-key the UC once mode FFs settled
  logic                 sys_mode_flush_q;
  logic                 sys_smc_inval_q;
  logic                 mem_viol_pend_q;
  logic [ROB_BITS-1:0]  mem_viol_rob_q;
  wire                  smc_flush_fire = (smc_st == SMC_SNOOP) && (smc_wait_cnt == 2'd0);
  assign                smc_full_flush_out   = smc_flush_q;
  // The snoops of the drained stores have arrived in the last clock of SMC_SNOOP. A store into an unmarked line has wiped the micro-op cache itself.
  assign                smc_uc_inval_out     = (smc_flush_fire && !smc_hot_q) || sys_inval_uc_q || init_we;
  assign                uc_ctx_switch_out    = uc_ctx_sw_q;
  assign                bpu_mode_flush_out   = sys_mode_flush_q;
  assign                bpu_arch_restore_out = smc_flush_q || sys_flush_q;
  assign                ret_br_valid_out     = (ret_q[0].valid && ret_q[0].is_branch) ||
                                               (ret_q[1].valid && ret_q[1].is_branch) ||
                                               (ret_q[2].valid && ret_q[2].is_branch);
  assign                ret_br_tag_out       = (ret_q[2].valid && ret_q[2].is_branch) ? ret_q[2].br_tag :
                                               (ret_q[1].valid && ret_q[1].is_branch) ? ret_q[1].br_tag :
                                                                                        ret_q[0].br_tag;
  // Architectural state snapshots -> u_sys (arch_fp_rdata shares rd_fp_prf port 0 w/ exf0_q.fa!)
  assign arch_spazo_cf = {flg_prf[aret_flg_rat], cf_prf[aret_cf_rat]};
  assign arch_fpcw     = fpcw_prf[aret_fpcw_rat];
  assign arch_fpcc     = fpcc_prf[aret_fpcc_rat];
  assign arch_fp_top   = aret_fp_top;
  assign arch_fp_tag   = aret_fp_tag;
  assign dbg_last_ret_next_pc = last_ret_next_pc_q;
  assign seg_ci_valid  = ret_q[0].valid && ret_q[0].is_seg;
  assign seg_ci_idx    = ret_q[0].seg_id;
  assign seg_ci_desc   = seg_desc_t'(segf_ci[ret_q[0].pfpcw_dst]);
  // Atomic Multi-Uop Commit & u_sys Orchestration State
  logic        scan_ok_q, scan_sys_pre_q, scan_exc_q, in_atomic_ret_q;
  logic        scan_undone_v_q;
  logic [ROB_BITS-1:0] scan_undone_idx_q;
  logic        mmio_rob_head_v_q;
  logic [ROB_BITS-1:0] mmio_rob_head_q;
  logic        step_done_q, step_hit_next_c;
  // Single step (EFLAGS.TF): an instruction that began with TF = 1 is followed by vector 1 with the address of the next one, before any
  // interrupt. Not after a load of SS.
  logic        tf_arm_q;                   // TF was set when the instruction at the head began
  logic        ss_pend_q;                  // it has finished: vector 1 is due
  wire         intr_rdy = sys_intr_ready || ss_pend_q;
  logic [1:0]  scan_exc_code_q;
  logic [ROB_BITS-1:0] scan_exc_rob_q;
  // Split 1W1R Distributed LUTRAMs for TLB-miss VA (saves ~3,000 LUTs + 2,048 FFs vs 64x32b FF mux!)
  (* ram_style = "distributed" *) logic [31:0] rob_mmu_ld_va [0:ROB_SIZE-1];
  (* ram_style = "distributed" *) logic [31:0] rob_mmu_st_va [0:ROB_SIZE-1];
  logic [ROB_SIZE-1:0] rob_mmu_wr, rob_mmu_cross;
  logic        mmu_dw_req_q, mmu_dw_wr_q, mmu_dw_cross_q;
  logic [31:0] mmu_dw_vaddr_q;
  logic [31:0] sys_u_req_pf_cr2_q;
  assign mmu_dw_req      = mmu_dw_req_q;
  assign mmu_dw_vaddr    = mmu_dw_vaddr_q;
  assign mmu_dw_is_wr    = mmu_dw_wr_q;
  assign mmu_dw_is_cross = mmu_dw_cross_q;
  assign sys_req_pf_cr2  = sys_u_req_pf_cr2_q;
  assign dbg_step_done = step_done_q && !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid;
  logic        sys_u_active_q, sys_u_is_exc_intr_q, sys_u_is_temp_io_q, sys_u_is_temp_in_q, sys_u_in_merge_q, sys_u_is_popf_q;
  logic [ROB_BITS-1:0] sys_u_rob_idx_q;
  logic [PRF_BITS-1:0] sys_u_prd_q;
  logic [FLG_BITS-1:0] sys_u_pflg_q;
  logic [CF_BITS-1:0]  sys_u_pcf_q;
  logic [31:0] sys_u_pc_q;
  width_t      sys_u_width_q;
  // v6.4: Exact committed REP trip-count retirement tracker (Stage D2 pure-FF -> cuts 25 LL off rob_done_v!)
  logic [1:0]  ret_rep_kind_q [0:2]; // 0=none, 1=step+1, 2=step+4, 3=exit
  logic [31:0] ret_rep_pc_q   [0:2];
  logic        rep_trk_v_q, rep_trk_ovf_q;
  logic [31:0] rep_trk_pc_q;
  logic [8:0]  rep_trk_cnt_q;
  logic        rep_train_v_q;
  logic [31:0] rep_train_pc_q;
  logic [8:0]  rep_train_cnt_q;
  assign rep_train_v   = rep_train_v_q;
  assign rep_train_pc  = rep_train_pc_q;
  assign rep_train_cnt = rep_train_cnt_q;
  logic        sys_u_req_v_q;
  logic        sys_quiesce_q;
  sys_subop_t  sys_u_req_subop_q;
  width_t      sys_u_req_width_q;
  logic [3:0]  sys_u_req_cc_q;
  logic [2:0]  sys_u_req_seg_q;
  logic        sys_u_req_a16_q;
  logic [31:0] sys_u_req_v1_q, sys_u_req_v2_q, sys_u_req_imm_q, sys_u_req_pc_q, sys_u_req_npc_q;
  logic [4:0]  sys_u_req_evec_q;
  logic [15:0] sys_u_req_eerr_q;
  logic        sys_u_req_ehas_q;
  assign sys_req_valid       = sys_u_req_v_q;
  assign sys_req_subop       = sys_u_req_subop_q;
  assign sys_req_width       = sys_u_req_width_q;
  assign sys_req_cc          = sys_u_req_cc_q;
  assign sys_req_seg_id      = sys_u_req_seg_q;
  assign sys_req_addr16      = sys_u_req_a16_q;
  assign sys_req_v1          = sys_u_req_v1_q;
  assign sys_req_v2          = sys_u_req_v2_q;
  assign sys_req_imm         = sys_u_req_imm_q;
  assign sys_req_pc          = sys_u_req_pc_q;
  assign sys_req_next_pc     = sys_u_req_npc_q;
  assign sys_req_exc_vec     = sys_u_req_evec_q;
  assign sys_req_exc_err     = sys_u_req_eerr_q;
  assign sys_req_exc_has_err = sys_u_req_ehas_q;
  assign sys_unit_hold_l1d   = sys_u_req_v_q || sys_u_active_q || sys_unit_busy ||
                               mmu_dw_req_q || mmu_dw_busy;
  assign be_if_drained       = !halted && !do_flush && !init_we && !(dbg_step_mode && step_done_q) &&
                               (smc_st == SMC_IDLE) && (rob_cnt == '0) && sq_empty && !l1d_busy_in &&
                               aux_idle && !sys_q.valid && !sys_wb_pending_q &&
                               !spec_any_active &&
                               !sys_quiesce_q && !sys_u_active_q && !sys_u_req_v_q && !sys_unit_busy && !sys_unit_done &&
                               !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done && !mmu_if_pf_pulse &&
                               !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid;
  // Registered branch & sys-flush flops (breaks ALU0 & ROB-head sys_fire -> do_flush paths!)
  br_res_t              br_res_q;
  wire                  br_misp_flush = br_res_q.valid && br_res_q.mispredict;
  logic                 sys_flush_q;
  logic [ROB_BITS-1:0]  sys_flush_rob_q;
  logic [CKPT_BITS-1:0] sys_flush_ckpt_q;
  logic [31:0]          sys_flush_tgt_q;
  // Replicated 0-LUT pure-FF flush drivers (phys_opt can replicate further if needed!)
  (* equivalent_register_removal = "no" *) logic do_flush_q;
  (* equivalent_register_removal = "no" *) logic redirect_valid_q;
  (* equivalent_register_removal = "no" *) logic lsu_flush_q;
  logic [31:0] redirect_pc_q; // 0-LUT pure-FF redirect PC to u_fe/u_uc!
  logic        redirect_rep_1x_q;
  logic        redirect_rep_bypass_q;
  logic        redirect_rep_rem_v_q;   // left the 4x loop because ECX < 4: ECX[1:0] single iterations remain
  logic [1:0]  redirect_rep_rem_q;
  // v6.3 Hardware PMU 7-Way Flush Breakdown (100% pure-FF, 0 ps on u_alu0/br_res_c!)
  logic        pmu_mmu_fl_q, pmu_vs_fl_q;
  logic [6:0]  pmu_flush_vec_q;
  // Pure FF registered flush range (a copy for each region of the chip) & busy signals (kills rob_head -> u_fpu & u_fpu -> u_be!)
  (* keep = "true" *) flush_rng_t  flush_rng_q, flush_rng_lsu_q, flush_rng_fpu_q;
  logic                 ex1_div_hold_q;       // an operation for the divider (not DIV_PREP) was issued to pipe 1 in the last clock
  logic                 exf1_ds_hold_q;       // a division or square root was issued to FP1 in the last clock
  logic                 exf1_pks_q;           // ... a PACK for the store queue
  logic                 fp_ds_flight_q;       // the unit is busy, or one was issued in the last two clocks: no other one yet
  logic                 fpu0_stall_q, fpu1_stall_q;
  // pure-FF 2nd-gen speculative wakeup cancel (cuts u_l1d -> wake0..2!): one for each queue (0 ALU0, 1 ALU1, 2 ALU2, 3 LD, 4 ST, 5 FP0), because it stands
  // before the choice of all of them (one flip-flop had 185 loads; dont_touch: opt_design would join them again)
  (* dont_touch = "true" *) logic [5:0] ld_s2_cancel_q;

  // Speculative wakeup broadcasts from IS/RR (Port 0, Port 1, Port 4 1-cycle ALUs)
  logic                wake0_v, wake1_v, wake2_v;
  logic [PRF_BITS-1:0] wake0_prd, wake1_prd, wake2_prd;
  logic                wake0_prd_en, wake1_prd_en, wake2_prd_en;
  logic [FLG_BITS-1:0] wake0_flg, wake1_flg, wake2_flg;
  logic                wake0_flg_en, wake1_flg_en, wake2_flg_en;
  logic [CF_BITS-1:0]  wake0_cf,  wake1_cf,  wake2_cf;
  logic                wake0_cf_en,  wake1_cf_en,  wake2_cf_en;

  // Age helper: distance from rob_head (0 = oldest, 63 = youngest)
  function automatic logic [ROB_BITS-1:0] rob_age(input logic [ROB_BITS-1:0] idx);
    return idx - rob_head[ROB_BITS-1:0];
  endfunction

  // 5 clean FF-driven write enables for WB-stage int_prf / flg_prf writes
  wire w0_v   = wb0_q.valid && !(do_flush && rob_fl(flush_rng, wb0_q.rob_idx));
  wire w1_v   = wb1_q.valid && !(do_flush && rob_fl(flush_rng, wb1_q.rob_idx));
  wire w4_v   = wb2_q.valid && !(do_flush && rob_fl(flush_rng, wb2_q.rob_idx));
  wire w2_v   = ld_int_wb.valid && !(do_flush && rob_fl(flush_rng, ld_int_wb.rob_idx));
  // Pure-FF aux_q flush gate (1-cycle safe stall on rare do_flush -> cuts 64:1 flush_mask mux off w3_fen->flg_spec_ready!)
  wire w3_v   = !sys_wb_any && ((aux_cnt != 4'd0)
                ? (aux_e[aux_head].valid && !(do_flush && !aux_e[aux_head].is_sys))
                : (muldiv_byp_v || fp0_byp_v || fpo_go));

  wire w0_en  = w0_v && wb0_q.prd_en;
  wire w1_en  = w1_v && wb1_q.prd_en;
  wire w4_en  = w4_v && wb2_q.prd_en;
  wire w2_en  = w2_v && ld_int_wb.prd_en;
  wire w3_en  = w3_v && wb_aux_q.prd_en;

  wire w0_fen = w0_v && wb0_q.writes_flags;
  wire w1_fen = w1_v && wb1_q.writes_flags;
  wire w4_fen = w4_v && wb2_q.writes_flags;
  wire w3_fen = w3_v && wb_aux_q.writes_flags;

  wire w0_cen = w0_v && wb0_q.writes_cf;
  wire w1_cen = w1_v && wb1_q.writes_cf;
  wire w4_cen = w4_v && wb2_q.writes_cf;
  wire w3_cen = w3_v && wb_aux_q.writes_cf;
  wire w4_cwen = w4_v && wb2_q.writes_fpcw;

  // Clean flush-gated FP WB validity signals (shared by rr_fp, rr_fpcc, fp_is_ready, and RF writes!)
  wire ld_fp_ok  = ld_fp_wb.valid && !(do_flush && rob_fl(flush_rng, ld_fp_wb.rob_idx));
  wire fp0_wb_ok = fp_wb0.valid   && !(do_flush && rob_fl(flush_rng, fp_wb0.rob_idx));
  wire fp1_wb_ok = fp_wb1.valid   && !(do_flush && rob_fl(flush_rng, fp_wb1.rob_idx));

`ifdef SIMULATION
  // Early wake-up: a confirmed operand must be on the bus of the loads in this clock
  always_ff @(posedge clk) if (!rst && !do_flush && ld_fpw_ok) for (int i = 0; i < IQ_FP_SZ; i++) begin
    if (iq_fp0[i].valid && ((iq_fp0[i].spec_fa && !(ld_fp_wb.valid && (ld_fp_wb.fprd == iq_fp0[i].u.fprs1))) || (iq_fp0[i].spec_fb && !(ld_fp_wb.valid && (ld_fp_wb.fprd == iq_fp0[i].u.fprs2)))))
      $fatal(1, "IQ_FP0 entry %0d: early wake-up without a number", i);
    if (iq_fp1[i].valid && ((iq_fp1[i].spec_fa && !(ld_fp_wb.valid && (ld_fp_wb.fprd == iq_fp1[i].u.fprs1))) || (iq_fp1[i].spec_fb && !(ld_fp_wb.valid && (ld_fp_wb.fprd == iq_fp1[i].u.fprs2)))))
      $fatal(1, "IQ_FP1 entry %0d: early wake-up without a number", i);
  end
`endif

  // IS/RR-stage RF read with WB-stage forwarding (Cluster A: ALUs/FP0, Cluster B: LD/ST)
  function automatic logic [31:0] rr_int_a(input logic [PRF_BITS-1:0] p);
    if (w0_en && (wb0_q.prd == p))     return wb0_q.data;
    if (w1_en && (wb1_q.prd == p))     return wb1_q.data;
    if (w4_en && (wb2_q.prd == p))     return wb2_q.data;
    if (w2_en && (ld_int_wb.prd == p)) return ld_int_wb.data;
    if (w3_en && (wb_aux_q.prd == p))  return wb_aux_q.data;
    return rd_int_prf_a(p);
  endfunction

  function automatic logic [31:0] rr_int_b(input logic [PRF_BITS-1:0] p);
    if (w0_en && (wb0_q.prd == p))     return wb0_q.data;
    if (w1_en && (wb1_q.prd == p))     return wb1_q.data;
    if (w4_en && (wb2_q.prd == p))     return wb2_q.data;
    if (w2_en && (ld_int_wb.prd == p)) return ld_int_wb.data;
    if (w3_en && (wb_aux_q.prd == p))  return wb_aux_q.data;
    return rd_int_prf_b(p);
  endfunction

  function automatic logic [4:0] rr_flg(input logic [FLG_BITS-1:0] p);
    if (w0_fen && (wb0_q.pflg_dst == p)) return wb0_q.flags[5:1];
    if (w1_fen && (wb1_q.pflg_dst == p)) return wb1_q.flags[5:1];
    if (w4_fen && (wb2_q.pflg_dst == p)) return wb2_q.flags[5:1];
    if (w3_fen && (wb_aux_q.pflg_dst == p)) return wb_aux_q.flags[5:1];
    return flg_prf[p];
  endfunction

  function automatic logic rr_cf(input logic [CF_BITS-1:0] p);
    if (w0_cen && (wb0_q.pcf_dst == p)) return wb0_q.flags[0];
    if (w1_cen && (wb1_q.pcf_dst == p)) return wb1_q.flags[0];
    if (w4_cen && (wb2_q.pcf_dst == p)) return wb2_q.flags[0];
    if (w3_cen && (wb_aux_q.pcf_dst == p)) return wb_aux_q.flags[0];
    return cf_prf[p];
  endfunction

  always_comb begin
    fcw_we = rst || sys_wb_fpcw_we || w4_cwen;
    fcw_wa = rst ? '0         : sys_wb_fpcw_we ? aret_fpcw_rat    : wb2_q.pfpcw_dst;
    fcw_wd = rst ? fpcw_reset : sys_wb_fpcw_we ? sys_wb_fpcw_data : wb2_q.data[15:0];
  end

  function automatic logic [15:0] rr_fpcw(input logic [FPCW_BITS-1:0] p);
    if (w4_cwen && (wb2_q.pfpcw_dst == p)) return wb2_q.data[15:0];
    return fpcw_prf[p];
  endfunction

  function automatic logic [79:0] rr_fp(input logic [FPRF_BITS-1:0] p);
    if (ld_fp_ok  && ld_fp_wb.fprd_en && (ld_fp_wb.fprd == p)) return ld_fp_wb.fdata;
    if (fp0_wb_ok && fp_wb0.fprd_en   && (fp_wb0.fprd   == p)) return fp_wb0.fdata;
    if (fp1_wb_ok && fp_wb1.fprd_en   && (fp_wb1.fprd   == p)) return fp_wb1.fdata;
    return rd_fp_prf(p);
  endfunction

  function automatic logic [3:0] rr_fpcc(input logic [FPCC_BITS-1:0] p);
    if (fp0_wb_ok && fp_wb0.fp_writes_cc && (fp_wb0.fpcc_dst == p)) return fp_wb0.fpcc;
    if (fp1_wb_ok && fp_wb1.fp_writes_cc && (fp_wb1.fpcc_dst == p)) return fp_wb1.fpcc;
    return fpcc_prf[p];
  endfunction

  function automatic logic [1:0] calc_byp_fp(input logic [FPRF_BITS-1:0] p);
    if (fp_s1_will_wb0 && (fp_s1_fprd0 == p)) return 2'd1;
    if (fp_s1_will_wb1 && (fp_s1_fprd1 == p)) return 2'd2;
    return 2'd0;
  endfunction

  // IS/RR-stage pre-decode of next-cycle EX->EX bypass select (0=RF, 1=wb0, 2=wb1, 3=wb2, 4=ld)
  wire ex0_will_wb = ex0_q.valid && !(do_flush && rob_fl(flush_rng, ex0_q.u.rob_idx));
  wire ex1_will_wb = ex1_q.valid && (ex1_q.u.fu != FU_MUL) && !(do_flush && rob_fl(flush_rng, ex1_q.u.rob_idx));
  wire ex2_will_wb = ex2_q.valid && !(do_flush && rob_fl(flush_rng, ex2_q.u.rob_idx));

  function automatic logic [2:0] calc_byp_int(input logic [PRF_BITS-1:0] p);
    if (ex0_will_wb  && ex0_q.u.prd_en && (ex0_q.u.prd == p)) return 3'd1;
    if (ex1_will_wb  && ex1_q.u.prd_en && (ex1_q.u.prd == p)) return 3'd2;
    if (ex2_will_wb  && ex2_q.u.prd_en && (ex2_q.u.prd == p)) return 3'd3;
    if (ld_s1_will_wb && (ld_s1_prd == p))                    return 3'd4;
    return 3'd0;
  endfunction

  function automatic logic [1:0] calc_byp_flg(input logic [FLG_BITS-1:0] p);
    if (ex0_will_wb && ex0_q.u.writes_flags && (ex0_q.u.pflg_dst == p)) return 2'd1;
    if (ex1_will_wb && ex1_q.u.writes_flags && (ex1_q.u.pflg_dst == p)) return 2'd2;
    if (ex2_will_wb && ex2_q.u.writes_flags && (ex2_q.u.pflg_dst == p)) return 2'd3;
    return 2'd0;
  endfunction

  function automatic logic [1:0] calc_byp_cf(input logic [CF_BITS-1:0] p);
    if (ex0_will_wb && ex0_q.u.writes_cf && (ex0_q.u.pcf_dst == p)) return 2'd1;
    if (ex1_will_wb && ex1_q.u.writes_cf && (ex1_q.u.pcf_dst == p)) return 2'd2;
    if (ex2_will_wb && ex2_q.u.writes_cf && (ex2_q.u.pcf_dst == p)) return 2'd3;
    return 2'd0;
  endfunction

  // Fast 5:1 EX->EX bypass driven purely by pre-decoded 3-bit FF select + pure FF sources!
  function automatic logic [31:0] sel_byp_int(input logic [2:0] sel, input logic [31:0] rf_val);
    case (sel)
      3'd1:    return wb0_byp_data_q;
      3'd2:    return wb1_byp_data_q;
      3'd3:    return wb2_byp_data_q;
      3'd4:    return ld_int_wb.data;
      default: return rf_val;
    endcase
  endfunction

  function automatic logic [4:0] sel_byp_flg(input logic [1:0] sel, input logic [4:0] rf_val);
    case (sel)
      2'd1:    return wb0_byp_flg_q;
      2'd2:    return wb1_byp_flg_q;
      2'd3:    return wb2_byp_flg_q;
      default: return rf_val;
    endcase
  endfunction

  function automatic logic sel_byp_cf(input logic [1:0] sel, input logic rf_val);
    case (sel)
      2'd1:    return wb0_byp_cf_q;
      2'd2:    return wb1_byp_cf_q;
      2'd3:    return wb2_byp_cf_q;
      default: return rf_val;
    endcase
  endfunction

  // --------------------------------------------------------------------------
  // 6. EX Stage: ALU0 (+ Branch), ALU1 (+ MulDiv), AGU, FPU
  // --------------------------------------------------------------------------
  // Port 0: ALU0 + Branch Resolution
  wire [31:0] ex0_a   = sel_byp_int(ex0_q.byp1, ex0_q.v1);
  wire [31:0] ex0_b   = sel_byp_int(ex0_q.byp2, ex0_q.v2);
  wire [5:0]  ex0_flg = {sel_byp_flg(ex0_q.bypf, ex0_q.vflg), sel_byp_cf(ex0_q.bypc, ex0_q.vcf)};

  logic [31:0] alu0_res, alu0_br_tgt;
  logic [5:0]  alu0_nflg;
  logic        alu0_br_tkn;

  // Preserve u_alu0 hierarchy so pblock_alu0 keeps ALL 4 CARRY8s stacked in 1 slice column!
  // Pre-muxed immediate into ex0_q.v2 in IS/RR -> pass use_imm=0 to cut 2 LUTs before CARRY8!
  (* keep_hierarchy = "yes" *)
  int_alu #(.FAST_BR(1'b1)) u_alu0 (
    .op(ex0_q.u.op), .width(ex0_q.u.width),
    .src1_full(ex0_a), .src2_full(ex0_b),
    .imm(ex0_q.u.imm), .use_imm(1'b0),
    .is_fused(ex0_q.u.is_fused), .is_pred(ex0_q.u.is_pred), .fuse_imm(ex0_q.u.fuse_imm),
    .rs1_hi8(ex0_q.u.rs1_hi8), .rs2_hi8(!ex0_q.u.use_imm && ex0_q.u.rs2_hi8), .rd_hi8(ex0_q.u.rd_hi8),
    .cc(ex0_q.u.cc), .scale(ex0_q.u.scale), .has_base(ex0_q.u.has_base), .has_idx(ex0_q.u.has_idx),
    .old_flags(ex0_flg),
    .result(alu0_res), .new_flags(alu0_nflg),
    .br_taken(alu0_br_tkn), .br_target(alu0_br_tgt)
  );

  // Branch Resolution & Misprediction Check on Port 0
  // Pre-compare taken target & fold 4x REP JLT4 zero-exit into br_take_tgt -> 1-LUT3 redirect_pc_q!
  wire tkn_tgt_ok     = (ex0_q.u.pred_target == alu0_br_tgt);
  wire rep_jlt4_zero  = (ex0_q.u.op == UOP_JCC) && ex0_q.u.has_base &&
                        (ex0_q.u.cc == 4'd2) && (ex0_a[1:0] == 2'd0);
  wire rep_exit_under = ex0_q.u.is_internal && !alu0_br_tkn && ex0_q.u.pred_taken;
  wire br_take_tgt    = alu0_br_tkn && !rep_jlt4_zero;
  br_res_t br_res_c;
  always_comb begin
    logic [31:0] act_tgt;
    logic        misp;
    act_tgt     = 32'd0;
    misp        = 1'b0;
    br_res_c    = '0;
    if (ex0_q.valid && ex0_q.u.is_branch) begin
      act_tgt = br_take_tgt ? alu0_br_tgt : (rep_exit_under ? ex0_q.u.pc : ex0_q.u.next_pc);
      if (ex0_q.u.is_cond)
        misp = alu0_br_tkn ? !(ex0_q.u.pred_taken && tkn_tgt_ok) : ex0_q.u.pred_taken;
      else
        misp = !(ex0_q.u.pred_taken && tkn_tgt_ok);
      br_res_c.valid       = 1'b1;
      br_res_c.mispredict  = misp;
      br_res_c.taken       = alu0_br_tkn;
      br_res_c.is_cond     = ex0_q.u.is_cond;
      br_res_c.is_call     = ex0_q.u.is_call;
      br_res_c.is_ret      = ex0_q.u.is_ret;
      br_res_c.is_ind      = (ex0_q.u.op == UOP_JMP_IND);
      br_res_c.is_internal = ex0_q.u.is_internal;
      br_res_c.rob_idx     = ex0_q.u.rob_idx;
      br_res_c.ckpt_id     = ex0_q.u.ckpt_id;
      br_res_c.pc          = ex0_q.u.pc;
      br_res_c.target      = act_tgt;
      br_res_c.br_tag      = ex0_q.u.pred_br_tag;
    end
  end

  always_comb begin
    wb0_c = '0;
    if (ex0_q.valid) begin
      wb0_c.valid        = 1'b1;
      wb0_c.rob_idx      = ex0_q.u.rob_idx;
      wb0_c.prd          = ex0_q.u.prd;
      wb0_c.prd_en       = ex0_q.u.prd_en;
      wb0_c.data         = alu0_res;
      wb0_c.pflg_dst     = ex0_q.u.pflg_dst;
      wb0_c.writes_flags = ex0_q.u.writes_flags;
      wb0_c.pcf_dst      = ex0_q.u.pcf_dst;
      wb0_c.writes_cf    = ex0_q.u.writes_cf;
      wb0_c.flags        = alu0_nflg;
    end
  end

  // Port 1: ALU1 + MulDiv
  wire [31:0] ex1_a   = sel_byp_int(ex1_q.byp1, ex1_q.v1);
  wire [31:0] ex1_b   = sel_byp_int(ex1_q.byp2, ex1_q.v2);
  wire [5:0]  ex1_flg = {sel_byp_flg(ex1_q.bypf, ex1_q.vflg), sel_byp_cf(ex1_q.bypc, ex1_q.vcf)};

  logic [31:0] alu1_res, alu1_br_tgt_nc;
  logic [5:0]  alu1_nflg;
  logic        alu1_br_tkn_nc;

  // Pre-muxed immediate into ex1_q.v2 in IS/RR -> pass use_imm=0 to cut 2 LUTs on u_alu1!
  int_alu u_alu1 (
    .op(ex1_q.u.op), .width(ex1_q.u.width),
    .src1_full(ex1_a), .src2_full(ex1_b),
    .imm(ex1_q.u.imm), .use_imm(1'b0),
    .is_fused(1'b0), .is_pred(ex1_q.u.is_pred), .fuse_imm(16'd0),
    .rs1_hi8(ex1_q.u.rs1_hi8), .rs2_hi8(!ex1_q.u.use_imm && ex1_q.u.rs2_hi8), .rd_hi8(ex1_q.u.rd_hi8),
    .cc(ex1_q.u.cc), .scale(ex1_q.u.scale), .has_base(ex1_q.u.has_base), .has_idx(ex1_q.u.has_idx),
    .old_flags(ex1_flg),
    .result(alu1_res), .new_flags(alu1_nflg),
    .br_taken(alu1_br_tkn_nc), .br_target(alu1_br_tgt_nc)
  );

  wire ex1_is_muldiv = ex1_q.valid && (ex1_q.u.fu == FU_MUL);
  always_comb begin
    wb1_c = '0;
    if (ex1_q.valid && !ex1_is_muldiv) begin
      wb1_c.valid        = 1'b1;
      wb1_c.rob_idx      = ex1_q.u.rob_idx;
      wb1_c.prd          = ex1_q.u.prd;
      wb1_c.prd_en       = ex1_q.u.prd_en;
      wb1_c.data         = alu1_res;
      wb1_c.pflg_dst     = ex1_q.u.pflg_dst;
      wb1_c.writes_flags = ex1_q.u.writes_flags;
      wb1_c.pcf_dst      = ex1_q.u.pcf_dst;
      wb1_c.writes_cf    = ex1_q.u.writes_cf;
      wb1_c.flags        = alu1_nflg;
    end
  end

  assign muldiv_req_valid        = ex1_is_muldiv && !(do_flush && rob_fl(flush_rng, ex1_q.u.rob_idx));
  assign muldiv_req_op           = ex1_q.u.op;
  assign muldiv_req_width        = ex1_q.u.width;
  assign muldiv_req_rob_idx      = ex1_q.u.rob_idx;
  assign muldiv_req_prd          = ex1_q.u.prd;
  assign muldiv_req_prd_en       = ex1_q.u.prd_en;
  assign muldiv_req_pflg_dst     = ex1_q.u.pflg_dst;
  assign muldiv_req_writes_flags = ex1_q.u.writes_flags;
  assign muldiv_req_pcf_dst      = ex1_q.u.pcf_dst;
  assign muldiv_req_writes_cf    = ex1_q.u.writes_cf;
  assign muldiv_req_src1         = ex1_a;
  assign muldiv_req_src2         = ex1_b;
  assign muldiv_req_old_flags    = ex1_flg;

  // Port 4: ALU2 (3rd parallel 1-cycle Integer ALU! Pre-muxed use_imm in ex2_q.v2 -> use_imm=0!)
  wire [31:0] ex2_a   = sel_byp_int(ex2_q.byp1, ex2_q.v1);
  wire [31:0] ex2_b   = sel_byp_int(ex2_q.byp2, ex2_q.v2);
  wire [5:0]  ex2_flg = {sel_byp_flg(ex2_q.bypf, ex2_q.vflg), sel_byp_cf(ex2_q.bypc, ex2_q.vcf)};

  logic [31:0] alu2_res, alu2_br_tgt_nc;
  logic [5:0]  alu2_nflg;
  logic        alu2_br_tkn_nc;

  int_alu #(.EXT_ALU(1'b1)) u_alu2 (
    .op(ex2_q.u.op), .width(ex2_q.u.width),
    .src1_full(ex2_a), .src2_full(ex2_b),
    .imm(ex2_q.u.imm), .use_imm(1'b0),
    .is_fused(1'b0), .is_pred(ex2_q.u.is_pred), .fuse_imm(16'd0),
    .rs1_hi8(ex2_q.u.rs1_hi8), .rs2_hi8(!ex2_q.u.use_imm && ex2_q.u.rs2_hi8), .rd_hi8(ex2_q.u.rd_hi8),
    .cc(ex2_q.u.cc), .scale(ex2_q.u.scale), .has_base(ex2_q.u.has_base), .has_idx(ex2_q.u.has_idx),
    .old_flags(ex2_flg),
    .result(alu2_res), .new_flags(alu2_nflg),
    .br_taken(alu2_br_tkn_nc), .br_target(alu2_br_tgt_nc)
  );

  // v6.4: UOP_FP_FNSTCW sub-reads on ALU2: cc=0 FPCW, 1 Sreg.sel, 2 PUSHF/D EFLAGS, 3 RDTSC lo, 4 RDTSC hi
  wire [15:0] ex2_sreg_sel = ex2_segr_q.sel;
  wire [31:0] ex2_sreg_val = (ex2_q.u.width == W16) ? {ex2_a[31:16], ex2_sreg_sel} : {16'd0, ex2_sreg_sel};
  wire [31:0] ex2_pushf_v  = {10'd0, sys_eflags_in[21:18], 2'b00, 1'b0, sys_eflags_in[14:12],
                              ex2_flg[5], df_flag, sys_eflags_in[9:8], ex2_flg[4], ex2_flg[3],
                              1'b0, ex2_flg[2], 1'b0, ex2_flg[1], 1'b1, ex2_flg[0]};
  logic [31:0] ex2_sysrd_v;
  always_comb begin
    case (ex2_q.u.cc[2:0])
      3'd1:    ex2_sysrd_v = ex2_sreg_val;
      3'd2:    ex2_sysrd_v = ex2_pushf_v;
      3'd3:    ex2_sysrd_v = sys_tsc_in[31:0];
      3'd4:    ex2_sysrd_v = tsc_hi_snap_q;
      default: ex2_sysrd_v = {16'd0, ex2_vfpcw_q};
    endcase
  end
  wire [31:0] ex2_res_w = (ex2_q.u.op == UOP_FP_FNSTCW) ? ex2_sysrd_v :
                          (ex2_q.u.op == UOP_FP_FLDCW)  ? ex2_a : alu2_res;
  always_comb begin
    wb2_c = '0;
    if (ex2_q.valid) begin
      wb2_c.valid        = !ex2_q.u.is_seg;      // segment loads complete from their own pipe
      wb2_c.rob_idx      = ex2_q.u.rob_idx;
      wb2_c.prd          = ex2_q.u.prd;
      wb2_c.prd_en       = ex2_q.u.prd_en;
      wb2_c.data         = ex2_res_w;
      wb2_c.pflg_dst     = ex2_q.u.pflg_dst;
      wb2_c.writes_flags = ex2_q.u.writes_flags;
      wb2_c.pcf_dst      = ex2_q.u.pcf_dst;
      wb2_c.writes_cf    = ex2_q.u.writes_cf;
      wb2_c.pfpcw_dst    = ex2_q.u.pfpcw_dst;
      wb2_c.writes_fpcw  = ex2_q.u.writes_fpcw;
      wb2_c.flags        = alu2_nflg;
    end
  end

  // Port 2A: Load AGU -> LSU (C4C: 3:2 CSA cuts 1 full 32-bit CARRY8 chain -> -0.50 ns!)
  wire [31:0] exm_ld_a       = sel_byp_int(exm_ld_q.byp1, exm_ld_q.v1);
  wire [31:0] exm_ld_b       = sel_byp_int(exm_ld_q.byp2, exm_ld_q.v2);
  wire [31:0] agu_ld_base_w  = exm_ld_q.u.has_base ? exm_ld_a : 32'd0;
  wire [31:0] agu_ld_idx_w   = exm_ld_q.u.has_idx  ? (exm_ld_b << exm_ld_q.u.scale) : 32'd0;
  wire [31:0] agu_ld_ea_s    = agu_ld_base_w ^ agu_ld_idx_w ^ exm_ld_q.u.imm;
  wire [31:0] agu_ld_ea_c    = {(agu_ld_base_w[30:0] & agu_ld_idx_w[30:0]) |
                                (agu_ld_base_w[30:0] & exm_ld_q.u.imm[30:0]) |
                                (agu_ld_idx_w[30:0]  & exm_ld_q.u.imm[30:0]), 1'b0};
  wire [31:0] agu_ld_ea_w    = agu_ld_ea_s + agu_ld_ea_c;
  wire [31:0] agu_ld_p16_s   = agu_ld_base_w ^ agu_ld_idx_w ^ exm_ld_imm_p16_q;
  wire [31:0] agu_ld_p16_c   = {(agu_ld_base_w[30:0] & agu_ld_idx_w[30:0]) |
                                (agu_ld_base_w[30:0] & exm_ld_imm_p16_q[30:0]) |
                                (agu_ld_idx_w[30:0]  & exm_ld_imm_p16_q[30:0]), 1'b0};
  wire [31:0] agu_ld_p16_w   = agu_ld_p16_s + agu_ld_p16_c;
  wire [16:0] agu_ld_lo16_s  = {1'b0, agu_ld_ea_w[15:0]} + {1'b0, exm_ld_sbase_q[15:0]};
  wire [31:0] agu_ld_lin16_w = {agu_ld_lo16_s[16] ? exm_ld_sbase_hi_p1_q : exm_ld_sbase_q[31:16], agu_ld_lo16_s[15:0]};
  wire [31:0] agu_ld_p16_16w = {16'd0, agu_ld_ea_w[15:0]} + exm_ld_sbase_p16_q;
  // Parallel Load AGU Segment Limit Check (0 extra LUTs on agu_ld_addr!)
  wire [31:0] agu_ld_off_s   = agu_ld_base_w ^ agu_ld_idx_w ^ exm_ld_raw_imm_q;
  wire [31:0] agu_ld_off_c   = {(agu_ld_base_w[30:0] & agu_ld_idx_w[30:0]) |
                                (agu_ld_base_w[30:0] & exm_ld_raw_imm_q[30:0]) |
                                (agu_ld_idx_w[30:0]  & exm_ld_raw_imm_q[30:0]), 1'b0};
  wire [31:0] agu_ld_off_raw = agu_ld_off_s + agu_ld_off_c;
  wire [31:0] agu_ld_eff_off = exm_ld_q.u.addr16 ? {16'd0, agu_ld_off_raw[15:0]} : agu_ld_off_raw;
  wire [32:0] agu_ld_end_off = {1'b0, agu_ld_eff_off} + {29'd0, exm_ld_len_m1_q};
  wire        agu_ld_lim_flt = exm_ld_seg_ed_q
                               ? ((agu_ld_eff_off <= exm_ld_seg_lim_q) || (agu_ld_end_off > {1'b0, exm_ld_seg_max_q}))
                               : (agu_ld_end_off > {1'b0, exm_ld_seg_lim_q});
  wire        agu_ld_fault    = exm_ld_seg_chk_q && (exm_ld_seg_sflt_q || agu_ld_lim_flt);
  wire [31:0] agu_ld_lin_w    = exm_ld_q.u.addr16 ? agu_ld_lin16_w       : agu_ld_ea_w;
  wire [27:0] agu_ld_p16_eff  = exm_ld_q.u.addr16 ? agu_ld_p16_16w[31:4] : agu_ld_p16_w[31:4];
  wire        agu_ld_cross    = pg_en && (agu_ld_lin_w[11:4] == 8'hFF) &&
                                ({1'b0, agu_ld_lin_w[3:0]} + {1'b0, exm_ld_len_m1_q} >= 5'h10);
  // Parallel 8-bit page-offset increment + pre-computed mmu_d_ld_pfn_p1 -> ZERO post-TLB CARRY8!
  wire [8:0]  agu_ld_off_p1   = {1'b0, agu_ld_lin_w[11:4]} + 9'd1;
  assign mmu_d_ld_vaddr       = agu_ld_lin_w;
  assign mmu_d_ld_cross       = agu_ld_cross;
  wire        agu_ld_tlb_miss = exm_ld_q.valid && !agu_ld_fault && pg_en && !mmu_d_ld_ok;

  assign agu_ld_en         = exm_ld_q.valid;
  assign agu_ld_valid      = exm_ld_q.valid && !agu_ld_fault && !agu_ld_tlb_miss &&
                             !(do_flush && rob_fl(flush_rng, exm_ld_q.u.rob_idx));
  assign agu_ld_lq_idx     = exm_ld_q.u.lq_idx;
  assign agu_ld_addr       = pg_en ? mmu_d_ld_paddr : agu_ld_lin_w;
  assign agu_ld_addr_hi_p1 = pg_en ? {agu_ld_off_p1[8] ? mmu_d_ld_pfn_p1 : mmu_d_ld_paddr[31:12], agu_ld_off_p1[7:0]}
                                   : agu_ld_p16_eff;
  assign agu_ld_cross_out  = pg_en && agu_ld_cross;
  assign agu_ld_pfn1       = pg_en ? (agu_ld_cross ? mmu_d_ld_pfn1 : mmu_d_ld_pfn_p1)
                                   : (agu_ld_lin_w[31:12] + 20'd1);

  // Port 2B: Store AGU + Data -> LSU (runs in parallel with Load AGU + pre-added sbase_hi_p1!)
  // Supports 1-uop scaled-index stores [idx*scale + disp] when !has_base && has_idx!
  wire [31:0] exm_st_a       = sel_byp_int(exm_st_q.byp1, exm_st_q.v1);
  wire [31:0] exm_st_b       = sel_byp_int(exm_st_q.byp2, exm_st_q.v2);
  wire [31:0] agu_st_base_w  = exm_st_q.u.has_base ? exm_st_a :
                               exm_st_q.u.has_idx  ? (exm_st_a << exm_st_q.u.scale) : 32'd0;
  wire [31:0] agu_st_ea_w    = agu_st_base_w + exm_st_q.u.imm;
  wire [31:0] agu_st_p3_w    = agu_st_base_w + exm_st_imm_p3_q;
  wire [16:0] agu_st_lo16_s  = {1'b0, agu_st_ea_w[15:0]} + {1'b0, exm_st_sbase_q[15:0]};
  wire [31:0] agu_st_lin16_w = {agu_st_lo16_s[16] ? exm_st_sbase_hi_p1_q : exm_st_sbase_q[31:16], agu_st_lo16_s[15:0]};
  wire [31:0] agu_st_p3_16w  = {16'd0, agu_st_ea_w[15:0]} + exm_st_sbase_p3_q;
  // Parallel Store AGU Segment Limit Check (0 extra LUTs on agu_st_addr!)
  wire [31:0] agu_st_off_raw = agu_st_base_w + exm_st_raw_imm_q;
  wire [31:0] agu_st_eff_off = exm_st_q.u.addr16 ? {16'd0, agu_st_off_raw[15:0]} : agu_st_off_raw;
  wire [32:0] agu_st_end_off = {1'b0, agu_st_eff_off} + {29'd0, exm_st_len_m1_q};
  wire        agu_st_lim_flt = exm_st_seg_ed_q
                               ? ((agu_st_eff_off <= exm_st_seg_lim_q) || (agu_st_end_off > {1'b0, exm_st_seg_max_q}))
                               : (agu_st_end_off > {1'b0, exm_st_seg_lim_q});
  wire        agu_st_fault    = exm_st_seg_chk_q && (exm_st_seg_sflt_q || agu_st_lim_flt);
  wire [31:0] agu_st_lin_w    = exm_st_q.u.addr16 ? agu_st_lin16_w : agu_st_ea_w;
  wire [31:0] agu_st_p3_eff   = exm_st_q.u.addr16 ? agu_st_p3_16w  : agu_st_p3_w;
  wire        agu_st_cross    = pg_en && (agu_st_lin_w[11:4] == 8'hFF) &&
                                ({1'b0, agu_st_lin_w[3:0]} + {1'b0, exm_st_len_m1_q} >= 5'h10);
  // Last byte of the store's container: address + 3, + 7 for 64 bits. Page offset and page number by themselves: ZERO post-TLB CARRY8! (Without paging: 64 bits
  // take the same way, with the number of the next page that is made for the second page anyway.)
  wire        agu_st_w64      = (exm_st_q.u.width == W64);
  wire [12:0] agu_st_off_px   = {1'b0, agu_st_lin_w[11:0]} + {10'd0, agu_st_w64, 2'd3};
  wire [19:0] agu_st_pg_p1    = agu_st_lin_w[31:12] + 20'd1;
  assign mmu_d_st_vaddr       = agu_st_lin_w;
  assign mmu_d_st_cross       = agu_st_cross;
  wire        agu_st_tlb_miss = exm_st_q.valid && !agu_st_fault && pg_en && !mmu_d_st_ok;

  wire        agu_st_is_probe   = (exm_st_q.u.cc == 4'd15);
  wire        exm_ld_flushed    = init_we || (do_flush && rob_fl(flush_rng, exm_ld_q.u.rob_idx));
  wire        exm_st_flushed    = init_we || (do_flush && rob_fl(flush_rng, exm_st_q.u.rob_idx));
  wire        spec_ld_flushed   = init_we || (do_flush && rob_fl(flush_rng, spec_ld_q.u.rob_idx));
  wire        spec_ld2_flushed  = init_we || (do_flush && rob_fl(flush_rng, spec_ld2_q.u.rob_idx));
  wire        spec_st_flushed   = init_we || (do_flush && rob_fl(flush_rng, spec_st_q.u.rob_idx));
  wire        ld_miss_elig      = agu_ld_tlb_miss && !agu_ld_cross && !exm_ld_from_spec_q && !exm_ld_flushed;
  wire        st_miss_elig      = agu_st_tlb_miss && !agu_st_cross && !agu_st_is_probe && !exm_st_from_spec_q && !exm_st_flushed;
  wire        ld_park_take      = ld_miss_elig && !spec_ld_v_q && !spec_ld2_v_q;
  wire        st_park_take      = st_miss_elig && !spec_st_v_q;
  wire        ld_park2_take     = ld_miss_elig && spec_ld_v_q && !spec_ld2_v_q;
  wire        ld_spec_take      = ld_park_take || ld_park2_take;
  wire        st_spec_take      = st_park_take;
  assign agu_st_en        = exm_st_q.valid && !agu_st_is_probe;
  assign agu_st_valid     = exm_st_q.valid && !agu_st_is_probe && !agu_st_fault && !agu_st_tlb_miss &&
                            !(do_flush && rob_fl(flush_rng, exm_st_q.u.rob_idx));
  assign agu_st_sq_idx    = exm_st_q.u.sq_idx;
  assign agu_st_addr      = pg_en ? mmu_d_st_paddr : agu_st_lin_w;
  wire [31:0] agu_st_np_px    = agu_st_w64 ? {agu_st_off_px[12] ? agu_st_pg_p1 : agu_st_lin_w[31:12], agu_st_off_px[11:0]} : agu_st_p3_eff;
  assign agu_st_addr_px   = pg_en ? {agu_st_off_px[12] ? mmu_d_st_pfn_p1 : mmu_d_st_paddr[31:12], agu_st_off_px[11:0]}
                                  : agu_st_np_px;
  assign agu_st_fpd       = (exm_st_q.u.cc == 4'd8);
  assign agu_st_cross_out = agu_st_cross;
  assign agu_st_pfn1      = pg_en ? (agu_st_cross ? mmu_d_st_pfn1 : mmu_d_st_pfn_p1)
                                  : agu_st_pg_p1;
  assign agu_st_wdata     = exm_st_q.u.rs2_hi8 ? {24'd0, exm_st_b[15:8]} : exm_st_b;

  // Port 3A: x87 FPU Pipe 0 (ADD/SUB/MISC/CMP/FNSTSW)
  wire [31:0] exf0_int_val = sel_byp_int(exf0_q.byp_int, exf0_q.vint);
  assign fpu0_req_valid        = exf0_q.valid && !(do_flush && rob_fl(flush_rng, exf0_q.u.rob_idx));
  assign fpu0_req_op           = exf0_q.u.op;
  assign fpu0_req_cc           = exf0_q.u.cc;
  assign fpu0_req_fpcw_mode    = exf0_fpcw_q;
  assign fpu0_req_rob_idx      = exf0_q.u.rob_idx;
  assign fpu0_req_fprd         = exf0_q.u.fprd;
  assign fpu0_req_fprd_en      = exf0_q.u.fprd_en;
  assign fpu0_req_fpcc_dst     = exf0_q.u.fpcc_dst;
  assign fpu0_req_fp_writes_cc = exf0_q.u.fp_writes_cc;
  assign fpu0_req_prd          = exf0_q.u.prd;
  assign fpu0_req_prd_en       = exf0_q.u.prd_en;
  assign fpu0_req_fp_top       = exf0_q.u.fp_top_snap;
  assign fpu0_req_fpcc_in      = exf0_q.fpcc;
  assign fpu0_req_int_old      = exf0_int_val;
  assign fpu0_req_width        = exf0_q.u.width;
  assign fpu0_req_fnx          = exf0_q.u.scale[0];
  assign fpu0_req_use_imm      = exf0_q.u.use_imm;
  assign fpu0_req_imm8         = exf0_q.u.imm[7:0];
  assign fpu0_req_fa           = exf0_q.fa;
  assign fpu0_req_fb           = exf0_q.fb;
  assign fpu0_req_bypa         = exf0_q.bypa;
  assign fpu0_req_bypb         = exf0_q.bypb;

  // Port 3B: x87 FPU Pipe 1 (MUL/DIV/SQRT/PACK)
  assign fpu1_req_valid        = exf1_q.valid && !(do_flush && rob_fl(flush_rng, exf1_q.u.rob_idx));
  assign fpu1_req_op           = exf1_q.u.op;
  assign fpu1_req_cc           = exf1_q.u.cc;
  assign fpu1_req_fpcw_mode    = exf1_fpcw_q;
  assign fpu1_req_rob_idx      = exf1_q.u.rob_idx;
  assign fpu1_req_fprd         = exf1_q.u.fprd;
  assign fpu1_req_fprd_en      = exf1_q.u.fprd_en;
  assign fpu1_req_fpcc_dst     = exf1_q.u.fpcc_dst;
  assign fpu1_req_fp_writes_cc = exf1_q.u.fp_writes_cc;
  assign fpu1_req_prd          = exf1_q.u.prd;
  assign fpu1_req_prd_en       = exf1_q.u.prd_en;
  assign fpu1_req_sq           = exf1_q.u.sq_idx;
  assign fpu1_req_pks          = exf1_pks_q;
  assign fpu1_req_width        = exf1_q.u.width;
  assign fpu1_req_fnx          = exf1_q.u.scale[0];
  assign fpu1_req_use_imm      = exf1_q.u.use_imm;
  assign fpu1_req_imm8         = exf1_q.u.imm[7:0];
  assign fpu1_req_fa           = exf1_q.fa;
  assign fpu1_req_fb           = exf1_q.fb;
  assign fpu1_req_bypa         = exf1_q.bypa;
  assign fpu1_req_bypb         = exf1_q.bypb;

  // --------------------------------------------------------------------------
  // 7. ROB-Head FU_SYS 2-Stage Pipelined Execution (breaks rob_head->int_prf->io->aux_q!)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic                 valid;
    uop_op_t              op;
    width_t               width;
    logic [ROB_BITS-1:0]  rob_idx;
    logic [PRF_BITS-1:0]  prd;
    logic                 prd_en;
    logic [CKPT_BITS-1:0] ckpt_id;
    logic [31:0]          next_pc;
    logic [31:0]          v1;
    logic [15:0]          port;
  } sys_stage_t;

  sys_stage_t  sys_q;
  rob_info_t   rob_h0;
  logic        sys_launch;
  logic        sys_fire, sys_flush, sys_wb_en;
  logic [31:0] sys_wb_data;
  logic        sys_set_halt;

  assign rob_h0          = ret_info[0];
  wire   rob_h0_valid    = rob_valid_v[rob_head[ROB_BITS-1:0]];
  wire   rob_h0_done     = rob_done_v[rob_head[ROB_BITS-1:0]];
  wire   rob_h0_exc      = rob_exc_v[rob_head[ROB_BITS-1:0]];
  assign dbg_rob_cnt     = rob_cnt;

  // Multi-uop Atomic Commit Forward Scanner (pure FF scan up to 16 uops; 0 path when sys_mode == 0!)
  logic                scan_ok_c, scan_sys_pre_c, scan_exc_c, scan_undone_v_c;
  logic [1:0]          scan_exc_code_c;
  logic [ROB_BITS-1:0] scan_exc_rob_c, scan_undone_idx_c;
  always_comb begin
    logic                stop;
    logic [ROB_BITS-1:0] idx;
    scan_ok_c         = 1'b0;
    scan_sys_pre_c    = 1'b0;
    scan_exc_c        = 1'b0;
    scan_exc_code_c   = 2'd0;
    scan_exc_rob_c    = '0;
    scan_undone_v_c   = 1'b0;
    scan_undone_idx_c = '0;
    stop              = 1'b0;
    idx               = '0;
    if (sys_mode && !in_atomic_ret_q && !sys_u_active_q && !sys_u_req_v_q && !mmu_dw_req_q && !mmu_dw_busy) begin
      for (int j = 0; j < 16; j++) begin
        if (!stop) begin                                                 // (behind the last entry: not valid, the scan ends)
          idx = ROB_BITS'(rob_head + (ROB_BITS+1)'(j));
          if (rob_valid_v[idx] && rob_done_v[idx]) begin
            if (mem_viol_pend_q && (idx == mem_viol_rob_q)) begin
              stop = 1'b1;
            end else if (rob_exc_v[idx]) begin
              scan_exc_c      = 1'b1;
              scan_exc_code_c = rob_exc_code[idx];
              scan_exc_rob_c  = idx;
              stop            = 1'b1;
            end else if (rob_last_v[idx]) begin
              scan_ok_c = 1'b1;
              stop      = 1'b1;
            end else if (j == 15) begin
              // Fallback for >16 uop ENTER with deep nesting: allow forward progress once first 16 are clean
              scan_ok_c = 1'b1;
              stop      = 1'b1;
            end
          end else if (rob_valid_v[idx] && rob_sys_v[idx]) begin
            if (j > 0) scan_sys_pre_c = 1'b1;
            stop = 1'b1;
          end else begin
            if (rob_valid_v[idx]) begin
              scan_undone_v_c   = 1'b1;
              scan_undone_idx_c = idx;
            end
            stop = 1'b1;
          end
        end
      end
    end
  end

  // Look-ahead for back-to-back long instructions (REP groups, far calls, ...): fin_q[i] = every uop from slot i up to
  // the end of its x86 instruction is done and fault-free (3 slots per cycle ripple; uops never become un-done, a flush
  // clears everything). The scanner above needs one cycle without retirement per instruction, fin_q needs none.
  logic [ROB_SIZE-1:0] fin_q;
  wire  [ROB_SIZE-1:0] fin_ok_w = rob_valid_v & rob_done_v & ~rob_exc_v;
  always_ff @(posedge clk) begin
    if (rst || !sys_mode || do_flush || init_we) fin_q <= '0;
    else
      for (int i = 0; i < ROB_SIZE; i++)
        fin_q[i] <= fin_ok_w[i] && (rob_last_v[i] ||
                    (fin_ok_w[ROB_BITS'(i + 1)] && (rob_last_v[ROB_BITS'(i + 1)] ||
                    (fin_ok_w[ROB_BITS'(i + 2)] && (rob_last_v[ROB_BITS'(i + 2)] || fin_q[ROB_BITS'(i + 3)])))));
  end
  wire fin_h0_ok = fin_q[rob_head[ROB_BITS-1:0]] && !mem_viol_valid && !mem_viol_pend_q;

  // ROB-Head u_sys & u_mmu Launch Conditions (strictly after pure-FF quiesce, ex0/ld/st, ret_q, SQ, L1D, MMIO, aux_q!)
  wire sys_u_in_flight = sys_u_active_q || sys_u_req_v_q || sys_unit_busy || sys_unit_done;
  wire [1:0]          eff_exc_code    = rob_h0_exc ? rob_exc_code[rob_head[ROB_BITS-1:0]] : scan_exc_code_q;
  wire [ROB_BITS-1:0] eff_exc_rob     = rob_h0_exc ? rob_head[ROB_BITS-1:0]               : scan_exc_rob_q;
  wire                eff_is_tlb_walk = (eff_exc_code == 2'd3);
  wire sys_h0_srdy   = (!rob_h0.prs1_en || int_ready[rob_h0.prs1]) &&
                       (!rob_h0.prs2_en || int_ready[rob_h0.prs2]);
  wire sys_h0_is_u_sys = (rob_h0.op == UOP_SYS_OP) || (rob_h0.op == UOP_FP_CPY) ||          // (a copy that the renaming has done is done)
                         (sys_mode && (rob_h0.op inside {UOP_FAULT, UOP_HLT, UOP_IN, UOP_OUT}));
  // Segment load for the system unit: it failed in the pipeline, or a cached descriptor has been overwritten since it was looked up
  wire seg_stale       = seg_stale_q || seg_kill;
  wire rob_h0_seg_slow = (rob_h0.op == UOP_SEGLD) && (rob_h0_done ? seg_stale : rob_sys_v[rob_head[ROB_BITS-1:0]]);
  wire sys_h0_committed_se = (rob_cnt != '0) && rob_h0_valid && rob_h0_done &&
                             rob_sys_v[rob_head[ROB_BITS-1:0]];
  // Pure-FF quiesce stage: freeze all 7 IQs + dispatch via sys_quiesce_q BEFORE launching u_sys/u_mmu!
  // Cuts the 40-level u_alu0/br_taken -> pipe_freeze_sys -> ex0_q path down to 1 LUT AND guarantees
  // ex0_q/exm_ld_q/exm_st_q drain completely (so br_res_c.valid == 0) before u_sys/u_mmu starts!
  wire sys_u_want_quiesce = !halted && !do_flush && !init_we && !(dbg_step_mode && step_done_q) &&
                            (smc_st == SMC_IDLE) && !sys_u_in_flight &&
                            !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done && !mmu_if_pf_pulse &&
                            (rob_cnt != '0) && rob_h0_valid &&
                            ((sys_mode && intr_rdy && !begun_insn && !in_atomic_ret_q && !sys_h0_committed_se) ||
                             (sys_mode && (rob_h0_exc || scan_exc_q) && !(dbg_step_mode && (rob_h0.pc != init_entry_pc))) ||
                             (sys_mode && !rob_h0_done && (rob_h0.op == UOP_FAULT) && !(dbg_step_mode && (rob_h0.pc != init_entry_pc))) ||
                             (((rob_h0.is_sys && !rob_h0_done && sys_h0_is_u_sys) || rob_h0_seg_slow) && sys_h0_srdy && !(dbg_step_mode && (rob_h0.pc != init_entry_pc))));
  // v6.3: Deferred mem_viol — check if at least 1 complete x86 instruction is strictly older than mem_viol_rob_q!
  logic mv_has_older_insn;
  always_comb begin
    logic [ROB_BITS-1:0] mv_age;
    mv_age            = mem_viol_rob_q - rob_head[ROB_BITS-1:0];
    mv_has_older_insn = (mv_age >= ROB_BITS'(16));
    for (int j = 0; j < 16; j++) begin
      if ((ROB_BITS'(j) < mv_age) && rob_last_v[ROB_BITS'(rob_head + (ROB_BITS+1)'(j))])
        mv_has_older_insn = 1'b1;
    end
  end

  wire sys_drain_rdy = sys_quiesce_q && !ss_block && !mmio_rob_head_v_q && !ex0_q.valid && !exm_ld_q.valid && !exm_st_q.valid &&
                       !agu_ld_exc_v_q && !agu_st_exc_v_q &&
                       !spec_any_active &&
                       !halted && !do_flush && !init_we &&
                       !(dbg_step_mode && step_done_q) && (smc_st == SMC_IDLE) &&
                       (!smc_inval_pend_q || begun_insn) && (!smc_inval_in || begun_insn) &&
                       (!mem_viol_valid || mid_insn_q) &&
                       (!mem_viol_pend_q || mv_has_older_insn || mid_insn_q) &&
                       !sys_q.valid && !sys_wb_pending_q &&
                       !sys_u_in_flight &&
                       !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done && !mmu_if_pf_pulse &&
                       sq_empty && !l1d_busy_in && aux_idle &&
                       !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid;
  wire sys_u_launch_intr  = sys_drain_rdy && sys_mode && intr_rdy &&
                            !begun_insn && !in_atomic_ret_q && !sys_h0_committed_se &&
                            (rob_cnt != '0) && rob_h0_valid;
  wire mmu_dw_launch      = sys_drain_rdy && !sys_u_launch_intr && sys_mode &&
                            (rob_cnt != '0) && rob_h0_valid && (rob_h0_exc || scan_exc_q) && eff_is_tlb_walk &&
                            !(dbg_step_mode && (rob_h0.pc != init_entry_pc));
  wire rob_h0_is_rep4     = (rob_h0.op == UOP_JCC) && rob_h0.prs1_en && (rob_h0.cc == 4'd2) &&
                            !rob_last_v[rob_head[ROB_BITS-1:0]];
  wire sys_exc_go         = sys_drain_rdy && !sys_u_launch_intr && !mmu_dw_launch && sys_mode &&
                            (rob_cnt != '0) && rob_h0_valid && (rob_h0_exc || scan_exc_q) && !eff_is_tlb_walk &&
                            !(dbg_step_mode && (rob_h0.pc != init_entry_pc));
  wire sys_u_launch_exc   = sys_exc_go && !rob_h0_is_rep4;
  // Segment fault inside a 4x REP group: replay it one iteration at a time, so that the fault is taken with the exact
  // ESI/EDI/ECX (same as for page faults, rep4_pf_downgrade)
  wire rep4_sf_fire       = sys_exc_go && rob_h0_is_rep4;
  wire sys_u_launch_fault = sys_drain_rdy && !sys_u_launch_intr && !mmu_dw_launch && !sys_u_launch_exc &&
                            sys_mode && (rob_cnt != '0) && rob_h0_valid && !rob_h0_done &&
                            (rob_h0.op == UOP_FAULT) &&
                            !(dbg_step_mode && (rob_h0.pc != init_entry_pc));
  wire sys_u_launch_op    = sys_drain_rdy && !sys_u_launch_intr && !mmu_dw_launch && !sys_u_launch_exc && !sys_u_launch_fault &&
                            (rob_cnt != '0) && rob_h0_valid &&
                            ((rob_h0.is_sys && !rob_h0_done && sys_h0_is_u_sys) || rob_h0_seg_slow) && sys_h0_srdy &&
                            !(dbg_step_mode && (rob_h0.pc != init_entry_pc));
  wire sys_u_launch_any   = sys_u_launch_intr || sys_u_launch_exc || sys_u_launch_fault || sys_u_launch_op;
  wire pipe_freeze_sys    = sys_quiesce_q || sys_u_in_flight || mmu_dw_req_q || mmu_dw_busy || mmu_dw_done;
  wire mmio_h0_undone     = (rob_cnt != '0) && rob_valid_v[rob_head[ROB_BITS-1:0]] && !rob_done_v[rob_head[ROB_BITS-1:0]];
  // Registered mmio_rob_head_q / mmio_rob_head_v_q cuts the cross-Pblock u_be/u_sys -> u_lsu MMIO path!
  // Requiring sq_empty && !l1d_busy_in && !mmio_ext_block && (ret_cnt==0) prevents SMC/DMA/sys overlap!
  wire [ROB_BITS-1:0] mmio_rob_head_c   = (!sys_mode || mmio_h0_undone) ? rob_head[ROB_BITS-1:0] : scan_undone_idx_q;
  wire                mmio_rob_head_v_c = !ss_block && sq_empty && !l1d_busy_in && !mmio_ext_block && (ret_cnt == 2'd0) &&
                            !do_flush && !init_we && (smc_st == SMC_IDLE) &&
                            !(smc_inval_pend_q && !begun_insn) && !(smc_inval_in && !begun_insn) &&
                            !(mem_viol_valid && !mid_insn_q) &&
                            !(mem_viol_pend_q && !mv_has_older_insn && !mid_insn_q) &&
                            !sys_q.valid && !sys_quiesce_q && !sys_u_want_quiesce &&
                            !sys_u_launch_any && !mmu_dw_launch && !sys_u_in_flight &&
                            !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done && !mmu_if_pf_pulse &&
                            !agu_ld_exc_v_q && !agu_st_exc_v_q &&
                            (!sys_mode
                              ? ((rob_cnt != '0) && rob_valid_v[rob_head[ROB_BITS-1:0]])
                              : ((mmio_h0_undone || scan_undone_v_q) &&
                                 !(intr_rdy && !begun_insn && !in_atomic_ret_q && !sys_h0_committed_se) &&
                                 !(rob_h0_exc || scan_exc_q)));
  assign mmio_rob_head    = mmio_rob_head_q;
  assign mmio_rob_head_v  = mmio_rob_head_v_q;
  always_ff @(posedge clk) rob_has_sys <= |(rob_valid_v & rob_sys_v);
  assign pmu_flush_cyc    = do_flush;
  assign pmu_flush_vec    = pmu_flush_vec_q;
  wire rep4_pf_downgrade  = mmu_dw_done && mmu_dw_fault && rob_h0_is_rep4;
  wire mmu_retry_flush    = (mmu_dw_done && (!mmu_dw_fault || rep4_pf_downgrade)) || rep4_sf_fire;

  wire sys_u_temp_in_fire = sys_unit_done && !sys_done_faulted && !sys_done_redirect && sys_u_is_temp_in_q;
  wire sys_u_popf_fire    = sys_unit_done && !sys_done_faulted && !sys_done_redirect && sys_u_is_popf_q;
  wire sys_u_aux_fire     = sys_u_temp_in_fire || sys_u_popf_fire;
  wire sys_u_flush_fire   = sys_unit_done && !sys_done_set_halt &&
                            (sys_done_faulted || sys_done_redirect || !sys_u_is_temp_io_q);
  wire [31:0] sys_io_in_hi     = sys_u_in_merge_q ? sys_u_req_v1_q : 32'd0;
  // Results that go into the auxiliary queue in this clock, in this order
  wire        aux_ap0         = muldiv_wb.valid && !muldiv_byp_v;
  wire        aux_ap1         = fp_wb0.valid && fp_wb0.prd_en && !fp0_byp_v;
  wire        aux_ap4         = (sys_fire && sys_wb_en) || sys_u_aux_fire;
  wire [31:0] sys_io_in_masked = (sys_u_width_q == W8)  ? {sys_io_in_hi[31:8],  sys_io_in_data[7:0]} :
                                 (sys_u_width_q == W16) ? {sys_io_in_hi[31:16], sys_io_in_data[15:0]} : sys_io_in_data;

  // Stage 1: Launch fast ROB-head FU_SYS op (CLD/STD, and !sys_mode IN/OUT/HLT/FAULT) into pure-FF sys_q
  always_comb begin
    sys_launch = 1'b0;
    if (!halted && !do_flush && !init_we && (smc_st == SMC_IDLE) && !(dbg_step_mode && step_done_q) &&
        (!mem_viol_pend_q || mv_has_older_insn || mid_insn_q) && !sys_wb_pending_q && !sys_q.valid &&
        !ret_q[0].valid && !ret_q[1].valid &&
        !(sys_mode && intr_rdy && !begun_insn && !in_atomic_ret_q) &&
        !sys_u_active_q && !sys_u_req_v_q && !sys_unit_busy && !sys_unit_done &&
        !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done && !ss_block &&
        (rob_cnt != '0) && rob_h0_valid && rob_h0.is_sys && !rob_h0_done && !sys_h0_is_u_sys && sys_h0_srdy &&
        !(dbg_step_mode && (rob_h0.pc != init_entry_pc))) begin
      case (rob_h0.op)
        UOP_IN:
          if (aux_cnt <= 4'd2) sys_launch = 1'b1;
        UOP_HLT, UOP_FAULT:
          if (sq_empty && aux_idle && !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid)
            sys_launch = 1'b1;
        default:
          sys_launch = 1'b1;
      endcase
    end
  end

  // Stage 2: Execute fast FU_SYS purely from FF sys_q (separate IO cmd from io_rdata -> no UNOPTFLAT!)
  always_comb begin
    sys_fire     = 1'b0;
    sys_flush    = 1'b0;
    sys_wb_en    = 1'b0;
    sys_set_halt = 1'b0;
    io_rd        = 1'b0;
    io_wr        = 1'b0;
    io_port      = sys_q.port;
    io_wdata     = sys_q.v1;

    if (sys_q.valid && !do_flush) begin
      sys_fire = 1'b1;
      case (sys_q.op)
        UOP_CLD, UOP_STD:   sys_flush = ((sys_q.op == UOP_STD) != df_flag);
        UOP_IN:             begin io_rd = 1'b1; sys_wb_en = sys_q.prd_en; end
        UOP_OUT:            io_wr = 1'b1;
        UOP_HLT, UOP_FAULT: sys_set_halt = 1'b1;
        default:            ;
      endcase
    end
  end

  always_comb begin
    sys_wb_data = 32'd0;
    if (sys_q.op == UOP_IN) begin
      case (sys_q.width)
        W8:      sys_wb_data = {sys_q.v1[31:8],  io_rdata[7:0]};
        W16:     sys_wb_data = {sys_q.v1[31:16], io_rdata[15:0]};
        default: sys_wb_data = io_rdata;
      endcase
    end
  end

  // Precise ROB-head Memory Ordering Violation / u_sys / Init Flush (reuses Commit RAT rollback!)
  // Do NOT gate on !rob_h0.is_fused (causes 3-way circular deadlock with intr_rdy + mem_viol_pend_q!);
  // instead guard !sys_h0_committed_se so committed I/O side effects retire before flushing!
  wire mem_viol_flush_fire  = !halted && !do_flush && !init_we && (smc_st == SMC_IDLE) && !ss_block &&
                              !sys_u_active_q && !sys_u_req_v_q && !sys_unit_busy && !sys_unit_done &&
                              !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done &&
                              mem_viol_pend_q && !mv_has_older_insn && !mid_insn_q && !sys_h0_committed_se &&
                              (rob_cnt != '0) && !sys_q.valid && !sys_wb_pending_q &&
                              !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid;
  wire ssb_flush_fire       = ssb_pend_q && ssb_rdy_q && !halted && !do_flush && !init_we && !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid;
  wire full_arch_flush_fire = smc_flush_fire || mem_viol_flush_fire || mmu_retry_flush || sys_u_flush_fire || ssb_flush_fire || init_we;

  // Next cycle's flush range from pure FFs (rob_head, sys_q.rob_idx, ex0_q.u.rob_idx)
  flush_rng_t next_flush_rng_c;
  always_comb begin
    next_flush_rng_c.all = full_arch_flush_fire;
    next_flush_rng_c.br  = (sys_fire && sys_flush) ? sys_q.rob_idx : ex0_q.u.rob_idx;
    next_flush_rng_c.hd  = rob_head[ROB_BITS-1:0];
    next_flush_rng_c.wr  = (next_flush_rng_c.br >= next_flush_rng_c.hd);
  end

  // Unified Flush Signal (100% 0-LUT pure FFs: do_flush_q, redirect_valid_q, lsu_flush_q, flush_mask_q!)
  wire next_do_flush_c = full_arch_flush_fire ||
                         ((smc_st == SMC_IDLE) && !sys_u_in_flight && !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done &&
                          ((sys_fire && sys_flush) ||
                           (br_res_c.valid && br_res_c.mispredict && !(do_flush && rob_fl(flush_rng, br_res_c.rob_idx)))));

  always_comb begin
    do_flush = do_flush_q;
    if (sys_flush_q) begin
      flush_br_rob  = sys_flush_rob_q;
      flush_ckpt_id = sys_flush_ckpt_q;
      flush_target  = sys_flush_tgt_q;
    end else if (br_misp_flush) begin
      flush_br_rob  = br_res_q.rob_idx;
      flush_ckpt_id = br_res_q.ckpt_id;
      flush_target  = br_res_q.target;
    end else begin
      flush_br_rob  = '0;
      flush_ckpt_id = '0;
      flush_target  = 32'd0;
    end
    flush_rng = flush_rng_q;       // (all users gate rob_fl() with do_flush / flush)
  end

  wire ckpt_t flush_ckpt_rd = ckpt_t'(ckpt_mem[flush_ckpt_id]);
  logic                 ckpt_we_q;
  logic [CKPT_BITS-1:0] ckpt_wa_q;
  logic [CKPT_W-1:0]    ckpt_wd_q;
  always_ff @(posedge clk) begin
    ckpt_we_q <= !rst && disp_accept[0] && disp_ckpt_we;
    ckpt_wa_q <= disp_ckpt_id;
    ckpt_wd_q <= CKPT_W'(disp_ckpt_val);
`ifdef SIMULATION
    if (!rst && do_flush && !smc_flush_q && ckpt_we_q && (ckpt_wa_q == flush_ckpt_id)) $fatal(1, "checkpoint %0d is read in the clock in which it is written", flush_ckpt_id);
`endif
  end
  assign redirect_valid          = redirect_valid_q;
  assign redirect_pc             = redirect_pc_q;
  assign redirect_rep_1x_out     = redirect_rep_1x_q;
  assign redirect_rep_bypass_out = redirect_rep_bypass_q;
  assign redirect_rep_rem_v_out  = redirect_rep_rem_v_q;
  assign redirect_rep_rem_out    = redirect_rep_rem_q;
  assign ex_br_out        = (sys_flush_q || smc_flush_q) ? '0 : br_res_q;
  assign lsu_flush        = lsu_flush_q;
  assign lsu_flush_rng    = flush_rng_lsu_q;
  assign fpu_flush_rng    = flush_rng_fpu_q;
  assign lsu_ckpt_lq_tail = flush_ckpt_rd.lq_tail;
  assign lsu_ckpt_sq_tail = flush_ckpt_rd.sq_tail;

  // --------------------------------------------------------------------------
  // 8. Split Issue Queue Select (7 queues: ALU0, ALU1, ALU2, LD, ST, FP0, FP1)
  // --------------------------------------------------------------------------
  logic       sel0_v, sel1_v, sel2_v, sel_ld_v, sel_st_v, self0_v, self1_v;
  logic       pk_alu0_v, pk_alu1_v, pk_alu2_v, pk_ld_v, pk_st_v, pk_f0_v, pk_f1_v;
  logic [2:0] pk_alu0_i, pk_alu1_i, pk_alu2_i, pk_ld_i, pk_st_i;
  logic [2:0] pk_f0_i, pk_f1_i;
  logic [2:0] sel0_i, sel1_i, sel2_i, sel_ld_i, sel_st_i;
  logic [2:0] self0_i, self1_i;

  function automatic logic is_div_op(input uop_op_t o);
    return (o inside {UOP_DIV_PREP, UOP_DIV_Q, UOP_IDIV_Q, UOP_DIV_R, UOP_IDIV_R,
                      UOP_SHLD_CL, UOP_SHRD_CL});
  endfunction
  function automatic logic is_div_light(input uop_op_t o);
    return (o inside {UOP_DIV_PREP, UOP_DIV_R, UOP_IDIV_R});
  endfunction

  function automatic logic [3:0] lsb8(input logic [7:0] m);
    if      (m[0]) return 4'b1000;
    else if (m[1]) return 4'b1001;
    else if (m[2]) return 4'b1010;
    else if (m[3]) return 4'b1011;
    else if (m[4]) return 4'b1100;
    else if (m[5]) return 4'b1101;
    else if (m[6]) return 4'b1110;
    else if (m[7]) return 4'b1111;
    else           return 4'b0000;
  endfunction

  function automatic logic [3:0] msb8(input logic [7:0] m);
    if      (m[7]) return 4'b1111;
    else if (m[6]) return 4'b1110;
    else if (m[5]) return 4'b1101;
    else if (m[4]) return 4'b1100;
    else if (m[3]) return 4'b1011;
    else if (m[2]) return 4'b1010;
    else if (m[1]) return 4'b1001;
    else if (m[0]) return 4'b1000;
    else           return 4'b0000;
  endfunction

  // C1 (v6.4): Gate post-select ONLY on sel*_v (completely breaks u_sys/st_q -> ex*_q[v1]/D 23-LL path!)
  wire pipe_issue_en        = !do_flush && !pipe_freeze_sys;

  // Select ready from IQ_ALU0 (3-LUT alternating picker; pure-FF ld_s2_cancel_q stops gen-2 poison!)
  logic [7:0] alu0_cand;
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      alu0_cand[i] = iq_alu0[i].valid && iq_alu0[i].rdy1 &&
                iq_alu0[i].rdy2 && iq_alu0[i].rdy_flg && iq_alu0[i].rdy_cf &&
                !(ld_s2_cancel_q[0] && (iq_alu0[i].g2_1 || iq_alu0[i].g2_2 || iq_alu0[i].g2_flg || iq_alu0[i].g2_cf));
    end
  end
  assign sel0_v = pk_alu0_v && pipe_issue_en;
  assign sel0_i = pk_alu0_i;

  // Select ready from IQ_ALU1. Divide uops (PREP latches the high half, Q computes, R reads the cached remainder) and
  // SHLD/SHRD CL share one unit with internal state: they issue in program order among themselves, but speculatively
  // (a flush aborts a wrong-path divide via flush_mask; #DE is taken when the instruction reaches the ROB head).
  // alu1_blk_q[i]: entry i has to wait, for an older one of them or for the unit (prepared one clock ahead, below)
  logic [7:0] alu1_cand;
  logic [7:0] alu1_div_w, alu1_div_old, alu1_div_nxt, alu1_blk_q;
  always_comb for (int i = 0; i < 8; i++) alu1_div_w[i] = iq_alu1[i].valid && iq_alu1[i].is_div;
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      alu1_cand[i] = iq_alu1[i].valid && iq_alu1[i].rdy1 &&
                iq_alu1[i].rdy2 && iq_alu1[i].rdy_flg && iq_alu1[i].rdy_cf && !alu1_blk_q[i] &&
                !((iq_alu1[i].u.fu == FU_MUL) && aux_hi_q) &&
                !(ld_s2_cancel_q[1] && (iq_alu1[i].g2_1 || iq_alu1[i].g2_2 || iq_alu1[i].g2_flg || iq_alu1[i].g2_cf));
    end
  end
  assign sel1_v = pk_alu1_v && pipe_issue_en;
  assign sel1_i = pk_alu1_i;

  // Select ready from IQ_ALU2 (3rd parallel 1-cycle Integer ALU + OoO FLDCW/FNSTCW!)
  // (PUSHFD behind an older CLI, STI or POPF (is_div here) waits for the head of the ROB. Compared one clock ahead, in alu2_head_q: once at the head, it stays
  // there until it has been executed; it issues a clock later than it could.)
  logic [7:0] alu2_cand, alu2_head_q;
  always_ff @(posedge clk) for (int i = 0; i < 8; i++) alu2_head_q[i] <= iq_alu2[i].valid && (iq_alu2[i].u.rob_idx == rob_head_iq1_q);
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst) for (int i = 0; i < 8; i++)
    if (iq_alu2[i].valid && iq_alu2[i].is_div && alu2_head_q[i] && (iq_alu2[i].u.rob_idx != rob_head_iq1_q)) $fatal(1, "IQ_ALU2 entry %0d: not at the head of the ROB", i);
`endif
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      alu2_cand[i] = iq_alu2[i].valid && iq_alu2[i].rdy1 &&
                iq_alu2[i].rdy2 && iq_alu2[i].rdy_flg && iq_alu2[i].rdy_cf && iq_alu2[i].rdy_cw &&
                (!iq_alu2[i].is_div || alu2_head_q[i]) &&
                !(ld_s2_cancel_q[2] && (iq_alu2[i].g2_1 || iq_alu2[i].g2_2 || iq_alu2[i].g2_flg || iq_alu2[i].g2_cf));
    end
  end
  assign sel2_v = pk_alu2_v && pipe_issue_en;
  assign sel2_i = pk_alu2_i;

  // Select ready from IQ_LD / IQ_ST (oldest-first age matrix)
  logic [7:0] ld_cand, st_cand;
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      ld_cand[i] = iq_ld[i].valid && iq_ld[i].rdy1 && iq_ld[i].rdy2 && iq_ld[i].rdy_cw &&
                   !(ld_s2_cancel_q[3] && (iq_ld[i].g2_1 || iq_ld[i].g2_2));
      st_cand[i] = iq_st[i].valid && iq_st[i].rdy1 && iq_st[i].rdy2 && iq_st[i].rdy_cw &&
                   !(ld_s2_cancel_q[4] && (iq_st[i].g2_1 || iq_st[i].g2_2));
    end
  end
  assign sel_ld_v = pk_ld_v && pipe_issue_en && !spec_any_active;
  assign sel_ld_i = pk_ld_i;
  assign sel_st_v = pk_st_v && pipe_issue_en && !spec_any_active;
  assign sel_st_i = pk_st_i;

  // Select ready from IQ_FP0 & IQ_FP1 (oldest-first age matrix, 4 entries each)
  logic [IQ_FP_SZ-1:0] fp0_cand, fp1_cand;
  always_comb begin
    for (int i = 0; i < IQ_FP_SZ; i++) begin
      fp0_cand[i] = iq_fp0[i].valid &&
                    iq_fp0[i].rdy_fa && iq_fp0[i].rdy_fb &&
                    iq_fp0[i].rdy_cc && iq_fp0[i].rdy_int && iq_fp0[i].rdy_cw &&
                    !(ld_s2_cancel_q[5] && iq_fp0[i].g2_int);
      fp1_cand[i] = iq_fp1[i].valid &&
                    iq_fp1[i].rdy_fa && iq_fp1[i].rdy_fb &&
                    iq_fp1[i].rdy_cw &&
                    (!iq_fp1[i].is_ds || !fp_ds_flight_q);
    end
  end
  // No place for another integer result, or an operand of a load that did not come in time: looked at behind the choice (the chosen operation waits then, and with
  // it the younger ones of its pipe: rare). Before it, these flip-flops were the start of the longest ways through payload, register file and bypass.
  logic [IQ_FP_SZ-1:0] fp0_hold, fp1_hold;
  always_comb
    for (int i = 0; i < IQ_FP_SZ; i++) begin
      fp0_hold[i] = (iq_fp0[i].u.prd_en && fp0_int_stall_q) || ((iq_fp0[i].spec_fa || iq_fp0[i].spec_fb) && !ld_fpw_ok);
      fp1_hold[i] = (iq_fp1[i].u.prd_en && fp1_int_stall_q) || ((iq_fp1[i].spec_fa || iq_fp1[i].spec_fb) && !ld_fpw_ok);
    end
  assign self0_v = pk_f0_v && pipe_issue_en && !fpu0_stall_q && !fp0_hold[pk_f0_i];
  assign self0_i = pk_f0_i;
  assign self1_v = pk_f1_v && pipe_issue_en && !fpu1_stall_q && !fp1_hold[pk_f1_i];
  assign self1_i = pk_f1_i;

  // Payload of the issue queues: read only when an entry issues, so it is kept in distributed RAM instead of flip-flops (whose write and read muxes
  // cost some 10 LUTs per bit). One bank per dispatch lane; the entry remembers its lane. The tags (operands, results that are broadcast at issue,
  // ROB index) come from the flip-flops of the entry.
  localparam int IQ_PLW = $bits(ren_uop_t);
  (* ram_style = "distributed" *) logic [IQ_PLW-1:0] iqp_alu0_0 [0:7], iqp_alu0_1 [0:7], iqp_alu0_2 [0:7];
  (* ram_style = "distributed" *) logic [IQ_PLW-1:0] iqp_alu1_0 [0:7], iqp_alu1_1 [0:7], iqp_alu1_2 [0:7];
  (* ram_style = "distributed" *) logic [IQ_PLW-1:0] iqp_alu2_0 [0:7], iqp_alu2_1 [0:7], iqp_alu2_2 [0:7];
  (* ram_style = "distributed" *) logic [IQ_PLW-1:0] iqp_ld_0 [0:7], iqp_ld_1 [0:7], iqp_ld_2 [0:7];
  (* ram_style = "distributed" *) logic [IQ_PLW-1:0] iqp_st_0 [0:7], iqp_st_1 [0:7], iqp_st_2 [0:7];
  (* ram_style = "distributed" *) logic [IQ_PLW-1:0] iqp_fp0_0 [0:7], iqp_fp0_1 [0:7], iqp_fp0_2 [0:7], iqp_fp0_3 [0:7];
  (* ram_style = "distributed" *) logic [IQ_PLW-1:0] iqp_fp1_0 [0:7], iqp_fp1_1 [0:7], iqp_fp1_2 [0:7], iqp_fp1_3 [0:7];
`ifdef SIMULATION
  initial for (int i = 0; i < 8; i++) begin
    iqp_alu0_0[i] = '0; iqp_alu0_1[i] = '0; iqp_alu0_2[i] = '0;
    iqp_alu1_0[i] = '0; iqp_alu1_1[i] = '0; iqp_alu1_2[i] = '0;
    iqp_alu2_0[i] = '0; iqp_alu2_1[i] = '0; iqp_alu2_2[i] = '0;
    iqp_ld_0[i] = '0; iqp_ld_1[i] = '0; iqp_ld_2[i] = '0;
    iqp_st_0[i] = '0; iqp_st_1[i] = '0; iqp_st_2[i] = '0;
    iqp_fp0_0[i] = '0; iqp_fp0_1[i] = '0; iqp_fp0_2[i] = '0; iqp_fp0_3[i] = '0;
    iqp_fp1_0[i] = '0; iqp_fp1_1[i] = '0; iqp_fp1_2[i] = '0; iqp_fp1_3[i] = '0;
  end
`endif
  // Waiting rooms of the two FP queues (iq_wait_ctl). Most of what stood in these queues waited for operands while they held up the dispatch
  localparam int unsigned WF_AW = 4;
  (* ram_style = "distributed" *) logic [IQ_PLW+4:0] iqw_fp0 [0:(1<<WF_AW)-1], iqw_fp1 [0:(1<<WF_AW)-1];
`ifdef SIMULATION
  initial for (int i = 0; i < (1 << WF_AW); i++) begin iqw_fp0[i] = '0; iqw_fp1[i] = '0; end
`endif
  logic [1:0]       iqf0_cap, iqf1_cap;
  logic             wf0_dir, wf1_dir, wf0_some, wf1_some, wf0_push, wf1_push, wf0_x, wf1_x;
  logic [ROB_BITS:0] wf0_pos, wf1_pos;
  logic [WF_AW-1:0] wf0_ra, wf1_ra;
  logic             wf0_adj_q, wf1_adj_q;        // what came last stands behind the branch of the same clock
  ren_uop_t         wf0_u, wf1_u;                // the oldest one, and which of its operands (control word, integer, condition code, B, A) were ready at the dispatch
  logic [4:0]       wf0_rdy, wf1_rdy;
  assign {wf0_rdy, wf0_u} = iqw_fp0[wf0_ra];
  assign {wf1_rdy, wf1_u} = iqw_fp1[wf1_ra];

  ren_uop_t pl_alu0, pl_alu1, pl_alu2, pl_ld, pl_st, pl_fp0, pl_fp1;
  always_comb begin
    pl_alu0 = ren_uop_t'(iq_alu0[sel0_i].ln[1] ? iqp_alu0_2[sel0_i] : iq_alu0[sel0_i].ln[0] ? iqp_alu0_1[sel0_i] : iqp_alu0_0[sel0_i]);
    pl_alu0.prs1 = iq_alu0[sel0_i].u.prs1;
    pl_alu0.prs2 = iq_alu0[sel0_i].u.prs2;
    pl_alu0.pflg_src = iq_alu0[sel0_i].u.pflg_src;
    pl_alu0.pcf_src = iq_alu0[sel0_i].u.pcf_src;
    pl_alu0.rob_idx = iq_alu0[sel0_i].u.rob_idx;
    pl_alu0.prd = iq_alu0[sel0_i].u.prd;
    pl_alu0.prd_en = iq_alu0[sel0_i].u.prd_en;
    pl_alu0.pflg_dst = iq_alu0[sel0_i].u.pflg_dst;
    pl_alu0.writes_flags = iq_alu0[sel0_i].u.writes_flags;
    pl_alu0.pcf_dst = iq_alu0[sel0_i].u.pcf_dst;
    pl_alu0.writes_cf = iq_alu0[sel0_i].u.writes_cf;
    pl_alu1 = ren_uop_t'(iq_alu1[sel1_i].ln[1] ? iqp_alu1_2[sel1_i] : iq_alu1[sel1_i].ln[0] ? iqp_alu1_1[sel1_i] : iqp_alu1_0[sel1_i]);
    pl_alu1.prs1 = iq_alu1[sel1_i].u.prs1;
    pl_alu1.prs2 = iq_alu1[sel1_i].u.prs2;
    pl_alu1.pflg_src = iq_alu1[sel1_i].u.pflg_src;
    pl_alu1.pcf_src = iq_alu1[sel1_i].u.pcf_src;
    pl_alu1.rob_idx = iq_alu1[sel1_i].u.rob_idx;
    pl_alu1.prd = iq_alu1[sel1_i].u.prd;
    pl_alu1.prd_en = iq_alu1[sel1_i].u.prd_en;
    pl_alu1.pflg_dst = iq_alu1[sel1_i].u.pflg_dst;
    pl_alu1.writes_flags = iq_alu1[sel1_i].u.writes_flags;
    pl_alu1.pcf_dst = iq_alu1[sel1_i].u.pcf_dst;
    pl_alu1.writes_cf = iq_alu1[sel1_i].u.writes_cf;
    pl_alu1.fu = iq_alu1[sel1_i].u.fu;
    pl_alu2 = ren_uop_t'(iq_alu2[sel2_i].ln[1] ? iqp_alu2_2[sel2_i] : iq_alu2[sel2_i].ln[0] ? iqp_alu2_1[sel2_i] : iqp_alu2_0[sel2_i]);
    pl_alu2.prs1 = iq_alu2[sel2_i].u.prs1;
    pl_alu2.prs2 = iq_alu2[sel2_i].u.prs2;
    pl_alu2.pflg_src = iq_alu2[sel2_i].u.pflg_src;
    pl_alu2.pcf_src = iq_alu2[sel2_i].u.pcf_src;
    pl_alu2.rob_idx = iq_alu2[sel2_i].u.rob_idx;
    pl_alu2.prd = iq_alu2[sel2_i].u.prd;
    pl_alu2.prd_en = iq_alu2[sel2_i].u.prd_en;
    pl_alu2.pflg_dst = iq_alu2[sel2_i].u.pflg_dst;
    pl_alu2.writes_flags = iq_alu2[sel2_i].u.writes_flags;
    pl_alu2.pcf_dst = iq_alu2[sel2_i].u.pcf_dst;
    pl_alu2.writes_cf = iq_alu2[sel2_i].u.writes_cf;
    pl_alu2.pfpcw_src = iq_alu2[sel2_i].u.pfpcw_src;
    pl_ld = ren_uop_t'(iq_ld[sel_ld_i].ln[1] ? iqp_ld_2[sel_ld_i] : iq_ld[sel_ld_i].ln[0] ? iqp_ld_1[sel_ld_i] : iqp_ld_0[sel_ld_i]);
    pl_ld.prs1 = iq_ld[sel_ld_i].u.prs1;
    pl_ld.prs2 = iq_ld[sel_ld_i].u.prs2;
    pl_ld.pfpcw_src = iq_ld[sel_ld_i].u.pfpcw_src;
    pl_ld.rob_idx = iq_ld[sel_ld_i].u.rob_idx;
    pl_st = ren_uop_t'(iq_st[sel_st_i].ln[1] ? iqp_st_2[sel_st_i] : iq_st[sel_st_i].ln[0] ? iqp_st_1[sel_st_i] : iqp_st_0[sel_st_i]);
    pl_st.prs1 = iq_st[sel_st_i].u.prs1;
    pl_st.prs2 = iq_st[sel_st_i].u.prs2;
    pl_st.pfpcw_src = iq_st[sel_st_i].u.pfpcw_src;
    pl_st.rob_idx = iq_st[sel_st_i].u.rob_idx;
    pl_fp0 = ren_uop_t'(iq_fp0[self0_i].ln[1] ? (iq_fp0[self0_i].ln[0] ? iqp_fp0_3[self0_i] : iqp_fp0_2[self0_i])
                                                     : (iq_fp0[self0_i].ln[0] ? iqp_fp0_1[self0_i] : iqp_fp0_0[self0_i]));
    pl_fp0.fprs1 = iq_fp0[self0_i].u.fprs1;
    pl_fp0.fprs2 = iq_fp0[self0_i].u.fprs2;
    pl_fp0.fpcc_src = iq_fp0[self0_i].u.fpcc_src;
    pl_fp0.prs1 = iq_fp0[self0_i].u.prs1;
    pl_fp0.pfpcw_src = iq_fp0[self0_i].u.pfpcw_src;
    pl_fp0.rob_idx = iq_fp0[self0_i].u.rob_idx;
    pl_fp0.prd_en = iq_fp0[self0_i].u.prd_en;
    pl_fp1 = ren_uop_t'(iq_fp1[self1_i].ln[1] ? (iq_fp1[self1_i].ln[0] ? iqp_fp1_3[self1_i] : iqp_fp1_2[self1_i])
                                                     : (iq_fp1[self1_i].ln[0] ? iqp_fp1_1[self1_i] : iqp_fp1_0[self1_i]));
    pl_fp1.fprs1 = iq_fp1[self1_i].u.fprs1;
    pl_fp1.fprs2 = iq_fp1[self1_i].u.fprs2;
    pl_fp1.pfpcw_src = iq_fp1[self1_i].u.pfpcw_src;
    pl_fp1.rob_idx = iq_fp1[self1_i].u.rob_idx;
    pl_fp1.prd_en = iq_fp1[self1_i].u.prd_en;
  end
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst) begin
    if (sel0_v && (pl_alu0 != iq_alu0[sel0_i].u)) $fatal(1, "payload of iq_alu0 differs from its entry");
    if (sel1_v && (pl_alu1 != iq_alu1[sel1_i].u)) $fatal(1, "payload of iq_alu1 differs from its entry");
    if (sel2_v && (pl_alu2 != iq_alu2[sel2_i].u)) $fatal(1, "payload of iq_alu2 differs from its entry");
    if (sel_ld_v && (pl_ld != iq_ld[sel_ld_i].u)) $fatal(1, "payload of iq_ld differs from its entry");
    if (sel_st_v && (pl_st != iq_st[sel_st_i].u)) $fatal(1, "payload of iq_st differs from its entry");
    if (self0_v && (pl_fp0 != iq_fp0[self0_i].u)) $fatal(1, "payload of iq_fp0 differs from its entry");
    if (self1_v && (pl_fp1 != iq_fp1[self1_i].u)) $fatal(1, "payload of iq_fp1 differs from its entry");
  end
`endif

  seg_desc_t ex2_segr_c;      // segment file read by the uop that issues to pipe 2
  assign ex2_segr_c = seg_desc_t'(segf_x2[pl_alu2.pfpcw_src]);

`ifdef SIMULATION
  // An entry that still waits for an operand which its table has called ready for some time has missed a broadcast
  logic [3:0] miss_n [0:6][0:7];
  always_ff @(posedge clk) begin
    logic w;
    for (int i = 0; i < 8; i++) begin
      for (int q = 0; q < 7; q++) begin
        case (q)
          0: w = iq_alu0[i].valid && ((!iq_alu0[i].rdy1 && int_spec_ready[iq_alu0[i].u.prs1]) || (!iq_alu0[i].rdy2 && int_spec_ready[iq_alu0[i].u.prs2]) || (!iq_alu0[i].rdy_flg && flg_spec_ready[iq_alu0[i].u.pflg_src]) || (!iq_alu0[i].rdy_cf && cf_spec_ready[iq_alu0[i].u.pcf_src]));
          1: w = iq_alu1[i].valid && ((!iq_alu1[i].rdy1 && int_spec_ready[iq_alu1[i].u.prs1]) || (!iq_alu1[i].rdy2 && int_spec_ready[iq_alu1[i].u.prs2]) || (!iq_alu1[i].rdy_flg && flg_spec_ready[iq_alu1[i].u.pflg_src]) || (!iq_alu1[i].rdy_cf && cf_spec_ready[iq_alu1[i].u.pcf_src]));
          2: w = iq_alu2[i].valid && ((!iq_alu2[i].rdy1 && int_spec_ready[iq_alu2[i].u.prs1]) || (!iq_alu2[i].rdy2 && int_spec_ready[iq_alu2[i].u.prs2]) || (!iq_alu2[i].rdy_flg && flg_spec_ready[iq_alu2[i].u.pflg_src]) || (!iq_alu2[i].rdy_cf && cf_spec_ready[iq_alu2[i].u.pcf_src]));
          3: w = iq_ld[i].valid && ((!iq_ld[i].rdy1 && int_spec_ready[iq_ld[i].u.prs1]) || (!iq_ld[i].rdy2 && int_spec_ready[iq_ld[i].u.prs2]));
          4: w = iq_st[i].valid && ((!iq_st[i].rdy1 && int_spec_ready[iq_st[i].u.prs1]) || (!iq_st[i].rdy2 && int_spec_ready[iq_st[i].u.prs2]));
          5: w = iq_fp0[i].valid && ((!iq_fp0[i].rdy_int && int_spec_ready[iq_fp0[i].u.prs1]) || (!iq_fp0[i].rdy_fa && fp_ready[iq_fp0[i].u.fprs1]) || (!iq_fp0[i].rdy_fb && fp_ready[iq_fp0[i].u.fprs2]) || (!iq_fp0[i].rdy_cc && fpcc_ready[iq_fp0[i].u.fpcc_src]));
          default: w = iq_fp1[i].valid && ((!iq_fp1[i].rdy_fa && fp_ready[iq_fp1[i].u.fprs1]) || (!iq_fp1[i].rdy_fb && fp_ready[iq_fp1[i].u.fprs2]));
        endcase
        // (FRSTOR takes registers that younger micro-ops have as their destination; those who wait for them will be flushed)
        miss_n[q][i] <= (rst || !w || ((q >= 5) && sys_u_active_q)) ? 4'd0 : miss_n[q][i] + 4'd1;
        if (!rst && w && (miss_n[q][i] == 4'd8)) $fatal(1, "issue queue %0d entry %0d missed a wake-up", q, i);
      end
    end
  end
`endif

  // Post-select end-of-cycle ld_s1_cancel kill (ONLY gates valid & IQ clear; wake0/1/2 100% decoupled!)
  wire sel0_is_spec = iq_alu0[sel0_i].spec1 || iq_alu0[sel0_i].spec2;
  wire sel1_is_spec = iq_alu1[sel1_i].spec1 || iq_alu1[sel1_i].spec2;
  wire sel2_is_spec = iq_alu2[sel2_i].spec1 || iq_alu2[sel2_i].spec2;
  wire sel0_ok      = sel0_v   && !(ld_s1_cancel && sel0_is_spec);
  wire sel1_ok      = sel1_v   && !(ld_s1_cancel && sel1_is_spec);
  wire sel2_ok      = sel2_v   && !(ld_s1_cancel && sel2_is_spec);
  wire sel_ld_ok    = sel_ld_v && !(ld_s1_cancel && (iq_ld[sel_ld_i].spec1 || iq_ld[sel_ld_i].spec2));
  wire sel_st_ok    = sel_st_v && !(ld_s1_cancel && (iq_st[sel_st_i].spec1 || iq_st[sel_st_i].spec2));
  wire self0_ok     = self0_v  && !(ld_s1_cancel && iq_fp0[self0_i].spec_int);

  // Full 1-cycle back-to-back wakeup from ALL 3 ALUs (100% decoupled from late u_l1d/ld_s1_cancel!)
  // Gen-1 spec ALU ops mark woken consumers with 1-bit g2_* (cancelled next cycle by pure-FF ld_s2_cancel_q!)
  assign wake0_v      = sel0_v;
  assign wake0_prd    = pl_alu0.prd;
  assign wake0_prd_en = sel0_v && pl_alu0.prd_en;
  assign wake0_flg    = pl_alu0.pflg_dst;
  assign wake0_flg_en = sel0_v && pl_alu0.writes_flags;
  assign wake0_cf     = pl_alu0.pcf_dst;
  assign wake0_cf_en  = sel0_v && pl_alu0.writes_cf;

  wire sel1_is_1cyc   = sel1_v && (pl_alu1.fu == FU_ALU);
  assign wake1_v      = sel1_is_1cyc;
  assign wake1_prd    = pl_alu1.prd;
  assign wake1_prd_en = sel1_is_1cyc && pl_alu1.prd_en;
  assign wake1_flg    = pl_alu1.pflg_dst;
  assign wake1_flg_en = sel1_is_1cyc && pl_alu1.writes_flags;
  assign wake1_cf     = pl_alu1.pcf_dst;
  assign wake1_cf_en  = sel1_is_1cyc && pl_alu1.writes_cf;

  assign wake2_v      = sel2_v;
  assign wake2_prd    = pl_alu2.prd;
  assign wake2_prd_en = sel2_v && pl_alu2.prd_en;
  assign wake2_flg    = pl_alu2.pflg_dst;
  assign wake2_flg_en = sel2_v && pl_alu2.writes_flags;
  assign wake2_cf     = pl_alu2.pcf_dst;
  assign wake2_cf_en  = sel2_v && pl_alu2.writes_cf;

  // Wake-up of waiting entries. The ready tables are read at dispatch, and once more one cycle later (late_*, by dispatch lane) for what happened in the
  // cycle of the dispatch; from then on an entry only listens to the broadcasts. Every event that sets a table bit is a broadcast as well:
  //   wake0..2 without speculation, w2 (loads), w3 (multiply / divide, x87, IN); a speculative wake-up that is confirmed (ex*_will_wb) was heard as g2
  //   by the entries present then, and an entry dispatched in that very cycle finds it in late_*.
  function automatic logic int_is_ready(input logic [PRF_BITS-1:0] p);
    return (wake0_prd_en && !sel0_is_spec && (wake0_prd == p)) ||
           (wake1_prd_en && !sel1_is_spec && (wake1_prd == p)) ||
           (wake2_prd_en && !sel2_is_spec && (wake2_prd == p)) ||
           (w2_en        && (ld_int_wb.prd == p)) ||
           (w3_en        && (wb_aux_q.prd  == p));
  endfunction

  function automatic logic int_wake_g2(input logic [PRF_BITS-1:0] p);
    return (wake0_prd_en && sel0_is_spec && (wake0_prd == p)) ||
           (wake1_prd_en && sel1_is_spec && (wake1_prd == p)) ||
           (wake2_prd_en && sel2_is_spec && (wake2_prd == p));
  endfunction

  function automatic logic flg_is_ready(input logic [FLG_BITS-1:0] p);
    return (wake0_flg_en && !sel0_is_spec && (wake0_flg == p)) ||
           (wake1_flg_en && !sel1_is_spec && (wake1_flg == p)) ||
           (wake2_flg_en && !sel2_is_spec && (wake2_flg == p)) ||
           (w3_fen       && (wb_aux_q.pflg_dst == p));
  endfunction

  function automatic logic flg_wake_g2(input logic [FLG_BITS-1:0] p);
    return (wake0_flg_en && sel0_is_spec && (wake0_flg == p)) ||
           (wake1_flg_en && sel1_is_spec && (wake1_flg == p)) ||
           (wake2_flg_en && sel2_is_spec && (wake2_flg == p));
  endfunction

  function automatic logic cf_is_ready(input logic [CF_BITS-1:0] p);
    return (wake0_cf_en && !sel0_is_spec && (wake0_cf == p)) ||
           (wake1_cf_en && !sel1_is_spec && (wake1_cf == p)) ||
           (wake2_cf_en && !sel2_is_spec && (wake2_cf == p)) ||
           (w3_cen      && (wb_aux_q.pcf_dst == p));
  endfunction

  function automatic logic cf_wake_g2(input logic [CF_BITS-1:0] p);
    return (wake0_cf_en && sel0_is_spec && (wake0_cf == p)) ||
           (wake1_cf_en && sel1_is_spec && (wake1_cf == p)) ||
           (wake2_cf_en && sel2_is_spec && (wake2_cf == p));
  endfunction

  // Fast FF-only readiness for DISPATCH (completely breaks sel0/1/2 & ld_s1 -> disp -> IQ paths!)
  function automatic logic int_is_ready_disp(input logic [PRF_BITS-1:0] p);
    return int_spec_ready[p] ||
           (w2_en && (ld_int_wb.prd == p)) ||
           (w3_en && (wb_aux_q.prd  == p));
  endfunction

  function automatic logic flg_is_ready_disp(input logic [FLG_BITS-1:0] p);
    return flg_spec_ready[p] ||
           (w3_fen && (wb_aux_q.pflg_dst == p));
  endfunction

  function automatic logic cf_is_ready_disp(input logic [CF_BITS-1:0] p);
    return cf_spec_ready[p] ||
           (w3_cen && (wb_aux_q.pcf_dst == p));
  endfunction

  function automatic logic fp_is_ready(input logic [FPRF_BITS-1:0] p);
    return (fp_wake0_v  && (fp_wake0_fprd  == p)) ||
           (fp_wake0m_v && (fp_wake0m_fprd == p)) ||
           (fp_wake1_v  && (fp_wake1_fprd  == p)) ||
           (fp_wake1m_v && (fp_wake1m_fprd == p)) ||
           (fp_wake1d_v && (fp_wake1d_fprd == p)) ||
           (ld_fp_ok    && ld_fp_wb.fprd_en && (ld_fp_wb.fprd == p)) ||
           (fp0_wb_ok   && fp_wb0.fprd_en   && (fp_wb0.fprd   == p)) ||
           (fp1_wb_ok   && fp_wb1.fprd_en   && (fp_wb1.fprd   == p));
  endfunction

  function automatic logic fpcc_is_ready(input logic [FPCC_BITS-1:0] p);
    return (fp_wake_cc_v && (fp_wake_cc_dst == p)) ||
           (fp0_wb_ok && fp_wb0.fp_writes_cc && (fp_wb0.fpcc_dst == p)) ||
           (fp1_wb_ok && fp_wb1.fp_writes_cc && (fp_wb1.fpcc_dst == p));
  endfunction

  // Operands of the uops dispatched in the last cycle, by lane, against the ready tables and the speculative wake-ups that are just being confirmed
  logic [PRF_BITS-1:0]  lt_p1_q [0:2], lt_p2_q [0:2];
  logic [FLG_BITS-1:0]  lt_fl_q [0:2];
  logic [CF_BITS-1:0]   lt_cf_q [0:2];
  logic [FPRF_BITS-1:0] lt_fa_q [0:2], lt_fb_q [0:2];
  logic [FPCC_BITS-1:0] lt_cc_q [0:2];
  logic [2:0] late_r1, late_r2, late_fl, late_cf, late_fa, late_fb, late_cc;
  function automatic logic exw_int(input logic [PRF_BITS-1:0] p);
    return (ex0_will_wb && ex0_q.u.prd_en && (ex0_q.u.prd == p)) || (ex1_will_wb && ex1_q.u.prd_en && (ex1_q.u.prd == p)) ||
           (ex2_will_wb && ex2_q.u.prd_en && (ex2_q.u.prd == p));
  endfunction
  always_ff @(posedge clk)
    for (int k = 0; k < 3; k++) begin
      lt_p1_q[k] <= disp_u[k].prs1;     lt_p2_q[k] <= disp_u[k].prs2;
      lt_fl_q[k] <= disp_u[k].pflg_src; lt_cf_q[k] <= disp_u[k].pcf_src;
      lt_fa_q[k] <= disp_u[k].fprs1;    lt_fb_q[k] <= disp_u[k].fprs2;    lt_cc_q[k] <= disp_u[k].fpcc_src;
    end
  always_comb
    for (int k = 0; k < 3; k++) begin
      late_r1[k] = int_spec_ready[lt_p1_q[k]] || exw_int(lt_p1_q[k]);
      late_r2[k] = int_spec_ready[lt_p2_q[k]] || exw_int(lt_p2_q[k]);
      late_fl[k] = flg_spec_ready[lt_fl_q[k]] || (ex0_will_wb && ex0_q.u.writes_flags && (ex0_q.u.pflg_dst == lt_fl_q[k])) ||
                   (ex1_will_wb && ex1_q.u.writes_flags && (ex1_q.u.pflg_dst == lt_fl_q[k])) || (ex2_will_wb && ex2_q.u.writes_flags && (ex2_q.u.pflg_dst == lt_fl_q[k]));
      late_cf[k] = cf_spec_ready[lt_cf_q[k]] || (ex0_will_wb && ex0_q.u.writes_cf && (ex0_q.u.pcf_dst == lt_cf_q[k])) ||
                   (ex1_will_wb && ex1_q.u.writes_cf && (ex1_q.u.pcf_dst == lt_cf_q[k])) || (ex2_will_wb && ex2_q.u.writes_cf && (ex2_q.u.pcf_dst == lt_cf_q[k]));
      late_fa[k] = fp_ready[lt_fa_q[k]];
      late_fb[k] = fp_ready[lt_fb_q[k]];
      late_cc[k] = fpcc_ready[lt_cc_q[k]];
    end
  // The same for the FP queues, with a fourth place for what came out of the waiting room (it has not been looked up before)
  logic [FPRF_BITS-1:0] wt0_fa_q, wt0_fb_q, wt1_fa_q, wt1_fb_q;
  logic [FPCC_BITS-1:0] wt0_cc_q;
  logic [PRF_BITS-1:0]  wt0_p1_q;
  always_ff @(posedge clk) begin
    wt0_fa_q <= wf0_u.fprs1; wt0_fb_q <= wf0_u.fprs2; wt0_cc_q <= wf0_u.fpcc_src; wt0_p1_q <= wf0_u.prs1;
    wt1_fa_q <= wf1_u.fprs1; wt1_fb_q <= wf1_u.fprs2;
  end
  wire [3:0] lf0_fa = {fp_ready[wt0_fa_q], late_fa};
  wire [3:0] lf0_fb = {fp_ready[wt0_fb_q], late_fb};
  wire [3:0] lf0_cc = {fpcc_ready[wt0_cc_q], late_cc};
  wire [3:0] lf0_r1 = {int_spec_ready[wt0_p1_q] || exw_int(wt0_p1_q), late_r1};
  wire [3:0] lf1_fa = {fp_ready[wt1_fa_q], late_fa};
  wire [3:0] lf1_fb = {fp_ready[wt1_fb_q], late_fb};

  wire ex2_cw_wake = ex2_will_wb && ex2_q.u.writes_fpcw;
  // Wake-up of waiting entries by broadcast (a result that was there before the dispatch is seen by fpcw_is_ready_disp / seg_rdy_c)
  function automatic logic fpcw_wakes(input logic [FPCW_BITS-1:0] p);
    return (ex2_cw_wake && (ex2_q.u.pfpcw_dst == p)) ||
           (w4_cwen     && (wb2_q.pfpcw_dst   == p));
  endfunction
  function automatic logic seg_wakes(input logic [FPCW_BITS-1:0] p);
    return segw_v_q && (segw_p_q == p);
  endfunction
  logic [7:0] seg_rdy_c;       // by segment number
  always_comb begin
    seg_rdy_c = 8'hFF;
    seg_rdy_c[SEG_ES] = fpcw_ready[seg_rat[0]] || seg_wakes(seg_rat[0]);
    seg_rdy_c[SEG_SS] = fpcw_ready[seg_rat[1]] || seg_wakes(seg_rat[1]);
    seg_rdy_c[SEG_DS] = fpcw_ready[seg_rat[2]] || seg_wakes(seg_rat[2]);
    seg_rdy_c[SEG_FS] = fpcw_ready[seg_rat[3]] || seg_wakes(seg_rat[3]);
    seg_rdy_c[SEG_GS] = fpcw_ready[seg_rat[4]] || seg_wakes(seg_rat[4]);
  end

  function automatic logic fpcw_is_ready_disp(input logic [FPCW_BITS-1:0] p);
    return fpcw_ready[p] || (w4_cwen && (wb2_q.pfpcw_dst == p));
  endfunction

  // --------------------------------------------------------------------------
  // 9. Free-Slot Counters & 3-Slot Finders for Split IQs (C12: 2-LUT popcount + parallel lsb8/msb8!)
  // --------------------------------------------------------------------------
  logic [3:0] iq0_free, iq1_free, iq2_free, iql_free, iqs_free;
  logic [3:0] iqf0_free, iqf1_free;
  logic [2:0] iq0_fslot [0:2], iq1_fslot [0:2], iq2_fslot [0:2];
  logic [2:0] iql_fslot [0:2], iqs_fslot [0:2];
  logic [2:0] iqf0_fslot [0:2], iqf1_fslot [0:2];

  function automatic logic [3:0] popcnt8(input logic [7:0] m);
    logic [2:0] lo, hi;
    lo = {2'd0, m[0]} + {2'd0, m[1]} + {2'd0, m[2]} + {2'd0, m[3]};
    hi = {2'd0, m[4]} + {2'd0, m[5]} + {2'd0, m[6]} + {2'd0, m[7]};
    return {1'b0, lo} + {1'b0, hi};
  endfunction

  function automatic logic [2:0] popcnt4(input logic [3:0] m);
    return {2'd0, m[0]} + {2'd0, m[1]} + {2'd0, m[2]} + {2'd0, m[3]};
  endfunction

  function automatic logic [8:0] find_fslots3(input logic [7:0] m);
    logic [3:0] s0, s1, s2;
    logic [7:0] m1;
    s0 = lsb8(m);
    m1 = m & ~(8'd1 << s0[2:0]);
    s1 = lsb8(m1);
    s2 = msb8(m);
    return {s2[2:0], s1[2:0], s0[2:0]};
  endfunction

  function automatic logic [5:0] find_fslots3_4(input logic [3:0] m);
    logic [1:0] s0, s1, s2;
    logic [3:0] m1;
    s0 = m[0] ? 2'd0 : m[1] ? 2'd1 : m[2] ? 2'd2 : 2'd3;
    m1 = m & ~(4'd1 << s0);
    s1 = m1[0] ? 2'd0 : m1[1] ? 2'd1 : m1[2] ? 2'd2 : 2'd3;
    s2 = m[3] ? 2'd3 : m[2] ? 2'd2 : m[1] ? 2'd1 : 2'd0;
    return {s2, s1, s0};
  endfunction

  always_comb begin
    logic [7:0] m0, m1, m2, ml, ms;
    logic [7:0] mf0, mf1;
    logic [8:0] f0, f1, f2, fl, fs;
    logic [8:0] ff0, ff1;
    for (int i = 0; i < 8; i++) begin
      m0[i]  = !iq_alu0[i].valid;
      m1[i]  = !iq_alu1[i].valid;
      m2[i]  = !iq_alu2[i].valid;
      ml[i]  = !iq_ld[i].valid;
      ms[i]  = !iq_st[i].valid;
    end
    for (int i = 0; i < IQ_FP_SZ; i++) begin
      mf0[i] = !iq_fp0[i].valid;
      mf1[i] = !iq_fp1[i].valid;
    end
    iq0_free  = popcnt8(m0);  iq1_free  = popcnt8(m1);  iq2_free  = popcnt8(m2);
    iql_free  = popcnt8(ml);  iqs_free  = popcnt8(ms);
    iqf0_free = popcnt8(mf0); iqf1_free = popcnt8(mf1);
    f0  = find_fslots3(m0);  f1  = find_fslots3(m1);  f2  = find_fslots3(m2);
    fl  = find_fslots3(ml);  fs  = find_fslots3(ms);
    ff0 = find_fslots3(mf0); ff1 = find_fslots3(mf1);
    iq0_fslot[0]  = f0[2:0];  iq0_fslot[1]  = f0[5:3];  iq0_fslot[2]  = f0[8:6];
    iq1_fslot[0]  = f1[2:0];  iq1_fslot[1]  = f1[5:3];  iq1_fslot[2]  = f1[8:6];
    iq2_fslot[0]  = f2[2:0];  iq2_fslot[1]  = f2[5:3];  iq2_fslot[2]  = f2[8:6];
    iql_fslot[0]  = fl[2:0];  iql_fslot[1]  = fl[5:3];  iql_fslot[2]  = fl[8:6];
    iqs_fslot[0]  = fs[2:0];  iqs_fslot[1]  = fs[5:3];  iqs_fslot[2]  = fs[8:6];
    iqf0_fslot[0] = ff0[2:0]; iqf0_fslot[1] = ff0[5:3]; iqf0_fslot[2] = ff0[8:6];
    iqf1_fslot[0] = ff1[2:0]; iqf1_fslot[1] = ff1[5:3]; iqf1_fslot[2] = ff1[8:6];
  end

  // --------------------------------------------------------------------------
  // 10. 100% Parallel-Prefix 3-Wide Rename & Dispatch Stage (~8-11 LUT lvls!)
  //   - Resource checks (lane_ok[0..2]) run in parallel via unconditional prefix sums
  //   - Unconditional RAT rename & FF-RAT readiness run in parallel with lane_ok!
  // --------------------------------------------------------------------------
  logic [1:0]  disp_cnt;
  (* keep = "true" *) logic [2:0]  disp_accept;
  ren_uop_t    disp_u       [0:2];
  rob_info_t   disp_rob_info[0:2];
  logic [2:0]  disp_route   [0:2]; // 0=ALU0, 1=ALU1, 2=LD, 3=FP0, 4=NONE, 5=ST, 6=ALU2, 7=FP1
  logic [PRF_BITS-1:0]  disp_old_prd  [0:2];
  logic [FLG_BITS-1:0]  disp_old_pflg [0:2];
  logic [CF_BITS-1:0]   disp_old_pcf  [0:2];
  logic [FPRF_BITS-1:0] disp_old_fprd [0:2];
  logic [FPCC_BITS-1:0] disp_old_fpcc [0:2];
  logic [FPCW_BITS-1:0] disp_old_pfpcw[0:2];
  logic                 disp_has_ckpt [0:2];
  // Parallel operand readiness (computed directly from FF RATs + RAW check!)
  logic [2:0]           disp_r1_ok, disp_r2_ok, disp_rflg_ok, disp_rcf_ok, disp_rcw_ok;
  logic [2:0]           disp_s1_spec, disp_s2_spec;
  logic [2:0]           disp_rfa_ok, disp_rfb_ok, disp_rcc_ok;

  // Post-rename speculative state outputs (selected cleanly by disp_cnt)
  logic [PRF_BITS-1:0]  n_int_rat   [0:ARCH_REGS-1];
  logic [FLG_BITS-1:0]  n_flg_rat;
  logic [CF_BITS-1:0]   n_cf_rat;
  logic [FPRF_BITS-1:0] n_fp_rat    [0:ARCH_FPREGS-1];
  logic [FPCC_BITS-1:0] n_fpcc_rat;
  logic [FPCW_BITS-1:0] n_fpcw_rat;
  logic [FPCW_BITS-1:0] n_seg_rat   [0:4];
  logic [2:0]           n_fp_top;
  logic [PRF_BITS:0]    n_int_fl_head;
  logic [FLG_BITS:0]    n_flg_fl_head;
  logic [CF_BITS:0]     n_cf_fl_head;
  logic [FPRF_BITS:0]   n_fp_fl_head;
  logic [FPCC_BITS:0]   n_fpcc_fl_head;
  logic [FPCW_BITS:0]   n_fpcw_fl_head;

  // Checkpoint snapshot captured at the single branch/CLD/STD in this cycle
  logic                 disp_ckpt_we;
  logic [CKPT_BITS-1:0] disp_ckpt_id;
  ckpt_t                disp_ckpt_val;

  logic alu_bal_tog;
  logic [3:0] mul_hold_q;   // >0: multiplies are (or were just) waiting in IQ_ALU1, the only queue that can issue them
  // Pure-FF 3-way ALU load-balancing (cuts iq1_free/iq2_free -> p_route -> disp_accept by 6 LUTs!)
  logic [2:0] alu_r0_q, alu_r1_q, alu_r2_q;

  // Step 10a: Per-lane static decode & unconditional prefix sums (parallel!)
  logic [2:0] p_seg;            // segment load
  logic [2:0] p_fcw;            // FLDCW
  logic [2:0] p_cpy;            // copy of an FP register: writes the map (p_fpdst) but takes none (p_fprd)
  logic [2:0] p_fpdst;
  logic [2:0] p_val, p_prd, p_fpst, p_flg, p_cf, p_fprd, p_fpcc, p_fpcw, p_ckpt, p_ld, p_st;
  logic [2:0] p_route [0:2];
  logic [1:0] pre_prd [0:2], cum_prd [0:2];
  logic [1:0] pre_flg [0:2], cum_flg [0:2];
  logic [1:0] pre_cf  [0:2], cum_cf  [0:2];
  logic [1:0] pre_fprd[0:2], cum_fprd[0:2];
  logic [1:0] pre_fpcc[0:2], cum_fpcc[0:2];
  logic [1:0] pre_fpcw[0:2], cum_fpcw[0:2];
  logic [1:0] pre_ld  [0:2], cum_ld  [0:2];
  logic [1:0] pre_st  [0:2], cum_st  [0:2], need_st [0:2];
  logic [1:0] cum_iq0 [0:2], cum_iq1 [0:2], cum_iq2 [0:2];
  logic [1:0] cum_iql [0:2], cum_iqs [0:2], cum_iqf0[0:2], cum_iqf1[0:2];
  (* keep = "true" *) logic [2:0] ok_g0_v, ok_g1_v, ok_g2_v;
  (* keep = "true" *) logic [2:0] lane_ok;

  // Dispatch-lane -> slot targets for the age matrices (independent of the resource/accept logic)
  function automatic logic [23:0] slot_tgt8(input logic [2:0] r, input logic [2:0] f0, input logic [2:0] f1, input logic [2:0] f2);
    logic [7:0] a0, a1, a2;
    a0 = r[0] ? (8'd1 << f0) : 8'd0;
    a1 = r[1] ? (8'd1 << (r[0] ? f1 : f0)) : 8'd0;
    a2 = r[2] ? (8'd1 << ((r[0] && r[1]) ? f2 : (r[0] || r[1]) ? f1 : f0)) : 8'd0;
    return {a2, a1, a0};
  endfunction
  function automatic logic [11:0] slot_tgt4(input logic [2:0] r, input logic [1:0] f0, input logic [1:0] f1, input logic [1:0] f2);
    logic [3:0] a0, a1, a2;
    a0 = r[0] ? (4'd1 << f0) : 4'd0;
    a1 = r[1] ? (4'd1 << (r[0] ? f1 : f0)) : 4'd0;
    a2 = r[2] ? (4'd1 << ((r[0] && r[1]) ? f2 : (r[0] || r[1]) ? f1 : f0)) : 4'd0;
    return {a2, a1, a0};
  endfunction
  // The slot number of the same targets, for the payload banks
  function automatic logic [8:0] slot_num8(input logic [2:0] r, input logic [2:0] f0, input logic [2:0] f1, input logic [2:0] f2);
    return {(r[0] && r[1]) ? f2 : (r[0] || r[1]) ? f1 : f0, r[0] ? f1 : f0, f0};
  endfunction
  logic [8:0]  sn_alu0, sn_alu1, sn_alu2, sn_ld, sn_st, sn_fp0, sn_fp1;
  logic [2:0]  pw_alu0, pw_alu1, pw_alu2, pw_ld, pw_st, pw_fp0, pw_fp1;
  logic [23:0] tg_alu0, tg_alu1, tg_alu2, tg_ld, tg_st;
  logic [23:0] tg_f0, tg_f1;
  logic [7:0]  vv_alu0, vv_alu1, vv_alu2, vv_ld, vv_st;
  logic [IQ_FP_SZ-1:0] vv_f0, vv_f1;
  wire [2:0] fp0_ln = {(p_route[2] == 3'd3), (p_route[1] == 3'd3), (p_route[0] == 3'd3)};     // lanes with a micro-op for FP pipe 0 / 1
  wire [2:0] fp1_ln = {(p_route[2] == 3'd7), (p_route[1] == 3'd7), (p_route[0] == 3'd7)};
  wire [1:0] wl0    = fp0_ln[0] ? 2'd0 : fp0_ln[1] ? 2'd1 : 2'd2;      // ... the first of them: the one that goes into the waiting room
  wire [1:0] wl1    = fp1_ln[0] ? 2'd0 : fp1_ln[1] ? 2'd1 : 2'd2;
  logic [2:0] iqf0_dslot [0:2], iqf1_dslot [0:2];                      // free entries for the lanes: without the one for the waiting room
  always_comb begin
    iqf0_dslot[0] = wf0_some ? iqf0_fslot[1] : iqf0_fslot[0];
    iqf0_dslot[1] = wf0_some ? iqf0_fslot[2] : iqf0_fslot[1];
    iqf0_dslot[2] = iqf0_fslot[2];
    iqf1_dslot[0] = wf1_some ? iqf1_fslot[1] : iqf1_fslot[0];
    iqf1_dslot[1] = wf1_some ? iqf1_fslot[2] : iqf1_fslot[1];
    iqf1_dslot[2] = iqf1_fslot[2];
  end
  always_comb begin
    logic [2:0] r0, r1, r2, rl, rs, rf0, rf1;
    for (int k = 0; k < 3; k++) begin
      r0[k]  = (p_route[k] == 3'd0);
      r1[k]  = (p_route[k] == 3'd1);
      r2[k]  = (p_route[k] == 3'd6);
      rl[k]  = (p_route[k] == 3'd2);
      rs[k]  = (p_route[k] == 3'd5);
      rf0[k] = fp0_ln[k];
      rf1[k] = fp1_ln[k];
    end
    tg_alu0 = slot_tgt8(r0, iq0_fslot[0], iq0_fslot[1], iq0_fslot[2]);
    tg_alu1 = slot_tgt8(r1, iq1_fslot[0], iq1_fslot[1], iq1_fslot[2]);
    tg_alu2 = slot_tgt8(r2, iq2_fslot[0], iq2_fslot[1], iq2_fslot[2]);
    tg_ld   = slot_tgt8(rl, iql_fslot[0], iql_fslot[1], iql_fslot[2]);
    tg_st   = slot_tgt8(rs, iqs_fslot[0], iqs_fslot[1], iqs_fslot[2]);
    tg_f0   = slot_tgt8(rf0, iqf0_dslot[0], iqf0_dslot[1], iqf0_dslot[2]);
    tg_f1   = slot_tgt8(rf1, iqf1_dslot[0], iqf1_dslot[1], iqf1_dslot[2]);
    for (int i = 0; i < 8; i++) begin
      vv_alu0[i] = iq_alu0[i].valid; vv_alu1[i] = iq_alu1[i].valid; vv_alu2[i] = iq_alu2[i].valid;
      vv_ld[i]   = iq_ld[i].valid;   vv_st[i]   = iq_st[i].valid;
    end
    for (int i = 0; i < IQ_FP_SZ; i++) begin
      vv_f0[i] = iq_fp0[i].valid; vv_f1[i] = iq_fp1[i].valid;
    end
    // Payload banks: written whenever a lane aims at a free slot, accepted or not (a slot that stays free is written again later)
    sn_alu0 = slot_num8(r0, iq0_fslot[0], iq0_fslot[1], iq0_fslot[2]);
    sn_alu1 = slot_num8(r1, iq1_fslot[0], iq1_fslot[1], iq1_fslot[2]);
    sn_alu2 = slot_num8(r2, iq2_fslot[0], iq2_fslot[1], iq2_fslot[2]);
    sn_ld = slot_num8(rl, iql_fslot[0], iql_fslot[1], iql_fslot[2]);
    sn_st = slot_num8(rs, iqs_fslot[0], iqs_fslot[1], iqs_fslot[2]);
    sn_fp0 = slot_num8(rf0, iqf0_dslot[0], iqf0_dslot[1], iqf0_dslot[2]);
    sn_fp1 = slot_num8(rf1, iqf1_dslot[0], iqf1_dslot[1], iqf1_dslot[2]);
    for (int k = 0; k < 3; k++) begin
      pw_alu0[k] = |(tg_alu0[8*k +: 8] & ~vv_alu0);
      pw_alu1[k] = |(tg_alu1[8*k +: 8] & ~vv_alu1);
      pw_alu2[k] = |(tg_alu2[8*k +: 8] & ~vv_alu2);
      pw_ld[k] = |(tg_ld[8*k +: 8] & ~vv_ld);
      pw_st[k] = |(tg_st[8*k +: 8] & ~vv_st);
      pw_fp0[k] = wf0_dir && (|(tg_f0[8*k +: 8] & ~vv_f0));
      pw_fp1[k] = wf1_dir && (|(tg_f1[8*k +: 8] & ~vv_f1));
    end
  end
  wire [7:0] unused_so_alu0, unused_sn_alu0;
  wire [7:0] unused_so_alu2, unused_sn_alu2;
  wire [7:0] unused_so_ld, unused_sn_ld;
  wire [7:0] unused_so_st, unused_sn_st;
  wire [IQ_FP_SZ-1:0] unused_so_f0, unused_sn_f0;
  wire [IQ_FP_SZ-1:0] unused_so_f1, unused_sn_f1;
  iq_age_pick #(.N(8), .IB(3)) u_age_alu0 (.clk(clk), .valid(vv_alu0), .mw(8'd0), .m0(tg_alu0[7:0]), .m1(tg_alu0[15:8]), .m2(tg_alu0[23:16]), .cand(alu0_cand), .v(pk_alu0_v), .idx(pk_alu0_i), .ser(8'(0)), .ser_old(unused_so_alu0), .ser_nxt(unused_sn_alu0));
  iq_age_pick #(.N(8), .IB(3)) u_age_alu1 (.clk(clk), .valid(vv_alu1), .mw(8'd0), .m0(tg_alu1[7:0]), .m1(tg_alu1[15:8]), .m2(tg_alu1[23:16]), .cand(alu1_cand), .v(pk_alu1_v), .idx(pk_alu1_i), .ser(alu1_div_w), .ser_old(alu1_div_old), .ser_nxt(alu1_div_nxt));
  iq_age_pick #(.N(8), .IB(3)) u_age_alu2 (.clk(clk), .valid(vv_alu2), .mw(8'd0), .m0(tg_alu2[7:0]), .m1(tg_alu2[15:8]), .m2(tg_alu2[23:16]), .cand(alu2_cand), .v(pk_alu2_v), .idx(pk_alu2_i), .ser(8'(0)), .ser_old(unused_so_alu2), .ser_nxt(unused_sn_alu2));
  iq_age_pick #(.N(8), .IB(3)) u_age_ld   (.clk(clk), .valid(vv_ld),   .mw(8'd0), .m0(tg_ld[7:0]),   .m1(tg_ld[15:8]),   .m2(tg_ld[23:16]),   .cand(ld_cand),   .v(pk_ld_v),   .idx(pk_ld_i), .ser(8'(0)), .ser_old(unused_so_ld), .ser_nxt(unused_sn_ld));
  iq_age_pick #(.N(8), .IB(3)) u_age_st   (.clk(clk), .valid(vv_st),   .mw(8'd0), .m0(tg_st[7:0]),   .m1(tg_st[15:8]),   .m2(tg_st[23:16]),   .cand(st_cand),   .v(pk_st_v),   .idx(pk_st_i), .ser(8'(0)), .ser_old(unused_so_st), .ser_nxt(unused_sn_st));
  iq_age_pick #(.N(IQ_FP_SZ), .IB(3)) u_age_f0 (.clk(clk), .valid(vv_f0), .mw(8'(wf0_some) << iqf0_fslot[0]), .m0(tg_f0[7:0]), .m1(tg_f0[15:8]), .m2(tg_f0[23:16]), .cand(fp0_cand), .v(pk_f0_v), .idx(pk_f0_i), .ser(IQ_FP_SZ'(0)), .ser_old(unused_so_f0), .ser_nxt(unused_sn_f0));
  iq_age_pick #(.N(IQ_FP_SZ), .IB(3)) u_age_f1 (.clk(clk), .valid(vv_f1), .mw(8'(wf1_some) << iqf1_fslot[0]), .m0(tg_f1[7:0]), .m1(tg_f1[15:8]), .m2(tg_f1[23:16]), .cand(fp1_cand), .v(pk_f1_v), .idx(pk_f1_i), .ser(IQ_FP_SZ'(0)), .ser_old(unused_so_f1), .ser_nxt(unused_sn_f1));

  // Which entries of IQ_ALU1 have to wait in the next clock because they are of the divider's class: an older one of the class is still waiting, a DIV_PREP is
  // just writing the high half, or the unit is busy and is needed. Ready in flip-flops, as the choice of the entry is the start of the longest way of the
  // backend; and exact: whether one of the class is issued in this clock comes late (sel1_ok), so the answers for "none", "DIV_PREP" and "another one" are
  // prepared side by side. A free entry gets the answer for the operation that may be written into it (only 'valid' chooses here, not the late accept).
  wire        sel1_div = sel1_ok && iq_alu1[sel1_i].is_div;
  logic [7:0] alu1_blk_none, alu1_blk_prep, alu1_blk_busy;
  always_comb begin
    logic [2:0] ld, ll;                       // the lane carries one of the class / one that does not need a free divider
    logic       none, one, busy;              // none waits; at most one waits; the unit will be busy
    for (int k = 0; k < 3; k++) begin
      ld[k] = is_div_op(disp_u[k].op);
      ll[k] = is_div_light(disp_u[k].op);
    end
    none = (alu1_div_w == 8'd0);
    one  = ((alu1_div_w & ~alu1_div_old) == 8'd0);
    busy = muldiv_div_busy || ex1_div_hold_q;
    for (int i = 0; i < 8; i++) begin
      logic c, l, g, o0, o1;
      if (iq_alu1[i].valid) begin
        c  = iq_alu1[i].is_div;
        l  = iq_alu1[i].div_light;
        g  = 1'b1;
        o0 = alu1_div_old[i];
        o1 = alu1_div_nxt[i];
      end else begin
        // (the first lane that aims at the entry, as below at the dispatch: with too few free entries the later lanes name the same one and stay behind)
        c  = tg_alu1[i] ? ld[0] : tg_alu1[8 + i] ? ld[1] : ld[2];
        l  = tg_alu1[i] ? ll[0] : tg_alu1[8 + i] ? ll[1] : ll[2];
        g  = tg_alu1[i] || (tg_alu1[8 + i] ? !ld[0] : !(ld[0] || ld[1]));                 // no older one in the same group
        o0 = none && g;
        o1 = one && g;
      end
      alu1_blk_none[i] = c && (!o0 || muldiv_prep_busy || (busy && !l));
      alu1_blk_prep[i] = c && (!o1 || muldiv_prep_busy || (busy && !l));
      alu1_blk_busy[i] = c && (!o1 || muldiv_prep_busy || !l);
    end
  end
  always_ff @(posedge clk) alu1_blk_q <= !sel1_div ? alu1_blk_none : iq_alu1[sel1_i].div_prep ? alu1_blk_prep : alu1_blk_busy;
`ifdef SIMULATION
  // The same, computed in the clock of the choice
  logic sim_div_busy_q, sim_prep_busy_q, sim_div_hold2_q;
  always_ff @(posedge clk) begin
    sim_div_busy_q  <= !rst && muldiv_div_busy;
    sim_prep_busy_q <= !rst && muldiv_prep_busy;
    sim_div_hold2_q <= !rst && ex1_div_hold_q;
    if (!rst) for (int i = 0; i < 8; i++)
      if (iq_alu1[i].valid && (alu1_blk_q[i] != (iq_alu1[i].is_div && !(alu1_div_old[i] && !sim_prep_busy_q &&
                                                                        (iq_alu1[i].div_light || !(sim_div_busy_q || ex1_div_hold_q || sim_div_hold2_q))))))
        $fatal(1, "IQ_ALU1 entry %0d: waits for the divider: %b", i, alu1_blk_q[i]);
  end
`endif

`ifdef OP_HIST
  int oph [0:255], opw [0:255]; int ophc, oph_full, oph_div;      // (measurement: operations issued by queue 1, kinds of the oldest entry while nothing is issued although something is ready)
  always @(posedge clk) if (!rst) begin
    ophc++;
    if (&vv_alu1) oph_full++;
    if (muldiv_div_busy) oph_div++;
    if (sel1_ok) oph[8'(iq_alu1[sel1_i].u.op)]++;
    else for (int i = 0; i < 8; i++) if (vv_alu1[i] && alu1_blk_q[i]) begin opw[8'(iq_alu1[i].u.op)]++; break; end
  end
  final begin
    $display("OPH clocks %0d queue 1 full %0d divider busy %0d", ophc, oph_full, oph_div);
    for (int i = 0; i < 256; i++) if (oph[i] + opw[i] > 0) begin automatic uop_op_t o = uop_op_t'(i); $display("OPH %s issued %0d first waiting %0d", o.name(), oph[i], opw[i]); end
  end
`endif

  // Compact clamped free counts — C6: ROB & all 6 FL counts are PURE FFs!
  wire [2:0] rob_cap    = rob_cap_q;
  wire [2:0] ifl_cap    = ifl_cap_q;
  wire [1:0] ffl_cap    = ffl_cap_q;
  wire [1:0] cffl_cap   = cffl_cap_q;
  wire [1:0] fpfl_cap   = fpfl_cap_q;
  wire [1:0] fpccfl_cap = fpccfl_cap_q;
  wire [1:0] fpcwfl_cap = {1'b0, fpcwfl_cap_q};
  wire [1:0] lq_cap     = (|lq_free_cnt[LQ_BITS:2])      ? 2'd3 : lq_free_cnt[1:0];
  wire [1:0] sq_cap     = (|sq_free_cnt[SQ_BITS:2])      ? 2'd3 : sq_free_cnt[1:0];
  wire [1:0] iq0_cap    = (|iq0_free[3:2])               ? 2'd3 : iq0_free[1:0];
  wire [1:0] iq1_cap    = (|iq1_free[3:2])               ? 2'd3 : iq1_free[1:0];
  wire [1:0] iq2_cap    = (|iq2_free[3:2])               ? 2'd3 : iq2_free[1:0];
  wire [1:0] iql_cap    = (|iql_free[3:2])               ? 2'd3 : iql_free[1:0];
  wire [1:0] iqs_cap    = (|iqs_free[3:2])               ? 2'd3 : iqs_free[1:0];
  iq_wait_ctl #(.AW(WF_AW), .PB(ROB_BITS+1)) u_wf0 (.clk(clk), .rst(rst), .free(iqf0_free), .cum(cum_iqf0), .cnt(disp_cnt), .fl(do_flush), .fl_all(smc_flush_q),
    .fl_pos(flush_ckpt_rd.wf0_pos), .cap(iqf0_cap), .direct(wf0_dir), .some(wf0_some), .push(wf0_push), .xfer(wf0_x), .pos(wf0_pos), .ra(wf0_ra));
  iq_wait_ctl #(.AW(WF_AW), .PB(ROB_BITS+1)) u_wf1 (.clk(clk), .rst(rst), .free(iqf1_free), .cum(cum_iqf1), .cnt(disp_cnt), .fl(do_flush), .fl_all(smc_flush_q),
    .fl_pos(flush_ckpt_rd.wf1_pos), .cap(iqf1_cap), .direct(wf1_dir), .some(wf1_some), .push(wf1_push), .xfer(wf1_x), .pos(wf1_pos), .ra(wf1_ra));
  // Registers R0..R7 that hold an MMX number: written by an MMX instruction, and no x87 instruction has written a register since. Their bits 79..64 are ones. Only
  // such a register can be the source of a copy at rename; from any other one the copy differs in these bits, and the system unit does it (cpy_slow). MMX
  // instructions have absolute register numbers, so this does not wait for the stack pointer
  logic [7:0] mmxr_q, aret_mmxr;
  logic [7:0] snap_mmxr [0:2];
  logic [2:0] cpy_slow;
  always_comb begin
    logic [7:0] c;
    logic       mmx;
    c = mmxr_q;
    for (int k = 0; k < 3; k++) begin
      mmx         = (uq_in[k].fp_pop == 2'd3);
      cpy_slow[k] = p_cpy[k] && mmx && !c[uq_in[k].fp_src2_st];
      if (uq_in[k].fp_xchg || (uq_in[k].fp_dst_en && !uq_in[k].fp_dst_tmp && !mmx)) c = 8'd0;
      else if (uq_in[k].fp_dst_en && !uq_in[k].fp_dst_tmp)                          c[uq_in[k].fp_dst_st] = 1'b1;
      snap_mmxr[k] = c;
    end
  end
  // A checkpoint is written one clock after the dispatch: the position is then the one behind the whole group
  wire [1:0] ckpt_ln = p_ckpt[0] ? 2'd0 : p_ckpt[1] ? 2'd1 : 2'd2;
  always_ff @(posedge clk) begin
    wf0_adj_q <= wf0_push && (cum_iqf0[ckpt_ln] == 2'd0);
    wf1_adj_q <= wf1_push && (cum_iqf1[ckpt_ln] == 2'd0);
  end

  always_comb begin
    for (int k = 0; k < 3; k++) begin
      p_val[k]    = uq_in[k].valid;
      p_prd[k]    = uq_meta_in[k].has_rd;
      p_fpst[k]   = uq_meta_in[k].is_fpst;
      p_flg[k]    = uq_in[k].writes_flags;
      p_cf[k]     = uq_in[k].writes_cf;
      p_cpy[k]    = uq_meta_in[k].is_cpy;
      p_fprd[k]   = uq_meta_in[k].takes_fp;
      p_fpdst[k]  = uq_in[k].fp_dst_en;
      p_fpcc[k]   = uq_in[k].fp_writes_cc;
      p_fpcw[k]   = uq_meta_in[k].is_cwp;
      p_seg[k]    = uq_meta_in[k].is_seg;
      p_fcw[k]    = uq_meta_in[k].is_cwp && !uq_meta_in[k].is_seg;
      p_ckpt[k]   = uq_meta_in[k].is_ckpt;
      p_ld[k]     = (uq_meta_in[k].qtype == 4'd2);
      p_st[k]     = (uq_meta_in[k].qtype == 4'd5) && (uq_in[k].cc != 4'd15);
      p_route[k]  = uq_meta_in[k].qtype[3]
                    ? ((k == 0) ? alu_r0_q : (k == 1) ? alu_r1_q : alu_r2_q)
                    : uq_meta_in[k].qtype[2:0];
    end

    // Unconditional parallel prefix sums across k=0,1,2
    pre_prd[0]  = 2'd0; cum_prd[0]  = {1'b0, p_prd[0]};
    pre_prd[1]  = cum_prd[0]; cum_prd[1] = cum_prd[0] + {1'b0, p_prd[1]};
    pre_prd[2]  = cum_prd[1]; cum_prd[2] = cum_prd[1] + {1'b0, p_prd[2]};

    pre_flg[0]  = 2'd0; cum_flg[0]  = {1'b0, p_flg[0]};
    pre_flg[1]  = cum_flg[0]; cum_flg[1] = cum_flg[0] + {1'b0, p_flg[1]};
    pre_flg[2]  = cum_flg[1]; cum_flg[2] = cum_flg[1] + {1'b0, p_flg[2]};

    pre_cf[0]   = 2'd0; cum_cf[0]   = {1'b0, p_cf[0]};
    pre_cf[1]   = cum_cf[0];  cum_cf[1]  = cum_cf[0]  + {1'b0, p_cf[1]};
    pre_cf[2]   = cum_cf[1];  cum_cf[2]  = cum_cf[1]  + {1'b0, p_cf[2]};

    pre_fprd[0] = 2'd0; cum_fprd[0] = {1'b0, p_fprd[0]};
    pre_fprd[1] = cum_fprd[0]; cum_fprd[1] = cum_fprd[0] + {1'b0, p_fprd[1]};
    pre_fprd[2] = cum_fprd[1]; cum_fprd[2] = cum_fprd[1] + {1'b0, p_fprd[2]};

    pre_fpcc[0] = 2'd0; cum_fpcc[0] = {1'b0, p_fpcc[0]};
    pre_fpcc[1] = cum_fpcc[0]; cum_fpcc[1] = cum_fpcc[0] + {1'b0, p_fpcc[1]};
    pre_fpcc[2] = cum_fpcc[1]; cum_fpcc[2] = cum_fpcc[1] + {1'b0, p_fpcc[2]};

    pre_fpcw[0] = 2'd0; cum_fpcw[0] = {1'b0, p_fpcw[0]};
    pre_fpcw[1] = cum_fpcw[0]; cum_fpcw[1] = cum_fpcw[0] + {1'b0, p_fpcw[1]};
    pre_fpcw[2] = cum_fpcw[1]; cum_fpcw[2] = cum_fpcw[1] + {1'b0, p_fpcw[2]};

    pre_ld[0]   = 2'd0; cum_ld[0]   = {1'b0, p_ld[0]};
    pre_ld[1]   = cum_ld[0]; cum_ld[1] = cum_ld[0] + {1'b0, p_ld[1]};
    pre_ld[2]   = cum_ld[1]; cum_ld[2] = cum_ld[1] + {1'b0, p_ld[2]};

    pre_st[0]   = 2'd0; cum_st[0]   = {1'b0, p_st[0]};
    pre_st[1]   = cum_st[0]; cum_st[1] = cum_st[0] + {1'b0, p_st[1]};
    pre_st[2]   = cum_st[1]; cum_st[2] = cum_st[1] + {1'b0, p_st[2]};
    // The FPU writes the data of a store into its entry, perhaps before the store itself is dispatched: the entry must be free then
    for (int k = 0; k < 3; k++) need_st[k] = pre_st[k] + {1'b0, p_st[k] || p_fpst[k]};

    cum_iq0[0]  = {1'b0, (p_route[0] == 3'd0)};
    cum_iq0[1]  = cum_iq0[0] + {1'b0, (p_route[1] == 3'd0)};
    cum_iq0[2]  = cum_iq0[1] + {1'b0, (p_route[2] == 3'd0)};

    cum_iq1[0]  = {1'b0, (p_route[0] == 3'd1)};
    cum_iq1[1]  = cum_iq1[0] + {1'b0, (p_route[1] == 3'd1)};
    cum_iq1[2]  = cum_iq1[1] + {1'b0, (p_route[2] == 3'd1)};

    cum_iq2[0]  = {1'b0, (p_route[0] == 3'd6)};
    cum_iq2[1]  = cum_iq2[0] + {1'b0, (p_route[1] == 3'd6)};
    cum_iq2[2]  = cum_iq2[1] + {1'b0, (p_route[2] == 3'd6)};

    cum_iql[0]  = {1'b0, (p_route[0] == 3'd2)};
    cum_iql[1]  = cum_iql[0] + {1'b0, (p_route[1] == 3'd2)};
    cum_iql[2]  = cum_iql[1] + {1'b0, (p_route[2] == 3'd2)};

    cum_iqs[0]  = {1'b0, (p_route[0] == 3'd5)};
    cum_iqs[1]  = cum_iqs[0] + {1'b0, (p_route[1] == 3'd5)};
    cum_iqs[2]  = cum_iqs[1] + {1'b0, (p_route[2] == 3'd5)};

    cum_iqf0[0] = {1'b0, (p_route[0] == 3'd3)};
    cum_iqf0[1] = cum_iqf0[0] + {1'b0, (p_route[1] == 3'd3)};
    cum_iqf0[2] = cum_iqf0[1] + {1'b0, (p_route[2] == 3'd3)};

    cum_iqf1[0] = {1'b0, (p_route[0] == 3'd7)};
    cum_iqf1[1] = cum_iqf1[0] + {1'b0, (p_route[1] == 3'd7)};
    cum_iqf1[2] = cum_iqf1[1] + {1'b0, (p_route[2] == 3'd7)};

    for (int k = 0; k < 3; k++) begin
      // Explicit balanced 2-level LUT6 tree (keep=true prevents -no_timing_driven serial chaining!)
      ok_g0_v[k] = p_val[k] &&
                   (3'(k)        <  rob_cap)    &&
                   ({1'b0, cum_prd[k]} <= ifl_cap) &&
                   (cum_flg[k]   <= ffl_cap)    &&
                   (cum_fprd[k]  <= fpfl_cap)   &&
                   (cum_fpcc[k]  <= fpccfl_cap);
      ok_g1_v[k] = (!p_ckpt[k]   || ckpt_free_found) &&
                   (cum_fpcw[k]  <= fpcwfl_cap) &&
                   (cum_ld[k]    <= lq_cap)     &&
                   (need_st[k]   <= sq_cap)     &&
                   (cum_iq0[k]   <= iq0_cap)    &&
                   (cum_iq1[k]   <= iq1_cap);
      ok_g2_v[k] = (cum_iq2[k]   <= iq2_cap)    &&
                   (cum_iql[k]   <= iql_cap)    &&
                   (cum_iqs[k]   <= iqs_cap)    &&
                   (cum_iqf0[k]  <= iqf0_cap)   &&
                   (cum_iqf1[k]  <= iqf1_cap)   &&
                   (cum_cf[k]    <= cffl_cap)   &&
                   !seg_sync_busy && !((k >= 1) && p_seg[0]) && !((k == 2) && p_seg[1]);   // a segment load ends its group
      lane_ok[k] = ok_g0_v[k] && ok_g1_v[k] && ok_g2_v[k];
    end

    // Full 3-wide dispatch RIGHT THROUGH branches, FLDCW, AND 3-wide x87 stack mutations (flat 1-LUT!)
    disp_accept[0] = !do_flush && !pipe_freeze_sys && (smc_st == SMC_IDLE) && !halted && lane_ok[0];
    disp_accept[1] = !do_flush && !pipe_freeze_sys && (smc_st == SMC_IDLE) && !halted && lane_ok[0] && lane_ok[1] &&
                     !(p_ckpt[0] && p_ckpt[1]);
    disp_accept[2] = !do_flush && !pipe_freeze_sys && (smc_st == SMC_IDLE) && !halted && lane_ok[0] && lane_ok[1] && lane_ok[2] &&
                     !(p_ckpt[0] && p_ckpt[1]) && !((p_ckpt[0] || p_ckpt[1]) && p_ckpt[2]);
    disp_cnt       = disp_accept[2] ? 2'd3 : disp_accept[1] ? 2'd2 : disp_accept[0] ? 2'd1 : 2'd0;
  end

  // Step 10b: Full 3-Wide Parallel Int + x87 FP Rename!
  always_comb begin
    logic [PRF_BITS-1:0]  alloc_prd   [0:2];
    logic [FLG_BITS-1:0]  alloc_flg   [0:2];
    logic [CF_BITS-1:0]   alloc_cf    [0:2];
    logic [FPRF_BITS-1:0] alloc_fprd  [0:2];
    logic [FPRF_BITS-1:0] new_fprd    [0:2];    // what the map gets for the destination: a free register, or for a copy that of the source
    logic [FPCC_BITS-1:0] alloc_fpcc  [0:2];
    logic [FPCW_BITS-1:0] alloc_fpcw;

    logic [PRF_BITS-1:0]  snap_int_rat  [0:2][0:ARCH_REGS-1];
    logic [FLG_BITS-1:0]  snap_flg_rat  [0:2];
    logic [CF_BITS-1:0]   snap_cf_rat   [0:2];
    logic [FPRF_BITS-1:0] snap_fp_rat   [0:2][0:ARCH_FPREGS-1];
    logic [2:0]           snap_fp_top   [0:2];
    logic [FPCC_BITS-1:0] snap_fpcc_rat [0:2];
    logic [FPCW_BITS-1:0] snap_fpcw_rat [0:2];
    logic [FPCW_BITS-1:0] snap_seg_rat  [0:2][0:4];
    logic                 rd_seg;
    logic [FPRF_BITS-1:0] cur_fp_rat    [0:ARCH_FPREGS-1];
    logic [ARCH_FPREGS-1:0] cur_fp_rdy;
    logic [2:0]           cur_fp_top;
    ckpt_t                snap_ckpt     [0:2];

    dec_uop_t             du;
    ren_uop_t             ru;
    logic [3:0]           fp_s1_a, fp_s2_a, fp_d_a, s0_a, si_a;
    logic [2:0]           after_push_top, map_top;
    logic                 is_mmx;
    logic [ROB_BITS-1:0]  this_rob;
    logic [FPRF_BITS-1:0] tmp_fp;
    logic                 tmp_fp_rdy;
    logic                 raw1, raw2, raw_flg, raw_cf, raw_fpcc, raw_fpcw;
    logic [PRF_BITS-1:0]  r_base1, r_base2, r_base_d;

    du = '0; ru = '0;
    fp_s1_a = 4'd0; fp_s2_a = 4'd0; fp_d_a = 4'd0; s0_a = 4'd0; si_a = 4'd0;
    after_push_top = 3'd0; map_top = 3'd0; is_mmx = 1'b0; this_rob = '0; tmp_fp = '0; tmp_fp_rdy = 1'b0;
    raw1 = 1'b0; raw2 = 1'b0; raw_flg = 1'b0; raw_cf = 1'b0; raw_fpcc = 1'b0; raw_fpcw = 1'b0; rd_seg = 1'b0;
    r_base1 = '0; r_base2 = '0; r_base_d = '0;

    // C7: Pre-read free-list allocations from 4-bank head windows (16:1+4:1 instead of 6x 64:1 muxes!)
    for (int k = 0; k < 3; k++) begin
      alloc_prd[k]  = int_fl_win[pre_prd[k]];
      alloc_flg[k]  = flg_fl_win[pre_flg[k]];
      alloc_cf[k]   = cf_fl_win[pre_cf[k]];
      alloc_fprd[k] = fp_fl_win[pre_fprd[k]];
      alloc_fpcc[k] = fpcc_fl_win[pre_fpcc[k]];
    end
    alloc_fpcw = fpcw_fl[fpcw_fl_head[FPCW_BITS-1:0]];

    // Copies: the register of the source, looked up beside the chain of the x87 stack below (that is the longest path of the renaming) and put in the place of the free
    // register before the chain. The numbers are absolute, so only the map and the MMX instructions before it in the group count: behind an x87 instruction that
    // writes a register the copy is one for the system unit (cpy_slow), and what stands here will be flushed
    new_fprd[0] = p_cpy[0] ? fp_rat[{1'b0, uq_in[0].fp_src2_st}] : alloc_fprd[0];
    new_fprd[1] = !p_cpy[1] ? alloc_fprd[1] :
                  (p_fpdst[0] && !uq_in[0].fp_dst_tmp && (uq_in[0].fp_dst_st == uq_in[1].fp_src2_st)) ? new_fprd[0] : fp_rat[{1'b0, uq_in[1].fp_src2_st}];
    new_fprd[2] = !p_cpy[2] ? alloc_fprd[2] :
                  (p_fpdst[1] && !uq_in[1].fp_dst_tmp && (uq_in[1].fp_dst_st == uq_in[2].fp_src2_st)) ? new_fprd[1] :
                  (p_fpdst[0] && !uq_in[0].fp_dst_tmp && (uq_in[0].fp_dst_st == uq_in[2].fp_src2_st)) ? new_fprd[0] : fp_rat[{1'b0, uq_in[2].fp_src2_st}];

    // Compute flat post-lane snapshots for int_rat, flg_rat, cf_rat, fpcc_rat, fpcw_rat
    for (int r = 0; r < ARCH_REGS; r++) begin
      snap_int_rat[0][r] = (p_prd[0]  && (4'(r) == uq_in[0].rd)) ? alloc_prd[0]  : int_rat[r];
      snap_int_rat[1][r] = (p_prd[1]  && (4'(r) == uq_in[1].rd)) ? alloc_prd[1]  : snap_int_rat[0][r];
      snap_int_rat[2][r] = (p_prd[2]  && (4'(r) == uq_in[2].rd)) ? alloc_prd[2]  : snap_int_rat[1][r];
    end
    snap_flg_rat[0]  = p_flg[0]  ? alloc_flg[0]  : flg_rat;
    snap_flg_rat[1]  = p_flg[1]  ? alloc_flg[1]  : snap_flg_rat[0];
    snap_flg_rat[2]  = p_flg[2]  ? alloc_flg[2]  : snap_flg_rat[1];
    snap_cf_rat[0]   = p_cf[0]   ? alloc_cf[0]   : cf_rat;
    snap_cf_rat[1]   = p_cf[1]   ? alloc_cf[1]   : snap_cf_rat[0];
    snap_cf_rat[2]   = p_cf[2]   ? alloc_cf[2]   : snap_cf_rat[1];
    snap_fpcc_rat[0] = p_fpcc[0] ? alloc_fpcc[0] : fpcc_rat;
    snap_fpcc_rat[1] = p_fpcc[1] ? alloc_fpcc[1] : snap_fpcc_rat[0];
    snap_fpcc_rat[2] = p_fpcc[2] ? alloc_fpcc[2] : snap_fpcc_rat[1];
    snap_fpcw_rat[0] = p_fcw[0] ? alloc_fpcw : fpcw_rat;
    snap_fpcw_rat[1] = p_fcw[1] ? alloc_fpcw : snap_fpcw_rat[0];
    snap_fpcw_rat[2] = p_fcw[2] ? alloc_fpcw : snap_fpcw_rat[1];
    for (int k = 0; k < 3; k++)
      for (int s = 0; s < 5; s++)
        snap_seg_rat[k][s] = (p_seg[k] && (seg_slot(uq_in[k].seg_id) == 3'(s))) ? alloc_fpcw : seg_rat[s];

    // Initialize rolling 9-entry x87 FP RAT, parallel 9-bit readiness & 3-bit fp_top!
    // Pre-reading fp_ready[fp_rat[r]] breaks the 17-level fp_fl -> cur_fp_rat -> fp_ready path!
    for (int r = 0; r < ARCH_FPREGS; r++) begin
      cur_fp_rat[r] = fp_rat[r];
      cur_fp_rdy[r] = fp_ready[fp_rat[r]];
    end
    cur_fp_top = fp_top;

    // Rename all 3 lanes (Int + full 3-wide x87 stack push/pop/FXCH!)
    for (int k = 0; k < 3; k++) begin
      du       = uq_in[k];
      this_rob = ROB_BITS'(rob_tail + (ROB_BITS+1)'(k));
      ru       = '0;
      ru.valid        = 1'b1;
      ru.op           = du.op;
      ru.fu           = du.fu;
      ru.width        = du.width;
      ru.rob_idx      = this_rob;
      ru.rs1_hi8      = du.rs1_hi8;
      ru.rs2_hi8      = du.rs2_hi8;
      ru.rd_hi8       = du.rd_hi8;
      ru.use_imm      = du.use_imm;
      ru.reads_flags  = du.reads_flags;
      ru.writes_flags = du.writes_flags;
      ru.reads_cf     = du.reads_cf;
      ru.writes_cf    = du.writes_cf;
      ru.reads_fpcw   = ((du.op == UOP_FP_FNSTCW) && (du.cc == 4'd0)) ||
                        (du.op inside {UOP_FP_ADD, UOP_FP_SUB,
                                       UOP_FP_MUL, UOP_FP_DIV, UOP_FP_SQRT, UOP_FP_PACK, UOP_FP_MISC});
      ru.writes_fpcw  = p_fcw[k];
      ru.is_seg       = p_seg[k];
      ru.seg_add      = (du.op == UOP_ADD) && du.has_base;
      rd_seg          = (du.fu == FU_LD) || (du.fu == FU_ST) || p_seg[k] || ru.seg_add || ((du.op == UOP_FP_FNSTCW) && (du.cc == 4'd1));
      ru.cc           = du.cc;
      ru.scale        = du.scale;
      ru.has_base     = du.has_base;
      ru.has_idx      = du.has_idx;
      ru.imm          = du.imm;
      ru.is_branch    = du.is_branch;
      ru.is_call      = du.is_call;
      ru.is_ret       = du.is_ret;
      ru.is_cond      = (du.op == UOP_JCC) || du.is_fused;
      ru.is_fused     = du.is_fused;
      ru.is_pred      = du.is_pred;
      ru.fuse_imm     = du.fuse_imm;
      ru.is_internal  = (du.op == UOP_JCC) && du.has_base && !du.cc[3];
      ru.ckpt_id      = ckpt_free_id;
      ru.pred_taken   = du.pred_taken;
      ru.pred_target  = du.pred_target;
      ru.pred_br_tag  = du.pred_br_tag;
      ru.pc           = du.pc;
      ru.next_pc      = du.next_pc;

      // Flat 1-level FF int_rat read + direct 2-way RAW override!
      r_base1   = int_rat[du.rs1];
      r_base2   = int_rat[du.rs2];
      r_base_d  = int_rat[du.rd];

      ru.prs1_en = (du.rs1 != REG_NONE);
      ru.prs2_en = (du.rs2 != REG_NONE);
      if (k == 0) begin
        ru.prs1        = ru.prs1_en ? r_base1 : '0;
        ru.prs2        = ru.prs2_en ? r_base2 : '0;
        ru.pflg_src    = flg_rat;
        ru.pcf_src     = cf_rat;
        ru.fpcc_src    = fpcc_rat;
        ru.pfpcw_src   = fpcw_rat;
        disp_old_prd[0]  = p_prd[0]  ? r_base_d : '0;
      end else if (k == 1) begin
        ru.prs1 = !ru.prs1_en ? '0 :
                  (p_prd[0]  && (du.rs1 == uq_in[0].rd)) ? alloc_prd[0]  : r_base1;
        ru.prs2 = !ru.prs2_en ? '0 :
                  (p_prd[0]  && (du.rs2 == uq_in[0].rd)) ? alloc_prd[0]  : r_base2;
        ru.pflg_src = snap_flg_rat[0];
        ru.pcf_src  = snap_cf_rat[0];
        ru.fpcc_src = snap_fpcc_rat[0];
        ru.pfpcw_src= snap_fpcw_rat[0];
        disp_old_prd[1]  = !p_prd[1] ? '0 :
                           (p_prd[0]  && (du.rd == uq_in[0].rd)) ? alloc_prd[0]  : r_base_d;
      end else begin
        ru.prs1 = !ru.prs1_en ? '0 :
                  (p_prd[1]  && (du.rs1 == uq_in[1].rd)) ? alloc_prd[1]  :
                  (p_prd[0]  && (du.rs1 == uq_in[0].rd)) ? alloc_prd[0]  : r_base1;
        ru.prs2 = !ru.prs2_en ? '0 :
                  (p_prd[1]  && (du.rs2 == uq_in[1].rd)) ? alloc_prd[1]  :
                  (p_prd[0]  && (du.rs2 == uq_in[0].rd)) ? alloc_prd[0]  : r_base2;
        ru.pflg_src = snap_flg_rat[1];
        ru.pcf_src  = snap_cf_rat[1];
        ru.fpcc_src = snap_fpcc_rat[1];
        ru.pfpcw_src= snap_fpcw_rat[1];
        disp_old_prd[2]  = !p_prd[2] ? '0 :
                           (p_prd[1]  && (du.rd == uq_in[1].rd)) ? alloc_prd[1]  :
                           (p_prd[0]  && (du.rd == uq_in[0].rd)) ? alloc_prd[0]  : r_base_d;
      end

      if (rd_seg) ru.pfpcw_src = seg_prn(du.seg_id);     // no producer in the same group: a segment load ends its group

      // 3-Wide Rolling x87 FP Source Read + Stack Mutation (FXCH / Push / Pop / Dst!)
      is_mmx         = (du.fp_pop == 2'd3);              // MMX: absolute register numbers, TOP := 0
      map_top        = is_mmx ? 3'd0 : cur_fp_top;
      fp_s1_a        = du.fp_src1_tmp ? 4'd8 : {1'b0, (map_top + du.fp_src1_st)};
      fp_s2_a        = du.fp_src2_tmp ? 4'd8 : {1'b0, (map_top + du.fp_src2_st)};
      after_push_top = du.fp_push ? (map_top - 3'd1) : map_top;
      fp_d_a         = du.fp_dst_tmp ? 4'd8 : {1'b0, (after_push_top + du.fp_dst_st)};

      ru.fprs1_en    = du.fp_src1_en;
      ru.fprs1       = du.fp_src1_en ? cur_fp_rat[fp_s1_a] : '0;
      ru.fprs2_en    = du.fp_src2_en;
      ru.fprs2       = du.fp_src2_en ? cur_fp_rat[fp_s2_a] : '0;
      ru.fp_reads_cc = du.fp_reads_cc;
      ru.fp_top_snap = cur_fp_top;
      disp_rfa_ok[k] = !ru.fprs1_en || cur_fp_rdy[fp_s1_a];
      disp_rfb_ok[k] = !ru.fprs2_en || cur_fp_rdy[fp_s2_a];

      disp_old_fprd[k] = p_fpdst[k] ? cur_fp_rat[fp_d_a] : '0;

      // Apply lane k's x87 stack mutation onto rolling cur_fp_rat / cur_fp_rdy / cur_fp_top
      if (du.fp_xchg) begin
        s0_a             = {1'b0, cur_fp_top};
        si_a             = {1'b0, (cur_fp_top + du.fp_src2_st)};
        tmp_fp           = cur_fp_rat[s0_a];
        cur_fp_rat[s0_a] = cur_fp_rat[si_a];
        cur_fp_rat[si_a] = tmp_fp;
        tmp_fp_rdy       = cur_fp_rdy[s0_a];
        cur_fp_rdy[s0_a] = cur_fp_rdy[si_a];
        cur_fp_rdy[si_a] = tmp_fp_rdy;
      end
      if (p_fpdst[k]) begin                              // (the copy of a register that is ready: whoever reads it in the same group finds that out a clock later, late_f*)
        cur_fp_rat[fp_d_a] = new_fprd[k];
        cur_fp_rdy[fp_d_a] = 1'b0;
      end
      cur_fp_top = is_mmx ? 3'd0 : (after_push_top + {1'b0, du.fp_pop});

      for (int r = 0; r < ARCH_FPREGS; r++) snap_fp_rat[k][r] = cur_fp_rat[r];
      snap_fp_top[k] = cur_fp_top;

      // Parallel readiness for Int / Flags / FPCC (FP readiness already computed via cur_fp_rdy!)
      raw1 = ((k >= 1) &&  (p_prd[0] && (uq_in[0].rd == du.rs1))) ||
             ((k == 2) &&  (p_prd[1] && (uq_in[1].rd == du.rs1)));
      raw2 = ((k >= 1) &&  (p_prd[0] && (uq_in[0].rd == du.rs2))) ||
             ((k == 2) &&  (p_prd[1] && (uq_in[1].rd == du.rs2)));
      raw_flg  = ((k >= 1) && p_flg[0])  || ((k == 2) && p_flg[1]);
      raw_cf   = ((k >= 1) && p_cf[0])   || ((k == 2) && p_cf[1]);
      raw_fpcc = ((k >= 1) && p_fpcc[0]) || ((k == 2) && p_fpcc[1]);
      raw_fpcw = ((k >= 1) && p_fcw[0]) || ((k == 2) && p_fcw[1]);

      disp_r1_ok[k]   = !ru.prs1_en     || (!raw1     && int_is_ready_disp(r_base1));
      disp_r2_ok[k]   = !ru.prs2_en     || (!raw2     && int_is_ready_disp(r_base2));
      disp_s1_spec[k] = 1'b0;
      disp_s2_spec[k] = 1'b0;
      disp_rflg_ok[k] = !ru.reads_flags || (!raw_flg  && flg_is_ready_disp(flg_rat));
      disp_rcf_ok[k]  = !ru.reads_cf    || (!raw_cf   && cf_is_ready_disp(cf_rat));
      disp_rcc_ok[k]  = !ru.fp_reads_cc || (!raw_fpcc && fpcc_ready[fpcc_rat]);
      disp_rcw_ok[k]  = rd_seg ? seg_rdy_c[du.seg_id] : (!ru.reads_fpcw || (!raw_fpcw && fpcw_is_ready_disp(fpcw_rat)));

      // Destinations
      disp_old_pflg[k]  = p_flg[k]  ? ru.pflg_src  : '0;
      disp_old_pcf[k]   = p_cf[k]   ? ru.pcf_src   : '0;
      disp_old_fpcc[k]  = p_fpcc[k] ? ru.fpcc_src  : '0;
      disp_old_pfpcw[k] = p_fpcw[k] ? ru.pfpcw_src : '0;

      if (p_prd[k])               begin ru.prd       = alloc_prd[k];  ru.prd_en       = 1'b1; end
      if (p_flg[k])  begin ru.pflg_dst  = alloc_flg[k];                          end
      if (p_cf[k])   begin ru.pcf_dst   = alloc_cf[k];                           end
      if (p_fprd[k]) begin ru.fprd      = alloc_fprd[k]; ru.fprd_en      = 1'b1; end
      if (p_fpcc[k]) begin ru.fpcc_dst  = alloc_fpcc[k]; ru.fp_writes_cc = 1'b1; end
      if (p_fpcw[k]) begin ru.pfpcw_dst = alloc_fpcw;                            end

      // LSU LQ/SQ indices directly from parallel pre_ld / pre_st!
      ru.lq_idx = LQ_BITS'(cur_lq_tail + LQ_PB'(pre_ld[k]));
      ru.sq_idx = SQ_BITS'(cur_sq_tail + (SQ_BITS+1)'(pre_st[k]));
      ru.seg_id = du.seg_id;
      ru.addr16 = du.addr16;

      disp_u[k]        = ru;
      disp_route[k]    = p_route[k];
      disp_has_ckpt[k] = p_ckpt[k];

      // Pre-pack cold ROB info struct for 4-bank 1R1W LUTRAM write
      disp_rob_info[k] = '{
        is_last_uop: du.is_last_uop, is_fused: (du.is_fused || du.is_pred),
        is_ld: (du.fu == FU_LD), is_st: (du.fu == FU_ST) && (du.cc != 4'd15),
        is_branch: du.is_branch, br_tag: du.pred_br_tag, has_ckpt: p_ckpt[k], ckpt_id: ru.ckpt_id,
        is_sys: (du.fu == FU_SYS) || p_cpy[k], op: du.op, width: du.width,
        arch_rd: du.rd, prd: ru.prd, old_prd: disp_old_prd[k], prd_en: ru.prd_en,
        pflg_dst: ru.pflg_dst, old_pflg: disp_old_pflg[k], writes_flags: ru.writes_flags,
        pcf_dst: ru.pcf_dst, old_pcf: disp_old_pcf[k], writes_cf: ru.writes_cf,
        fprd: new_fprd[k], old_fprd: disp_old_fprd[k], fprd_en: p_fpdst[k], fp_alloc: ru.fprd_en,
        fp_dst_a: fp_d_a, fp_xchg: du.fp_xchg,
        fp_xchg_si: ru.fp_top_snap + du.fp_src2_st,
        fp_new_top: cur_fp_top,
        fp_tg: is_mmx ? (du.fp_push ? 3'd4 : 3'd3) : (du.fp_push && (du.fp_pop != 2'd0)) ? 3'd5 :
               ((du.op == UOP_NOP) && du.fp_src2_tmp) ? 3'd0 : {1'b0, du.fp_pop},
        fpcc_dst: ru.fpcc_dst, old_fpcc: disp_old_fpcc[k], fp_writes_cc: ru.fp_writes_cc,
        pfpcw_dst: ru.pfpcw_dst, old_pfpcw: disp_old_pfpcw[k], writes_fpcw: p_fpcw[k],
        prs1: ru.prs1, prs1_en: ru.prs1_en, prs2: ru.prs2, prs2_en: ru.prs2_en,
        use_imm: du.use_imm, imm: du.imm, seg_id: du.seg_id, addr16: du.addr16, cc: du.cc,
        pc: du.pc, next_pc: du.next_pc
      };

      // Checkpoint snapshot (exact post-lane Int + x87 FP RAT/top/free-list!)
      snap_ckpt[k]              = '0;
      snap_ckpt[k].valid        = 1'b1;
      snap_ckpt[k].rob_idx      = this_rob;
      snap_ckpt[k].rob_tail     = rob_tail + (ROB_BITS+1)'(k) + 1'b1;
      for (int r = 0; r < ARCH_REGS; r++)   snap_ckpt[k].int_rat[r] = snap_int_rat[k][r];
      snap_ckpt[k].flg_rat      = snap_flg_rat[k];
      snap_ckpt[k].cf_rat       = snap_cf_rat[k];
      for (int r = 0; r < ARCH_FPREGS; r++) snap_ckpt[k].fp_rat[r]  = snap_fp_rat[k][r];
      snap_ckpt[k].fpcc_rat     = snap_fpcc_rat[k];
      snap_ckpt[k].fpcw_rat     = snap_fpcw_rat[k];
      for (int s = 0; s < 5; s++) snap_ckpt[k].seg_rat[s] = seg_rat[s];      // a branch and a segment load are never in one group in this order
      snap_ckpt[k].fp_top       = snap_fp_top[k];
      snap_ckpt[k].mmxr         = snap_mmxr[k];
      snap_ckpt[k].int_fl_head  = int_fl_head  + (PRF_BITS+1)'(cum_prd[k]);
      snap_ckpt[k].flg_fl_head  = flg_fl_head  + (FLG_BITS+1)'(cum_flg[k]);
      snap_ckpt[k].cf_fl_head   = cf_fl_head   + (CF_BITS+1)'(cum_cf[k]);
      snap_ckpt[k].fp_fl_head   = fp_fl_head   + (FPRF_BITS+1)'(cum_fprd[k]);
      snap_ckpt[k].fpcc_fl_head = fpcc_fl_head + (FPCC_BITS+1)'(cum_fpcc[k]);
      snap_ckpt[k].fpcw_fl_head = fpcw_fl_head + (FPCW_BITS+1)'(cum_fpcw[k]);
      snap_ckpt[k].lq_tail      = cur_lq_tail  + LQ_PB'(cum_ld[k]);
      snap_ckpt[k].sq_tail      = cur_sq_tail  + (SQ_BITS+1)'(cum_st[k]);

      // Drive LSU alloc ports (gated cleanly by disp_accept[k])
      alloc_ld_en[k]      = disp_accept[k] && p_ld[k];
      alloc_ld_rob[k]     = this_rob;
      alloc_ld_pc_hash[k] = du.pc[7:0] ^ du.pc[15:8] ^ {du.pc[19:16], 4'd0};
      alloc_ld_op[k]      = du.op;
      alloc_ld_w[k]       = du.width;
      alloc_ld_cc[k]      = du.cc;
      alloc_ld_prd[k]     = ru.prd;
      alloc_ld_prd_en[k]  = ru.prd_en;
      alloc_ld_fprd[k]    = ru.fprd;
      alloc_ld_fprd_en[k] = ru.fprd_en;
      alloc_st_en[k]      = disp_accept[k] && p_st[k];
      alloc_st_rob[k]     = this_rob;
      alloc_st_w[k]       = du.width;
    end

    // Select final post-dispatch Int / Flg / CF / FP / FPCC / FPCW RAT & Free List heads by disp_cnt!
    if (disp_cnt == 2'd3) begin
      for (int r = 0; r < ARCH_REGS; r++)   n_int_rat[r] = snap_int_rat[2][r];
      for (int r = 0; r < ARCH_FPREGS; r++) n_fp_rat[r]  = snap_fp_rat[2][r];
      n_flg_rat      = snap_flg_rat[2];
      n_cf_rat       = snap_cf_rat[2];
      n_fp_top       = snap_fp_top[2];
      n_fpcc_rat     = snap_fpcc_rat[2];
      n_fpcw_rat     = snap_fpcw_rat[2];
      for (int s = 0; s < 5; s++) n_seg_rat[s] = snap_seg_rat[2][s];
      n_int_fl_head  = int_fl_head  + (PRF_BITS+1)'(cum_prd[2]);
      n_flg_fl_head  = flg_fl_head  + (FLG_BITS+1)'(cum_flg[2]);
      n_cf_fl_head   = cf_fl_head   + (CF_BITS+1)'(cum_cf[2]);
      n_fp_fl_head   = fp_fl_head   + (FPRF_BITS+1)'(cum_fprd[2]);
      n_fpcc_fl_head = fpcc_fl_head + (FPCC_BITS+1)'(cum_fpcc[2]);
      n_fpcw_fl_head = fpcw_fl_head + (FPCW_BITS+1)'(cum_fpcw[2]);
    end else if (disp_cnt == 2'd2) begin
      for (int r = 0; r < ARCH_REGS; r++)   n_int_rat[r] = snap_int_rat[1][r];
      for (int r = 0; r < ARCH_FPREGS; r++) n_fp_rat[r]  = snap_fp_rat[1][r];
      n_flg_rat      = snap_flg_rat[1];
      n_cf_rat       = snap_cf_rat[1];
      n_fp_top       = snap_fp_top[1];
      n_fpcc_rat     = snap_fpcc_rat[1];
      n_fpcw_rat     = snap_fpcw_rat[1];
      for (int s = 0; s < 5; s++) n_seg_rat[s] = snap_seg_rat[1][s];
      n_int_fl_head  = int_fl_head  + (PRF_BITS+1)'(cum_prd[1]);
      n_flg_fl_head  = flg_fl_head  + (FLG_BITS+1)'(cum_flg[1]);
      n_cf_fl_head   = cf_fl_head   + (CF_BITS+1)'(cum_cf[1]);
      n_fp_fl_head   = fp_fl_head   + (FPRF_BITS+1)'(cum_fprd[1]);
      n_fpcc_fl_head = fpcc_fl_head + (FPCC_BITS+1)'(cum_fpcc[1]);
      n_fpcw_fl_head = fpcw_fl_head + (FPCW_BITS+1)'(cum_fpcw[1]);
    end else begin
      for (int r = 0; r < ARCH_REGS; r++)   n_int_rat[r] = snap_int_rat[0][r];
      for (int r = 0; r < ARCH_FPREGS; r++) n_fp_rat[r]  = snap_fp_rat[0][r];
      n_flg_rat      = snap_flg_rat[0];
      n_cf_rat       = snap_cf_rat[0];
      n_fp_top       = snap_fp_top[0];
      n_fpcc_rat     = snap_fpcc_rat[0];
      n_fpcw_rat     = snap_fpcw_rat[0];
      for (int s = 0; s < 5; s++) n_seg_rat[s] = snap_seg_rat[0][s];
      n_int_fl_head  = int_fl_head  + (PRF_BITS+1)'(cum_prd[0]);
      n_flg_fl_head  = flg_fl_head  + (FLG_BITS+1)'(cum_flg[0]);
      n_cf_fl_head   = cf_fl_head   + (CF_BITS+1)'(cum_cf[0]);
      n_fp_fl_head   = fp_fl_head   + (FPRF_BITS+1)'(cum_fprd[0]);
      n_fpcc_fl_head = fpcc_fl_head + (FPCC_BITS+1)'(cum_fpcc[0]);
      n_fpcw_fl_head = fpcw_fl_head + (FPCW_BITS+1)'(cum_fpcw[0]);
    end

    // At most 1 checkpoint (always the last accepted lane!)
    disp_ckpt_id    = ckpt_free_id;
    disp_ckpt_we    = (disp_accept[0] && p_ckpt[0]) ||
                      (disp_accept[1] && p_ckpt[1]) ||
                      (disp_accept[2] && p_ckpt[2]);
    disp_ckpt_val   = (disp_accept[2] && p_ckpt[2]) ? snap_ckpt[2] :
                      (disp_accept[1] && p_ckpt[1]) ? snap_ckpt[1] : snap_ckpt[0];
  end

  assign uq_pop_cnt = disp_cnt;

  // Free places after this clock, clamped to what one clock can use, for 0, 1, 2 or 3 dispatched micro-ops (0 also in a flush: then the heads go back)
  (* keep = "true" *) logic [2:0] cap_ifl_c [0:3];
  (* keep = "true" *) logic [2:0] cap_rob_r [0:3][0:3];              // [dispatched][retired]
  (* keep = "true" *) logic [1:0] cap_ffl_c [0:3], cap_cfl_c [0:3], cap_fpfl_c [0:3], cap_fpccfl_c [0:3];
  (* keep = "true" *) logic [3:0] cap_fpcwfl_c, cwp_idle_c;
  always_comb begin
    logic [PRF_BITS:0]  t_i, h_i, c_i;
    logic [FLG_BITS:0]  t_f, h_f, c_f;
    logic [CF_BITS:0]   t_c, h_c, c_c;
    logic [FPRF_BITS:0] t_p, h_p, c_p;
    logic [FPCC_BITS:0] t_q, h_q, c_q;
    logic [FPCW_BITS:0] t_w, h_w, c_w;
    logic [ROB_BITS:0]  h_r, t_r, c_r, c_x;
    // the tails with the registers that come back in this clock
    t_i = int_fl_tail; t_f = flg_fl_tail; t_c = cf_fl_tail; t_p = fp_fl_tail; t_q = fpcc_fl_tail;
    t_w = fpcw_fl_tail + (FPCW_BITS+1)'(ret_q[0].valid && ret_q[0].writes_fpcw);
    for (int k = 0; k < 3; k++) begin
      t_i = t_i + (PRF_BITS+1)'(ret_q[k].valid && ret_q[k].prd_en);
      t_f = t_f + (FLG_BITS+1)'(ret_q[k].valid && ret_q[k].writes_flags);
      t_c = t_c + (CF_BITS+1)'(ret_q[k].valid && ret_q[k].writes_cf);
      t_p = t_p + (FPRF_BITS+1)'(fpr_v[k]);
      t_q = t_q + (FPCC_BITS+1)'(ret_q[k].valid && ret_q[k].fp_writes_cc);
    end
    for (int j = 0; j < 4; j++) begin
      if (j == 0) begin
        h_i = !do_flush ? int_fl_head  : smc_flush_q ? int_fl_tail  - (PRF_BITS+1)'(PRF_SIZE - ARCH_REGS)      : flush_ckpt_rd.int_fl_head;
        h_f = !do_flush ? flg_fl_head  : smc_flush_q ? flg_fl_tail  - (FLG_BITS+1)'(FLG_SIZE - 1)              : flush_ckpt_rd.flg_fl_head;
        h_c = !do_flush ? cf_fl_head   : smc_flush_q ? cf_fl_tail   - (CF_BITS+1)'(CF_SIZE - 1)                : flush_ckpt_rd.cf_fl_head;
        h_p = !do_flush ? fp_fl_head   : smc_flush_q ? fp_fl_chead                                             : flush_ckpt_rd.fp_fl_head;
        h_q = !do_flush ? fpcc_fl_head : smc_flush_q ? fpcc_fl_tail - (FPCC_BITS+1)'(FPCC_SIZE - 1)            : flush_ckpt_rd.fpcc_fl_head;
        h_w = !do_flush ? fpcw_fl_head : smc_flush_q ? fpcw_fl_tail - (FPCW_BITS+1)'(CWP_FREE)                 : flush_ckpt_rd.fpcw_fl_head;
        t_r = !do_flush ? rob_tail     : smc_flush_q ? rob_head                                                : flush_ckpt_rd.rob_tail;
      end else begin
        h_i = int_fl_head  + (PRF_BITS+1)'(cum_prd[j-1]);
        h_f = flg_fl_head  + (FLG_BITS+1)'(cum_flg[j-1]);
        h_c = cf_fl_head   + (CF_BITS+1)'(cum_cf[j-1]);
        h_p = fp_fl_head   + (FPRF_BITS+1)'(cum_fprd[j-1]);
        h_q = fpcc_fl_head + (FPCC_BITS+1)'(cum_fpcc[j-1]);
        h_w = fpcw_fl_head + (FPCW_BITS+1)'(cum_fpcw[j-1]);
        t_r = rob_tail     + (ROB_BITS+1)'(j);
      end
      c_i = t_i - h_i; c_f = t_f - h_f; c_c = t_c - h_c; c_p = t_p - h_p; c_q = t_q - h_q; c_w = t_w - h_w;
      // (the number of retired micro-ops is known last: free places for each number of them)
      h_r = rob_head;
      c_r = {~h_r[ROB_BITS], h_r[ROB_BITS-1:0]} - t_r;
      for (int r = 0; r < 4; r++) begin
        c_x = c_r + (ROB_BITS+1)'(r);
        cap_rob_r[j][r] = (|c_x[ROB_BITS:2]) ? 3'd4 : {1'b0, c_x[1:0]};
      end
      cap_ifl_c[j]    = (|c_i[PRF_BITS:3])  ? 3'd7 : c_i[2:0];
      cap_ffl_c[j]    = (|c_f[FLG_BITS:2])  ? 2'd3 : c_f[1:0];
      cap_cfl_c[j]    = (|c_c[CF_BITS:2])   ? 2'd3 : c_c[1:0];
      cap_fpfl_c[j]   = (|c_p[FPRF_BITS:2]) ? 2'd3 : c_p[1:0];
      cap_fpccfl_c[j] = (|c_q[FPCC_BITS:2]) ? 2'd3 : c_q[1:0];
      cap_fpcwfl_c[j] = |c_w;
      cwp_idle_c[j]   = (c_w == (FPCW_BITS+1)'(CWP_FREE));
    end
  end

  // --------------------------------------------------------------------------
  // 11. 3-Wide In-Order ROB Retirement Logic (with Exact Instruction-Boundary SMC!)
  // --------------------------------------------------------------------------
  logic [1:0]  ret_cnt;
  logic [1:0]  ret_ld_c, ret_st_c;
  logic        ret_smc_drain_now, ret_smc_defer_inval;
  logic [31:0] ret_smc_redir_pc;
  logic        ret_next_mid_insn, ret_next_smc_insn, ret_insn_fin_c, ret_inline4_c;

  always_comb begin
    logic                 cont, re_done, inline_ok, inline4_ok;
    logic                 cur_mid, cur_iat, cur_smc, hit_smc;
    logic [ROB_BITS-1:0]  ridx, rk, rk3;
    rob_info_t            re, rek;
    logic [2:0]           u_ok, u_last;
    logic                 u_ok3, u_last3;
    cont                = 1'b1;
    re_done             = 1'b0;
    inline_ok           = 1'b0;
    inline4_ok          = 1'b0;
    cur_mid             = mid_insn_q;
    cur_iat             = in_atomic_ret_q;
    cur_smc             = smc_insn_pend_q;
    hit_smc             = 1'b0;
    ridx                = '0;
    rk                  = '0;
    rk3                 = ROB_BITS'(rob_head + (ROB_BITS+1)'(3));
    re                  = '0;
    rek                 = '0;
    u_ok                = 3'd0;
    u_last              = 3'd0;
    u_ok3               = 1'b0;
    u_last3             = 1'b0;
    ret_cnt             = 2'd0;
    ret_ld_c            = 2'd0;
    ret_st_c            = 2'd0;
    ret_smc_drain_now   = 1'b0;
    ret_smc_defer_inval = 1'b0;
    ret_smc_redir_pc    = 32'd0;
    step_hit_next_c     = 1'b0;
    ret_insn_fin_c      = 1'b0;
    ret_inline4_c       = 1'b0;
    ret_ss_seen_c       = ss_seen_q;
    ret_ss_end_c        = 1'b0;

    // Retire normally, or finish an in-progress multi-uop (or pre-boundary fused) x86 instruction!
    if (!halted && !do_flush && !init_we && !(dbg_step_mode && step_done_q) && (smc_st == SMC_IDLE) &&
        !sys_u_active_q && !sys_u_req_v_q && !sys_unit_busy && !sys_unit_done &&
        !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done && !ss_block &&
        !(sys_mode && intr_rdy && !begun_insn && !in_atomic_ret_q && !sys_h0_committed_se) &&
        !(sys_mode && (rob_h0_exc || scan_exc_q) && !(dbg_step_mode && (rob_h0.pc != init_entry_pc))) &&
        (!smc_inval_pend_q || begun_insn || sys_h0_committed_se) &&
        (!mem_viol_valid || mid_insn_q || sys_h0_committed_se) &&
        (!mem_viol_pend_q || mv_has_older_insn || mid_insn_q || sys_h0_committed_se)) begin
      for (int k = 0; k < 3; k++) begin
        rk        = ROB_BITS'(rob_head + (ROB_BITS+1)'(k));
        rek       = ret_info[k];
        u_last[k] = rob_last_v[rk];
        u_ok[k]   = rob_valid_v[rk] && rob_done_v[rk] &&                 // (behind the last entry nothing is valid: no need to count)
                    !(sys_mode && rob_exc_v[rk]) &&
                    !((k > 0) && (rek.fp_xchg || rek.writes_fpcw)) &&   // FXCH, FLDCW, segment load: slot 0 only
                    !((k == 0) && (rek.op == UOP_SEGLD) && seg_stale) &&
                    !(viol_chk_busy && (rk == viol_chk_rob)) &&
                    !(mem_viol_valid && (rk == mem_viol_rob)) &&
                    !(mem_viol_pend_q && (rk == mem_viol_rob_q)) &&
                    !(dbg_step_mode && (rek.pc != init_entry_pc));
      end
      u_last3 = rob_last_v[rk3];
      u_ok3   = rob_valid_v[rk3] && rob_done_v[rk3] &&
                !(sys_mode && rob_exc_v[rk3]) &&
                !(viol_chk_busy && (rk3 == viol_chk_rob)) &&
                !(mem_viol_valid && (rk3 == mem_viol_rob)) &&
                !(mem_viol_pend_q && (rk3 == mem_viol_rob_q));
      for (int k = 0; k < 3; k++) begin
        if (cont && rob_valid_v[ROB_BITS'(rob_head + (ROB_BITS+1)'(k))]) begin
          ridx    = ROB_BITS'(rob_head + (ROB_BITS+1)'(k));
          re      = ret_info[k];
          if (dbg_step_mode && rob_valid_v[ridx] && (re.pc != init_entry_pc)) begin
            // Reached the instruction AFTER the single-stepped (or REP-exited) instruction!
            step_hit_next_c = 1'b1;
            cont            = 1'b0;
          end else begin
            // Pure rob_valid_v && rob_done_v; retire rare FXCH in slot 0 only (saves 2x full aret crossbars!)
            re_done = u_ok[k];
            // In sys_mode, enforce atomic multi-uop commit: inline 2/3/4-uop fast path (0 dead bubbles on CALL/REP!)
            // with scan_ok_q / scan_sys_pre_q fallback for >=5-uop instructions.
            if (sys_mode && re_done) begin
              if (!cur_mid && !cur_iat && !u_last[k]) begin
                inline4_ok = 1'b0;
                if (k == 0) begin
                  inline4_ok = u_ok[1] && !u_last[1] && u_ok[2] && !u_last[2] && u_ok3 && u_last3;
                  inline_ok  = (u_ok[1] && u_last[1]) ||
                               (u_ok[1] && !u_last[1] && u_ok[2] && u_last[2]) ||
                               inline4_ok;
                end else if (k == 1) begin
                  inline_ok = u_ok[2] && u_last[2];
                end else begin
                  inline_ok = 1'b0;
                end
                if (!inline_ok && ((k > 0) || (!scan_ok_q && !scan_sys_pre_q && !fin_h0_ok)))
                  re_done = 1'b0;
                else if (inline4_ok)
                  ret_inline4_c = 1'b1;
              end
            end
            if (re_done) begin
              hit_smc = cur_smc || (re.is_st && sq_smc_next[ret_st_c]);    // (ret_st_c: stores retired before it in this cycle)
              ret_cnt = ret_cnt + 2'd1;
              if (re.is_ld) ret_ld_c = ret_ld_c + 2'd1;
              if (re.is_st) ret_st_c = ret_st_c + 2'd1;
              cur_mid = !rob_last_v[ridx];
              if ((k == 0) && (re.op == UOP_SEGLD) && (re.seg_id == SEG_SS)) ret_ss_seen_c = 1'b1;
              if (rob_last_v[ridx]) begin
                ret_ss_end_c   = ret_ss_seen_c;       // end of an instruction that loads SS
                cur_iat        = 1'b0;
                ret_insn_fin_c = 1'b1;
                if (dbg_step_mode && (re.next_pc != init_entry_pc)) begin
                  step_hit_next_c = 1'b1;
                  cont            = 1'b0;
                end else if (hit_smc) begin
                  cur_smc = 1'b0;
                  cont    = 1'b0; // stop retiring at exact x86 instruction boundary!
                  if (re.is_branch) begin
                    ret_smc_defer_inval = 1'b1;
                  end else begin
                    ret_smc_drain_now = 1'b1;
                    ret_smc_redir_pc  = re.next_pc;
                  end
                end else if (ret_ss_seen_c || smc_inval_pend_q || mem_viol_pend_q || mem_viol_valid || (sys_mode && (intr_rdy || tf_arm_q || sys_int_shadow || rob_sys_v[ridx]))) begin
                  // Reached clean x86 instruction boundary while async SMC, mem-viol, INTR, shadow, or non-flushing FU_SYS retires
                  cont = 1'b0;
                end
              end else begin
                cur_smc = hit_smc;
              end
            end else begin
              cont = 1'b0;
            end
          end
        end
      end
    end
    ret_next_mid_insn = cur_mid;
    ret_next_smc_insn = cur_smc;
  end

  assign ret_ld_cnt     = ret_ld_c;
  assign ret_st_cnt     = ret_st_c;
  assign ret_insn_pulse = ret_insn_fin_c;
  always_ff @(posedge clk) begin
    rio_1x_q <= !rst && sys_done_rep_1x;
    dev_rd_q <= !rst && (rio_1x_q || (!(do_flush && flush_rng_q.all) && !ret_insn_fin_c && (dev_ld_go || dev_rd_q)));
  end

  // Shared 3-Port rd_int_prf_c (C3 v6.3: pure-FF ret_q[k].valid select cuts +2.8 ns off rob_head->arch_rf!)
  // Safe: sys_u_launch_any & sys_launch strictly require !ret_q[0].valid && !ret_q[1].valid!
  wire [PRF_BITS-1:0] prf_c_r0_p = ret_q[0].valid ? ret_q[0].prd : rob_h0.prs1;
  wire [PRF_BITS-1:0] prf_c_r1_p = ret_q[1].valid ? ret_q[1].prd : rob_h0.prs2;
  wire [31:0]         prf_c_r0_v = rd_int_prf_c(prf_c_r0_p);
  wire [31:0]         prf_c_r1_v = rd_int_prf_c(prf_c_r1_p);
  wire [31:0]         prf_c_r2_v = rd_int_prf_c(ret_q[2].prd);

  // Shared FP PRF Port 0 (u_sys FSAVE/FSTENV mutually exclusive w/ iq_fp0 issue -> 5->4 ports, -600 LUTs!)
  wire [FPRF_BITS-1:0] fp_rd0_p = sys_u_active_q ? aret_fp_rat[{1'b0, sys_fp_ridx}]
                                                 : pl_fp0.fprs1;
  wire [79:0]          fp_rd0_v = rd_fp_prf(fp_rd0_p);
  assign arch_fp_rdata          = exf0_q.fa;     // a clock later (no result of the FP pipes is on its way while the system unit works)
`ifdef SIMULATION
  assign arch_fp_rdata_c        = fp_rd0_v;
`endif

  // Dedicated 1W1R Distributed LUTRAM Writes for TLB-Miss Virtual Addresses (from pure-FF agu_*_exc_q!)
  always_ff @(posedge clk) begin
    if (agu_ld_exc_v_q && agu_ld_exc_tlb_q && !(do_flush && rob_fl(flush_rng, agu_ld_exc_rob_q)))
      rob_mmu_ld_va[agu_ld_exc_rob_q] <= agu_ld_exc_va_q;
    if (agu_st_exc_v_q && agu_st_exc_tlb_q && !(do_flush && rob_fl(flush_rng, agu_st_exc_rob_q)))
      rob_mmu_st_va[agu_st_exc_rob_q] <= agu_st_exc_va_q;
  end

  // What may come into the FP queues: the dispatch lanes, and as number 3 the oldest one of the waiting room. Its operands are ready if they were at the dispatch, or
  // else looked up in the next clock (lf*_*); only the control word, which has no such second look, is looked up here
  ren_uop_t  nf0_u [0:3], nf1_u [0:3];
  always_comb begin
    for (int k = 0; k < 3; k++) begin nf0_u[k] = disp_u[k]; nf1_u[k] = disp_u[k]; end
    nf0_u[3] = wf0_u;
    nf1_u[3] = wf1_u;
  end
  wire [3:0] nf0_fa = {wf0_rdy[0], disp_rfa_ok};
  wire [3:0] nf0_fb = {wf0_rdy[1], disp_rfb_ok};
  wire [3:0] nf0_cc = {wf0_rdy[2], disp_rcc_ok};
  wire [3:0] nf0_r1 = {wf0_rdy[3], disp_r1_ok | disp_s1_spec};
  wire [3:0] nf0_s1 = {1'b0,       disp_s1_spec};
  wire [3:0] nf0_cw = {wf0_rdy[4] || fpcw_is_ready_disp(wf0_u.pfpcw_src), disp_rcw_ok};
  wire [3:0] nf1_fa = {wf1_rdy[0], disp_rfa_ok};
  wire [3:0] nf1_fb = {wf1_rdy[1], disp_rfb_ok};
  wire [3:0] nf1_cw = {wf1_rdy[4] || fpcw_is_ready_disp(wf1_u.pfpcw_src), disp_rcw_ok};

  // --------------------------------------------------------------------------
  // 12. Sequential State Updates
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      halted      <= 1'b0;
      df_flag     <= 1'b0;
      fp_top      <= 3'd0;
      alu_bal_tog <= 1'b0;
      alu_r0_q    <= 3'd6;
      mul_hold_q  <= 4'd0;
      alu_r1_q    <= 3'd1;
      alu_r2_q    <= 3'd0;

      // Initialize PRFs & Ready vectors (LVT=5 on 0..7 returns init_esp for r4 / 0 else!)
      for (int i = 0; i < PRF_SIZE; i++)  int_prf_lvt[i] <= (i < ARCH_REGS) ? 3'd5 : 3'd0;
      for (int i = 0; i < FLG_SIZE; i++)  flg_prf[i]     <= 5'd0;
      cf_prf <= '0;
      for (int i = 0; i < FPRF_SIZE; i++) fp_prf_lvt[i]  <= 2'd0;
      for (int i = 0; i < FPCC_SIZE; i++) fpcc_prf[i]    <= 4'd0;

      int_ready      <= {{(PRF_SIZE-ARCH_REGS){1'b0}}, {ARCH_REGS{1'b1}}};
      int_spec_ready <= {{(PRF_SIZE-ARCH_REGS){1'b0}}, {ARCH_REGS{1'b1}}};
      flg_spec_ready <= {{(FLG_SIZE-1){1'b0}}, 1'b1};
      cf_spec_ready  <= {{(CF_SIZE-1){1'b0}}, 1'b1};
      fp_ready       <= {{(FPRF_SIZE-ARCH_FPREGS){1'b0}}, {ARCH_FPREGS{1'b1}}};
      fpcc_ready     <= {{(FPCC_SIZE-1){1'b0}}, 1'b1};
      fpcw_ready     <= {2'b11, {(FPCW_SIZE-2-CWP_ARCH){1'b0}}, {CWP_ARCH{1'b1}}};

      // Initialize RATs, Architectural Commit RAT, & architectural shadow RF
      for (int r = 0; r < ARCH_REGS; r++) begin
        int_rat[r]      <= PRF_BITS'(r);
        aret_int_rat[r] <= PRF_BITS'(r);
      end
      for (int r = 0; r < 8; r++) begin
        init_regs_q[r] <= init_gpr_en ? init_gpr[r] : ((r == 4) ? init_esp : 32'd0);
        arch_rf[r]     <= init_gpr_en ? init_gpr[r] : ((r == 4) ? init_esp : 32'd0);
      end
      flg_rat      <= '0;
      aret_flg_rat <= '0;
      cf_rat       <= '0;
      aret_cf_rat  <= '0;
      for (int r = 0; r < ARCH_FPREGS; r++) begin
        fp_rat[r]      <= FPRF_BITS'(r);
        aret_fp_rat[r] <= FPRF_BITS'(r);
      end
      fpcc_rat           <= '0;
      aret_fpcc_rat      <= '0;
      fpcw_rat           <= '0;
      aret_fpcw_rat      <= '0;
      for (int s = 0; s < 5; s++) begin
        seg_rat[s]      <= FPCW_BITS'(s + 1);
        aret_seg_rat[s] <= FPCW_BITS'(s + 1);
      end
      aret_fp_top        <= 3'd0;
      aret_fp_tag        <= 8'd0;
      last_ret_next_pc_q <= init_entry_pc;
      smc_st             <= SMC_IDLE;
      smc_wait_cnt       <= 2'd0;
      smc_redir_pc_q     <= 32'd0;
      smc_inval_pend_q   <= 1'b0;
      smc_hot_q          <= 1'b0;
      mid_insn_q         <= 1'b0;
      smc_insn_pend_q    <= 1'b0;
      smc_flush_q        <= 1'b0;
      sys_inval_uc_q     <= 1'b0;
      uc_ctx_sw_q        <= 1'b0;
      init_we_dly_q      <= 3'd0;
      sys_mode_flush_q   <= 1'b0;
      sys_smc_inval_q    <= 1'b0;
      mem_viol_pend_q    <= 1'b0;
      mem_viol_rob_q     <= '0;
      ld_s2_cancel_q     <= 6'd0;
      scan_ok_q          <= 1'b0;
      scan_undone_v_q    <= 1'b0;
      scan_undone_idx_q  <= '0;
      mmio_rob_head_v_q  <= 1'b0;
      mmio_rob_head_q    <= '0;
      scan_sys_pre_q     <= 1'b0;
      scan_exc_q         <= 1'b0;
      scan_exc_code_q    <= 2'd0;
      scan_exc_rob_q     <= '0;
      rob_mmu_wr         <= '0;
      rob_mmu_cross      <= '0;
      mmu_dw_req_q       <= 1'b0;
      mmu_dw_wr_q        <= 1'b0;
      mmu_dw_cross_q     <= 1'b0;
      mmu_dw_vaddr_q     <= 32'd0;
      sys_u_req_pf_cr2_q <= 32'd0;
      in_atomic_ret_q    <= 1'b0;
      step_done_q        <= 1'b0;
      tf_arm_q           <= 1'b0;
      ss_pend_q          <= 1'b0;
      sys_u_active_q     <= 1'b0;
      sys_u_is_exc_intr_q<= 1'b0;
      sys_u_is_temp_io_q <= 1'b0;
      sl1_v_q <= 1'b0; sl1_ss_q <= 1'b0; sl2_v_q <= 1'b0; sl2_ok_q <= 1'b0;
      sl1_rob_q <= '0; sl2_rob_q <= '0; sl1_dst_q <= '0; sl1_sel_q <= 16'd0;
      sl1_old_q <= '0; ex2_segr_q <= '0;
      segw_v_q <= 1'b0; segw_p_q <= '0; segw_d_q <= '0;
      seg_stale_q <= 1'b0; cwp_idle_q <= 1'b1; seg_none_q <= 1'b1;
      ss_seen_q <= 1'b0; ss_hold_q <= 1'b0; ssb_pend_q <= 1'b0; ssb_rdy_q <= 1'b0;
      sys_u_is_temp_in_q <= 1'b0;
      sys_u_in_merge_q   <= 1'b0;
      sys_u_rob_idx_q    <= '0;
      sys_u_prd_q        <= '0;
      sys_u_pc_q         <= 32'd0;
      sys_u_width_q      <= W32;
      sys_u_req_v_q      <= 1'b0;
      sys_quiesce_q      <= 1'b0;
      sys_u_req_subop_q  <= SYS_NOP;
      sys_u_req_width_q  <= W32;
      sys_u_req_cc_q     <= 4'd0;
      sys_u_req_seg_q    <= SEG_DS;
      sys_u_req_a16_q    <= 1'b0;
      sys_u_req_v1_q     <= 32'd0;
      sys_u_req_v2_q     <= 32'd0;
      sys_u_req_imm_q    <= 32'd0;
      sys_u_req_pc_q     <= 32'd0;
      sys_u_req_npc_q    <= 32'd0;
      sys_u_req_evec_q   <= 5'd0;
      sys_u_req_eerr_q   <= 16'd0;
      sys_u_req_ehas_q   <= 1'b0;

      // Free registers: the rings write their start values themselves and are busy so long: nothing is free before
      int_fl_head <= '0;
      int_fl_tail <= (PRF_BITS+1)'(PRF_SIZE - ARCH_REGS);
      ifl_cap_q   <= 3'd0;

      flg_fl_head <= '0;
      flg_fl_tail <= (FLG_BITS+1)'(FLG_SIZE - 1);
      ffl_cap_q   <= 2'd0;

      cf_fl_head <= '0;
      cf_fl_tail <= (CF_BITS+1)'(CF_SIZE - 1);
      cffl_cap_q <= 2'd0;

      fp_fl_head <= '0;
      fp_fl_chead <= '0;
      sys_fv_q <= 1'b0;
      mmxr_q <= 8'd0;
      aret_mmxr <= 8'd0;
      fp_fl_tail <= (FPRF_BITS+1)'(FPRF_SIZE - ARCH_FPREGS);
      fpfl_cap_q <= 2'd0;

      fpcc_fl_head <= '0;
      fpcc_fl_tail <= (FPCC_BITS+1)'(FPCC_SIZE - 1);
      fpccfl_cap_q <= 2'd0;

      for (int i = 0; i < FPCW_SIZE; i++)
        fpcw_fl[i] <= (i < CWP_FREE) ? FPCW_BITS'(i + CWP_ARCH) : '0;
      fpcw_fl_head <= '0;
      fpcw_fl_tail <= (FPCW_BITS+1)'(CWP_FREE);
      fpcwfl_cap_q <= 1'b1;

      ckpt_valid       <= '0;
      for (int c = 0; c < CKPT_NUM; c++)   ckpt_rob[c] <= '0;
      rob_valid_v      <= '0;
      rob_done_v       <= '0;
      rob_last_v       <= '0;
      rob_sys_v        <= '0;
      rob_exc_v        <= '0;
      rob_if_mod_v     <= '0;
      for (int i = 0; i < ROB_SIZE; i++) rob_exc_code[i] <= 2'd0;
      rob_head         <= '0;
      rob_head_iq1_q   <= '0;
      rob_head_iqm_q   <= '0;
      rob_tail         <= '0;
      rob_cap_q        <= 3'd4;
      sys_wb_pending_q <= 1'b0;
      sys_q            <= '0;

      for (int i = 0; i < 8; i++) begin
        iq_alu0[i] <= '0;
        iq_alu1[i] <= '0;
        iq_alu2[i] <= '0;
        iq_ld[i]   <= '0;
        iq_st[i]   <= '0;
      end
      for (int i = 0; i < IQ_FP_SZ; i++) begin
        iq_fp0[i]  <= '0;
        iq_fp1[i]  <= '0;
      end

      ex0_q <= '0; ex1_q <= '0; ex2_q <= '0; ex2_vfpcw_q <= 16'h037F; tsc_hi_snap_q <= 32'd0;
      sys_u_is_popf_q <= 1'b0; sys_u_pflg_q <= '0; sys_u_pcf_q <= '0;
      rep_trk_v_q <= 1'b0; rep_trk_ovf_q <= 1'b0; rep_trk_pc_q <= 32'd0; rep_trk_cnt_q <= 9'd0;
      for (int k = 0; k < 3; k++) begin ret_rep_kind_q[k] <= 2'd0; ret_rep_pc_q[k] <= 32'd0; end
      rep_train_v_q <= 1'b0; rep_train_pc_q <= 32'd0; rep_train_cnt_q <= 9'd0;
      exm_ld_q <= '0; exm_st_q <= '0;
      exm_ld_imm_p16_q <= 32'd0; exm_st_imm_p3_q <= 32'd0;
      exm_ld_sbase_q   <= 32'd0; exm_ld_sbase_hi_p1_q <= 16'd0; exm_ld_sbase_p16_q <= 32'd0;
      exm_st_sbase_q   <= 32'd0; exm_st_sbase_hi_p1_q <= 16'd0; exm_st_sbase_p3_q  <= 32'd0;
      agu_ld_exc_v_q   <= 1'b0;  agu_ld_exc_tlb_q <= 1'b0; agu_ld_exc_cross_q <= 1'b0;
      agu_ld_exc_rob_q <= '0;    agu_ld_exc_code_q <= 2'd0; agu_ld_exc_va_q <= 32'd0;
      agu_st_exc_v_q   <= 1'b0;  agu_st_exc_is_exc_q <= 1'b0; agu_st_exc_tlb_q <= 1'b0;
      agu_st_exc_cross_q <= 1'b0; agu_st_exc_rob_q <= '0; agu_st_exc_code_q <= 2'd0; agu_st_exc_va_q <= 32'd0;
      spec_ld_v_q <= 1'b0; spec_ld_rdy_q <= 1'b0; spec_ld_miss_q <= 1'b0;
      spec_ld2_v_q <= 1'b0; spec_ld2_q <= '0;
      spec_ld2_va_q <= 32'd0; spec_ld2_imm_px_q <= 32'd0; spec_ld2_sbase_q <= 32'd0; spec_ld2_sbase_px_q <= 32'd0;
      spec_ld2_sbase_hi_p1_q <= 16'd0; spec_ld2_len_m1_q <= 4'd3;
      spec_st_v_q <= 1'b0; spec_st_rdy_q <= 1'b0; spec_st_miss_q <= 1'b0;
      spec_mmu_busy_q <= 1'b0; spec_mmu_killed_q <= 1'b0; spec_mmu_src_q <= 1'b0;
      mmu_spec_d_req_q  <= 1'b0; mmu_spec_d_wr_q <= 1'b0; mmu_spec_d_va_q <= 32'd0;
      spec_ld_q <= '0; spec_st_q <= '0;
      spec_ld_va_q <= 32'd0; spec_ld_imm_px_q <= 32'd0; spec_ld_sbase_q <= 32'd0; spec_ld_sbase_px_q <= 32'd0;
      spec_ld_sbase_hi_p1_q <= 16'd0; spec_ld_len_m1_q <= 4'd3;
      spec_st_va_q <= 32'd0; spec_st_imm_px_q <= 32'd0; spec_st_sbase_q <= 32'd0; spec_st_sbase_px_q <= 32'd0;
      spec_st_sbase_hi_p1_q <= 16'd0; spec_st_len_m1_q <= 4'd3;
      exm_ld_from_spec_q <= 1'b0; exm_st_from_spec_q <= 1'b0;
      exm_ld_raw_imm_q <= 32'd0; exm_ld_seg_lim_q <= 32'hFFFF_FFFF; exm_ld_seg_max_q <= 32'hFFFF_FFFF;
      exm_ld_len_m1_q  <= 4'd3;  exm_ld_seg_chk_q <= 1'b0; exm_ld_seg_sflt_q <= 1'b0;
      exm_ld_seg_ed_q  <= 1'b0;  exm_ld_is_ss_q   <= 1'b0;
      exm_st_raw_imm_q <= 32'd0; exm_st_seg_lim_q <= 32'hFFFF_FFFF; exm_st_seg_max_q <= 32'hFFFF_FFFF;
      exm_st_len_m1_q  <= 4'd3;  exm_st_seg_chk_q <= 1'b0; exm_st_seg_sflt_q <= 1'b0;
      exm_st_seg_ed_q  <= 1'b0;  exm_st_is_ss_q   <= 1'b0;
      exf0_q <= '0; exf1_q <= '0;
      exf0_fpcw_q <= 4'b0011; exf1_fpcw_q <= 4'b0011;
      wb0_q <= '0; wb1_q <= '0; wb2_q <= '0;
      wb0_byp_data_q <= 32'd0; wb1_byp_data_q <= 32'd0; wb2_byp_data_q <= 32'd0;
      wb0_byp_flg_q  <= 5'd0;  wb1_byp_flg_q  <= 5'd0;  wb2_byp_flg_q  <= 5'd0;
      wb0_byp_cf_q   <= 1'b0;  wb1_byp_cf_q   <= 1'b0;  wb2_byp_cf_q   <= 1'b0;
      for (int i = 0; i < 8; i++) aux_e[i] <= '0;
      aux_head <= 3'd0; aux_tail <= 3'd0; aux_cnt <= 4'd0; aux_hi_q <= 1'b0;
      for (int k = 0; k < 3; k++) begin
        ret_q[k]           <= '0;
        dbg_ret_insn_pc[k] <= 32'd0;
      end
      dbg_ret_insn_v   <= 3'b000;
      dbg_rob_head_pc  <= 32'd0;
      dbg_rob_head_op  <= 7'd0;
      br_res_q         <= '0;
      sys_flush_q      <= 1'b0;
      sys_flush_rob_q  <= '0;
      sys_flush_ckpt_q <= '0;
      sys_flush_tgt_q  <= 32'd0;
      do_flush_q       <= 1'b0;
      redirect_valid_q  <= 1'b0;
      redirect_pc_q         <= 32'd0;
      redirect_rep_1x_q     <= 1'b0;
      redirect_rep_bypass_q <= 1'b0;
      redirect_rep_rem_v_q  <= 1'b0;
      redirect_rep_rem_q    <= 2'd0;
      pmu_mmu_fl_q      <= 1'b0;
      pmu_vs_fl_q       <= 1'b0;
      pmu_flush_vec_q   <= 7'd0;
      lsu_flush_q      <= 1'b0;
      flush_rng_q      <= '0;
      flush_rng_lsu_q  <= '0;
      flush_rng_fpu_q  <= '0;
      ex1_div_hold_q   <= 1'b0;
      exf1_ds_hold_q   <= 1'b0;
      exf1_pks_q       <= 1'b0;
      fp_ds_flight_q   <= 1'b0;
      fpu0_stall_q     <= 1'b0;
      fpu1_stall_q     <= 1'b0;
      fp0_int_stall_q  <= 1'b0;
      fp1_int_stall_q  <= 1'b0;
      fpi_val <= 8'd0; fpi_head <= 3'd0; fpi_tail <= 3'd0; fpi_cnt <= 4'd0; fpo_v_q <= 1'b0; movd_fast_q <= 1'b0;

      cnt_cycles        <= 32'd0;
      cnt_retired_insns <= 32'd0;
      cnt_retired_uops  <= 32'd0;
      cnt_branches      <= 32'd0;
      cnt_mispredicts   <= 32'd0;
      cnt_fp_ops        <= 32'd0;
    end else begin
      if (!halted) cnt_cycles <= cnt_cycles + 32'd1;
      alu_bal_tog <= ~alu_bal_tog;
      begin
        // Least-loaded-first permutation of the 3 ALU queues (ALU0 also carries every branch, so its
        // occupancy steers plain ALU uops to ALU1/ALU2). Lanes 0/1/2 get the 1st/2nd/3rd choice.
        logic       le01, le02, le12, mul1;
        logic [3:0] f1e;
        logic [2:0] q1st, q2nd, q3rd;
        logic [3:0] f2nd, f3rd;
        // ALU1 is the only multiplier port: while multiplies are around it counts as 3 entries fuller
        mul1 = 1'b0;
        for (int i = 0; i < 8; i++) mul1 |= iq_alu1[i].valid && (iq_alu1[i].u.fu == FU_MUL);
        mul_hold_q <= mul1 ? 4'd8 : (mul_hold_q != 4'd0) ? mul_hold_q - 4'd1 : 4'd0;
        f1e  = (mul_hold_q == 4'd0) ? iq1_free : (iq1_free > 4'd3) ? (iq1_free - 4'd3) : 4'd0;
        le12 = alu_bal_tog ? (f1e >= iq2_free) : (f1e > iq2_free);
        le01 = (iq0_free > f1e);
        le02 = (iq0_free > iq2_free);
        if (le01 && le02) begin
          q1st = 3'd0; q2nd = le12 ? 3'd1 : 3'd6; q3rd = le12 ? 3'd6 : 3'd1;
          f2nd = le12 ? iq1_free : iq2_free; f3rd = le12 ? iq2_free : iq1_free;
        end else if (le01) begin
          q1st = 3'd6; q2nd = 3'd0; q3rd = 3'd1; f2nd = iq0_free; f3rd = iq1_free;
        end else if (le02) begin
          q1st = 3'd1; q2nd = 3'd0; q3rd = 3'd6; f2nd = iq0_free; f3rd = iq2_free;
        end else begin
          q1st = le12 ? 3'd1 : 3'd6; q2nd = le12 ? 3'd6 : 3'd1; q3rd = 3'd0;
          f2nd = le12 ? iq2_free : iq1_free; f3rd = iq0_free;
        end
        alu_r0_q <= q1st;
        alu_r1_q <= (f2nd <= 4'd1) ? q1st : q2nd;
        alu_r2_q <= (f3rd <= 4'd2) ? q1st : q3rd;
      end

      // ---- A. Latch EX -> WB & Commit Registered WB Ports to PRFs & ROB ----
      // EX stage latches ONLY into small local wb0_q / wb1_q / wb2_q / br_res_q FFs!
      wb0_q            <= (wb0_c.valid && !(do_flush && rob_fl(flush_rng, wb0_c.rob_idx))) ? wb0_c : '0;
      wb1_q            <= (wb1_c.valid && !(do_flush && rob_fl(flush_rng, wb1_c.rob_idx))) ? wb1_c : '0;
      wb2_q            <= (wb2_c.valid && !(do_flush && rob_fl(flush_rng, wb2_c.rob_idx))) ? wb2_c : '0;
      wb0_byp_data_q   <= alu0_res;
      wb1_byp_data_q   <= alu1_res;
      wb2_byp_data_q   <= ex2_res_w;
      wb0_byp_flg_q    <= alu0_nflg[5:1];
      wb1_byp_flg_q    <= alu1_nflg[5:1];
      wb2_byp_flg_q    <= alu2_nflg[5:1];
      wb0_byp_cf_q     <= alu0_nflg[0];
      wb1_byp_cf_q     <= alu1_nflg[0];
      wb2_byp_cf_q     <= alu2_nflg[0];
      br_res_q         <= (br_res_c.valid && !(do_flush && rob_fl(flush_rng, br_res_c.rob_idx))) ? br_res_c : '0;
      do_flush_q        <= next_do_flush_c;
      pmu_mmu_fl_q      <= mmu_retry_flush;
      pmu_vs_fl_q       <= smc_flush_fire || mem_viol_flush_fire;
      pmu_flush_vec_q   <= 7'd0;
      if (do_flush_q) begin
        if (pmu_mmu_fl_q)                    pmu_flush_vec_q[4] <= 1'b1; // MMU walk retry / REP4 #PF
        else if (pmu_vs_fl_q)                pmu_flush_vec_q[5] <= 1'b1; // mem_viol / SMC
        else if (smc_flush_q || sys_flush_q) pmu_flush_vec_q[6] <= 1'b1; // u_sys / CLD/STD
        else if (br_res_q.is_internal)       pmu_flush_vec_q[3] <= 1'b1; // REP internal branch
        else if (br_res_q.is_cond)           pmu_flush_vec_q[0] <= 1'b1; // Conditional branch
        else if (br_res_q.is_ret)            pmu_flush_vec_q[1] <= 1'b1; // RET (RAS)
        else                                 pmu_flush_vec_q[2] <= 1'b1; // Indirect JMP/CALL / direct tgt
      end
      redirect_valid_q  <= next_do_flush_c;
      redirect_rep_rem_v_q <= !full_arch_flush_fire && !(sys_fire && sys_flush) &&
                              br_res_c.valid && br_res_c.mispredict && !rep_jlt4_zero &&
                              !(do_flush && rob_fl(flush_rng, br_res_c.rob_idx)) &&
                              (ex0_q.u.op == UOP_JCC) && ex0_q.u.has_base && (ex0_q.u.cc == 4'd2);
      redirect_rep_rem_q   <= ex0_a[1:0];
      redirect_rep_1x_q <= rep4_pf_downgrade || rep4_sf_fire || sys_done_rep_1x ||
                           ((smc_flush_fire || mem_viol_flush_fire) && rob_h0_is_rep4) ||
                           (!full_arch_flush_fire && !(sys_fire && sys_flush) &&
                            br_res_c.valid && br_res_c.mispredict && !rep_jlt4_zero &&
                            !(do_flush && rob_fl(flush_rng, br_res_c.rob_idx)) &&
                            (ex0_q.u.op == UOP_JCC) && ex0_q.u.has_base &&
                            ((ex0_q.u.cc == 4'd2) || (ex0_q.u.cc == 4'd3)));
      redirect_rep_bypass_q <= !full_arch_flush_fire && !(sys_fire && sys_flush) &&
                               br_res_c.valid && br_res_c.mispredict && rep_exit_under &&
                               !(do_flush && rob_fl(flush_rng, br_res_c.rob_idx));
      // 1-LUT3 flattened redirect_pc_q mux after late br_take_tgt (pre-muxes non-branch PCs in parallel!)
      begin
        logic        non_br_v;
        logic [31:0] non_br_pc, pc_if_tkn, pc_if_fall;
        non_br_v   = init_we || sys_u_flush_fire || ssb_flush_fire || smc_flush_fire || mem_viol_flush_fire || mmu_retry_flush || (sys_fire && sys_flush);
        non_br_pc  = init_we                                 ? init_entry_pc  :
                     sys_u_flush_fire                        ? sys_done_eip   :
                     ssb_flush_fire                          ? last_ret_next_pc_q :
                     smc_flush_fire                          ? smc_redir_pc_q :
                     (mem_viol_flush_fire || mmu_retry_flush) ? rob_h0.pc      : sys_q.next_pc;
        pc_if_tkn  = non_br_v ? non_br_pc : alu0_br_tgt;
        pc_if_fall = non_br_v ? non_br_pc : (rep_exit_under ? ex0_q.u.pc : ex0_q.u.next_pc);
        redirect_pc_q <= br_take_tgt ? pc_if_tkn : pc_if_fall;
      end
      if (ex2_q.valid && (ex2_q.u.op == UOP_FP_FNSTCW) && (ex2_q.u.cc == 4'd3) &&
          !(do_flush && rob_fl(flush_rng, ex2_q.u.rob_idx)))
        tsc_hi_snap_q <= sys_tsc_in[63:32];
      lsu_flush_q      <= next_do_flush_c;
      smc_flush_q      <= full_arch_flush_fire;
      sys_smc_inval_q  <= (sys_unit_done || init_we) ? 1'b0 : (sys_smc_inval_q || (sys_u_in_flight && smc_inval_in));
      // DF-dependent string ops are never cached in UC -> CLD/STD never wipes UC/FTB/RAS!
      // Only wipe RAS on true CR0/CR3/CR4/CS-mode switches (sys_done_flush_bpu), NOT INVLPG/CLTS/POPF/SS!
      sys_inval_uc_q   <= (sys_unit_done && (sys_done_inval_uc || sys_smc_inval_q || smc_inval_in)) || init_we || init_we_dly_q[2];
      uc_ctx_sw_q      <= sys_u_flush_fire || ssb_flush_fire || init_we_dly_q[2];
      init_we_dly_q    <= {init_we_dly_q[1:0], init_we};
      sys_mode_flush_q <= (sys_unit_done && sys_done_flush_bpu) || init_we;
      sys_redir_out    <= sys_unit_done && sys_done_redirect && !sys_done_rep_1x;
      flush_rng_q      <= next_flush_rng_c;
      flush_rng_lsu_q  <= next_flush_rng_c;
      flush_rng_fpu_q  <= next_flush_rng_c;

      // Speculative Load Memory-Ordering Violation Pending Tracker
      // (Independent keep vs new so a same-cycle younger branch flush NEVER drops mem_viol_valid!)
      begin
        logic mv_keep, mv_new;
        mv_keep = mem_viol_pend_q && !(do_flush && (smc_flush_q || rob_fl(flush_rng, mem_viol_rob_q)));
        mv_new  = mem_viol_valid && (smc_st == SMC_IDLE) && !(do_flush && rob_fl(flush_rng, mem_viol_rob));
        if (mv_keep && mv_new) begin
          mem_viol_pend_q <= 1'b1;
          if (rob_age(mem_viol_rob) < rob_age(mem_viol_rob_q))
            mem_viol_rob_q <= mem_viol_rob;
        end else if (mv_new) begin
          mem_viol_pend_q <= 1'b1;
          mem_viol_rob_q  <= mem_viol_rob;
        end else begin
          mem_viol_pend_q <= mv_keep;
        end
      end

      // SMC Drain & Refetch State Machine (0 overhead when smc_st == SMC_IDLE!)
      // CRITICAL: u_sys stack/mem writes to an L1I-cached code/stack line (e.g. DOS CS==SS PUSH Sreg!)
      // already invalidate L1I & Uop Cache and flush FE via sys_u_flush_fire -> MUST NOT trigger
      // smc_st to re-execute the in-flight u_sys instruction at rob_h0.pc!
      mid_insn_q      <= smc_flush_q ? 1'b0 : ret_next_mid_insn;
      smc_insn_pend_q <= smc_flush_q ? 1'b0 : ret_next_smc_insn;
      if (sys_u_flush_fire || init_we) begin
        smc_inval_pend_q <= 1'b0;
        smc_hot_q        <= 1'b0;
        smc_st           <= SMC_IDLE;
      end else begin
        smc_hot_q <= smc_hot_in || (smc_hot_q && !smc_flush_fire);
        if (((smc_inval_in && (!sys_u_in_flight || sys_u_is_temp_io_q)) || ret_smc_defer_inval) &&
            (smc_st != SMC_DRAIN))
          smc_inval_pend_q <= 1'b1;
        case (smc_st)
          SMC_IDLE: begin
            if (ret_smc_drain_now) begin
              smc_redir_pc_q   <= ret_smc_redir_pc;
              smc_inval_pend_q <= 1'b0;
              smc_st           <= SMC_DRAIN;
            end else if (!halted && !do_flush && smc_inval_pend_q && !begun_insn && !ss_block &&
                         !sys_u_in_flight && !mmu_dw_req_q && !mmu_dw_busy && !mmu_dw_done &&
                         !sys_q.valid && !sys_wb_pending_q && !sys_h0_committed_se &&
                         (rob_cnt != '0) && !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid) begin
              smc_redir_pc_q   <= rob_h0.pc;
              smc_inval_pend_q <= 1'b0;
              smc_st           <= SMC_DRAIN;
            end
          end
          SMC_DRAIN: begin
            if (sq_empty && !l1d_busy_in &&
                !ret_q[0].valid && !ret_q[1].valid && !ret_q[2].valid) begin
              smc_wait_cnt <= 2'd3;
              smc_st       <= SMC_SNOOP;
            end
          end
          SMC_SNOOP: begin
            if (smc_wait_cnt != 2'd0) begin
              smc_wait_cnt <= smc_wait_cnt - 2'd1;
            end else begin
              if (!smc_inval_in) smc_inval_pend_q <= 1'b0;
              smc_st           <= SMC_IDLE;
            end
          end
          default: smc_st <= SMC_IDLE;
        endcase
      end
      fpu0_stall_q  <= fpu_wb0_stall;
      fpu1_stall_q  <= fpu_wb1_stall;
      // Integer results: at most two of pipe 0 on the way (aux_q then stays below 8 entries for every arrival pattern of MUL/DIV, FNSTSW,
      // FCOMI and IN); pipe 1: 9 places (FIFO + output register), minus one operation selected now and one in the next cycle
      fp0_int_stall_q <= (aux_cnt >= 4'd2) || (exf0_q.valid && exf0_q.u.prd_en) || fpu_fp0_int_pend;
      fp1_int_stall_q <= ({1'b0, fpi_cnt} + {4'd0, fpo_v_q} + {4'd0, exf1_q.valid && exf1_q.u.prd_en} + {1'b0, fpu_fp1_int_pend}) > 5'd7;
      aux_hi_q      <= (aux_cnt >= 4'd2);

      // 5 Clean One-Hot Registered LVT Updates for 5-Bank RAM64M8 int_prf (banks written below!)
      // sys_wb_gpr_we shares Bank 4 while u_sys owns ROB head (aret_int_rat is disjoint from speculative prds!)
      if (init_we) begin
        halted <= 1'b0;
        for (int r = 0; r < 8; r++) begin
          init_regs_q[r] <= init_gpr_en ? init_gpr[r] : ((r == 4) ? init_esp : 32'd0);
          arch_rf[r]     <= init_gpr_en ? init_gpr[r] : ((r == 4) ? init_esp : 32'd0);
        end
        for (int r = 0; r < ARCH_REGS; r++) begin
          int_prf_lvt[aret_int_rat[r]]    <= 3'd5;
          int_ready[aret_int_rat[r]]      <= 1'b1;
          int_spec_ready[aret_int_rat[r]] <= 1'b1;
        end
      end else begin
        for (int i = 0; i < PRF_SIZE; i++) begin
          logic e0, e1, e2, e3, e4;
          e0 = w0_en && (wb0_q.prd == PRF_BITS'(i));
          e1 = w1_en && (wb1_q.prd == PRF_BITS'(i));
          e4 = w4_en && (wb2_q.prd == PRF_BITS'(i));
          e2 = w2_en && (ld_int_wb.prd == PRF_BITS'(i));
          e3 = sys_wb_gpr_we ? (aret_int_rat[{1'b0, sys_wb_gpr_idx}] == PRF_BITS'(i))
                             : (w3_en && (wb_aux_q.prd == PRF_BITS'(i)));
          if (e0 || e1 || e4 || e2 || e3) begin
            int_prf_lvt[i]    <= e0 ? 3'd0 : e1 ? 3'd1 : e4 ? 3'd2 : e2 ? 3'd3 : 3'd4;
            int_ready[i]      <= 1'b1;
            int_spec_ready[i] <= 1'b1;
          end
        end
        if (sys_wb_gpr_we) arch_rf[sys_wb_gpr_idx] <= sys_wb_gpr_data;
      end

      // 4 Clean One-Hot Registered Write Ports on flg_prf (SPAZO) & cf_prf (CF)
      for (int i = 0; i < FLG_SIZE; i++) begin
        logic f0, f1, f4, f3;
        f0 = w0_fen && (wb0_q.pflg_dst == FLG_BITS'(i));
        f1 = w1_fen && (wb1_q.pflg_dst == FLG_BITS'(i));
        f4 = w4_fen && (wb2_q.pflg_dst == FLG_BITS'(i));
        f3 = sys_wb_flg_we ? (aret_flg_rat == FLG_BITS'(i))
                           : (w3_fen && (wb_aux_q.pflg_dst == FLG_BITS'(i)));
        if (f0 || f1 || f4 || f3) begin
          flg_prf[i]        <= f0 ? wb0_q.flags[5:1] : f1 ? wb1_q.flags[5:1] : f4 ? wb2_q.flags[5:1] :
                               sys_wb_flg_we ? sys_wb_flg_data[5:1] : wb_aux_q.flags[5:1];
          flg_spec_ready[i] <= 1'b1;
        end
      end
      for (int i = 0; i < CF_SIZE; i++) begin
        logic c0, c1, c4, c3;
        c0 = w0_cen && (wb0_q.pcf_dst == CF_BITS'(i));
        c1 = w1_cen && (wb1_q.pcf_dst == CF_BITS'(i));
        c4 = w4_cen && (wb2_q.pcf_dst == CF_BITS'(i));
        c3 = sys_wb_cf_we ? (aret_cf_rat == CF_BITS'(i))
                          : (w3_cen && (wb_aux_q.pcf_dst == CF_BITS'(i)));
        if (c0 || c1 || c4 || c3) begin
          cf_prf[i]        <= c0 ? wb0_q.flags[0] : c1 ? wb1_q.flags[0] : c4 ? wb2_q.flags[0] :
                              sys_wb_cf_we ? sys_wb_flg_data[0] : wb_aux_q.flags[0];
          cf_spec_ready[i] <= 1'b1;
        end
      end
      if (sys_wb_df_we) df_flag <= sys_wb_df_data;
      if (w4_cwen)  fpcw_ready[wb2_q.pfpcw_dst] <= 1'b1;      // fpcw_prf and the segment file: reset-free block below
      if (segw_v_q) fpcw_ready[segw_p_q]        <= 1'b1;

      // Segment load pipe
      sl1_v_q   <= ex2_will_wb && ex2_q.u.is_seg;
      sl1_rob_q <= ex2_q.u.rob_idx;
      sl1_dst_q <= ex2_q.u.pfpcw_dst;
      sl1_sel_q <= ex2_q.u.prs2_en ? ex2_b[15:0] : ex2_a[15:0];       // LES .. LGS: rs1 = offset, rs2 = selector
      sl1_ss_q  <= (ex2_q.u.seg_id == SEG_SS);
      sl1_old_q <= ex2_segr_q;
      sl2_v_q   <= sl1_v_q && !(do_flush && rob_fl(flush_rng, sl1_rob_q));
      sl2_ok_q  <= sl1_rm || sl_ok;
      sl2_rob_q <= sl1_rob_q;
      segw_v_q  <= sl1_v_q ? ((sl1_rm || sl_ok) && !(do_flush && rob_fl(flush_rng, sl1_rob_q))) : seg_sync_busy;
      segw_p_q  <= sl1_v_q ? sl1_dst_q : sync_prn_c;
      segw_d_q  <= !sl1_v_q ? sync_d_c :
                   sl1_rm   ? '{sel: sl1_sel_q, base: {12'd0, sl1_sel_q, 4'd0}, limit_raw: sl1_old_q.limit_raw, flags: sl1_old_q.flags} : sl_desc;
      if (!sl1_v_q && (seg_dirty == 6'd0)) seg_none_q <= 1'b0;
      ss_seen_q <= !(init_we || (do_flush && smc_flush_q)) && ret_ss_seen_c && !ret_ss_end_c;
      ss_hold_q <= !(init_we || (do_flush && smc_flush_q)) && ret_ss_end_c;
      ssb_rdy_q <= ssb_pend_q && !full_arch_flush_fire;
      if (init_we || full_arch_flush_fire) ssb_pend_q <= 1'b0;
      else if (ssb_chg)                    ssb_pend_q <= 1'b1;
      if (sl2_v_q && !(do_flush && rob_fl(flush_rng, sl2_rob_q))) begin
        if (sl2_ok_q) rob_done_v[sl2_rob_q] <= 1'b1;
        else          rob_sys_v[sl2_rob_q]  <= 1'b1;
      end
      if (init_we || (do_flush && smc_flush_q)) seg_stale_q <= 1'b0;
      else if (seg_kill)                        seg_stale_q <= 1'b1;
      else if (cwp_idle_q)                      seg_stale_q <= 1'b0;

      // Mark ROB entries done & capture precise exceptions (AGU segment faults + near-branch CS.limit + #DE!)
      if (w0_v) begin
        rob_done_v[wb0_q.rob_idx] <= 1'b1;
        if (sys_mode && br_res_q.valid && !br_res_q.is_internal && br_res_q.taken &&
            (br_res_q.target > seg_byte_limit(seg_desc[SEG_CS]))) begin
          rob_exc_v[wb0_q.rob_idx]    <= 1'b1;
          rob_exc_code[wb0_q.rob_idx] <= 2'd2; // EXC_GP
        end
      end
      if (w1_v) rob_done_v[wb1_q.rob_idx]     <= 1'b1;
      if (w4_v) rob_done_v[wb2_q.rob_idx]     <= 1'b1;
      if (w2_v) rob_done_v[ld_int_wb.rob_idx] <= 1'b1;
      if (w3_v && wb_aux_q.set_rob_done) rob_done_v[wb_aux_q.rob_idx] <= 1'b1;
      // 1-cycle FF pipeline for rare AGU fault / TLB-miss / probe completion (incl. direct spec_ld/st S-TLB misses!)
      begin
        logic ld_exm_exc_v, st_exm_exc_v, sst_miss_fire, sld_miss, sld_go, spk;
        ld_exm_exc_v  = exm_ld_q.valid && (agu_ld_fault || (agu_ld_tlb_miss && !ld_spec_take)) && !exm_ld_flushed;
        st_exm_exc_v  = exm_st_q.valid && (agu_st_fault || (agu_st_tlb_miss && !st_spec_take) || agu_st_is_probe) && !exm_st_flushed;
        // Page not in the second-level TLB either: the parked load is reported like a miss of the load in the AGU. There is none then: no load is issued from the
        // clock after the parking until the places are empty, and the answer of the second-level TLB takes longer than the one that was already under way. So
        // which address is recorded depends on flip-flops only, not on the AGU and the TLB
        spk           = spec_ld_v_q && spec_ld_miss_q;
        sld_miss      = spk && !spec_ld_flushed;
`ifdef SIMULATION
        if (spk && ld_exm_exc_v) $fatal(1, "a load in the AGU has an exception while a parked load reports its miss");
`endif
        sst_miss_fire = spec_st_v_q && spec_st_miss_q && !spec_st_flushed && !st_exm_exc_v;
        sld_go        = !spec_ld_v_q || spec_ld_flushed || sld_miss || spec_ld_rdy_q; // slot 1 is empty or leaves (flip-flops only)

        agu_ld_exc_v_q     <= spk ? sld_miss            : ld_exm_exc_v;
        agu_ld_exc_rob_q   <= spk ? spec_ld_q.u.rob_idx : exm_ld_q.u.rob_idx;
        agu_ld_exc_tlb_q   <= spk || agu_ld_tlb_miss;
        agu_ld_exc_cross_q <= !spk && agu_ld_cross;
        agu_ld_exc_code_q  <= (!spk && agu_ld_fault) ? (exm_ld_is_ss_q ? 2'd1 : 2'd2) : 2'd3;
        agu_ld_exc_va_q    <= spk ? spec_ld_va_q        : agu_ld_lin_w;

        agu_st_exc_v_q      <= st_exm_exc_v || sst_miss_fire;
        agu_st_exc_rob_q    <= st_exm_exc_v ? exm_st_q.u.rob_idx : spec_st_q.u.rob_idx;
        agu_st_exc_is_exc_q <= st_exm_exc_v ? (agu_st_fault || agu_st_tlb_miss) : 1'b1;
        agu_st_exc_tlb_q    <= st_exm_exc_v ? agu_st_tlb_miss    : 1'b1;
        agu_st_exc_cross_q  <= st_exm_exc_v ? agu_st_cross       : 1'b0;
        agu_st_exc_code_q   <= st_exm_exc_v ? (agu_st_fault ? (exm_st_is_ss_q ? 2'd1 : 2'd2) : 2'd3) : 2'd3;
        agu_st_exc_va_q     <= st_exm_exc_v ? agu_st_lin_w       : spec_st_va_q;

        // v6.4: Collision-Free Dual-Pipe Speculative L2 S-TLB -> L1 D-TLB Refill Controller
        mmu_spec_d_req_q <= 1'b0;

        // 1. Track active u_mmu probe completion or flush-kill
        if (spec_mmu_busy_q) begin
          if (mmu_spec_d_done) begin
            spec_mmu_busy_q   <= 1'b0;
            spec_mmu_killed_q <= 1'b0;
            if (!spec_mmu_killed_q) begin
              if (!spec_mmu_src_q && spec_ld_v_q && !spec_ld_flushed) begin
                if (mmu_spec_d_hit) spec_ld_rdy_q  <= 1'b1;
                else                spec_ld_miss_q <= 1'b1;
              end else if (spec_mmu_src_q && spec_st_v_q && !spec_st_flushed) begin
                if (mmu_spec_d_hit) spec_st_rdy_q  <= 1'b1;
                else                spec_st_miss_q <= 1'b1;
              end
            end
          end else begin
            if ((!spec_mmu_src_q && spec_ld_flushed) ||
                (spec_mmu_src_q  && spec_st_flushed))
              spec_mmu_killed_q <= 1'b1;
          end
        end

        // 2. Park/Release spec_ld_q & spec_st_q (independent pipes -> simultaneous LD+ST miss OK!)
        //    0-CE payload capture: ~257 payload FFs gate ONLY on pure-FF !spec_*_v_q (ld_park_take requires !spec_ld_v_q!),
        //    eliminating u_mmu -> ld_park_take -> fo=257 CE pins (-1.2+ ns!)
        if (!spec_ld2_v_q) begin
          spec_ld2_q             <= '{valid: 1'b1, u: exm_ld_q.u, v1: exm_ld_a, v2: exm_ld_b,
                                      vflg: 5'd0, vcf: 1'b0, byp1: 3'd0, byp2: 3'd0, bypf: 2'd0, bypc: 2'd0};
          spec_ld2_va_q          <= agu_ld_lin_w;
          spec_ld2_imm_px_q      <= exm_ld_imm_p16_q;
          spec_ld2_sbase_q       <= exm_ld_sbase_q;
          spec_ld2_sbase_hi_p1_q <= exm_ld_sbase_hi_p1_q;
          spec_ld2_sbase_px_q    <= exm_ld_sbase_p16_q;
          spec_ld2_len_m1_q      <= exm_ld_len_m1_q;
        end
        if (!spec_ld_v_q && !spec_ld2_v_q) begin
          spec_ld_q             <= '{valid: 1'b1, u: exm_ld_q.u, v1: exm_ld_a, v2: exm_ld_b,
                                     vflg: 5'd0, vcf: 1'b0, byp1: 3'd0, byp2: 3'd0, bypf: 2'd0, bypc: 2'd0};
          spec_ld_va_q          <= agu_ld_lin_w;
          spec_ld_imm_px_q      <= exm_ld_imm_p16_q;
          spec_ld_sbase_q       <= exm_ld_sbase_q;
          spec_ld_sbase_hi_p1_q <= exm_ld_sbase_hi_p1_q;
          spec_ld_sbase_px_q    <= exm_ld_sbase_p16_q;
          spec_ld_len_m1_q      <= exm_ld_len_m1_q;
        end else if (spec_ld2_v_q && sld_go) begin
          // Slot 1 leaves, or was flushed in the cycle in which slot 2 was filled: slot 2 moves up
          spec_ld_q             <= spec_ld2_q;
          spec_ld_va_q          <= spec_ld2_va_q;
          spec_ld_imm_px_q      <= spec_ld2_imm_px_q;
          spec_ld_sbase_q       <= spec_ld2_sbase_q;
          spec_ld_sbase_hi_p1_q <= spec_ld2_sbase_hi_p1_q;
          spec_ld_sbase_px_q    <= spec_ld2_sbase_px_q;
          spec_ld_len_m1_q      <= spec_ld2_len_m1_q;
        end
        if (spec_ld2_v_q && (spec_ld2_flushed || sld_go))
          spec_ld2_v_q <= 1'b0;
        else if (ld_park2_take)
          spec_ld2_v_q <= 1'b1;
        if ((spec_ld_v_q || spec_ld2_v_q) && sld_go) begin
          // The page of slot 1 was just refilled: a slot 2 load to the same page replays at once, without its own probe
          spec_ld_v_q    <= spec_ld2_v_q && !spec_ld2_flushed;
          spec_ld_rdy_q  <= spec_ld2_v_q && !spec_ld2_flushed && spec_ld2_same_pg && spec_ld_v_q && spec_ld_rdy_q && !spec_ld_flushed;
          spec_ld_miss_q <= 1'b0;
        end else if (ld_park_take) begin
          spec_ld_v_q    <= 1'b1;
          spec_ld_rdy_q  <= 1'b0;
          spec_ld_miss_q <= 1'b0;
        end

        if (!spec_st_v_q) begin
          spec_st_q             <= '{valid: 1'b1, u: exm_st_q.u, v1: exm_st_a, v2: exm_st_b,
                                     vflg: 5'd0, vcf: 1'b0, byp1: 3'd0, byp2: 3'd0, bypf: 2'd0, bypc: 2'd0};
          spec_st_va_q          <= agu_st_lin_w;
          spec_st_imm_px_q      <= exm_st_imm_p3_q;
          spec_st_sbase_q       <= exm_st_sbase_q;
          spec_st_sbase_hi_p1_q <= exm_st_sbase_hi_p1_q;
          spec_st_sbase_px_q    <= exm_st_sbase_p3_q;
          spec_st_len_m1_q      <= exm_st_len_m1_q;
        end
        if (spec_st_v_q && (spec_st_flushed || sst_miss_fire || spec_st_rdy_q)) begin
          spec_st_v_q    <= 1'b0;
          spec_st_rdy_q  <= 1'b0;
          spec_st_miss_q <= 1'b0;
        end else if (st_park_take) begin
          spec_st_v_q    <= 1'b1;
          spec_st_rdy_q  <= 1'b0;
          spec_st_miss_q <= 1'b0;
        end

        // 3. u_mmu Speculative Probe Arbiter (100% pure-FF control & VA mux -> zero AGU/u_mmu timing path!)
        if (!spec_mmu_busy_q || mmu_spec_d_done) begin
          if (spec_ld_v_q && !spec_ld_rdy_q && !spec_ld_miss_q && !spec_ld_flushed &&
              !(spec_mmu_busy_q && mmu_spec_d_done && !spec_mmu_src_q)) begin
            spec_mmu_busy_q   <= 1'b1;
            spec_mmu_killed_q <= 1'b0;
            spec_mmu_src_q    <= 1'b0;
            mmu_spec_d_req_q  <= 1'b1;
            mmu_spec_d_va_q   <= spec_ld_va_q;
            mmu_spec_d_wr_q   <= 1'b0;
          end else if (spec_st_v_q && !spec_st_rdy_q && !spec_st_miss_q && !spec_st_flushed &&
                       !(spec_mmu_busy_q && mmu_spec_d_done && spec_mmu_src_q)) begin
            spec_mmu_busy_q   <= 1'b1;
            spec_mmu_killed_q <= 1'b0;
            spec_mmu_src_q    <= 1'b1;
            mmu_spec_d_req_q  <= 1'b1;
            mmu_spec_d_va_q   <= spec_st_va_q;
            mmu_spec_d_wr_q   <= 1'b1;
          end
        end
      end

      if (agu_ld_exc_v_q && !(do_flush && rob_fl(flush_rng, agu_ld_exc_rob_q))) begin
        rob_done_v[agu_ld_exc_rob_q]   <= 1'b1;
        rob_exc_v[agu_ld_exc_rob_q]    <= 1'b1;
        rob_exc_code[agu_ld_exc_rob_q] <= agu_ld_exc_code_q;
        if (agu_ld_exc_tlb_q) begin
          rob_mmu_wr[agu_ld_exc_rob_q]    <= 1'b0;
          rob_mmu_cross[agu_ld_exc_rob_q] <= agu_ld_exc_cross_q;
        end
      end
      if (ex0_q.valid && br_res_c.valid && br_res_c.is_internal && br_res_c.taken &&
          ((ex0_q.u.cc != 4'd2) || rep_jlt4_zero) &&
          !(do_flush && rob_fl(flush_rng, ex0_q.u.rob_idx))) begin
        rob_last_v[ex0_q.u.rob_idx] <= 1'b1;
      end
      if (agu_st_exc_v_q && !(do_flush && rob_fl(flush_rng, agu_st_exc_rob_q))) begin
        rob_done_v[agu_st_exc_rob_q] <= 1'b1;
        if (agu_st_exc_is_exc_q) begin
          rob_exc_v[agu_st_exc_rob_q]    <= 1'b1;
          rob_exc_code[agu_st_exc_rob_q] <= agu_st_exc_code_q;
        end
        if (agu_st_exc_tlb_q) begin
          rob_mmu_wr[agu_st_exc_rob_q]    <= 1'b1;
          rob_mmu_cross[agu_st_exc_rob_q] <= agu_st_exc_cross_q;
        end
      end
      if (sys_mode && muldiv_wb.valid && muldiv_wb.exc_valid && !(do_flush && rob_fl(flush_rng, muldiv_wb.rob_idx))) begin
        rob_exc_v[muldiv_wb.rob_idx]    <= 1'b1;
        rob_exc_code[muldiv_wb.rob_idx] <= 2'd0; // EXC_DE
      end

      if (br_res_q.valid && !sys_flush_q && !br_res_q.is_internal) begin
        cnt_branches <= cnt_branches + 32'd1;
        if (br_res_q.mispredict) cnt_mispredicts <= cnt_mispredicts + 32'd1;
      end

      // Port 2 (LSU Store Ready & FP Load Writeback -> Bank 0 of LVT RAM64M fp_prf!)
      if (st_ready_valid && !(do_flush && rob_fl(flush_rng, st_ready_rob)))
        rob_done_v[st_ready_rob] <= 1'b1;
      if (fps_v && !(do_flush && rob_fl(flush_rng, fps_rob)))          // data of a store, by the FPU
        rob_done_v[fps_rob] <= 1'b1;
      if (sys_fpw_q) begin
        if (sys_wb_fp_we) begin
          fp_prf_w0[fp_sys_p_q]  <= sys_wb_fp_data;
          fp_prf_lvt[fp_sys_p_q] <= 2'd0;
          fp_ready[fp_sys_p_q]   <= 1'b1;
        end
      end else if (ld_fp_wb.valid && !(do_flush && rob_fl(flush_rng, ld_fp_wb.rob_idx))) begin
        if (ld_fp_wb.fprd_en) begin
          fp_prf_w0[ld_fp_wb.fprd]  <= ld_fp_wb.fdata;
          fp_prf_lvt[ld_fp_wb.fprd] <= 2'd0;
          fp_ready[ld_fp_wb.fprd]   <= 1'b1;
        end
        rob_done_v[ld_fp_wb.rob_idx] <= 1'b1;
      end

      // Dual-Issue x87 FPU completion: Pipe 0 -> Bank 1, Pipe 1 -> Bank 2 (100% parallel!)
      begin
        logic fp0_ok, fp1_ok;
        fp0_ok = fp_wb0.valid && !(do_flush && rob_fl(flush_rng, fp_wb0.rob_idx));
        fp1_ok = fp_wb1.valid && !(do_flush && rob_fl(flush_rng, fp_wb1.rob_idx));
        if (fp0_ok || fp1_ok)
          cnt_fp_ops <= cnt_fp_ops + {31'd0, fp0_ok} + {31'd0, fp1_ok};
        if (fp0_ok) begin
          if (fp_wb0.fprd_en) begin
            fp_prf_w1[fp_wb0.fprd]  <= fp_wb0.fdata;
            if (!sys_fpw_q) fp_prf_lvt[fp_wb0.fprd] <= 2'd1;   // (nobody reads bank 1 then)
            fp_ready[fp_wb0.fprd]   <= 1'b1;
          end
          if (fp_wb0.fp_writes_cc) begin
            fpcc_prf[fp_wb0.fpcc_dst]   <= fp_wb0.fpcc;
            fpcc_ready[fp_wb0.fpcc_dst] <= 1'b1;
          end
          if (!fp_wb0.prd_en) begin
            rob_done_v[fp_wb0.rob_idx] <= 1'b1;
          end
        end
        if (fp1_ok) begin
          if (fp_wb1.fprd_en) begin
            fp_prf_w2[fp_wb1.fprd]  <= fp_wb1.fdata;
            if (!sys_fpw_q) fp_prf_lvt[fp_wb1.fprd] <= 2'd2;
            fp_ready[fp_wb1.fprd]   <= 1'b1;
          end
          if (fp_wb1.fp_writes_cc) begin
            fpcc_prf[fp_wb1.fpcc_dst]   <= fp_wb1.fpcc;
            fpcc_ready[fp_wb1.fpcc_dst] <= 1'b1;
          end
          if (!fp_wb1.prd_en) begin
            rob_done_v[fp_wb1.rob_idx] <= 1'b1;
          end
        end
        if (sys_wb_fp_st_we) begin
          fpcc_prf[aret_fpcc_rat]   <= sys_wb_fp_cc;
          fpcc_ready[aret_fpcc_rat] <= 1'b1;
        end
      end

      // Atomic Multi-Uop Commit Scanner State & ROB-Head u_sys / u_mmu Launcher
      mmio_rob_head_v_q <= mmio_rob_head_v_c;
      mmio_rob_head_q   <= mmio_rob_head_c;
      if (do_flush || init_we || (ret_cnt != 2'd0) || sys_u_launch_any || mmu_dw_launch) begin
        scan_ok_q       <= 1'b0;
        scan_sys_pre_q  <= 1'b0;
        scan_exc_q      <= 1'b0;
        scan_undone_v_q <= 1'b0;
      end else begin
        scan_ok_q         <= scan_ok_c;
        scan_sys_pre_q    <= scan_sys_pre_c;
        scan_exc_q        <= scan_exc_c;
        scan_exc_code_q   <= scan_exc_code_c;
        scan_exc_rob_q    <= scan_exc_rob_c;
        scan_undone_v_q   <= scan_undone_v_c;
        scan_undone_idx_q <= scan_undone_idx_c;
      end
      mmu_dw_req_q <= 1'b0;
      if (mmu_dw_launch) begin
        mmu_dw_req_q   <= 1'b1;
        mmu_dw_vaddr_q <= rob_mmu_wr[eff_exc_rob] ? rob_mmu_st_va[eff_exc_rob] : rob_mmu_ld_va[eff_exc_rob];
        mmu_dw_wr_q    <= rob_mmu_wr[eff_exc_rob];
        mmu_dw_cross_q <= rob_mmu_cross[eff_exc_rob];
      end
      if (init_we) begin
        step_done_q <= 1'b0;
      end else if (dbg_step_mode && (step_hit_next_c || (sys_u_flush_fire && !sys_done_rep_1x))) begin
        step_done_q <= 1'b1;
      end
      if (init_we) begin
        tf_arm_q  <= 1'b0;
        ss_pend_q <= 1'b0;
      end else begin
        if (sys_u_req_v_q && (sys_u_req_subop_q == SYS_EXC_TRAP) && (sys_u_req_evec_q == EXC_DB)) ss_pend_q <= 1'b0;   // on its way
        if (ret_insn_fin_c) begin
          tf_arm_q <= sys_tf;
          if (tf_arm_q && !ret_ss_end_c) ss_pend_q <= 1'b1;
        end
        if (sys_u_flush_fire) begin                          // an instruction of the system unit, or an exception / interrupt was delivered (TF is 0 then)
          tf_arm_q  <= sys_tf;
          ss_pend_q <= tf_arm_q && !sys_u_is_exc_intr_q && !sys_done_faulted && !sys_ss_ld &&
                       !((sys_u_req_subop_q inside {SYS_INT_SW, SYS_INTO_CHK}) && !sys_tf);
        end
      end
      if (do_flush || init_we) begin
        in_atomic_ret_q <= 1'b0;
      end else if (ret_cnt != 2'd0) begin
        in_atomic_ret_q <= ret_next_mid_insn && (in_atomic_ret_q || scan_ok_q || fin_h0_ok || ret_inline4_c);
      end

      sys_u_req_v_q <= 1'b0;
      if (init_we || do_flush || sys_u_launch_any || mmu_dw_launch)
        sys_quiesce_q <= 1'b0;
      else
        sys_quiesce_q <= sys_u_want_quiesce;
      if (init_we) begin
        sys_u_active_q <= 1'b0;
      end else if (mmu_dw_done && mmu_dw_fault && !rep4_pf_downgrade) begin
        // ROB-head Data Page Fault (#PF) from u_mmu PTW!
        sys_u_req_v_q       <= 1'b1;
        sys_u_active_q      <= 1'b1;
        sys_u_rob_idx_q     <= rob_head[ROB_BITS-1:0];
        sys_u_pc_q          <= rob_h0.pc;
        sys_u_req_subop_q   <= SYS_EXC_TRAP;
        sys_u_req_imm_q     <= {26'd0, SYS_EXC_TRAP};
        sys_u_req_pc_q      <= rob_h0.pc;
        sys_u_req_npc_q     <= rob_h0.next_pc;
        sys_u_req_evec_q    <= EXC_PF;
        sys_u_req_eerr_q    <= mmu_dw_pf_err;
        sys_u_req_ehas_q    <= 1'b1;
        sys_u_req_pf_cr2_q  <= mmu_dw_pf_cr2;
        sys_u_is_exc_intr_q <= 1'b1;
        sys_u_is_temp_io_q  <= 1'b0;
        sys_u_is_temp_in_q  <= 1'b0;
        sys_u_is_popf_q     <= 1'b0;
      end else if (mmu_if_pf_pulse && !sys_u_active_q && !sys_u_req_v_q &&
                   (rob_cnt == '0) && !do_flush && !mmu_dw_busy) begin
        // Non-speculative Instruction Fetch Page Fault (#PF) while pipeline 100% drained!
        sys_u_req_v_q       <= 1'b1;
        sys_u_active_q      <= 1'b1;
        sys_u_pc_q          <= fe_pf_eip;
        sys_u_req_subop_q   <= SYS_EXC_TRAP;
        sys_u_req_imm_q     <= {26'd0, SYS_EXC_TRAP};
        sys_u_req_pc_q      <= fe_pf_eip;
        sys_u_req_npc_q     <= fe_pf_eip;
        sys_u_req_evec_q    <= ss_pend_q ? EXC_DB : EXC_PF;      // (the step before it goes first; the page fault comes again)
        sys_u_req_eerr_q    <= ss_pend_q ? 16'd0 : mmu_if_pf_err;
        sys_u_req_ehas_q    <= !ss_pend_q;
        sys_u_req_pf_cr2_q  <= fe_pf_straddle ? {mmu_if_pf_cr2[31:12], 12'h000} : mmu_if_pf_cr2;
        sys_u_is_exc_intr_q <= 1'b1;
        sys_u_is_temp_io_q  <= 1'b0;
        sys_u_is_temp_in_q  <= 1'b0;
        sys_u_is_popf_q     <= 1'b0;
      end else if (sys_u_launch_any) begin
        logic [31:0] su_v1, su_v2;
        su_v1             = rob_h0.prs1_en ? prf_c_r0_v : 32'd0;
        su_v2             = rob_h0.prs2_en ? prf_c_r1_v : 32'd0;
        sys_u_req_v_q     <= 1'b1;
        sys_u_active_q    <= 1'b1;
        sys_u_rob_idx_q   <= rob_head[ROB_BITS-1:0];
        sys_u_prd_q       <= rob_h0.prd;
        sys_u_pflg_q      <= rob_h0.pflg_dst;
        sys_u_pcf_q       <= rob_h0.pcf_dst;
        sys_u_pc_q        <= rob_h0.pc;
        sys_u_width_q     <= rob_h0.width;
        sys_u_req_width_q <= rob_h0.width;
        sys_u_req_cc_q    <= rob_h0.cc;
        sys_u_req_seg_q   <= rob_h0.seg_id;
        sys_u_req_a16_q   <= rob_h0.addr16;
        sys_u_req_v1_q    <= su_v1;
        sys_u_req_v2_q    <= su_v2;
        sys_u_req_pc_q    <= rob_h0.pc;
        sys_u_req_npc_q   <= rob_h0.next_pc;
        sys_u_req_ehas_q  <= 1'b0;
        sys_u_is_popf_q   <= 1'b0;
        if (sys_u_launch_intr) begin
          sys_u_req_subop_q   <= ss_pend_q ? SYS_EXC_TRAP : SYS_EXT_INTR;
          sys_u_req_imm_q     <= {26'd0, ss_pend_q ? SYS_EXC_TRAP : SYS_EXT_INTR};
          sys_u_req_evec_q    <= ss_pend_q ? EXC_DB : 5'd0;
          sys_u_req_eerr_q    <= 16'd0;
          sys_u_is_exc_intr_q <= 1'b1;
          sys_u_is_temp_io_q  <= 1'b0;
          sys_u_is_temp_in_q  <= 1'b0;
        end else if (sys_u_launch_exc) begin
          sys_u_req_subop_q   <= SYS_EXC_TRAP;
          sys_u_req_imm_q     <= {26'd0, SYS_EXC_TRAP};
          sys_u_req_evec_q    <= dec_exc_code(eff_exc_code);
          sys_u_req_eerr_q    <= 16'd0;
          sys_u_is_exc_intr_q <= 1'b1;
          sys_u_is_temp_io_q  <= 1'b0;
          sys_u_is_temp_in_q  <= 1'b0;
        end else if (sys_u_launch_fault) begin
          sys_u_req_subop_q   <= SYS_EXC_TRAP;
          sys_u_req_imm_q     <= {26'd0, SYS_EXC_TRAP};
          sys_u_req_evec_q    <= rob_h0.imm[4:0];
          sys_u_req_eerr_q    <= rob_h0.imm[31:16];
          sys_u_is_exc_intr_q <= 1'b1;
          sys_u_is_temp_io_q  <= 1'b0;
          sys_u_is_temp_in_q  <= 1'b0;
        end else if (rob_h0.op == UOP_HLT) begin
          sys_u_req_subop_q   <= SYS_HLT;
          sys_u_req_imm_q     <= {26'd0, SYS_HLT};
          sys_u_req_evec_q    <= 5'd0;
          sys_u_req_eerr_q    <= 16'd0;
          sys_u_is_exc_intr_q <= 1'b0;
          sys_u_is_temp_io_q  <= 1'b0;
          sys_u_is_temp_in_q  <= 1'b0;
        end else if (rob_h0.op == UOP_IN) begin
          // v6.3: ZERO-FLUSH IN (both INS/T0 and standalone IN AL/AX/EAX via aux_q + upper-EAX merge!)
          // (cc[3]: a block of REP INS / REP OUTS, the answer is the number of its elements)
          sys_u_req_subop_q   <= rob_h0.cc[3] ? SYS_REP_IO : SYS_IN_OP;
          sys_u_req_imm_q     <= {rob_h0.imm[15:0], rob_h0.use_imm, 2'b00, 1'b1, 6'd0, SYS_IN_OP};
          sys_u_req_evec_q    <= 5'd0;
          sys_u_req_eerr_q    <= 16'd0;
          sys_u_is_exc_intr_q <= 1'b0;
          sys_u_is_temp_io_q  <= 1'b1;
          sys_u_is_temp_in_q  <= 1'b1;
          sys_u_in_merge_q    <= (rob_h0.arch_rd < 4'd8);
        end else if (rob_h0.op == UOP_OUT) begin
          // v6.3: ZERO-FLUSH OUT for all I/O ports except A20/8042-reset (0x92, 0x60, 0x64)!
          logic [15:0] out_port_w;
          out_port_w          = rob_h0.use_imm ? rob_h0.imm[15:0] : su_v2[15:0];
          sys_u_req_subop_q   <= SYS_OUT_OP;
          sys_u_req_imm_q     <= {rob_h0.imm[15:0], rob_h0.use_imm, 3'b000, 6'd0, SYS_OUT_OP};
          sys_u_req_evec_q    <= 5'd0;
          sys_u_req_eerr_q    <= 16'd0;
          sys_u_is_exc_intr_q <= 1'b0;
          sys_u_is_temp_io_q  <= !rob_h0.is_last_uop ||
                                 !((out_port_w inside {16'h0092, 16'h0060, 16'h0064, 16'h00F2}) ||
                                   (out_port_w[15:2] == 14'h033F));
          sys_u_is_temp_in_q  <= 1'b0;
          sys_u_in_merge_q    <= 1'b0;
        end else begin
          // UOP_SYS_OP (v6.4: zero-flush POPF when is_mem_q=1 & !df_chg), or a segment load or copy that could not be done in the pipeline
          sys_subop_t su_sub;
          logic       su_popf_fast;
          su_sub              = sys_subop_t'(rob_h0.imm[5:0]);
          su_popf_fast        = (su_sub == SYS_POPF) && rob_h0.imm[12];
          sys_u_req_subop_q   <= su_sub;
          sys_u_req_imm_q     <= rob_h0.imm;
          sys_u_req_evec_q    <= 5'd0;
          sys_u_req_eerr_q    <= 16'd0;
          sys_u_is_exc_intr_q <= 1'b0;
          sys_u_is_temp_io_q  <= (su_sub inside {SYS_CLI, SYS_STI, SYS_FNCLEX, SYS_FWAIT}) || su_popf_fast;
          sys_u_is_temp_in_q  <= 1'b0;
          sys_u_is_popf_q     <= su_popf_fast;
          sys_u_in_merge_q    <= 1'b0;
        end
      end else if (sys_unit_done) begin
        sys_u_active_q <= 1'b0;
        if (sys_done_set_halt) begin
          halted <= 1'b1;
        end else if (!sys_done_faulted && !sys_done_redirect && sys_u_is_temp_io_q) begin
          if (!sys_u_is_temp_in_q && !sys_u_is_popf_q) rob_done_v[sys_u_rob_idx_q] <= 1'b1;
        end
      end

      // ROB-Head FU_SYS 2-Stage Pipeline (Stage 1: launch sys_q; Stage 2: execute from pure FFs!)
      sys_flush_q <= 1'b0;
      if ((aux_cnt != 4'd0) && !sys_wb_any && aux_e[aux_head].valid && aux_e[aux_head].is_sys)
        sys_wb_pending_q <= 1'b0;
      if (sys_u_aux_fire || (sys_fire && sys_wb_en))
        sys_wb_pending_q <= 1'b1;
      // Gate 83-FF sys_q payload ONLY on pure-FF !sys_q.valid (cuts u_alu0/sys_launch -> sys_q/CE!)
      if (!sys_q.valid) begin
        sys_q.op      <= rob_h0.op;
        sys_q.width   <= rob_h0.width;
        sys_q.rob_idx <= rob_head[ROB_BITS-1:0];
        sys_q.prd     <= rob_h0.prd;
        sys_q.prd_en  <= rob_h0.prd_en;
        sys_q.ckpt_id <= rob_h0.ckpt_id;
        sys_q.next_pc <= rob_h0.next_pc;
        sys_q.v1      <= prf_c_r0_v;
        sys_q.port    <= rob_h0.use_imm ? rob_h0.imm[15:0] : prf_c_r1_v[15:0];
      end
      if (sys_launch) begin
        sys_q.valid <= 1'b1;
      end
      if (do_flush && rob_fl(flush_rng, sys_q.rob_idx)) begin
        sys_q.valid <= 1'b0;
      end else if (sys_fire) begin
        sys_q.valid <= 1'b0;
        if (sys_q.op == UOP_CLD) df_flag <= 1'b0;
        if (sys_q.op == UOP_STD) df_flag <= 1'b1;
        if (!sys_wb_en && !sys_set_halt)
          rob_done_v[sys_q.rob_idx] <= 1'b1;
        if (sys_flush) begin
          sys_flush_q      <= 1'b1;
          sys_flush_rob_q  <= sys_q.rob_idx;
          sys_flush_ckpt_q <= sys_q.ckpt_id;
          sys_flush_tgt_q  <= sys_q.next_pc;
        end
        if (sys_set_halt) halted <= 1'b1;
      end
      if (do_flush && smc_flush_q) begin
        sys_wb_pending_q <= 1'b0;
        sys_q.valid      <= 1'b0;
      end

      // Parallel-Prefix Flush-Decoupled Auxiliary WB Queue (v6.4 C8: 8 entries -> halves mux & crossbar!)
      begin
        logic       ap0, ap1, ap4, aux_pop;
        logic       av0, av1;
        logic [2:0] aw0, aw1, aw4;
        logic [2:0] ap_tot;
        ap0    = aux_ap0;
        ap1    = aux_ap1;
        ap4    = aux_ap4;
        av0    = !(do_flush && rob_fl(flush_rng, muldiv_wb.rob_idx));
        av1    = !(do_flush && rob_fl(flush_rng, fp_wb0.rob_idx));
        aw0    = aux_tail;
        aw1    = aux_tail + {2'd0, ap0};
        aw4    = aux_tail + ({2'd0, ap0} + {2'd0, ap1});
        ap_tot = {2'd0, ap0} + {2'd0, ap1} + {2'd0, ap4};

        aux_pop = (aux_cnt != 4'd0) && !sys_wb_any && !(do_flush && !aux_e[aux_head].is_sys);
        if (aux_pop) aux_head <= aux_head + 3'd1;
        aux_tail <= aux_tail + ap_tot;
        aux_cnt  <= aux_cnt - {3'd0, aux_pop} + {1'b0, ap_tot};
`ifdef SIMULATION
        if ((aux_cnt - {3'd0, aux_pop} + {1'b0, ap_tot}) > 4'd8)
          $fatal(1, "aux_q overflow! cnt=%0d pop=%0d add=%0d", aux_cnt, aux_pop, ap_tot);
`endif

        for (int i = 0; i < 8; i++) begin
          logic m0, m1, m4;
          m0 = ap0 && (aw0 == 3'(i));
          m1 = ap1 && (aw1 == 3'(i));
          m4 = ap4 && (aw4 == 3'(i));
          if (m0 || m1 || m4) begin
            aux_e[i].valid        <= m0 ? av0 : m1 ? av1 : 1'b1;
            aux_e[i].is_sys       <= m4;
            aux_e[i].src          <= m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
            aux_e[i].rob_idx      <= m0 ? muldiv_wb.rob_idx :
                                     m1 ? fp_wb0.rob_idx :
                                     sys_u_aux_fire ? sys_u_rob_idx_q : sys_q.rob_idx;
          end else if (do_flush && aux_e[i].valid && !aux_e[i].is_sys && rob_fl(flush_rng, aux_e[i].rob_idx)) begin
            aux_e[i].valid <= 1'b0;
          end
        end
      end

      // FP pipe 1 -> integer results: FIFO and output register
      begin
        if (fpo_free) begin
          fpo_v_q <= fpi_pop ? (fpi_val[fpi_head] && !(do_flush && rob_fl(flush_rng, fpi_rob[fpi_head]))) : (movd_fast || (fpi_arr && fpi_ok));
          fpo_q   <= fpi_pop ? fpi_t'(fpi_mem[fpi_head]) : movd_fast ? '{rob_idx: exf1_q.u.rob_idx, prd: exf1_q.u.prd, data: fp1_raw32} : fpi_in;
        end else if (do_flush && rob_fl(flush_rng, fpo_q.rob_idx)) begin
          fpo_v_q <= 1'b0;
        end
        movd_fast_q <= movd_fast;
`ifdef SIMULATION
        if (movd_fast_q && (!fp_int1.valid || (fpo_q != fpi_in))) $fatal(1, "MOVD: %h went ahead, the FPU delivers %b %h", fpo_q, fp_int1.valid, fpi_in);
`endif
        for (int i = 0; i < 8; i++) if (do_flush && rob_fl(flush_rng, fpi_rob[i])) fpi_val[i] <= 1'b0;
        if (fpi_push) begin
          fpi_val[fpi_tail] <= fpi_ok;
          fpi_rob[fpi_tail] <= fp_int1.rob_idx;
        end
        if (fpi_pop)  fpi_head <= fpi_head + 3'd1;
        if (fpi_push) fpi_tail <= fpi_tail + 3'd1;
        fpi_cnt <= fpi_cnt + {3'd0, fpi_push} - {3'd0, fpi_pop};
`ifdef SIMULATION
        if (fpi_push && !fpi_pop && (fpi_cnt == 4'd8)) $fatal(1, "fpi FIFO overflow!");
`endif
      end

      // Set early speculative ready bits on non-spec ALU IS/RR + confirmed EX-stage spec-ALU + S1 L1D-hit + FPU!
      // (Non-spec gate guarantees int_spec_ready/flg_spec_ready/cf_spec_ready are NEVER poisoned by L1D miss!)
      ld_s2_cancel_q <= {6{ld_s1_cancel}};
      if (wake0_prd_en && !sel0_is_spec)  int_spec_ready[wake0_prd] <= 1'b1;
      if (wake0_flg_en && !sel0_is_spec)  flg_spec_ready[wake0_flg] <= 1'b1;
      if (wake0_cf_en  && !sel0_is_spec)  cf_spec_ready[wake0_cf]   <= 1'b1;
      if (wake1_prd_en && !sel1_is_spec)  int_spec_ready[wake1_prd] <= 1'b1;
      if (wake1_flg_en && !sel1_is_spec)  flg_spec_ready[wake1_flg] <= 1'b1;
      if (wake1_cf_en  && !sel1_is_spec)  cf_spec_ready[wake1_cf]   <= 1'b1;
      if (wake2_prd_en && !sel2_is_spec)  int_spec_ready[wake2_prd] <= 1'b1;
      if (wake2_flg_en && !sel2_is_spec)  flg_spec_ready[wake2_flg] <= 1'b1;
      if (wake2_cf_en  && !sel2_is_spec)  cf_spec_ready[wake2_cf]   <= 1'b1;
      if (ex0_will_wb && ex0_q.u.prd_en)       int_spec_ready[ex0_q.u.prd]      <= 1'b1;
      if (ex0_will_wb && ex0_q.u.writes_flags) flg_spec_ready[ex0_q.u.pflg_dst] <= 1'b1;
      if (ex0_will_wb && ex0_q.u.writes_cf)    cf_spec_ready[ex0_q.u.pcf_dst]   <= 1'b1;
      if (ex1_will_wb && ex1_q.u.prd_en)       int_spec_ready[ex1_q.u.prd]      <= 1'b1;
      if (ex1_will_wb && ex1_q.u.writes_flags) flg_spec_ready[ex1_q.u.pflg_dst] <= 1'b1;
      if (ex1_will_wb && ex1_q.u.writes_cf)    cf_spec_ready[ex1_q.u.pcf_dst]   <= 1'b1;
      if (ex2_will_wb && ex2_q.u.prd_en)       int_spec_ready[ex2_q.u.prd]      <= 1'b1;
      if (ex2_will_wb && ex2_q.u.writes_flags) flg_spec_ready[ex2_q.u.pflg_dst] <= 1'b1;
      if (ex2_will_wb && ex2_q.u.writes_cf)    cf_spec_ready[ex2_q.u.pcf_dst]   <= 1'b1;
      if (ld_s1_will_wb) int_spec_ready[ld_s1_prd] <= 1'b1;
      if (!do_flush) begin
        if (fp_wake0_v)   fp_ready[fp_wake0_fprd]    <= 1'b1;
        if (fp_wake0m_v)  fp_ready[fp_wake0m_fprd]   <= 1'b1;
        if (fp_wake1_v)   fp_ready[fp_wake1_fprd]    <= 1'b1;
        if (fp_wake1m_v)  fp_ready[fp_wake1m_fprd]   <= 1'b1;
        if (fp_wake1d_v)  fp_ready[fp_wake1d_fprd]   <= 1'b1;
        if (fp_wake_cc_v) fpcc_ready[fp_wake_cc_dst] <= 1'b1;
      end

      // ---- B. IS/RR -> EX Pipeline Latches (C1: unconditional payload latches -> ZERO pipe_freeze_sys on CE!) ----
      ex0_q.valid <= sel0_ok;
      ex0_q.u     <= pl_alu0;
      ex0_q.v1    <= rr_int_a(pl_alu0.prs1);
      ex0_q.v2    <= pl_alu0.use_imm
                     ? (pl_alu0.is_fused
                          ? {{16{pl_alu0.fuse_imm[15]}}, pl_alu0.fuse_imm}
                          : pl_alu0.imm)
                     : rr_int_a(pl_alu0.prs2);
      ex0_q.vflg  <= rr_flg(pl_alu0.pflg_src);
      ex0_q.vcf   <= rr_cf(pl_alu0.pcf_src);
      ex0_q.byp1  <= calc_byp_int(pl_alu0.prs1);
      ex0_q.byp2  <= pl_alu0.use_imm ? 3'd0 : calc_byp_int(pl_alu0.prs2);
      ex0_q.bypf  <= calc_byp_flg(pl_alu0.pflg_src);
      ex0_q.bypc  <= calc_byp_cf(pl_alu0.pcf_src);
      if (sel0_ok) iq_alu0[sel0_i].valid <= 1'b0;

      ex1_q.valid  <= sel1_ok;
      ex1_div_hold_q <= sel1_div && !iq_alu1[sel1_i].div_prep;
      ex1_q.u      <= pl_alu1;
      ex1_q.v1     <= rr_int_a(pl_alu1.prs1);
      ex1_q.v2     <= pl_alu1.use_imm ? pl_alu1.imm : rr_int_a(pl_alu1.prs2);
      ex1_q.vflg   <= rr_flg(pl_alu1.pflg_src);
      ex1_q.vcf    <= rr_cf(pl_alu1.pcf_src);
      ex1_q.byp1   <= calc_byp_int(pl_alu1.prs1);
      ex1_q.byp2   <= pl_alu1.use_imm ? 3'd0 : calc_byp_int(pl_alu1.prs2);
      ex1_q.bypf   <= calc_byp_flg(pl_alu1.pflg_src);
      ex1_q.bypc   <= calc_byp_cf(pl_alu1.pcf_src);
      if (sel1_ok) iq_alu1[sel1_i].valid <= 1'b0;

      ex2_q.valid <= sel2_ok;
      ex2_q.u     <= pl_alu2;
      ex2_q.v1    <= rr_int_a(pl_alu2.prs1);
      ex2_segr_q  <= ex2_segr_c;
      ex2_q.v2    <= pl_alu2.seg_add ? ex2_segr_c.base :
                     pl_alu2.use_imm ? pl_alu2.imm : rr_int_a(pl_alu2.prs2);
      ex2_q.vflg  <= rr_flg(pl_alu2.pflg_src);
      ex2_q.vcf   <= rr_cf(pl_alu2.pcf_src);
      ex2_vfpcw_q <= rr_fpcw(pl_alu2.pfpcw_src);
      ex2_q.byp1  <= calc_byp_int(pl_alu2.prs1);
      ex2_q.byp2  <= pl_alu2.use_imm ? 3'd0 : calc_byp_int(pl_alu2.prs2);
      ex2_q.bypf  <= calc_byp_flg(pl_alu2.pflg_src);
      ex2_q.bypc  <= calc_byp_cf(pl_alu2.pcf_src);
      if (sel2_ok) iq_alu2[sel2_i].valid <= 1'b0;

      begin
        logic replay_ld_go, replay_st_go;
        logic [31:0] ld_sb, ld_imm_eff;
        logic [2:0]  ld_sid;
        segf_m_t     ld_sf;
        logic [3:0]  ld_lm1;
        logic        ld_pm;
        logic [31:0] st_sb, st_raw_disp, st_imm_eff;
        logic [2:0]  st_sid;
        segf_m_t     st_sf;
        logic [3:0]  st_lm1;
        logic        st_pm, st_uimm;

        replay_ld_go = spec_ld_v_q && spec_ld_rdy_q && !spec_ld_flushed;
        replay_st_go = spec_st_v_q && spec_st_rdy_q && !spec_st_flushed;

        // Pre-compute IQ_LD/IQ_ST segment-check metadata unconditionally (0-CE on ~200 FFs!)
        // On replay, exm_*_seg_chk_q is cleared to 0 so these fields are ignored.
        ld_sid     = pl_ld.seg_id;
        ld_sf      = segf_m_t'(segf_ld[pl_ld.pfpcw_src]);
        ld_sb      = ld_sf.base;
        ld_imm_eff = pl_ld.addr16 ? pl_ld.imm : (pl_ld.imm + ld_sb);
        ld_pm      = cr0_pe && !vm_mode;
        if (pl_ld.op == UOP_LD_FP) begin
          case (pl_ld.cc[2:0])
            3'd1, 3'd4, 3'd5: ld_lm1 = 4'd7; // fp64, int64, MMX raw 64
            3'd3:       ld_lm1 = 4'd1;
            default:    ld_lm1 = 4'd3;
          endcase
        end else begin
          case (pl_ld.width)
            W8:      ld_lm1 = 4'd0;
            W16:     ld_lm1 = 4'd1;
            W64:     ld_lm1 = 4'd7;
            default: ld_lm1 = 4'd3;
          endcase
        end
        exm_ld_raw_imm_q  <= pl_ld.imm;
        exm_ld_seg_sflt_q <= ld_pm && ld_sf.bad;
        exm_ld_seg_ed_q   <= ld_pm && ld_sf.ed;
        exm_ld_seg_lim_q  <= ld_sf.lim;
        exm_ld_seg_max_q  <= {{16{ld_sf.big}}, 16'hFFFF};
        exm_ld_is_ss_q    <= (ld_sid == SEG_SS);

        // 100% pure-FF mux (replay_ld_go vs IQ_LD) -> ZERO u_mmu/AGU feedback into exm_ld_q (-3.5 ns!)
        exm_ld_q.valid     <= replay_ld_go || sel_ld_ok;
        exm_ld_from_spec_q <= replay_ld_go;
        if (replay_ld_go) begin
          exm_ld_q.u           <= spec_ld_q.u;
          exm_ld_q.v1          <= spec_ld_q.v1;
          exm_ld_q.v2          <= spec_ld_q.v2;
          exm_ld_q.vflg        <= 5'd0;
          exm_ld_q.vcf         <= 1'b0;
          exm_ld_q.byp1        <= 3'd0;
          exm_ld_q.byp2        <= 3'd0;
          exm_ld_q.bypf        <= 2'd0;
          exm_ld_q.bypc        <= 2'd0;
          exm_ld_imm_p16_q     <= spec_ld_imm_px_q;
          exm_ld_sbase_q       <= spec_ld_sbase_q;
          exm_ld_sbase_hi_p1_q <= spec_ld_sbase_hi_p1_q;
          exm_ld_sbase_p16_q   <= spec_ld_sbase_px_q;
          exm_ld_seg_chk_q     <= 1'b0;
          exm_ld_len_m1_q      <= spec_ld_len_m1_q;
        end else begin
          logic [31:0] ld_sb_p16;
          ld_sb_p16            = ld_sf.base_px;
          exm_ld_q.u           <= pl_ld;
          exm_ld_q.u.imm       <= ld_imm_eff;
          exm_ld_imm_p16_q     <= pl_ld.addr16 ? (pl_ld.imm + 32'd16)
                                                           : (pl_ld.imm + ld_sb_p16);
          exm_ld_sbase_q       <= ld_sb;
          exm_ld_sbase_hi_p1_q <= ld_sf.hi_p1;
          exm_ld_sbase_p16_q   <= ld_sb_p16;
          exm_ld_seg_chk_q     <= sys_mode && (ld_sid < 3'd6);
          exm_ld_len_m1_q      <= ld_lm1;
          exm_ld_q.v1          <= rr_int_b(pl_ld.prs1);
          exm_ld_q.v2          <= rr_int_b(pl_ld.prs2);
          exm_ld_q.vflg        <= 5'd0;
          exm_ld_q.vcf         <= 1'b0;
          exm_ld_q.byp1        <= calc_byp_int(pl_ld.prs1);
          exm_ld_q.byp2        <= calc_byp_int(pl_ld.prs2);
          exm_ld_q.bypf        <= 2'd0;
          exm_ld_q.bypc        <= 2'd0;
        end
        if (sel_ld_ok) iq_ld[sel_ld_i].valid <= 1'b0;

        st_sid      = pl_st.seg_id;
        st_sf       = segf_m_t'(segf_st[pl_st.pfpcw_src]);
        st_sb       = st_sf.base;
        st_uimm     = pl_st.use_imm;
        // v6.4 Push-Immediate Store: use_imm=1 carries 32b store data in u.imm & fixed -2/-4 ESP disp!
        st_raw_disp = st_uimm ? ((pl_st.width == W16) ? -32'd2 : -32'd4)
                              : pl_st.imm;
        st_imm_eff  = pl_st.addr16 ? st_raw_disp : (st_raw_disp + st_sb);
        st_pm       = cr0_pe && !vm_mode;
        case (pl_st.width)
          W8:      st_lm1 = 4'd0;
          W16:     st_lm1 = 4'd1;
          W64:     st_lm1 = 4'd7;
          default: st_lm1 = 4'd3;
        endcase
        exm_st_raw_imm_q  <= st_raw_disp;
        exm_st_seg_sflt_q <= st_pm && st_sf.bad;
        exm_st_seg_ed_q   <= st_pm && st_sf.ed;
        exm_st_seg_lim_q  <= st_sf.lim;
        exm_st_seg_max_q  <= {{16{st_sf.big}}, 16'hFFFF};
        exm_st_is_ss_q    <= (st_sid == SEG_SS);

        // 100% pure-FF mux (replay_st_go vs IQ_ST) -> ZERO u_mmu/AGU feedback into exm_st_q (-3.5 ns!)
        exm_st_q.valid     <= replay_st_go || sel_st_ok;
        exm_st_from_spec_q <= replay_st_go;
        if (replay_st_go) begin
          exm_st_q.u           <= spec_st_q.u;
          exm_st_q.v1          <= spec_st_q.v1;
          exm_st_q.v2          <= spec_st_q.v2;
          exm_st_q.vflg        <= 5'd0;
          exm_st_q.vcf         <= 1'b0;
          exm_st_q.byp1        <= 3'd0;
          exm_st_q.byp2        <= 3'd0;
          exm_st_q.bypf        <= 2'd0;
          exm_st_q.bypc        <= 2'd0;
          exm_st_imm_p3_q      <= spec_st_imm_px_q;
          exm_st_sbase_q       <= spec_st_sbase_q;
          exm_st_sbase_hi_p1_q <= spec_st_sbase_hi_p1_q;
          exm_st_sbase_p3_q    <= spec_st_sbase_px_q;
          exm_st_seg_chk_q     <= 1'b0;
          exm_st_len_m1_q      <= spec_st_len_m1_q;
        end else begin
          logic [31:0] st_sb_p3;
          st_sb_p3             = st_sf.base_px;
          exm_st_q.u           <= pl_st;
          exm_st_q.u.imm       <= st_imm_eff;
          exm_st_imm_p3_q      <= pl_st.addr16 ? (st_raw_disp + 32'd3)
                                                           : (st_raw_disp + st_sb_p3);
          exm_st_sbase_q       <= st_sb;
          exm_st_sbase_hi_p1_q <= st_sf.hi_p1;
          exm_st_sbase_p3_q    <= st_sb_p3;
          exm_st_seg_chk_q     <= sys_mode && (st_sid < 3'd6);
          exm_st_len_m1_q      <= st_lm1;
          exm_st_q.v1          <= rr_int_b(pl_st.prs1);
          exm_st_q.v2          <= st_uimm ? pl_st.imm : rr_int_b(pl_st.prs2);
          exm_st_q.vflg        <= 5'd0;
          exm_st_q.vcf         <= 1'b0;
          exm_st_q.byp1        <= calc_byp_int(pl_st.prs1);
          exm_st_q.byp2        <= st_uimm ? 3'd0 : calc_byp_int(pl_st.prs2);
          exm_st_q.bypf        <= 2'd0;
          exm_st_q.bypc        <= 2'd0;
        end
        if (sel_st_ok) iq_st[sel_st_i].valid <= 1'b0;
      end

      exf0_q.valid <= self0_ok;
      begin
        logic [15:0] cw0;
        cw0 = rr_fpcw(pl_fp0.pfpcw_src);
        exf0_q.u       <= pl_fp0;
        // (while the system unit reads the x87 registers through this port, fp_rd0_p is its register, not that of pl_fp0: no bypass then)
        exf0_q.fa      <= (!sys_u_active_q && ld_fp_ok  && ld_fp_wb.fprd_en && (ld_fp_wb.fprd == pl_fp0.fprs1)) ? ld_fp_wb.fdata :
                          (!sys_u_active_q && fp0_wb_ok && fp_wb0.fprd_en   && (fp_wb0.fprd   == pl_fp0.fprs1)) ? fp_wb0.fdata :
                          (!sys_u_active_q && fp1_wb_ok && fp_wb1.fprd_en   && (fp_wb1.fprd   == pl_fp0.fprs1)) ? fp_wb1.fdata :
                          fp_rd0_v;
        exf0_q.fb      <= rr_fp(pl_fp0.fprs2);
        exf0_q.bypa    <= calc_byp_fp(pl_fp0.fprs1);
        exf0_q.bypb    <= calc_byp_fp(pl_fp0.fprs2);
        exf0_q.fpcc    <= rr_fpcc(pl_fp0.fpcc_src);
        exf0_q.vint    <= rr_int_a(pl_fp0.prs1);
        exf0_q.byp_int <= calc_byp_int(pl_fp0.prs1);
        exf0_fpcw_q    <= {cw0[11:10], cw0[9:8]};
      end
      if (self0_ok) iq_fp0[self0_i].valid <= 1'b0;

      exf1_q.valid <= self1_v;
      exf1_ds_hold_q <= self1_v && iq_fp1[self1_i].is_ds;
      exf1_pks_q     <= self1_v && iq_fp1[self1_i].is_pks;
      fp_ds_flight_q <= fpu_divsqrt_busy || exf1_ds_hold_q || (self1_v && iq_fp1[self1_i].is_ds);
      begin
        logic [15:0] cw1;
        cw1 = rr_fpcw(pl_fp1.pfpcw_src);
        exf1_q.u       <= pl_fp1;
        exf1_q.fa      <= rr_fp(pl_fp1.fprs1);
        exf1_q.fb      <= rr_fp(pl_fp1.fprs2);
        exf1_q.bypa    <= calc_byp_fp(pl_fp1.fprs1);
        exf1_q.bypb    <= calc_byp_fp(pl_fp1.fprs2);
        exf1_q.fpcc    <= 4'd0;
        exf1_q.vint    <= 32'd0;
        exf1_q.byp_int <= 3'd0;
        exf1_fpcw_q    <= {cw1[11:10], cw1[9:8]};
      end
      if (self1_v) iq_fp1[self1_i].valid <= 1'b0;

      // ---- C. Wakeup Existing Issue Queue Entries (gen-1 S0 load wake + gen-2 spec-ALU wake!) ----
      for (int i = 0; i < 8; i++) begin
        // IQ_ALU0
        iq_alu0[i].nw <= 1'b0;
        if (iq_alu0[i].valid) begin
          if (do_flush && rob_fl(flush_rng, iq_alu0[i].u.rob_idx))
            iq_alu0[i].valid <= 1'b0;
          else begin
            if (iq_alu0[i].spec1) begin
              iq_alu0[i].spec1 <= 1'b0;
              if (ld_s1_cancel) iq_alu0[i].rdy1 <= 1'b0;
            end else if (iq_alu0[i].g2_1) begin
              iq_alu0[i].g2_1 <= 1'b0;
              if (ld_s2_cancel_q[0]) iq_alu0[i].rdy1 <= 1'b0;
            end else if (!iq_alu0[i].rdy1) begin
              if ((int_is_ready(iq_alu0[i].u.prs1) || (iq_alu0[i].nw && late_r1[iq_alu0[i].ln]))) iq_alu0[i].rdy1 <= 1'b1;
              else if (int_wake_g2(iq_alu0[i].u.prs1)) begin
                iq_alu0[i].rdy1 <= 1'b1; iq_alu0[i].g2_1 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_alu0[i].u.prs1)) begin
                iq_alu0[i].rdy1 <= 1'b1; iq_alu0[i].spec1 <= 1'b1;
              end
            end
            if (iq_alu0[i].spec2) begin
              iq_alu0[i].spec2 <= 1'b0;
              if (ld_s1_cancel) iq_alu0[i].rdy2 <= 1'b0;
            end else if (iq_alu0[i].g2_2) begin
              iq_alu0[i].g2_2 <= 1'b0;
              if (ld_s2_cancel_q[0]) iq_alu0[i].rdy2 <= 1'b0;
            end else if (!iq_alu0[i].rdy2) begin
              if ((int_is_ready(iq_alu0[i].u.prs2) || (iq_alu0[i].nw && late_r2[iq_alu0[i].ln]))) iq_alu0[i].rdy2 <= 1'b1;
              else if (int_wake_g2(iq_alu0[i].u.prs2)) begin
                iq_alu0[i].rdy2 <= 1'b1; iq_alu0[i].g2_2 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_alu0[i].u.prs2)) begin
                iq_alu0[i].rdy2 <= 1'b1; iq_alu0[i].spec2 <= 1'b1;
              end
            end
            if (iq_alu0[i].g2_flg) begin
              iq_alu0[i].g2_flg <= 1'b0;
              if (ld_s2_cancel_q[0]) iq_alu0[i].rdy_flg <= 1'b0;
            end else if (!iq_alu0[i].rdy_flg) begin
              if ((flg_is_ready(iq_alu0[i].u.pflg_src) || (iq_alu0[i].nw && late_fl[iq_alu0[i].ln]))) iq_alu0[i].rdy_flg <= 1'b1;
              else if (flg_wake_g2(iq_alu0[i].u.pflg_src)) begin
                iq_alu0[i].rdy_flg <= 1'b1; iq_alu0[i].g2_flg <= 1'b1;
              end
            end
            if (iq_alu0[i].g2_cf) begin
              iq_alu0[i].g2_cf <= 1'b0;
              if (ld_s2_cancel_q[0]) iq_alu0[i].rdy_cf <= 1'b0;
            end else if (!iq_alu0[i].rdy_cf) begin
              if ((cf_is_ready(iq_alu0[i].u.pcf_src) || (iq_alu0[i].nw && late_cf[iq_alu0[i].ln]))) iq_alu0[i].rdy_cf <= 1'b1;
              else if (cf_wake_g2(iq_alu0[i].u.pcf_src)) begin
                iq_alu0[i].rdy_cf <= 1'b1; iq_alu0[i].g2_cf <= 1'b1;
              end
            end
          end
        end
        // IQ_ALU1
        iq_alu1[i].nw <= 1'b0;
        if (iq_alu1[i].valid) begin
          if (do_flush && rob_fl(flush_rng, iq_alu1[i].u.rob_idx))
            iq_alu1[i].valid <= 1'b0;
          else begin
            if (iq_alu1[i].spec1) begin
              iq_alu1[i].spec1 <= 1'b0;
              if (ld_s1_cancel) iq_alu1[i].rdy1 <= 1'b0;
            end else if (iq_alu1[i].g2_1) begin
              iq_alu1[i].g2_1 <= 1'b0;
              if (ld_s2_cancel_q[1]) iq_alu1[i].rdy1 <= 1'b0;
            end else if (!iq_alu1[i].rdy1) begin
              if ((int_is_ready(iq_alu1[i].u.prs1) || (iq_alu1[i].nw && late_r1[iq_alu1[i].ln]))) iq_alu1[i].rdy1 <= 1'b1;
              else if (int_wake_g2(iq_alu1[i].u.prs1)) begin
                iq_alu1[i].rdy1 <= 1'b1; iq_alu1[i].g2_1 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_alu1[i].u.prs1)) begin
                iq_alu1[i].rdy1 <= 1'b1; iq_alu1[i].spec1 <= 1'b1;
              end
            end
            if (iq_alu1[i].spec2) begin
              iq_alu1[i].spec2 <= 1'b0;
              if (ld_s1_cancel) iq_alu1[i].rdy2 <= 1'b0;
            end else if (iq_alu1[i].g2_2) begin
              iq_alu1[i].g2_2 <= 1'b0;
              if (ld_s2_cancel_q[1]) iq_alu1[i].rdy2 <= 1'b0;
            end else if (!iq_alu1[i].rdy2) begin
              if ((int_is_ready(iq_alu1[i].u.prs2) || (iq_alu1[i].nw && late_r2[iq_alu1[i].ln]))) iq_alu1[i].rdy2 <= 1'b1;
              else if (int_wake_g2(iq_alu1[i].u.prs2)) begin
                iq_alu1[i].rdy2 <= 1'b1; iq_alu1[i].g2_2 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_alu1[i].u.prs2)) begin
                iq_alu1[i].rdy2 <= 1'b1; iq_alu1[i].spec2 <= 1'b1;
              end
            end
            if (iq_alu1[i].g2_flg) begin
              iq_alu1[i].g2_flg <= 1'b0;
              if (ld_s2_cancel_q[1]) iq_alu1[i].rdy_flg <= 1'b0;
            end else if (!iq_alu1[i].rdy_flg) begin
              if ((flg_is_ready(iq_alu1[i].u.pflg_src) || (iq_alu1[i].nw && late_fl[iq_alu1[i].ln]))) iq_alu1[i].rdy_flg <= 1'b1;
              else if (flg_wake_g2(iq_alu1[i].u.pflg_src)) begin
                iq_alu1[i].rdy_flg <= 1'b1; iq_alu1[i].g2_flg <= 1'b1;
              end
            end
            if (iq_alu1[i].g2_cf) begin
              iq_alu1[i].g2_cf <= 1'b0;
              if (ld_s2_cancel_q[1]) iq_alu1[i].rdy_cf <= 1'b0;
            end else if (!iq_alu1[i].rdy_cf) begin
              if ((cf_is_ready(iq_alu1[i].u.pcf_src) || (iq_alu1[i].nw && late_cf[iq_alu1[i].ln]))) iq_alu1[i].rdy_cf <= 1'b1;
              else if (cf_wake_g2(iq_alu1[i].u.pcf_src)) begin
                iq_alu1[i].rdy_cf <= 1'b1; iq_alu1[i].g2_cf <= 1'b1;
              end
            end
          end
        end
        // IQ_ALU2
        iq_alu2[i].nw <= 1'b0;
        if (iq_alu2[i].valid) begin
          if (do_flush && rob_fl(flush_rng, iq_alu2[i].u.rob_idx))
            iq_alu2[i].valid <= 1'b0;
          else begin
            if (iq_alu2[i].spec1) begin
              iq_alu2[i].spec1 <= 1'b0;
              if (ld_s1_cancel) iq_alu2[i].rdy1 <= 1'b0;
            end else if (iq_alu2[i].g2_1) begin
              iq_alu2[i].g2_1 <= 1'b0;
              if (ld_s2_cancel_q[2]) iq_alu2[i].rdy1 <= 1'b0;
            end else if (!iq_alu2[i].rdy1) begin
              if ((int_is_ready(iq_alu2[i].u.prs1) || (iq_alu2[i].nw && late_r1[iq_alu2[i].ln]))) iq_alu2[i].rdy1 <= 1'b1;
              else if (int_wake_g2(iq_alu2[i].u.prs1)) begin
                iq_alu2[i].rdy1 <= 1'b1; iq_alu2[i].g2_1 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_alu2[i].u.prs1)) begin
                iq_alu2[i].rdy1 <= 1'b1; iq_alu2[i].spec1 <= 1'b1;
              end
            end
            if (iq_alu2[i].spec2) begin
              iq_alu2[i].spec2 <= 1'b0;
              if (ld_s1_cancel) iq_alu2[i].rdy2 <= 1'b0;
            end else if (iq_alu2[i].g2_2) begin
              iq_alu2[i].g2_2 <= 1'b0;
              if (ld_s2_cancel_q[2]) iq_alu2[i].rdy2 <= 1'b0;
            end else if (!iq_alu2[i].rdy2) begin
              if ((int_is_ready(iq_alu2[i].u.prs2) || (iq_alu2[i].nw && late_r2[iq_alu2[i].ln]))) iq_alu2[i].rdy2 <= 1'b1;
              else if (int_wake_g2(iq_alu2[i].u.prs2)) begin
                iq_alu2[i].rdy2 <= 1'b1; iq_alu2[i].g2_2 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_alu2[i].u.prs2)) begin
                iq_alu2[i].rdy2 <= 1'b1; iq_alu2[i].spec2 <= 1'b1;
              end
            end
            if (iq_alu2[i].g2_flg) begin
              iq_alu2[i].g2_flg <= 1'b0;
              if (ld_s2_cancel_q[2]) iq_alu2[i].rdy_flg <= 1'b0;
            end else if (!iq_alu2[i].rdy_flg) begin
              if ((flg_is_ready(iq_alu2[i].u.pflg_src) || (iq_alu2[i].nw && late_fl[iq_alu2[i].ln]))) iq_alu2[i].rdy_flg <= 1'b1;
              else if (flg_wake_g2(iq_alu2[i].u.pflg_src)) begin
                iq_alu2[i].rdy_flg <= 1'b1; iq_alu2[i].g2_flg <= 1'b1;
              end
            end
            if (iq_alu2[i].g2_cf) begin
              iq_alu2[i].g2_cf <= 1'b0;
              if (ld_s2_cancel_q[2]) iq_alu2[i].rdy_cf <= 1'b0;
            end else if (!iq_alu2[i].rdy_cf) begin
              if ((cf_is_ready(iq_alu2[i].u.pcf_src) || (iq_alu2[i].nw && late_cf[iq_alu2[i].ln]))) iq_alu2[i].rdy_cf <= 1'b1;
              else if (cf_wake_g2(iq_alu2[i].u.pcf_src)) begin
                iq_alu2[i].rdy_cf <= 1'b1; iq_alu2[i].g2_cf <= 1'b1;
              end
            end
            if (!iq_alu2[i].rdy_cw && (fpcw_wakes(iq_alu2[i].u.pfpcw_src) || seg_wakes(iq_alu2[i].u.pfpcw_src))) iq_alu2[i].rdy_cw <= 1'b1;
          end
        end
        // IQ_LD
        iq_ld[i].nw <= 1'b0;
        if (iq_ld[i].valid) begin
          if (do_flush && rob_fl(flush_rng, iq_ld[i].u.rob_idx))
            iq_ld[i].valid <= 1'b0;
          else begin
            if (!iq_ld[i].rdy_cw && seg_wakes(iq_ld[i].u.pfpcw_src)) iq_ld[i].rdy_cw <= 1'b1;
            if (iq_ld[i].spec1) begin
              iq_ld[i].spec1 <= 1'b0;
              if (ld_s1_cancel) iq_ld[i].rdy1 <= 1'b0;
            end else if (iq_ld[i].g2_1) begin
              iq_ld[i].g2_1 <= 1'b0;
              if (ld_s2_cancel_q[3]) iq_ld[i].rdy1 <= 1'b0;
            end else if (!iq_ld[i].rdy1) begin
              if ((int_is_ready(iq_ld[i].u.prs1) || (iq_ld[i].nw && late_r1[iq_ld[i].ln]))) iq_ld[i].rdy1 <= 1'b1;
              else if (int_wake_g2(iq_ld[i].u.prs1)) begin
                iq_ld[i].rdy1 <= 1'b1; iq_ld[i].g2_1 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_ld[i].u.prs1)) begin
                iq_ld[i].rdy1 <= 1'b1; iq_ld[i].spec1 <= 1'b1;
              end
            end
            if (iq_ld[i].spec2) begin
              iq_ld[i].spec2 <= 1'b0;
              if (ld_s1_cancel) iq_ld[i].rdy2 <= 1'b0;
            end else if (iq_ld[i].g2_2) begin
              iq_ld[i].g2_2 <= 1'b0;
              if (ld_s2_cancel_q[3]) iq_ld[i].rdy2 <= 1'b0;
            end else if (!iq_ld[i].rdy2) begin
              if ((int_is_ready(iq_ld[i].u.prs2) || (iq_ld[i].nw && late_r2[iq_ld[i].ln]))) iq_ld[i].rdy2 <= 1'b1;
              else if (int_wake_g2(iq_ld[i].u.prs2)) begin
                iq_ld[i].rdy2 <= 1'b1; iq_ld[i].g2_2 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_ld[i].u.prs2)) begin
                iq_ld[i].rdy2 <= 1'b1; iq_ld[i].spec2 <= 1'b1;
              end
            end
          end
        end
        // IQ_ST
        iq_st[i].nw <= 1'b0;
        if (iq_st[i].valid) begin
          if (do_flush && rob_fl(flush_rng, iq_st[i].u.rob_idx))
            iq_st[i].valid <= 1'b0;
          else begin
            if (!iq_st[i].rdy_cw && seg_wakes(iq_st[i].u.pfpcw_src)) iq_st[i].rdy_cw <= 1'b1;
            if (iq_st[i].spec1) begin
              iq_st[i].spec1 <= 1'b0;
              if (ld_s1_cancel) iq_st[i].rdy1 <= 1'b0;
            end else if (iq_st[i].g2_1) begin
              iq_st[i].g2_1 <= 1'b0;
              if (ld_s2_cancel_q[4]) iq_st[i].rdy1 <= 1'b0;
            end else if (!iq_st[i].rdy1) begin
              if ((int_is_ready(iq_st[i].u.prs1) || (iq_st[i].nw && late_r1[iq_st[i].ln]))) iq_st[i].rdy1 <= 1'b1;
              else if (int_wake_g2(iq_st[i].u.prs1)) begin
                iq_st[i].rdy1 <= 1'b1; iq_st[i].g2_1 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_st[i].u.prs1)) begin
                iq_st[i].rdy1 <= 1'b1; iq_st[i].spec1 <= 1'b1;
              end
            end
            if (iq_st[i].spec2) begin
              iq_st[i].spec2 <= 1'b0;
              if (ld_s1_cancel) iq_st[i].rdy2 <= 1'b0;
            end else if (iq_st[i].g2_2) begin
              iq_st[i].g2_2 <= 1'b0;
              if (ld_s2_cancel_q[4]) iq_st[i].rdy2 <= 1'b0;
            end else if (!iq_st[i].rdy2) begin
              if ((int_is_ready(iq_st[i].u.prs2) || (iq_st[i].nw && late_r2[iq_st[i].ln]))) iq_st[i].rdy2 <= 1'b1;
              else if (int_wake_g2(iq_st[i].u.prs2)) begin
                iq_st[i].rdy2 <= 1'b1; iq_st[i].g2_2 <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_st[i].u.prs2)) begin
                iq_st[i].rdy2 <= 1'b1; iq_st[i].spec2 <= 1'b1;
              end
            end
          end
        end
      end
      for (int i = 0; i < IQ_FP_SZ; i++) begin
        // IQ_FP0 (ADD/SUB/MISC/CMP/FNSTSW)
        iq_fp0[i].nw <= 1'b0;
        if (iq_fp0[i].valid) begin
          if (do_flush && rob_fl(flush_rng, iq_fp0[i].u.rob_idx))
            iq_fp0[i].valid <= 1'b0;
          else begin
            iq_fp0[i].spec_fa <= 1'b0;
            if (iq_fp0[i].spec_fa) begin
              if (!ld_fpw_ok) iq_fp0[i].rdy_fa <= 1'b0;
            end else if (!iq_fp0[i].rdy_fa) begin
              if (fp_is_ready(iq_fp0[i].u.fprs1) || (iq_fp0[i].nw && lf0_fa[iq_fp0[i].ln])) iq_fp0[i].rdy_fa <= 1'b1;
              else if (ld_fpw_v && (ld_fpw_fprd == iq_fp0[i].u.fprs1)) begin
                iq_fp0[i].rdy_fa <= 1'b1; iq_fp0[i].spec_fa <= 1'b1;
              end
            end
            iq_fp0[i].spec_fb <= 1'b0;
            if (iq_fp0[i].spec_fb) begin
              if (!ld_fpw_ok) iq_fp0[i].rdy_fb <= 1'b0;
            end else if (!iq_fp0[i].rdy_fb) begin
              if (fp_is_ready(iq_fp0[i].u.fprs2) || (iq_fp0[i].nw && lf0_fb[iq_fp0[i].ln])) iq_fp0[i].rdy_fb <= 1'b1;
              else if (ld_fpw_v && (ld_fpw_fprd == iq_fp0[i].u.fprs2)) begin
                iq_fp0[i].rdy_fb <= 1'b1; iq_fp0[i].spec_fb <= 1'b1;
              end
            end
            if (!iq_fp0[i].rdy_cc && (fpcc_is_ready(iq_fp0[i].u.fpcc_src) || (iq_fp0[i].nw && lf0_cc[iq_fp0[i].ln]))) iq_fp0[i].rdy_cc <= 1'b1;
            if (iq_fp0[i].spec_int) begin
              iq_fp0[i].spec_int <= 1'b0;
              if (ld_s1_cancel) iq_fp0[i].rdy_int <= 1'b0;
            end else if (iq_fp0[i].g2_int) begin
              iq_fp0[i].g2_int <= 1'b0;
              if (ld_s2_cancel_q[5]) iq_fp0[i].rdy_int <= 1'b0;
            end else if (!iq_fp0[i].rdy_int) begin
              if ((int_is_ready(iq_fp0[i].u.prs1) || (iq_fp0[i].nw && lf0_r1[iq_fp0[i].ln]))) iq_fp0[i].rdy_int <= 1'b1;
              else if (int_wake_g2(iq_fp0[i].u.prs1)) begin
                iq_fp0[i].rdy_int <= 1'b1; iq_fp0[i].g2_int <= 1'b1;
              end else if (ld_wake_v && (ld_wake_prd == iq_fp0[i].u.prs1)) begin
                iq_fp0[i].rdy_int <= 1'b1; iq_fp0[i].spec_int <= 1'b1;
              end
            end
            if (!iq_fp0[i].rdy_cw && fpcw_wakes(iq_fp0[i].u.pfpcw_src)) iq_fp0[i].rdy_cw <= 1'b1;
          end
        end
        // IQ_FP1 (MUL/DIV/SQRT/PACK)
        iq_fp1[i].nw <= 1'b0;
        if (iq_fp1[i].valid) begin
          if (do_flush && rob_fl(flush_rng, iq_fp1[i].u.rob_idx))
            iq_fp1[i].valid <= 1'b0;
          else begin
            iq_fp1[i].spec_fa <= 1'b0;
            if (iq_fp1[i].spec_fa) begin
              if (!ld_fpw_ok) iq_fp1[i].rdy_fa <= 1'b0;
            end else if (!iq_fp1[i].rdy_fa) begin
              if (fp_is_ready(iq_fp1[i].u.fprs1) || (iq_fp1[i].nw && lf1_fa[iq_fp1[i].ln])) iq_fp1[i].rdy_fa <= 1'b1;
              else if (ld_fpw_v && (ld_fpw_fprd == iq_fp1[i].u.fprs1)) begin
                iq_fp1[i].rdy_fa <= 1'b1; iq_fp1[i].spec_fa <= 1'b1;
              end
            end
            iq_fp1[i].spec_fb <= 1'b0;
            if (iq_fp1[i].spec_fb) begin
              if (!ld_fpw_ok) iq_fp1[i].rdy_fb <= 1'b0;
            end else if (!iq_fp1[i].rdy_fb) begin
              if (fp_is_ready(iq_fp1[i].u.fprs2) || (iq_fp1[i].nw && lf1_fb[iq_fp1[i].ln])) iq_fp1[i].rdy_fb <= 1'b1;
              else if (ld_fpw_v && (ld_fpw_fprd == iq_fp1[i].u.fprs2)) begin
                iq_fp1[i].rdy_fb <= 1'b1; iq_fp1[i].spec_fb <= 1'b1;
              end
            end
            if (!iq_fp1[i].rdy_cw && fpcw_wakes(iq_fp1[i].u.pfpcw_src)) iq_fp1[i].rdy_cw <= 1'b1;
          end
        end
      end

      // ---- D. 2-Stage Pipelined 3-Wide In-Order ROB Retirement ----
      // Stage D1: Pop rob_head -> latch ret_q[0..2] & tiny 2-bit ret_rep_kind_q[0..2] (reads 4-bank LUTRAM ret_info[0..2]!)
      begin
        // The packet is loaded in every clock: only its valid bit (and the state of the ROB) waits for the number of retired operations. Whoever reads
        // it looks at the valid bit first; dbg_ret_insn_pc without dbg_ret_insn_v is the instruction at the head.
        for (int k = 0; k < 3; k++) begin
          logic                go;
          logic [ROB_BITS-1:0] ridx;
          rob_info_t re;
          go   = 2'(k) < ret_cnt;
          ridx = ROB_BITS'(rob_head + (ROB_BITS+1)'(k));
          re   = ret_info[k];
          if ((re.op == UOP_SUB) && (re.arch_rd == REG_ECX) && re.use_imm &&
              (re.next_pc == re.pc) && ((re.imm[2:0] == 3'd4) || (re.imm[2:0] == 3'd1)))
            ret_rep_kind_q[k] <= (re.imm[2:0] == 3'd4) ? 2'd2 : 2'd1;
          else if ((re.op == UOP_JCC) && re.prs1_en && !re.is_last_uop && rob_last_v[ridx])
            ret_rep_kind_q[k] <= 2'd3;
          else
            ret_rep_kind_q[k] <= 2'd0;
          ret_rep_pc_q[k] <= re.pc;
          ret_q[k] <= '{
            valid: go, is_last_uop: rob_last_v[ridx], is_fused: re.is_fused,
            prd_en: re.prd_en, arch_rd: re.arch_rd, prd: re.prd, old_prd: re.old_prd,
            writes_flags: re.writes_flags, pflg_dst: re.pflg_dst, old_pflg: re.old_pflg,
            writes_cf: re.writes_cf, pcf_dst: re.pcf_dst, old_pcf: re.old_pcf,
            fprd_en: re.fprd_en, fprd: re.fprd, old_fprd: re.old_fprd,
            fp_dst_a: re.fp_dst_a, fp_alloc: re.fp_alloc, fp_xchg: re.fp_xchg,
            fp_xchg_si: re.fp_xchg_si, fp_new_top: re.fp_new_top, fp_tg: re.fp_tg,
            fp_writes_cc: re.fp_writes_cc, fpcc_dst: re.fpcc_dst, old_fpcc: re.old_fpcc,
            writes_fpcw: re.writes_fpcw, is_seg: (re.op == UOP_SEGLD), seg_id: re.seg_id, pfpcw_dst: re.pfpcw_dst, old_pfpcw: re.old_pfpcw,
            has_ckpt: re.has_ckpt, ckpt_id: re.ckpt_id,
            is_branch: re.is_branch, br_tag: re.br_tag
          };
          dbg_ret_insn_v[k]  <= go && rob_last_v[ridx];
          dbg_ret_insn_pc[k] <= re.pc;
          if (go) begin
            rob_valid_v[ridx]  <= 1'b0;
            rob_if_mod_v[ridx] <= 1'b0;
            last_ret_next_pc_q <= re.next_pc;
          end
        end
      end
      sys_fv_q <= sys_wb_fp_we;
      if (rst || init_we || do_flush) sys_fpw_q <= 1'b0;
      else if (sys_u_launch_any)      sys_fpw_q <= sys_u_launch_op && ((rob_h0.op == UOP_FP_CPY) || ((rob_h0.op == UOP_SYS_OP) && (sys_subop_t'(rob_h0.imm[5:0]) inside {SYS_FRSTOR, SYS_FBLD})));
      if (sys_wb_fp_we) begin                                            // the system unit writes R[sys_wb_fp_idx]
        ret_q[0].fprd     <= fp_sys_p_q;
        ret_q[0].old_fprd <= aret_fp_rat[{1'b0, sys_wb_fp_idx}];
        ret_q[0].fp_dst_a <= {1'b0, sys_wb_fp_idx};
        ret_q[0].fp_alloc <= 1'b1;
      end
      // Stage D2 REP Trip-Count Tracker (100% pure-FF inputs ret_q/ret_rep_* -> cuts 25 LL off rob_done_v!)
      rep_train_v_q <= 1'b0;
      begin
        logic        trk_v, trk_ovf;
        logic [31:0] trk_pc;
        logic [8:0]  trk_cnt;
        trk_v   = (sys_u_flush_fire || init_we) ? 1'b0 : rep_trk_v_q;
        trk_ovf = (sys_u_flush_fire || init_we) ? 1'b0 : rep_trk_ovf_q;
        trk_pc  = rep_trk_pc_q;
        trk_cnt = (sys_u_flush_fire || init_we) ? 9'd0 : rep_trk_cnt_q;
        for (int k = 0; k < 3; k++) begin
          if (ret_q[k].valid) begin
            if ((ret_rep_kind_q[k] == 2'd1) || (ret_rep_kind_q[k] == 2'd2)) begin
              logic [2:0] step_c;
              logic [9:0] sum_c;
              step_c = (ret_rep_kind_q[k] == 2'd2) ? 3'd4 : 3'd1;
              if (trk_v && (trk_pc == ret_rep_pc_q[k])) begin
                sum_c = {1'b0, trk_cnt} + {7'd0, step_c};
                if (trk_ovf || (sum_c >= 10'd511)) begin
                  trk_ovf = 1'b1;
                  trk_cnt = 9'h1FF;
                end else begin
                  trk_cnt = sum_c[8:0];
                end
              end else begin
                trk_v   = 1'b1;
                trk_ovf = 1'b0;
                trk_pc  = ret_rep_pc_q[k];
                trk_cnt = {6'd0, step_c};
              end
            end else if (ret_rep_kind_q[k] == 2'd3) begin
              rep_train_v_q   <= 1'b1;
              rep_train_pc_q  <= ret_rep_pc_q[k];
              rep_train_cnt_q <= (trk_v && (trk_pc == ret_rep_pc_q[k])) ? (trk_ovf ? 9'h1FF : trk_cnt) : 9'd0;
              trk_v           = 1'b0;
              trk_ovf         = 1'b0;
              trk_cnt         = 9'd0;
            end else if (ret_q[k].is_last_uop && trk_v && (ret_rep_pc_q[k] != trk_pc)) begin
              trk_v   = 1'b0;
              trk_ovf = 1'b0;
              trk_cnt = 9'd0;
            end
          end
        end
        rep_trk_v_q   <= trk_v;
        rep_trk_ovf_q <= trk_ovf;
        rep_trk_pc_q  <= trk_pc;
        rep_trk_cnt_q <= trk_cnt;
      end
      dbg_rob_head_pc  <= rob_h0.pc;
      dbg_rob_head_op  <= rob_h0.op;
      rob_head         <= rob_head + (ROB_BITS+1)'(ret_cnt);
      rob_head_iq1_q   <= ROB_BITS'(rob_head + (ROB_BITS+1)'(ret_cnt));
      rob_head_iqm_q   <= ROB_BITS'(rob_head + (ROB_BITS+1)'(ret_cnt));
      if (sys_u_flush_fire && !sys_done_faulted && !sys_done_rep_1x && !sys_u_is_exc_intr_q) begin
        cnt_retired_uops   <= cnt_retired_uops + 32'd1;
        dbg_ret_insn_v[0]  <= 1'b1;
        dbg_ret_insn_pc[0] <= sys_u_pc_q;
        last_ret_next_pc_q <= sys_done_eip;
      end else begin
        cnt_retired_uops   <= cnt_retired_uops + {30'd0, ret_cnt};
        if (sys_u_flush_fire)                              last_ret_next_pc_q <= sys_done_eip;
        else if (init_we)                                  last_ret_next_pc_q <= init_entry_pc;
        else if (dbg_step_mode && step_hit_next_c && (ret_cnt == 2'd0)) last_ret_next_pc_q <= rob_h0.pc;
      end

      // Stage D2 + Stage E: Pure-FF ret_q[0..2] frees old physical regs into 4-bank FLs,
      // updates arch_rf + aret_*, and computes exact next pure-FF *_cap_q counters (C6)!
      begin
        logic [PRF_BITS:0]    n_ifl_t;
        logic [FLG_BITS:0]    n_ffl_t;
        logic [CF_BITS:0]     n_cfl_t;
        logic [FPRF_BITS:0]   n_fpfl_t;
        logic [FPCC_BITS:0]   n_fpccfl_t;
        logic [FPCW_BITS:0]   n_fpcwfl_t;
        logic [3:0]           inc_insns;
        logic [FPRF_BITS-1:0] xchg_s0_v, xchg_si_v;
        n_ifl_t    = int_fl_tail;
        n_ffl_t    = flg_fl_tail;
        n_cfl_t    = cf_fl_tail;
        n_fpfl_t   = fp_fl_tail;
        n_fpccfl_t = fpcc_fl_tail;
        n_fpcwfl_t = fpcw_fl_tail;
        inc_insns  = 4'd0;
        xchg_s0_v  = aret_fp_rat[{1'b0, ret_q[0].fp_new_top}];
        xchg_si_v  = aret_fp_rat[{1'b0, ret_q[0].fp_xchg_si}];

        for (int k = 0; k < 3; k++) begin
          if (ret_q[k].valid) begin
            if (ret_q[k].prd_en) begin
              n_ifl_t = n_ifl_t + 1'b1;
              if (ret_q[k].arch_rd < 4'd8)
                arch_rf[ret_q[k].arch_rd[2:0]] <= (k == 0) ? prf_c_r0_v :
                                                  (k == 1) ? prf_c_r1_v : prf_c_r2_v;
            end
            if (ret_q[k].writes_flags) begin
              n_ffl_t = n_ffl_t + 1'b1;
            end
            if (ret_q[k].writes_cf) begin
              n_cfl_t = n_cfl_t + 1'b1;
            end
            if (ret_q[k].fp_writes_cc) begin
              n_fpccfl_t = n_fpccfl_t + 1'b1;
            end
            if ((k == 0) && ret_q[0].writes_fpcw) begin
              fpcw_fl[n_fpcwfl_t[FPCW_BITS-1:0]] <= ret_q[0].old_pfpcw;
              n_fpcwfl_t = n_fpcwfl_t + 1'b1;
            end
            if (ret_q[k].has_ckpt) begin
              ckpt_valid[ret_q[k].ckpt_id] <= 1'b0;
            end
            if (ret_q[k].is_last_uop)
              inc_insns = inc_insns + ((ret_rep_kind_q[k] == 2'd2) ? 4'd4 : ret_q[k].is_fused ? 4'd2 : 4'd1); // 4x REP group
          end
        end

        for (int k = 0; k < 3; k++) n_fpfl_t = n_fpfl_t + (FPRF_BITS+1)'(fpr_v[k]);
        fp_fl_chead <= fp_fl_chead + (FPRF_BITS+1)'(ret_fv[0] && ret_q[0].fp_alloc) + (FPRF_BITS+1)'(ret_fv[1] && ret_q[1].fp_alloc) + (FPRF_BITS+1)'(ret_fv[2] && ret_q[2].fp_alloc);

        // Flat per-register Commit RAT priority muxes (1-LUT6 per bit!)
        for (int r = 0; r < ARCH_REGS; r++) begin
          if (ret_q[2].valid && ret_q[2].prd_en && (ret_q[2].arch_rd == 4'(r)))
            aret_int_rat[r] <= ret_q[2].prd;
          else if (ret_q[1].valid && ret_q[1].prd_en && (ret_q[1].arch_rd == 4'(r)))
            aret_int_rat[r] <= ret_q[1].prd;
          else if (ret_q[0].valid && ret_q[0].prd_en && (ret_q[0].arch_rd == 4'(r)))
            aret_int_rat[r] <= ret_q[0].prd;
        end
        if (ret_q[2].valid && ret_q[2].writes_flags)      aret_flg_rat <= ret_q[2].pflg_dst;
        else if (ret_q[1].valid && ret_q[1].writes_flags) aret_flg_rat <= ret_q[1].pflg_dst;
        else if (ret_q[0].valid && ret_q[0].writes_flags) aret_flg_rat <= ret_q[0].pflg_dst;

        if (ret_q[2].valid && ret_q[2].writes_cf)         aret_cf_rat  <= ret_q[2].pcf_dst;
        else if (ret_q[1].valid && ret_q[1].writes_cf)    aret_cf_rat  <= ret_q[1].pcf_dst;
        else if (ret_q[0].valid && ret_q[0].writes_cf)    aret_cf_rat  <= ret_q[0].pcf_dst;

        for (int r = 0; r < ARCH_FPREGS; r++) begin
          if (ret_fv[2] && (ret_q[2].fp_dst_a == 4'(r)))
            aret_fp_rat[r] <= ret_q[2].fprd;
          else if (ret_fv[1] && (ret_q[1].fp_dst_a == 4'(r)))
            aret_fp_rat[r] <= ret_q[1].fprd;
          else if (ret_fv[0] && (ret_q[0].fp_dst_a == 4'(r)))
            aret_fp_rat[r] <= ret_q[0].fprd;
          else if (ret_q[0].valid && ret_q[0].fp_xchg && (4'(r) == {1'b0, ret_q[0].fp_new_top}))
            aret_fp_rat[r] <= xchg_si_v;
          else if (ret_q[0].valid && ret_q[0].fp_xchg && (4'(r) == {1'b0, ret_q[0].fp_xchg_si}))
            aret_fp_rat[r] <= xchg_s0_v;
        end
        if (ret_q[2].valid && ret_q[2].fp_writes_cc)      aret_fpcc_rat <= ret_q[2].fpcc_dst;
        else if (ret_q[1].valid && ret_q[1].fp_writes_cc) aret_fpcc_rat <= ret_q[1].fpcc_dst;
        else if (ret_q[0].valid && ret_q[0].fp_writes_cc) aret_fpcc_rat <= ret_q[0].fpcc_dst;

        if (ret_q[0].valid && ret_q[0].writes_fpcw && !ret_q[0].is_seg) aret_fpcw_rat <= ret_q[0].pfpcw_dst;
        if (ret_q[0].valid && ret_q[0].is_seg) aret_seg_rat[seg_slot(ret_q[0].seg_id)] <= ret_q[0].pfpcw_dst;

        begin
          logic [7:0] tg;
          logic [2:0] p1, p2;
          tg = aret_fp_tag;
          for (int k = 0; k < 3; k++) begin
            p1 = ret_q[k].fp_new_top - 3'd1;
            p2 = ret_q[k].fp_new_top - 3'd2;
            if (ret_q[k].valid) begin
              if (ret_q[k].fprd_en && !ret_q[k].fp_dst_a[3])          tg[ret_q[k].fp_dst_a[2:0]] = 1'b1;
              if ((ret_q[k].fp_tg == 3'd1) || (ret_q[k].fp_tg == 3'd2)) tg[p1] = 1'b0;
              if (ret_q[k].fp_tg == 3'd2)                             tg[p2] = 1'b0;
              if (ret_q[k].fp_tg == 3'd5)                             tg[ret_q[k].fp_xchg_si] = 1'b0;
              if (ret_q[k].fp_tg == 3'd3)                             tg = 8'hFF;
              if (ret_q[k].fp_tg == 3'd4)                             tg = 8'h00;
            end
          end
          aret_fp_tag <= sys_wb_fp_tag_we ? sys_wb_fp_tag : tg;
        end
        begin
          logic [7:0] c;
          c = aret_mmxr;
          for (int k = 0; k < 3; k++)
            if (ret_q[k].valid && (ret_q[k].fp_xchg || (ret_q[k].fprd_en && !ret_q[k].fp_dst_a[3]))) begin
              if (ret_q[k].fp_tg == 3'd3) c[ret_q[k].fp_dst_a[2:0]] = 1'b1;
              else                        c = 8'd0;
            end
          if (sys_wb_fp_we) c[sys_wb_fp_idx] = &sys_wb_fp_data[79:64];   // (a program gets its MMX registers back)
          aret_mmxr <= c;
        end
        if (sys_wb_fp_st_we)     aret_fp_top <= sys_wb_fp_top;
        else if (ret_q[2].valid) aret_fp_top <= ret_q[2].fp_new_top;
        else if (ret_q[1].valid) aret_fp_top <= ret_q[1].fp_new_top;
        else if (ret_q[0].valid) aret_fp_top <= ret_q[0].fp_new_top;

        int_fl_tail       <= n_ifl_t;
        flg_fl_tail       <= n_ffl_t;
        cf_fl_tail        <= n_cfl_t;
        fp_fl_tail        <= n_fpfl_t;
        fpcc_fl_tail      <= n_fpccfl_t;
        fpcw_fl_tail      <= n_fpcwfl_t;
        cnt_retired_insns <= cnt_retired_insns + {28'd0, inc_insns} +
                             {31'd0, (sys_u_flush_fire && !sys_done_faulted && !sys_done_rep_1x && !sys_u_is_exc_intr_q)};

        // C6: free places after this clock (cap_*_c: for 0..3 dispatched micro-ops; the number of them only selects)
        rob_cap_q    <= cap_rob_r[disp_cnt][ret_cnt];
        ifl_cap_q    <= cap_ifl_c[disp_cnt];
        ffl_cap_q    <= cap_ffl_c[disp_cnt];
        cffl_cap_q   <= cap_cfl_c[disp_cnt];
        fpfl_cap_q   <= cap_fpfl_c[disp_cnt];
        fpccfl_cap_q <= cap_fpccfl_c[disp_cnt];
        fpcwfl_cap_q <= cap_fpcwfl_c[disp_cnt];
        cwp_idle_q   <= cwp_idle_c[disp_cnt];
        if (|fl_busy) begin
          ifl_cap_q    <= 3'd0;
          ffl_cap_q    <= 2'd0;
          cffl_cap_q   <= 2'd0;
          fpfl_cap_q   <= 2'd0;
          fpccfl_cap_q <= 2'd0;
        end
      end

      // ---- E. Flush Recovery OR 3-Wide Dispatch ----
      if (sys_fpw_q) fp_fl_head <= fp_fl_chead;                          // (nothing is dispatched while the system unit works, and a flush of everything follows)
      if (do_flush) begin
        if (smc_flush_q) begin
          // Full Architectural ROB-Head Rollback from Commit RAT (exact for SMC/exceptions!)
          for (int r = 0; r < ARCH_REGS; r++)   int_rat[r] <= aret_int_rat[r];
          flg_rat  <= aret_flg_rat;
          cf_rat   <= aret_cf_rat;
          for (int r = 0; r < ARCH_FPREGS; r++) fp_rat[r]  <= aret_fp_rat[r];
          fpcc_rat <= aret_fpcc_rat;
          fpcw_rat <= aret_fpcw_rat;
          for (int s = 0; s < 5; s++) seg_rat[s] <= aret_seg_rat[s];
          fp_top   <= aret_fp_top;
          mmxr_q   <= aret_mmxr;

          int_fl_head  <= int_fl_tail  - (PRF_BITS+1)'(PRF_SIZE - ARCH_REGS);
          flg_fl_head  <= flg_fl_tail  - (FLG_BITS+1)'(FLG_SIZE - 1);
          cf_fl_head   <= cf_fl_tail   - (CF_BITS+1)'(CF_SIZE - 1);
          fp_fl_head   <= fp_fl_chead;
          fpcc_fl_head <= fpcc_fl_tail - (FPCC_BITS+1)'(FPCC_SIZE - 1);
          fpcw_fl_head <= fpcw_fl_tail - (FPCW_BITS+1)'(CWP_FREE);
          rob_tail     <= rob_head;
        end else begin
          // 1-cycle Checkpoint Recovery from flat RAM32M16 ckpt_mem!
          for (int r = 0; r < ARCH_REGS; r++)   int_rat[r] <= flush_ckpt_rd.int_rat[r];
          flg_rat  <= flush_ckpt_rd.flg_rat;
          cf_rat   <= flush_ckpt_rd.cf_rat;
          for (int r = 0; r < ARCH_FPREGS; r++) fp_rat[r]  <= flush_ckpt_rd.fp_rat[r];
          fpcc_rat <= flush_ckpt_rd.fpcc_rat;
          fpcw_rat <= flush_ckpt_rd.fpcw_rat;
          for (int s = 0; s < 5; s++) seg_rat[s] <= flush_ckpt_rd.seg_rat[s];
          fp_top   <= flush_ckpt_rd.fp_top;
          mmxr_q   <= flush_ckpt_rd.mmxr;

          int_fl_head  <= flush_ckpt_rd.int_fl_head;
          flg_fl_head  <= flush_ckpt_rd.flg_fl_head;
          cf_fl_head   <= flush_ckpt_rd.cf_fl_head;
          fp_fl_head   <= flush_ckpt_rd.fp_fl_head;
          fpcc_fl_head <= flush_ckpt_rd.fpcc_fl_head;
          fpcw_fl_head <= flush_ckpt_rd.fpcw_fl_head;
          rob_tail     <= flush_ckpt_rd.rob_tail;
        end

        // Clear flushed ROB entries and checkpoints
        for (int i = 0; i < ROB_SIZE; i++) begin
          if (rob_fl(flush_rng, ROB_BITS'(i))) begin
            rob_valid_v[i]  <= 1'b0;
            rob_if_mod_v[i] <= 1'b0;
          end
        end
        for (int c = 0; c < CKPT_NUM; c++) begin
          if (ckpt_valid[c] && rob_fl(flush_rng, ckpt_rob[c])) ckpt_valid[c] <= 1'b0;
        end
      end else if (disp_accept[0]) begin
        // Commit speculative Rename maps & Free List heads
        for (int r = 0; r < ARCH_REGS; r++)   int_rat[r] <= n_int_rat[r];
        flg_rat  <= n_flg_rat;
        cf_rat   <= n_cf_rat;
        for (int r = 0; r < ARCH_FPREGS; r++) fp_rat[r]  <= n_fp_rat[r];
        fpcc_rat <= n_fpcc_rat;
        fpcw_rat <= n_fpcw_rat;
        for (int s = 0; s < 5; s++) seg_rat[s] <= n_seg_rat[s];
        fp_top   <= n_fp_top;
        mmxr_q   <= (disp_cnt == 2'd3) ? snap_mmxr[2] : (disp_cnt == 2'd2) ? snap_mmxr[1] : snap_mmxr[0];

        int_fl_head  <= n_int_fl_head;
        flg_fl_head  <= n_flg_fl_head;
        cf_fl_head   <= n_cf_fl_head;
        fp_fl_head   <= n_fp_fl_head;
        fpcc_fl_head <= n_fpcc_fl_head;
        fpcw_fl_head <= n_fpcw_fl_head;
        rob_tail     <= rob_tail + (ROB_BITS+1)'(disp_cnt);

        if (disp_ckpt_we) begin
          ckpt_valid[disp_ckpt_id] <= 1'b1;
          ckpt_rob[disp_ckpt_id]   <= disp_ckpt_val.rob_idx;
        end

        // (4-bank LUTRAM rob_b0..b3 & ckpt_mem written in dedicated reset-free always_ff below!)

        // Mark ROB valid/done bits & clear newly-allocated ready bits
        for (int k = 0; k < 3; k++) begin
          if (disp_accept[k]) begin
            ren_uop_t ru;
            dec_uop_t du;
            logic [ROB_BITS-1:0] ridx;
            ru   = disp_u[k];
            du   = uq_in[k];
            ridx = ru.rob_idx;

            // Mark newly allocated dest physical registers NOT ready
            if (ru.prd_en) begin
              int_ready[ru.prd]      <= 1'b0;
              int_spec_ready[ru.prd] <= 1'b0;
            end
            if (ru.writes_flags) flg_spec_ready[ru.pflg_dst] <= 1'b0;
            if (ru.writes_cf)    cf_spec_ready[ru.pcf_dst]   <= 1'b0;
            if (ru.fprd_en)      fp_ready[ru.fprd]           <= 1'b0;
            if (ru.fp_writes_cc) fpcc_ready[ru.fpcc_dst]     <= 1'b0;
            if (ru.writes_fpcw || ru.is_seg) fpcw_ready[ru.pfpcw_dst] <= 1'b0;

            // Populate ROB valid & done FFs
            rob_valid_v[ridx]  <= 1'b1;
            rob_done_v[ridx]   <= (du.op == UOP_NOP) || (p_cpy[k] && !cpy_slow[k]); // NOP, FXCH and copies of FP registers complete at dispatch!
            rob_last_v[ridx]   <= du.is_last_uop;
            rob_sys_v[ridx]    <= (du.fu == FU_SYS) || cpy_slow[k];
            rob_exc_v[ridx]    <= 1'b0;
            rob_if_mod_v[ridx] <= (du.op == UOP_SYS_OP) &&
                                  (sys_subop_t'(du.imm[5:0]) inside {SYS_CLI, SYS_STI, SYS_POPF});
          end
        end

        // Parallel 1-LUT6 Per-Slot Issue Queue Insertion across all 7 Split IQs
        // Decoupled static slot match (m0/m1/m2 -> sel) runs 100% in parallel with disp_accept;
        // disp_accept[0..2] only gates the final 1-LUT write-enable (cuts 5 LUT levels off all 7 IQs!)
        begin
          logic [2:0] r0, r1, r2, rl, rs, lane_ifm;
          logic       older_ifm;
          older_ifm = |(rob_valid_v & rob_if_mod_v);
          for (int k = 0; k < 3; k++) begin
            r0[k]  = (p_route[k] == 3'd0);
            r1[k]  = (p_route[k] == 3'd1);
            r2[k]  = (p_route[k] == 3'd6);
            rl[k]  = (p_route[k] == 3'd2);
            rs[k]  = (p_route[k] == 3'd5);
            lane_ifm[k] = (uq_in[k].op == UOP_SYS_OP) &&
                          (sys_subop_t'(uq_in[k].imm[5:0]) inside {SYS_CLI, SYS_STI, SYS_POPF});
          end
          for (int s = 0; s < 8; s++) begin
            logic h0, h1, h2, m0, m1, m2, we;
            logic [1:0] sel;
            // IQ_ALU0
            h0 = (iq0_fslot[0] == 3'(s)); h1 = (iq0_fslot[1] == 3'(s)); h2 = (iq0_fslot[2] == 3'(s));
            m0 = r0[0] && h0;
            m1 = r0[1] && (r0[0] ? h1 : h0);
            m2 = r0[2] && ((r0[0] && r0[1]) ? h2 : (r0[0] || r0[1]) ? h1 : h0);
            we = (disp_accept[0] && m0) || (disp_accept[1] && m1) || (disp_accept[2] && m2);
            sel = m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
            if (we) begin
              iq_alu0[s].valid   <= 1'b1;
              iq_alu0[s].u       <= disp_u[sel];
              iq_alu0[s].ln      <= sel;
              iq_alu0[s].nw      <= 1'b1;
              iq_alu0[s].rdy1    <= disp_r1_ok[sel] || disp_s1_spec[sel];
              iq_alu0[s].rdy2    <= disp_r2_ok[sel] || disp_s2_spec[sel];
              iq_alu0[s].spec1   <= disp_s1_spec[sel];
              iq_alu0[s].spec2   <= disp_s2_spec[sel];
              iq_alu0[s].g2_1    <= 1'b0;
              iq_alu0[s].g2_2    <= 1'b0;
              iq_alu0[s].g2_flg  <= 1'b0;
              iq_alu0[s].g2_cf   <= 1'b0;
              iq_alu0[s].rdy_flg <= disp_rflg_ok[sel];
              iq_alu0[s].rdy_cf  <= disp_rcf_ok[sel];
              iq_alu0[s].rdy_cw  <= 1'b1;
              iq_alu0[s].is_div  <= 1'b0;
            end
            // IQ_ALU1
            h0 = (iq1_fslot[0] == 3'(s)); h1 = (iq1_fslot[1] == 3'(s)); h2 = (iq1_fslot[2] == 3'(s));
            m0 = r1[0] && h0;
            m1 = r1[1] && (r1[0] ? h1 : h0);
            m2 = r1[2] && ((r1[0] && r1[1]) ? h2 : (r1[0] || r1[1]) ? h1 : h0);
            we = (disp_accept[0] && m0) || (disp_accept[1] && m1) || (disp_accept[2] && m2);
            sel = m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
            if (we) begin
              iq_alu1[s].valid   <= 1'b1;
              iq_alu1[s].u       <= disp_u[sel];
              iq_alu1[s].ln      <= sel;
              iq_alu1[s].nw      <= 1'b1;
              iq_alu1[s].rdy1    <= disp_r1_ok[sel] || disp_s1_spec[sel];
              iq_alu1[s].rdy2    <= disp_r2_ok[sel] || disp_s2_spec[sel];
              iq_alu1[s].spec1   <= disp_s1_spec[sel];
              iq_alu1[s].spec2   <= disp_s2_spec[sel];
              iq_alu1[s].g2_1    <= 1'b0;
              iq_alu1[s].g2_2    <= 1'b0;
              iq_alu1[s].g2_flg  <= 1'b0;
              iq_alu1[s].g2_cf   <= 1'b0;
              iq_alu1[s].rdy_flg <= disp_rflg_ok[sel];
              iq_alu1[s].rdy_cf  <= disp_rcf_ok[sel];
              iq_alu1[s].rdy_cw  <= 1'b1;
              iq_alu1[s].is_div  <= is_div_op(disp_u[sel].op);
              iq_alu1[s].div_light <= is_div_light(disp_u[sel].op);
              iq_alu1[s].div_prep  <= (disp_u[sel].op == UOP_DIV_PREP);
            end
            // IQ_ALU2
            h0 = (iq2_fslot[0] == 3'(s)); h1 = (iq2_fslot[1] == 3'(s)); h2 = (iq2_fslot[2] == 3'(s));
            m0 = r2[0] && h0;
            m1 = r2[1] && (r2[0] ? h1 : h0);
            m2 = r2[2] && ((r2[0] && r2[1]) ? h2 : (r2[0] || r2[1]) ? h1 : h0);
            we = (disp_accept[0] && m0) || (disp_accept[1] && m1) || (disp_accept[2] && m2);
            sel = m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
            if (we) begin
              iq_alu2[s].valid   <= 1'b1;
              iq_alu2[s].u       <= disp_u[sel];
              iq_alu2[s].ln      <= sel;
              iq_alu2[s].nw      <= 1'b1;
              iq_alu2[s].rdy1    <= disp_r1_ok[sel] || disp_s1_spec[sel];
              iq_alu2[s].rdy2    <= disp_r2_ok[sel] || disp_s2_spec[sel];
              iq_alu2[s].spec1   <= disp_s1_spec[sel];
              iq_alu2[s].spec2   <= disp_s2_spec[sel];
              iq_alu2[s].g2_1    <= 1'b0;
              iq_alu2[s].g2_2    <= 1'b0;
              iq_alu2[s].g2_flg  <= 1'b0;
              iq_alu2[s].g2_cf   <= 1'b0;
              iq_alu2[s].rdy_flg <= disp_rflg_ok[sel];
              iq_alu2[s].rdy_cf  <= disp_rcf_ok[sel];
              iq_alu2[s].rdy_cw  <= disp_rcw_ok[sel];
              // Reuse is_div on IQ_ALU2 as wait_if: serialize PUSHFD (cc=2) behind older CLI/STI/POPF!
              iq_alu2[s].is_div  <= (disp_u[sel].op == UOP_FP_FNSTCW) && (disp_u[sel].cc == 4'd2) &&
                                    (older_ifm || ((sel >= 2'd1) && lane_ifm[0]) || ((sel == 2'd2) && lane_ifm[1]));
            end
            // IQ_LD
            h0 = (iql_fslot[0] == 3'(s)); h1 = (iql_fslot[1] == 3'(s)); h2 = (iql_fslot[2] == 3'(s));
            m0 = rl[0] && h0;
            m1 = rl[1] && (rl[0] ? h1 : h0);
            m2 = rl[2] && ((rl[0] && rl[1]) ? h2 : (rl[0] || rl[1]) ? h1 : h0);
            we = (disp_accept[0] && m0) || (disp_accept[1] && m1) || (disp_accept[2] && m2);
            sel = m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
            if (we) begin
              iq_ld[s].valid   <= 1'b1;
              iq_ld[s].u       <= disp_u[sel];
              iq_ld[s].ln      <= sel;
              iq_ld[s].nw      <= 1'b1;
              iq_ld[s].rdy1    <= disp_r1_ok[sel] || disp_s1_spec[sel];
              iq_ld[s].rdy2    <= disp_r2_ok[sel] || disp_s2_spec[sel];
              iq_ld[s].spec1   <= disp_s1_spec[sel];
              iq_ld[s].spec2   <= disp_s2_spec[sel];
              iq_ld[s].g2_1    <= 1'b0;
              iq_ld[s].g2_2    <= 1'b0;
              iq_ld[s].g2_flg  <= 1'b0;
              iq_ld[s].g2_cf   <= 1'b0;
              iq_ld[s].rdy_flg <= 1'b1;
              iq_ld[s].rdy_cf  <= 1'b1;
              iq_ld[s].rdy_cw  <= disp_rcw_ok[sel];
              iq_ld[s].is_div  <= 1'b0;
            end
            // IQ_ST
            h0 = (iqs_fslot[0] == 3'(s)); h1 = (iqs_fslot[1] == 3'(s)); h2 = (iqs_fslot[2] == 3'(s));
            m0 = rs[0] && h0;
            m1 = rs[1] && (rs[0] ? h1 : h0);
            m2 = rs[2] && ((rs[0] && rs[1]) ? h2 : (rs[0] || rs[1]) ? h1 : h0);
            we = (disp_accept[0] && m0) || (disp_accept[1] && m1) || (disp_accept[2] && m2);
            sel = m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
            if (we) begin
              iq_st[s].valid   <= 1'b1;
              iq_st[s].u       <= disp_u[sel];
              iq_st[s].ln      <= sel;
              iq_st[s].nw      <= 1'b1;
              iq_st[s].rdy1    <= disp_r1_ok[sel] || disp_s1_spec[sel];
              iq_st[s].rdy2    <= disp_r2_ok[sel] || disp_s2_spec[sel];
              iq_st[s].spec1   <= disp_s1_spec[sel];
              iq_st[s].spec2   <= disp_s2_spec[sel];
              iq_st[s].g2_1    <= 1'b0;
              iq_st[s].g2_2    <= 1'b0;
              iq_st[s].g2_flg  <= 1'b0;
              iq_st[s].g2_cf   <= 1'b0;
              iq_st[s].rdy_flg <= 1'b1;
              iq_st[s].rdy_cf  <= 1'b1;
              iq_st[s].rdy_cw  <= disp_rcw_ok[sel];
              iq_st[s].is_div  <= 1'b0;
            end
          end
        end
      end
      // ---- F. New entries of the FP queues: from the dispatch lanes, or the oldest one of the waiting room ----
      for (int s = 0; s < IQ_FP_SZ; s++) begin
        logic hw, h0, h1, h2, m0, m1, m2, we;
        logic [1:0] sel;
        // IQ_FP0
        hw = wf0_some && (iqf0_fslot[0] == 3'(s));
        h0 = (iqf0_dslot[0] == 3'(s)); h1 = (iqf0_dslot[1] == 3'(s)); h2 = (iqf0_dslot[2] == 3'(s));
        m0 = fp0_ln[0] && h0;
        m1 = fp0_ln[1] && (fp0_ln[0] ? h1 : h0);
        m2 = fp0_ln[2] && ((fp0_ln[0] && fp0_ln[1]) ? h2 : (fp0_ln[0] || fp0_ln[1]) ? h1 : h0);
        we = (wf0_dir && ((disp_accept[0] && m0) || (disp_accept[1] && m1) || (disp_accept[2] && m2))) || (wf0_x && hw);
        sel = hw ? 2'd3 : m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
        if (we) begin
          iq_fp0[s].valid    <= 1'b1;
          iq_fp0[s].u        <= nf0_u[sel];
          iq_fp0[s].ln       <= sel;
          iq_fp0[s].nw       <= 1'b1;
          iq_fp0[s].rdy_fa   <= nf0_fa[sel];
          iq_fp0[s].rdy_fb   <= nf0_fb[sel];
          iq_fp0[s].spec_fa  <= 1'b0;
          iq_fp0[s].spec_fb  <= 1'b0;
          iq_fp0[s].rdy_cc   <= nf0_cc[sel];
          iq_fp0[s].rdy_int  <= nf0_r1[sel];
          iq_fp0[s].spec_int <= nf0_s1[sel];
          iq_fp0[s].g2_int   <= 1'b0;
          iq_fp0[s].rdy_cw   <= nf0_cw[sel];
          iq_fp0[s].is_ds    <= 1'b0;
          iq_fp0[s].is_pks   <= 1'b0;
        end
        // IQ_FP1
        hw = wf1_some && (iqf1_fslot[0] == 3'(s));
        h0 = (iqf1_dslot[0] == 3'(s)); h1 = (iqf1_dslot[1] == 3'(s)); h2 = (iqf1_dslot[2] == 3'(s));
        m0 = fp1_ln[0] && h0;
        m1 = fp1_ln[1] && (fp1_ln[0] ? h1 : h0);
        m2 = fp1_ln[2] && ((fp1_ln[0] && fp1_ln[1]) ? h2 : (fp1_ln[0] || fp1_ln[1]) ? h1 : h0);
        we = (wf1_dir && ((disp_accept[0] && m0) || (disp_accept[1] && m1) || (disp_accept[2] && m2))) || (wf1_x && hw);
        sel = hw ? 2'd3 : m0 ? 2'd0 : m1 ? 2'd1 : 2'd2;
        if (we) begin
          iq_fp1[s].valid    <= 1'b1;
          iq_fp1[s].u        <= nf1_u[sel];
          iq_fp1[s].ln       <= sel;
          iq_fp1[s].nw       <= 1'b1;
          iq_fp1[s].rdy_fa   <= nf1_fa[sel];
          iq_fp1[s].rdy_fb   <= nf1_fb[sel];
          iq_fp1[s].spec_fa  <= 1'b0;
          iq_fp1[s].spec_fb  <= 1'b0;
          iq_fp1[s].is_pks   <= (nf1_u[sel].op == UOP_FP_PACK) && !nf1_u[sel].prd_en;
          iq_fp1[s].rdy_cc   <= 1'b1;
          iq_fp1[s].rdy_int  <= 1'b1;
          iq_fp1[s].spec_int <= 1'b0;
          iq_fp1[s].rdy_cw   <= nf1_cw[sel];
          iq_fp1[s].is_ds    <= (nf1_u[sel].op inside {UOP_FP_DIV, UOP_FP_SQRT}) ||
                                ((nf1_u[sel].op == UOP_FP_MISC) && (nf1_u[sel].cc[3] || !nf1_u[sel].cc[2]));
        end
      end
    end
  end

  // Dedicated reset-free LUTRAM write block: 5-Bank LVT Int PRF + 4-Bank ROB + Checkpoint RAM
  always_ff @(posedge clk) begin
    logic [ROB_BITS-3:0] rt_hi, rt_hi_p1;
    logic [1:0]          rt_lo, l0, l1, l2, l3;
    rt_hi    = rob_tail[ROB_BITS-1:2];
    rt_hi_p1 = rt_hi + 1'b1;
    rt_lo    = rob_tail[1:0];
    if (fpi_push) fpi_mem[fpi_tail] <= fpi_in;
    if (pw_alu0[0]) iqp_alu0_0[sn_alu0[2:0]] <= IQ_PLW'(disp_u[0]);
    if (pw_alu0[1]) iqp_alu0_1[sn_alu0[5:3]] <= IQ_PLW'(disp_u[1]);
    if (pw_alu0[2]) iqp_alu0_2[sn_alu0[8:6]] <= IQ_PLW'(disp_u[2]);
    if (pw_alu1[0]) iqp_alu1_0[sn_alu1[2:0]] <= IQ_PLW'(disp_u[0]);
    if (pw_alu1[1]) iqp_alu1_1[sn_alu1[5:3]] <= IQ_PLW'(disp_u[1]);
    if (pw_alu1[2]) iqp_alu1_2[sn_alu1[8:6]] <= IQ_PLW'(disp_u[2]);
    if (pw_alu2[0]) iqp_alu2_0[sn_alu2[2:0]] <= IQ_PLW'(disp_u[0]);
    if (pw_alu2[1]) iqp_alu2_1[sn_alu2[5:3]] <= IQ_PLW'(disp_u[1]);
    if (pw_alu2[2]) iqp_alu2_2[sn_alu2[8:6]] <= IQ_PLW'(disp_u[2]);
    if (pw_ld[0]) iqp_ld_0[sn_ld[2:0]] <= IQ_PLW'(disp_u[0]);
    if (pw_ld[1]) iqp_ld_1[sn_ld[5:3]] <= IQ_PLW'(disp_u[1]);
    if (pw_ld[2]) iqp_ld_2[sn_ld[8:6]] <= IQ_PLW'(disp_u[2]);
    if (pw_st[0]) iqp_st_0[sn_st[2:0]] <= IQ_PLW'(disp_u[0]);
    if (pw_st[1]) iqp_st_1[sn_st[5:3]] <= IQ_PLW'(disp_u[1]);
    if (pw_st[2]) iqp_st_2[sn_st[8:6]] <= IQ_PLW'(disp_u[2]);
    if (pw_fp0[0]) iqp_fp0_0[sn_fp0[2:0]] <= IQ_PLW'(disp_u[0]);
    if (pw_fp0[1]) iqp_fp0_1[sn_fp0[5:3]] <= IQ_PLW'(disp_u[1]);
    if (pw_fp0[2]) iqp_fp0_2[sn_fp0[8:6]] <= IQ_PLW'(disp_u[2]);
    if (pw_fp1[0]) iqp_fp1_0[sn_fp1[2:0]] <= IQ_PLW'(disp_u[0]);
    if (pw_fp1[1]) iqp_fp1_1[sn_fp1[5:3]] <= IQ_PLW'(disp_u[1]);
    if (pw_fp1[2]) iqp_fp1_2[sn_fp1[8:6]] <= IQ_PLW'(disp_u[2]);
    if (wf0_x) iqp_fp0_3[iqf0_fslot[0]] <= IQ_PLW'(wf0_u);
    if (wf1_x) iqp_fp1_3[iqf1_fslot[0]] <= IQ_PLW'(wf1_u);
    // (the place behind the last one, if it is free: written whether something comes or not)
    if (!wf0_dir && iqf0_cap[0]) iqw_fp0[wf0_pos[WF_AW-1:0]] <= {disp_rcw_ok[wl0], disp_r1_ok[wl0], disp_rcc_ok[wl0], disp_rfb_ok[wl0], disp_rfa_ok[wl0], IQ_PLW'(disp_u[wl0])};
    if (!wf1_dir && iqf1_cap[0]) iqw_fp1[wf1_pos[WF_AW-1:0]] <= {disp_rcw_ok[wl1], disp_r1_ok[wl1], disp_rcc_ok[wl1], disp_rfb_ok[wl1], disp_rfa_ok[wl1], IQ_PLW'(disp_u[wl1])};
    if (fcw_we) fpcw_prf[fcw_wa] <= fcw_wd;
    if (aux_ap0) aux_md [aux_tail]                                      <= {muldiv_wb.prd, muldiv_wb.prd_en, muldiv_wb.data, muldiv_wb.pflg_dst, muldiv_wb.writes_flags, muldiv_wb.pcf_dst, muldiv_wb.writes_cf, muldiv_wb.flags};
    if (aux_ap1) aux_fp [aux_tail + {2'd0, aux_ap0}]                    <= {fp_wb0.prd, fp_wb0.idata};
    if (aux_ap4) aux_sys[aux_tail + ({2'd0, aux_ap0} + {2'd0, aux_ap1})] <= {sys_u_temp_in_fire ? sys_u_prd_q : sys_q.prd, !sys_u_popf_fire, sys_u_temp_in_fire ? sys_io_in_masked : sys_wb_data,
                                                               sys_u_pflg_q, sys_u_popf_fire, sys_u_pcf_q, sys_u_popf_fire, sys_io_in_data[5:0]};
    if (segw_v_q) begin
      segf_m_t    m;
      logic [3:0] tp;
      tp        = segw_d_q.flags[15:12];                      // {code, conforming / expand-down, readable / writable, accessed}
      m.base    = segw_d_q.base;
      m.base_px = segw_d_q.base + 32'd16;
      m.hi_p1   = segw_d_q.base[31:16] + 16'd1;
      m.lim     = seg_byte_limit(segw_d_q);
      m.bad     = !segw_d_q.flags[8] || !segw_d_q.flags[11] || (tp[3] && !tp[1]);
      m.ed      = !tp[3] && tp[2];
      m.big     = segw_d_q.flags[7];
      segf_ld[segw_p_q] <= m;
      m.base_px = segw_d_q.base + 32'd3;
      m.bad     = !segw_d_q.flags[8] || !segw_d_q.flags[11] || tp[3] || !tp[1];
      segf_st[segw_p_q] <= m;
      segf_x2[segw_p_q] <= segw_d_q;
      segf_ci[segw_p_q] <= segw_d_q;
    end
    l0       = 2'd0 - rt_lo;
    l1       = 2'd1 - rt_lo;
    l2       = 2'd2 - rt_lo;
    l3       = 2'd3 - rt_lo;
    if (!rst) begin
      if (w0_en) begin
        int_prf_a0[wb0_q.prd] <= wb0_q.data;
        int_prf_b0[wb0_q.prd] <= wb0_q.data;
        int_prf_c0[wb0_q.prd] <= wb0_q.data;
      end
      if (w1_en) begin
        int_prf_a1[wb1_q.prd] <= wb1_q.data;
        int_prf_b1[wb1_q.prd] <= wb1_q.data;
        int_prf_c1[wb1_q.prd] <= wb1_q.data;
      end
      if (w4_en) begin
        int_prf_a2[wb2_q.prd] <= wb2_q.data;
        int_prf_b2[wb2_q.prd] <= wb2_q.data;
        int_prf_c2[wb2_q.prd] <= wb2_q.data;
      end
      if (w2_en) begin
        int_prf_a3[ld_int_wb.prd] <= ld_int_wb.data;
        int_prf_b3[ld_int_wb.prd] <= ld_int_wb.data;
        int_prf_c3[ld_int_wb.prd] <= ld_int_wb.data;
      end
      if (sys_wb_gpr_we) begin
        int_prf_a4[aret_int_rat[{1'b0, sys_wb_gpr_idx}]] <= sys_wb_gpr_data;
        int_prf_b4[aret_int_rat[{1'b0, sys_wb_gpr_idx}]] <= sys_wb_gpr_data;
        int_prf_c4[aret_int_rat[{1'b0, sys_wb_gpr_idx}]] <= sys_wb_gpr_data;
      end else if (w3_en) begin
        int_prf_a4[wb_aux_q.prd] <= wb_aux_q.data;
        int_prf_b4[wb_aux_q.prd] <= wb_aux_q.data;
        int_prf_c4[wb_aux_q.prd] <= wb_aux_q.data;
      end
      if (disp_accept[0]) begin
        if ((l0 != 2'd3) && disp_accept[l0]) rob_b0[(2'd0 < rt_lo) ? rt_hi_p1 : rt_hi] <= ROB_INFO_W'(disp_rob_info[l0]);
        if ((l1 != 2'd3) && disp_accept[l1]) rob_b1[(2'd1 < rt_lo) ? rt_hi_p1 : rt_hi] <= ROB_INFO_W'(disp_rob_info[l1]);
        if ((l2 != 2'd3) && disp_accept[l2]) rob_b2[(2'd2 < rt_lo) ? rt_hi_p1 : rt_hi] <= ROB_INFO_W'(disp_rob_info[l2]);
        if ((l3 != 2'd3) && disp_accept[l3]) rob_b3[rt_hi]                             <= ROB_INFO_W'(disp_rob_info[l3]);
      end
      // (a clock after the dispatch: the branch cannot come back from its ALU before)
      if (ckpt_we_q) begin
        ckpt_t cw;
        cw         = ckpt_t'(ckpt_wd_q);
        cw.wf0_pos = wf0_pos - (ROB_BITS+1)'(wf0_adj_q);
        cw.wf1_pos = wf1_pos - (ROB_BITS+1)'(wf1_adj_q);
        ckpt_mem[ckpt_wa_q] <= CKPT_W'(cw);
      end
    end
  end

`ifdef PERF_PROBE
  `include "perf_probe_be.svh"
`endif

endmodule
