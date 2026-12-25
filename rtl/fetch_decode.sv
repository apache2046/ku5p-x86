// ============================================================================
// fetch_decode.sv — High-Fmax Superscalar 2-Wide x86-32 + x87 Frontend (v3.3)
// Pipeline: F1 -> F2 (prefix predecode) -> Circular fb_q[0:3]
//           -> Pre-aligned 32B ibuf[0:31] (D1: ZERO barrel shift before decode!)
//           -> D2a (u_dec0/1 || u_bpu) -> D2b (d3_u/d3_bpu) -> UQ[0:11]
// Key v3.3 Physical-Timing Optimizations (~13-14 LUT levels -> 220+ MHz XCKU5P):
//   - Pre-aligned ibuf[0:31] feeds u_len0 & gen_len1[1..7] directly from FFs!
//   - Parallel merged[0:47] splices fb_q[fb_head] at ibuf_cnt in parallel with u_len!
//   - 0-bubble predicted-taken target load directly through merged[i + d1_consumed]!
//   - Circular fb_q[0:3] never shifts 800 bytes on pop; small 4-entry cm[0:3] tracks FTB!
//   - D2b register (`d3_u`/`d3_bpu`) completely decouples u_bpu & u_dec0 from uq[0:11]!
// ============================================================================
// One signal chosen by the final direction of the branch in F2 / D2, the last thing the predictor knows: a LUT5 behind it, not more. It is a module, and its instances have
// dont_touch, because synthesis joins equal parts of expressions: the direction once for all, the choice behind it. (dont_touch on a net does not help against that, the net
// only gets a LUT1 behind the common LUT.)
module by_dir (
  input  logic dir_known,                    // direction = dir_known ? dir_val : dir_cnt
  input  logic dir_val,
  input  logic dir_cnt,
  input  logic if_tkn,
  input  logic if_not,
  output logic y
);
  assign y = dir_known ? (dir_val ? if_tkn : if_not) : (dir_cnt ? if_tkn : if_not);
endmodule

module fetch_decode #(
  parameter bit SYS_MODE_CONST = 1'b0,
  parameter bit SYS_MODE_VAL   = 1'b0,
  parameter bit UC_DIRECT      = 1'b1    // lines of the micro-op cache go from F2 into the micro-op queue without the D2b register: a clock less after every redirect
                                         // (0: through D2b as before; the condition of the F1 request is the new one in both cases)
) (
  input  logic                             clk,
  input  logic                             rst,
  input  logic [31:0]                      entry_pc,
  input  logic                             df_flag,
  input  logic                             cs_d_mode,   // 1=32-bit CS, 0=16-bit CS
  input  logic                             ss_b_mode,   // 1=32-bit SS, 0=16-bit SS
  input  logic                             cpl3,        // CPL == 3
  input  logic                             itlb_chg,    // L1 I-TLB entry replaced / flushed
  input  logic [31:0]                      seg_base_cs, // CS linear base for L1I fetch
  input  logic [31:0]                      cs_limit,    // CS byte limit (for sys_mode CS limit check)
  input  logic                             sys_mode_in, // 1=enforce CS limit faults
  input  logic                             fpu_trap_nm, // CR0.EM || CR0.TS -> #NM on x87 D8..DF
  input  logic                             fpu_trap_fwait, // CR0.TS && CR0.MP -> #NM on FWAIT (9B)
  input  logic                             mmx_ud,         // CR0.EM -> #UD on MMX instructions
  input  logic                             vm_mode,     // 1=V86 mode (PUSHF/POPF check IOPL)
  input  logic                             tf_mode,     // EFLAGS.TF: one instruction at a time (nothing fused)
  input  logic                             tsc_trap,    // 1=CR0.PE && CR4.TSD && CPL!=0 (RDTSC #GP)
  input  logic                             pg_en,       // 1=CR0.PG paging enabled

  // MMU Fetch Fast uTLB & Non-Speculative Walk Interface
  output logic [31:0]                      mmu_if_vaddr,
  input  logic                             mmu_if_utlb_hit,
  input  logic [31:0]                      mmu_if_paddr,
  output logic                             mmu_if_miss_req,
  output logic                             fe_if_drained,
  output logic                             fe_if_abort,
  output logic [31:0]                      fe_pf_eip,
  output logic                             fe_pf_straddle,

  // Backend redirect (EX branch mispredict or ROB-head CLD/STD flush)
  input  logic                             redirect_valid,
  input  logic [31:0]                      redirect_pc,
  input  logic                             redirect_rep_1x,
  input  logic                             redirect_rep_bypass,
  input  logic                             redirect_rep_rem_v,  // 4x loop left with 1..3 iterations to go:
  input  logic [1:0]                       redirect_rep_rem,    // exact number (no second flush at the end)
  input  logic                             rep_train_v,
  input  logic [31:0]                      rep_train_pc,
  input  logic [8:0]                       rep_train_cnt,

  // L1I Cache Interface
  output logic                             l1i_f1_req,
  output logic [31:0]                      l1i_f1_addr,
  input  logic                             l1i_f2_valid,
  input  logic                             l1i_f2_hit,
  input  logic [255:0]                     l1i_f2_line,
  input  logic [95:0]                      l1i_f2_pd,     // predecode bits of its bytes: {opcode with ModRM, 0Fh, prefix}
  input  logic [31:0]                      l1i_f2_addr,
  input  logic                             l1i_f2_hot,    // changing code
  input  logic                             l1i_miss_busy,
  input  logic                             l1i_refill_busy, // the same without a miss that is found in this clock (early)
  input  logic                             smc_inval,
  input  logic                             smc_hot_inval, // a store into a line with changing code
  input  logic                             uc_evict_inval,
  input  logic                             ctx_switch,       // sys_unit finished with a flush: code context may differ

  // Branch Predictor Interface
  output logic [6:0]                       bpu_ctx_gen,      // context generation mixed into the FTB tag
  input  logic [7:0]                       bpu_hist,         // last conditional branches ([0] = newest)
  input  logic [31:0]                      bpu_ras_top,      // return stack after the branch in F2 / D2
  output logic [31:0]                      bpu_f1_pc,
  input  logic                             bpu_f1_ftb_hit,
  input  logic                             bpu_f1_pred_taken,
  input  logic [31:0]                      bpu_f1_pred_target,
  input  logic [3:0]                       bpu_f1_pred_end_off,

  output logic                             bpu_pre_en,
  output logic [31:0]                      bpu_pre_pc,
  output x86_k62_pkg::bpu_x_t              bpu_pre_xa,       // bpu_x(bpu_pre_pc) = bpu_pre_xa | bpu_pre_xb, earlier than the address
  output x86_k62_pkg::bpu_x_t              bpu_pre_xb,
  output logic                             bpu_d_br_valid,
  output logic                             bpu_d_snap_req,
  output logic                             bpu_d_uc_br,
  output logic                             bpu_d_ftb_ok,
  output logic                             bpu_d_ftb_clear,
  output logic [31:0]                      bpu_d_br_pc,
  output logic [31:0]                      bpu_d_fetch_pc,
  output logic [3:0]                       bpu_d_br_end_off,
  output logic                             bpu_d_is_cond,
  output logic                             bpu_d_is_call,
  output logic                             bpu_d_is_ret,
  output logic                             bpu_d_is_ind,
  output logic [31:0]                      bpu_d_direct_target,
  output logic [31:0]                      bpu_d_next_pc,
  output logic                             bpu_d_f1_pred_taken,
  output logic [31:0]                      bpu_d_f1_pred_target,
  input  logic                             bpu_d_pred_taken,
  input  logic [31:0]                      bpu_d_pred_target,
  input  logic [31:0]                      bpu_d_tgt_taken,   // the target if taken (early: without the direction)
  input  logic                             bpu_d_dir_known,   // direction = known ? val : cnt; cnt is the last signal of the predictor
  input  logic                             bpu_d_dir_val,
  input  logic                             bpu_d_dir_cnt,
  input  logic                             bpu_d_ovr_tkn,     // the branch changes the way of the fetch if it is taken / not taken (early)
  input  logic                             bpu_d_ovr_not,
  input  logic [x86_k62_pkg::BR_TAG_BITS-1:0] bpu_d_br_tag,

  // Uop Queue -> Rename/Dispatch (3 uops/cycle + pre-decoded static dispatch metadata!)
  output x86_k62_pkg::dec_uop_t            uq_out [0:2],
  output x86_k62_pkg::uq_meta_t            uq_meta_out [0:2],
  input  logic [1:0]                       uq_pop_cnt,
  output logic [31:0]                      dbg_f1_pc,
  output logic [2:0]                       dbg_fb_cnt,
  output logic [3:0]                       dbg_uq_cnt,
  output logic                             pmu_uc_hit_cyc
);
  import x86_k62_pkg::*;

  wire sys_mode = SYS_MODE_CONST ? SYS_MODE_VAL : sys_mode_in;

  // --------------------------------------------------------------------------
  // 1. Circular 4-Entry Fetch Packet Queue (NEVER shifts 800 FFs on pop!)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic [15:0][7:0] bytes;
    logic [15:0]      pfx_any;
    logic [15:0]      is_0f;
    logic [15:0]      mrm_1b;
    logic [4:0]       len;          // 1..16 valid bytes
    logic [31:0]      pc;           // PC of bytes[0]
    logic [31:0]      fetch_pc;     // F1 chunk PC for FTB training
    logic             pred_taken;
    logic [31:0]      pred_target;
    logic             hot;          // from a line with changing code
  } fb_entry_t;

  fb_entry_t  fb_q [0:3];
  logic [1:0] fb_head, fb_tail;
  logic [2:0] fb_cnt;
  logic [3:0] fb_no_uc_q;
  logic       ibuf_no_uc_q, d2_no_uc_q;

  // --------------------------------------------------------------------------
  // 2. Pre-Aligned 32-Byte Instruction Buffer `ibuf` + Circular 4-Entry `cm`
  //    Byte 0 is ALWAYS Slot 0; circular cm[0:3] NEVER shifts pred_target/pc!
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic [4:0]  len;         // original F1 chunk length (1..16)
    logic [31:0] fetch_pc;
    logic        pred_taken;
    logic [31:0] pred_target;
    logic        hot;
  } cm_store_t;

  typedef struct packed {
    logic [4:0]  rem;         // remaining unconsumed bytes in ibuf (1..16)
    logic [3:0]  off;         // offset within original F1 chunk
    logic [4:0]  len;         // original F1 chunk length (1..16)
    logic [31:0] fetch_pc;
    logic        pred_taken;
    logic [31:0] pred_target;
    logic        hot;
  } cm_entry_t;

  logic [31:0][7:0] ibuf_b;
  logic [31:0]      ibuf_pa, ibuf_0f, ibuf_mrm;
  // v6.4: Derive 66/67/F3/F2/seg ONLY for active prefix window ibuf_b[0..5] (-1.4K LUTs, -672 FFs!)
  logic [5:0]       ib_p66, ib_p67, ib_pf3, ib_pf2;
  logic [5:0][2:0]  ib_pseg;
  always_comb begin
    for (int i = 0; i < 6; i++) begin
      ib_p66[i]  = (ibuf_b[i] == 8'h66);
      ib_p67[i]  = (ibuf_b[i] == 8'h67);
      ib_pf3[i]  = (ibuf_b[i] == 8'hF3);
      ib_pf2[i]  = (ibuf_b[i] == 8'hF2);
      ib_pseg[i] = byte_seg_pfx(ibuf_b[i]);
    end
  end
  // Instructions for slot 0 only, by one of their first three bytes: 16-bit addresses (67) and what is checked beside the decoder (see d2_alt)
  logic [6:1]       ib_only0;
  always_comb for (int i = 1; i <= 6; i++) ib_only0[i] = ibuf_b[i] inside {8'h67, 8'hF0, 8'hF1};
  wire  [1:0]       ib_pf0 = {ibuf_b[1] == 8'hF0, ibuf_b[0] == 8'hF0};
  logic [5:0]       ibuf_cnt;      // 0..32 valid contiguous bytes in ibuf[0..ibuf_cnt-1]
  (* extract_enable = "no" *) logic [31:0] ibuf_pc;   // PC of ibuf_b[0] (no enable: it would wait for the direction of the branch, see ibuf_pc_d_c)
  logic             ibuf_has_taken;// 1 -> last chunk in ibuf had pred_taken=1
  // 1-cycle D1 prefix peel accumulator for instructions with >=3 prefixes (0 LUTs on fast path!)
  typedef struct packed {
    logic        active;
    logic        has_66;
    logic        has_67;
    logic        has_f3;
    logic        has_f2;
    logic [2:0]  seg;
    logic [31:0] orig_pc;
    logic        hot;
  } pfx_acc_t;
  pfx_acc_t         d1_pfx_acc_q;
  logic             d1_lock_q;     // LOCK is among the prefixes taken out before (this and the next mean something only with d1_pfx_acc_q.active)
  logic [2:0]       d1_pk_q;       // how many times two prefixes were taken out; 7: at least
  cm_store_t        cm [0:3];
  logic [1:0]       cm_head, cm_tail;
  logic [2:0]       cm_cnt;
  logic [4:0]       cm_rem0_q;
  logic [3:0]       cm_off0_q;

  // F1/F2 State + 2-Way 1024-Entry Compressed-Meta BRAM Micro-Op Cache Mode State
  localparam int UC_BITS = 12; // 1024 sets x 4 ways = 4096 lines x 4 uops = 16384 uops
  // Local registered mode FFs (all mode bits only change across u_sys/init_we pipeline flushes -> cuts u_sys->u_fe!)
  (* equivalent_register_removal = "no", max_fanout = 32 *) logic fe_cs_d_q;
  (* equivalent_register_removal = "no", max_fanout = 32 *) logic fe_ss_b_q;
  logic fe_vm_q, fe_tsc_trap_q, fe_fpu_nm_q, fe_fpu_fw_q;
  always_ff @(posedge clk) begin
    fe_cs_d_q     <= cs_d_mode;
    fe_ss_b_q     <= ss_b_mode;
    fe_vm_q       <= vm_mode;
    fe_tsc_trap_q <= tsc_trap;
    fe_fpu_nm_q   <= fpu_trap_nm;
    fe_fpu_fw_q   <= fpu_trap_fwait;
  end
  (* extract_enable = "no" *) logic [31:0] f1_pc;
  logic        f2_meta_valid;
  logic [31:0] f2_meta_pc;
  logic [4:0]  f2_meta_len;
  logic        f2_meta_pred_taken;
  logic [31:0] f2_meta_pred_target;
  logic        uc_mode_q;            // 1 = streaming 3-wide from BRAM uop_cache; 0 = legacy DEC
  logic        f1_came_from_taken_q; // 1 = DEC f1_pc is a clean FTB taken target -> safe UC re-entry
  logic        uc_f2_valid;
  logic [UC_BITS-1:0] uc_f2_idx;
  logic        uc_f2_pred_tkn;
  logic [31:0] uc_f2_pred_tgt;
  logic [31:0] uc_f2_fall_pc;
  logic        uc_f2_has_br, uc_f2_br_is_cond, uc_f2_br_is_call, uc_f2_br_is_ret, uc_f2_br_is_ind;
  logic [31:0] uc_f2_br_pc, uc_f2_br_imm;

  // Forward declarations for uop_cache lookup & builder
  logic        uc_f1_read_en, uc_f1_hit, uc_f1_pred_tkn;
  logic [31:0] uc_f1_next_pc, uc_f1_pred_tgt, uc_f1_fall_pc;
  logic [UC_BITS-1:0] uc_f1_idx;
  logic        uc_f1_xpage;
  logic        uc_f1_has_br, uc_f1_br_is_cond, uc_f1_br_is_call, uc_f1_br_is_ret, uc_f1_br_is_ind;
  logic [31:0] uc_f1_br_pc;
  bpu_x_t      uc_f1_br_xa, uc_f1_br_xb;
  dec_uop_t    uc_f2_u [0:3];
  logic [2:0]  uc_f2_cnt;
  logic        uc_pred_upd_en, uc_pred_upd_tkn;
  logic [UC_BITS-1:0] uc_pred_upd_idx;
  logic [31:0] uc_pred_upd_tgt;
  logic        uc_upd_en_q;
  logic [UC_BITS-1:0] uc_upd_idx_q;
  logic        uc_wr_en;
  logic        uc_b_valid, uc_b_pend_commit;
  logic [31:0] uc_b_start_pc, uc_b_next_pc, uc_b_pred_tgt, uc_b_br_pc;
  logic [2:0]  uc_b_cnt;
  dec_uop_t    uc_b_u [0:3];
  logic        uc_b_has_br, uc_b_br_cond, uc_b_br_call, uc_b_br_ret, uc_b_br_ind, uc_b_pred_tkn, uc_b_jmp_fold;
  // 1-cycle pure-FF commit stage between uc_b_* and u_uc write port (0-LUT u_uc WE!)
  logic        uc_c_valid;
  logic [31:0] uc_c_start_pc, uc_c_next_pc, uc_c_pred_tgt, uc_c_br_pc;
  logic [2:0]  uc_c_cnt;
  dec_uop_t    uc_c_u [0:3];
  logic        uc_c_has_br, uc_c_br_cond, uc_c_br_call, uc_c_br_ret, uc_c_br_ind, uc_c_pred_tkn, uc_c_jmp_fold;

  // Pure-FF F1 PC (cuts u_be/redirect_pc_q -> u_uc -> u_bpu/u_scl2 & shaves -0.65 ns off f1_pc -> u_uc!)
  wire  [31:0] eff_f1_pc = f1_pc;
  wire  [31:0] f1_lin_pc = seg_base_cs + eff_f1_pc;
  assign pmu_uc_hit_cyc  = uc_f2_valid;

  // Code-context generation: keeps UC + FTB contents across CS/SS/mode switches (Win98 16/32-bit thunks!)
  localparam int UC_GEN_W = 7;
  logic [UC_GEN_W-1:0] uc_gen;
  logic                uc_ctx_dirty, uc_scrub_start;
  logic                uc_list_ovf;             // more places with changing code than the list holds: the next change wipes everything
  wire                 uc_wipe = smc_inval || uc_evict_inval || (smc_hot_inval && uc_list_ovf);
  logic                d3_hot_q, uc_b_hot, uc_c_hot;
  wire  [70:0] uc_ctx_key = {tf_mode, seg_base_cs, cs_limit, cs_d_mode, ss_b_mode, vm_mode, tsc_trap, fpu_trap_nm, fpu_trap_fwait};
  wire  [4:0]  uc_ctx_idx = seg_base_cs[8:4] ^ seg_base_cs[13:9] ^ seg_base_cs[18:14] ^ seg_base_cs[23:19] ^
                            {cs_limit[13:12], cs_d_mode, ss_b_mode, vm_mode ^ fpu_trap_nm ^ tf_mode};
  uc_ctx #(.GEN_W(UC_GEN_W), .CTX_BITS(5), .KEY_W(71)) u_ctx (
    .clk         (clk),
    .rst         (rst),
    .hard_inval  (uc_wipe),
    .ctx_switch  (ctx_switch),
    .uc_fill     (uc_wr_en),
    .key_in      (uc_ctx_key),
    .idx_in      (uc_ctx_idx),
    .gen         (uc_gen),
    .dirty       (uc_ctx_dirty),
    .scrub_start (uc_scrub_start)
  );
  assign bpu_ctx_gen = uc_gen;
  logic tf_q;                        // single step: nothing is fused, folded or predicated
  always_ff @(posedge clk) tf_q <= tf_mode;

  // Fast direction of the conditional branch at the end of the line in F1. The branch in F2 is not in the history yet: its F1 prediction stands in
  // (when F2 decides otherwise this lookup is dropped anyway)
  logic uc_f1_dir;
  uc_dir u_dir (
    .clk      (clk),
    .f1_pc    (eff_f1_pc),
    .f1_hist  ((uc_f2_valid && uc_f2_has_br && uc_f2_br_is_cond) ? {bpu_hist[6:0], uc_f2_pred_tkn} : bpu_hist),
    .f1_dir   (uc_f1_dir),
    .f2_v     (uc_f2_valid && uc_f2_has_br && uc_f2_br_is_cond && !redirect_valid),
    .f2_tkn   (bpu_d_pred_taken),
    .fill_v   (uc_wr_en && uc_c_has_br && uc_c_br_cond),
    .fill_pc  (uc_c_start_pc),
    .fill_tkn (uc_c_pred_tkn)
  );

  // The set of f1_pc in the micro-op cache, changed together with it. The arrays of the cache are block RAMs: they get the set of the next address one
  // clock ahead, f1_set_nx_c, or f1_set_alt_c if the final prediction of the branch in F2 changes the way (its direction is known too late for an address)
  function automatic logic [UC_BITS-3:0] uc_hash(input logic [31:0] pc);
    return pc[UC_BITS-3:0] ^ pc[2*(UC_BITS-2)-1:UC_BITS-2];
  endfunction
  (* extract_enable = "no" *) logic [UC_BITS-3:0] f1_set_q;
  logic [UC_BITS-3:0] f1_set_early_c, f1_set_alt_c, uc_f1_next_set;
  logic               f1_alt_go_c, f1_alt_bad_c, uc_f1_stale;
  logic [UC_BITS-3:0] f1_set_nx_c;             // f1_set_early_c as if the L1I had no miss
  logic               f1_miss_c;               // it has one: the fetch goes back
  logic               f1_go_uc_c, f1_go_nx_c;  // the fetch goes on: next line of the micro-op cache / sequential address
  uop_cache #(.UC_BITS(UC_BITS), .GEN_W(UC_GEN_W)) u_uc (
    .clk           (clk),
    .rst           (rst),
    .smc_inval     (uc_inval_any),
    .list_reset    (uc_wipe),
    .list_clear    (smc_hot_inval && !uc_list_ovf),
    .list_ovf      (uc_list_ovf),
    .wr_hot        (uc_c_hot),
    .gen           (uc_gen),
    .scrub_start   (uc_scrub_start),
    .f1_read_en    (uc_f1_read_en),
    .f1_data_en    (uc_mode_q),             // (whether it hits is known too late for the enable of 56 block RAMs)
    .f1_pc         (eff_f1_pc),
    .f1_set        (f1_set_q),
    .nx_set        (f1_set_nx_c),
    .alt_set       (f1_set_alt_c),
    .nx_alt        (f1_alt_go_c),
    .alt_bad       (f1_alt_bad_c),
    .nx_bad        (f1_miss_c),
    .f1_stale      (uc_f1_stale),
    .f1_next_set   (uc_f1_next_set),
    .f1_hit        (uc_f1_hit),
    .f1_next_pc    (uc_f1_next_pc),
    .f1_pred_tkn   (uc_f1_pred_tkn),
    .f1_pred_tgt   (uc_f1_pred_tgt),
    .f1_fall_pc    (uc_f1_fall_pc),
    .f1_idx        (uc_f1_idx),
    .f1_has_br     (uc_f1_has_br),
    .f1_xpage      (uc_f1_xpage),
    .f1_br_is_cond (uc_f1_br_is_cond),
    .f1_br_is_call (uc_f1_br_is_call),
    .f1_br_is_ret  (uc_f1_br_is_ret),
    .f1_br_is_ind  (uc_f1_br_is_ind),
    .f1_br_pc      (uc_f1_br_pc),
    .f1_br_sel     (uc_mode_q),
    .f1_br_xa      (uc_f1_br_xa),
    .f1_br_xb      (uc_f1_br_xb),
    .f1_dir        (uc_f1_dir),
    .f1_ras        (bpu_ras_top),
    .f2_u          (uc_f2_u),
    .f2_cnt        (uc_f2_cnt),
    .f2_br_imm     (uc_f2_br_imm),
    .pred_upd_en   (uc_pred_upd_en),
    .pred_upd_idx  (uc_pred_upd_idx),
    .pred_upd_tkn  (uc_pred_upd_tkn),
    .pred_upd_tgt  (uc_pred_upd_tgt),
    .wr_en          (uc_wr_en),
    .wr_pre_pc      (uc_b_start_pc),
    .wr_start_pc    (uc_c_start_pc),
    .wr_fall_pc     (uc_c_next_pc),
    .wr_is_jmp_fold (uc_c_jmp_fold),
    .wr_cnt         (uc_c_cnt),
    .wr_u          (uc_c_u),
    .wr_has_br     (uc_c_has_br),
    .wr_xpage      (uc_c_xpg),
    .wr_br_is_cond (uc_c_br_cond),
    .wr_br_is_call (uc_c_br_call),
    .wr_br_is_ret  (uc_c_br_ret),
    .wr_br_is_ind  (uc_c_br_ind),
    .wr_br_pc      (uc_c_br_pc),
    .wr_pred_tkn   (uc_c_pred_tkn),
    .wr_pred_tgt   (uc_c_pred_tgt)
  );
  logic [5:0]  f1_to_line_end;
  logic [4:0]  f1_raw_bytes;
  logic        f1_use_ftb;
  logic [4:0]  f1_chunk_len;
  logic [31:0] f1_next_pc;

  always_comb begin
    f1_to_line_end = 6'd32 - {1'b0, f1_lin_pc[4:0]};
    if (f1_to_line_end > 6'd26)
      f1_raw_bytes = 5'd16;
    else if (f1_to_line_end > 6'd16)
      f1_raw_bytes = f1_to_line_end[4:0] - 5'd11;
    else
      f1_raw_bytes = f1_to_line_end[4:0];

    f1_use_ftb   = bpu_f1_ftb_hit && bpu_f1_pred_taken &&
                   ({1'b0, bpu_f1_pred_end_off} < f1_raw_bytes);
    f1_chunk_len = f1_use_ftb ? ({1'b0, bpu_f1_pred_end_off} + 5'd1) : f1_raw_bytes;
    f1_next_pc   = f1_use_ftb ? bpu_f1_pred_target : (eff_f1_pc + {27'd0, f1_raw_bytes});
  end

  assign bpu_f1_pc  = eff_f1_pc;
  assign dbg_f1_pc  = f1_pc;
  assign dbg_fb_cnt = fb_cnt;

`ifdef SIMULATION
  // The predecode bits of the L1I (made there when a line is written) are checked against these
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
`endif

  function automatic logic [2:0] byte_seg_pfx(input logic [7:0] x);
    case (x)
      8'h26: return SEG_ES;
      8'h2E: return SEG_CS;
      8'h36: return SEG_SS;
      8'h3E: return SEG_DS;
      8'h64: return SEG_FS;
      8'h65: return SEG_GS;
      default: return 3'd7;
    endcase
  endfunction

  // F2: Extract 16 bytes and their predecode bits (prefix / 0F / ModR/M) from the 32-byte L1I line
  fb_entry_t f2_new;
  always_comb begin
    logic [4:0] off, bi;
    off    = l1i_f2_addr[4:0];
    bi     = 5'd0;
    f2_new = '0;
    for (int i = 0; i < 16; i++) begin
      bi = off + 5'(i);
      f2_new.bytes[i]   = l1i_f2_line[{bi, 3'b000} +: 8];
      f2_new.pfx_any[i] = l1i_f2_pd[{2'd0, bi}];
      f2_new.is_0f[i]   = l1i_f2_pd[{2'd1, bi}];
      f2_new.mrm_1b[i]  = l1i_f2_pd[{2'd2, bi}];
    end
    f2_new.len         = f2_meta_len;
    f2_new.pc          = f2_meta_pc;
    f2_new.fetch_pc    = f2_meta_pc;
    f2_new.pred_taken  = f2_meta_pred_taken;
    f2_new.pred_target = f2_meta_pred_target;
    f2_new.hot         = l1i_f2_hot;
  end
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && l1i_f2_valid && l1i_f2_hit)
    for (int i = 0; i < 32; i++) if ({l1i_f2_pd[64 + i], l1i_f2_pd[32 + i], l1i_f2_pd[i]} != {byte_has_modrm_1b(l1i_f2_line[i*8 +: 8]), l1i_f2_line[i*8 +: 8] == 8'h0F, is_pfx_byte(l1i_f2_line[i*8 +: 8])})
      $fatal(1, "fetch: predecode bits of byte %0d of the line at %h do not belong to it", i, l1i_f2_addr);
`endif

  // --------------------------------------------------------------------------
  // 3. D2a -> D2b (`d3_u`/`d3_bpu`) -> Uop Queue (`uq[0:11]`)
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] next_pc;
    logic        pfx_66;
    logic        pfx_67;
    logic        pfx_rep;
    logic        pfx_f2;
    logic [2:0]  seg_ovr;
    logic        is_0f;
    logic [7:0]  op;
    logic        has_modrm;
    logic [7:0]  modrm;
    logic        has_sib;
    logic [7:0]  sib;
    logic [31:0] disp;
    logic [31:0] imm;
    logic        pred_taken;
    logic [31:0] pred_target;
    logic [BR_TAG_BITS-1:0] pred_br_tag;
  } d2_pkt_t;

  typedef struct packed {
    logic        bpu_done;
    logic        valid_pkt;
    logic        br_valid;
    logic        is_hammock;
    logic        false_ftb_trunc;
    logic [4:0]  consumed;
    cm_entry_t   c0;
    cm_entry_t   c1;
    cm_entry_t   c2;
    logic [31:0] trunc_pc;
    logic [31:0] trunc_fpc;
    logic [31:0] br_rel;
    logic        is_cond;
    logic        is_call;
    logic        is_ret;
    logic        is_ind;
  } d2_br_t;

  (* max_fanout = 64 *) d2_pkt_t d2_p0;
  (* max_fanout = 64 *) d2_pkt_t d2_p1;
  d2_br_t  d2_br;
  logic    d2_emit_hi;
  // Hardware D2a 4x-Unrolled REP MOVS/STOS Micro-Loop Engine & Multi-Beat uCode Sequencer
  logic [1:0]  rep_st_q;
  logic        rep_single_q;
  // How often a REP MOVS/STOS runs, by its address: no flush at its end, nor between the 4x part and the rest. 256 places (they were 16: the copy routines of one display driver
  // have some thirty of them with fixed counts, Diablo II predicted 233 of 1,281 right, now 1,119). Distributed RAM without a reset: a wrong count only costs a flush.
  // The entry for an instruction is read while it is in D1 and stands in rp_e_q beside it in D2. Training (or the end of the trust in an entry, after a count that was too small):
  // a clock after the event, reading and writing in one clock through the second port.
  typedef struct packed { logic [15:0] tag; logic [8:0] cnt; logic [1:0] conf; } rp_ent_t;
  (* ram_style = "distributed" *) rp_ent_t rp_mem_d [0:255];
  (* ram_style = "distributed" *) rp_ent_t rp_mem_t [0:255];
`ifdef SIMULATION
  initial for (int i = 0; i < 256; i++) begin rp_mem_d[i] = '0; rp_mem_t[i] = '0; end
`endif
  function automatic logic [7:0] rp_ix(input logic [31:0] a); return a[9:2] ^ a[17:10]; endfunction
  rp_ent_t     rp_e_q;
  logic        rt_v_q, rt_no_q;      // training; the entry has said too little: no trust any more
  logic [7:0]  rt_i_q;
  logic [15:0] rt_tag_q;
  logic [8:0]  rt_cnt_q;
  always_ff @(posedge clk) begin
    rt_v_q   <= (rep_train_v || (redirect_valid && redirect_rep_bypass)) && !rst;
    rt_no_q  <= redirect_valid && redirect_rep_bypass;
    rt_i_q   <= rp_ix((redirect_valid && redirect_rep_bypass) ? redirect_pc : rep_train_pc);
    rt_tag_q <= (redirect_valid && redirect_rep_bypass) ? redirect_pc[21:6] : rep_train_pc[21:6];
    rt_cnt_q <= rep_train_cnt;
  end
  wire rp_ent_t rt_old  = rp_mem_t[rt_i_q];
  wire          rt_same = (rt_old.tag == rt_tag_q);
  rp_ent_t      rt_new;
  logic         rt_we;
  always_comb begin
    rt_new = rt_old;
    rt_we  = rt_v_q;
    if (rt_no_q) begin
      rt_we       = rt_v_q && rt_same;
      rt_new.conf = 2'd0;
    end else if (rt_same) begin
      if (rt_cnt_q == 9'h1FF)          begin rt_new.cnt = 9'h1FF; rt_new.conf = 2'd0; end
      else if (rt_old.cnt == rt_cnt_q) rt_new.conf = (rt_old.conf == 2'd3) ? 2'd3 : rt_old.conf + 2'd1;
      else if (rt_old.conf == 2'd0)    begin rt_new.cnt = rt_cnt_q; rt_new.conf = 2'd1; end
      else                             rt_new.conf = 2'd0;
    end else begin
      rt_we  = rt_v_q && (rt_cnt_q != 9'h1FF);
      rt_new = '{tag: rt_tag_q, cnt: rt_cnt_q, conf: 2'd1};
    end
  end
  always_ff @(posedge clk) if (rt_we) begin rp_mem_d[rt_i_q] <= rt_new; rp_mem_t[rt_i_q] <= rt_new; end

  // The second table: by the address and the last four counts (5 bits each). Tiles and sprites are drawn row by row with one instruction and counts like 16 14 14 12 12 10 10 ...
  // which the first table never learns. ha_q: the counts of the retired instructions; hs_q: these and the predicted ones that are on their way. After a flush hs_q follows ha_q until
  // the next repeated instruction is decoded: by then the older ones have nearly always retired. (If not, or if a prediction was missing: another entry, at worst a flush.)
  (* ram_style = "distributed" *) rp_ent_t rh_mem_d [0:255];
  (* ram_style = "distributed" *) rp_ent_t rh_mem_t [0:255];
`ifdef SIMULATION
  initial for (int i = 0; i < 256; i++) begin rh_mem_d[i] = '0; rh_mem_t[i] = '0; end
`endif
  logic [19:0] ha_q, hs_q;
  logic        hs_ok_q;
  wire  [19:0] hs_now = hs_ok_q ? hs_q : ha_q;
  function automatic logic [7:0]  rh_ix (input logic [31:0] a, input logic [19:0] h); return a[9:2] ^ a[17:10] ^ h[7:0] ^ {h[11:8], h[15:12]} ^ {4'd0, h[19:16]}; endfunction
  function automatic logic [15:0] rh_tag(input logic [31:0] a, input logic [19:0] h); return a[17:2] ^ h[15:0] ^ {h[19:16], 12'd0}; endfunction
  rp_ent_t     rh_e_q;
  logic [15:0] rh_tag_q;             // the tag the entry has to have for the instruction in D2
  logic        ru_v_q;
  logic [7:0]  ru_i_q;
  logic [15:0] ru_tag_q;
  always_ff @(posedge clk) begin
    ru_v_q   <= rep_train_v && !rst;
    ru_i_q   <= rh_ix(rep_train_pc, ha_q);
    ru_tag_q <= rh_tag(rep_train_pc, ha_q);
    if (rst)              ha_q <= 20'd0;
    else if (rep_train_v) ha_q <= {ha_q[14:0], (rep_train_cnt > 9'd31) ? 5'd31 : rep_train_cnt[4:0]};
  end
  wire rp_ent_t ru_old = rh_mem_t[ru_i_q];
  rp_ent_t      ru_new;
  always_comb begin
    ru_new = ru_old;
    if (ru_old.tag == ru_tag_q) begin
      if (ru_old.cnt == rt_cnt_q)   ru_new.conf = (ru_old.conf == 2'd3) ? 2'd3 : ru_old.conf + 2'd1;
      else if (ru_old.conf == 2'd0) begin ru_new.cnt = rt_cnt_q; ru_new.conf = 2'd1; end
      else                          ru_new.conf = 2'd0;
    end else if (ru_old.conf == 2'd3) ru_new.conf = 2'd2;                       // (one that works stays for one more turn)
    else ru_new = '{tag: ru_tag_q, cnt: rt_cnt_q, conf: 2'd1};
  end
  always_ff @(posedge clk) if (ru_v_q) begin rh_mem_d[ru_i_q] <= ru_new; rh_mem_t[ru_i_q] <= ru_new; end
`ifdef REP_TRACE
  always @(posedge clk) begin                  // (measurement: which counts come, what was predicted)
    if (rep_train_v && !rst) $display("REPT %0t %08x %0d", $time, rep_train_pc, rep_train_cnt);
    if (d2_is_rep && !d3_stall && !rep_active_q && !redirect_valid) $display("REPD %0t %08x %0d %0d %0d", $time, d2_p0.pc, eff_rep_pred, eff_rep_rem, rep_rinit_v_q);
  end
`endif
  logic        rep_active_q, rep_pred_en_q, rep_pred_bypass_q;
  logic [8:0]  rep_rem_q;
  logic        rep_rinit_v_q;            // the backend told the exact remaining iteration count
  logic [1:0]  rep_rinit_q;
  logic [2:0]  uc_st_q;
  logic [4:0]  uc_cnt_q;

  // D2b Pipeline Register (completely breaks u_bpu & u_dec0 -> uq[0:15] & uc_b paths!)
  dec_uop_t            d3_u [0:3];
  logic [2:0]          d3_n;
  // Found out beside the decoder: the instruction in slot 0 is not what the decoder makes of it. Its first uop is replaced in D2b, the others never retire.
  typedef enum logic [1:0] {ALT_NO, ALT_INT1, ALT_UD, ALT_GP} alt_t;
  alt_t                d3_alt_q;
  logic                d3_br_valid;
  logic                d3_bpu_tkn;
  logic [31:0]         d3_bpu_tgt;
  logic [BR_TAG_BITS-1:0] d3_bpu_tag;
  logic                d3_from_dec, d3_cache_ok;
  logic [31:0]         d3_start_pc, d3_end_pc;
  logic                d3_br_cond, d3_br_call, d3_br_ret, d3_br_ind;

  localparam int UQ_SIZE = 16; // 16-entry power-of-2 UQ (v6.4: 4-bank LUTRAM uq_b0..b3 -> -3.8K LUTs, -3.9K FFs!)
  localparam int UQ_W    = $bits(dec_uop_t);
  (* ram_style = "distributed" *) logic [UQ_W-1:0] uq_b0 [0:3];
  (* ram_style = "distributed" *) logic [UQ_W-1:0] uq_b1 [0:3];
  (* ram_style = "distributed" *) logic [UQ_W-1:0] uq_b2 [0:3];
  (* ram_style = "distributed" *) logic [UQ_W-1:0] uq_b3 [0:3];
`ifdef SIMULATION
  initial begin
    for (int i = 0; i < 4; i++) begin
      uq_b0[i] = '0; uq_b1[i] = '0; uq_b2[i] = '0; uq_b3[i] = '0;
    end
  end
`endif
  uq_meta_t   uq_meta_b0 [0:3], uq_meta_b1 [0:3], uq_meta_b2 [0:3], uq_meta_b3 [0:3];
  (* max_fanout = 32 *) logic [3:0] uq_head;
  (* max_fanout = 24 *) logic [1:0] uq_ra0_q, uq_ra1_q, uq_ra2_q, uq_ra3_q;
  logic [3:0] uq_tail;
  logic [4:0] uq_cnt;
  wire  [4:0] uq_free = 5'(UQ_SIZE) - uq_cnt;
  assign dbg_uq_cnt = uq_cnt[3:0];

  // D2b -> UQ stall (pure 2-LUT FF compare!)
  wire d3_stall = (d3_n != 3'd0) && ({2'b0, d3_n} > uq_free);

  // D2a End-Chunk & BPU Drive (handles up to 3 chunks spanned by a single packet!)
  logic        d2_bpu_active;
  logic        d2_end_pred, d2_end_at_end, d2_false_ftb_nonbr;
  logic [31:0] d2_end_fpc, d2_end_ptgt;
  logic [3:0]  d2_end_off;
  logic [31:0] d2_br_pc_w, d2_br_next_pc_w, d2_nonbr_next_pc_w;

  always_comb begin
    logic [5:0] c01_rem, c012_rem, pos_in_c;
    d2_bpu_active = !redirect_valid && !d2_br.bpu_done;
    c01_rem       = {1'b0, d2_br.c0.rem} + {1'b0, d2_br.c1.rem};
    c012_rem      = c01_rem + {1'b0, d2_br.c2.rem};
    pos_in_c      = 6'd0;

    if (d2_br.false_ftb_trunc) begin
      d2_end_fpc    = d2_br.trunc_fpc;
      d2_end_pred   = 1'b1;
      d2_end_ptgt   = 32'd0;
      d2_end_off    = 4'd0;
      d2_end_at_end = 1'b0;
    end else if (d2_br.consumed <= d2_br.c0.rem) begin
      pos_in_c      = {2'b0, d2_br.c0.off} + {1'b0, d2_br.consumed};
      d2_end_fpc    = d2_br.c0.fetch_pc;
      d2_end_pred   = d2_br.c0.pred_taken;
      d2_end_ptgt   = d2_br.c0.pred_target;
      d2_end_off    = 4'(pos_in_c - 6'd1);
      d2_end_at_end = (d2_br.consumed == d2_br.c0.rem);
    end else if ({1'b0, d2_br.consumed} <= c01_rem) begin
      pos_in_c      = {2'b0, d2_br.c1.off} + ({1'b0, d2_br.consumed} - {1'b0, d2_br.c0.rem});
      d2_end_fpc    = d2_br.c1.fetch_pc;
      d2_end_pred   = d2_br.c1.pred_taken;
      d2_end_ptgt   = d2_br.c1.pred_target;
      d2_end_off    = 4'(pos_in_c - 6'd1);
      d2_end_at_end = ({1'b0, d2_br.consumed} == c01_rem);
    end else begin
      pos_in_c      = {2'b0, d2_br.c2.off} + ({1'b0, d2_br.consumed} - c01_rem);
      d2_end_fpc    = d2_br.c2.fetch_pc;
      d2_end_pred   = d2_br.c2.pred_taken;
      d2_end_ptgt   = d2_br.c2.pred_target;
      d2_end_off    = 4'(pos_in_c - 6'd1);
      d2_end_at_end = ({1'b0, d2_br.consumed} == c012_rem);
    end

    d2_false_ftb_nonbr = d2_br.valid_pkt && d2_end_pred && d2_end_at_end && !d2_br.br_valid;
    d2_br_pc_w         = d2_p0.pc;
    d2_br_next_pc_w    = d2_p0.next_pc;
    d2_nonbr_next_pc_w = d2_br.false_ftb_trunc ? d2_br.trunc_pc :
                         (d2_p1.valid ? d2_p1.next_pc : d2_p0.next_pc);
  end

  // Shared BPU Decode Port: 0-LUT FF-driven from uc_f2_br_* (zero BRAM DOUT on BPU path!)
  assign bpu_d_br_valid       = uc_f2_valid ? (!redirect_valid && uc_f2_has_br)
                                            : (d2_bpu_active && d2_br.br_valid);
  assign bpu_d_uc_br          = uc_f2_valid && uc_f2_has_br;
  assign bpu_d_snap_req       = uc_f2_valid ? (!redirect_valid && uc_f2_has_br)
                                            : (d2_bpu_active && (d2_br.br_valid || (d2_p0.valid && (d2_p0.pfx_rep || d2_p0.pfx_f2))));
  // The group in D2 has bytes of a line with changing code
  wire   [5:0] d2_rem01       = {1'b0, d2_br.c0.rem} + {1'b0, d2_br.c1.rem};
  logic  d2_pfx_hot_q;
  wire   d2_hot_c             = d2_pfx_hot_q || d2_br.c0.hot || ((d2_br.consumed > d2_br.c0.rem) && d2_br.c1.hot) || (({1'b0, d2_br.consumed} > d2_rem01) && d2_br.c2.hot);
  assign bpu_d_ftb_ok         = uc_f2_valid ? 1'b0 : (d2_br.consumed != 5'd0);
  assign bpu_d_ftb_clear      = uc_f2_valid ? 1'b0 : (d2_bpu_active && (d2_br.false_ftb_trunc || d2_false_ftb_nonbr));
  assign bpu_d_br_pc          = uc_f2_valid ? uc_f2_br_pc          : d2_br_pc_w;
  assign bpu_d_fetch_pc       = uc_f2_valid ? 32'd0                : d2_end_fpc;
  assign bpu_d_br_end_off     = uc_f2_valid ? 4'd0                 : d2_end_off;
  assign bpu_d_is_cond        = uc_f2_valid ? uc_f2_br_is_cond     : d2_br.is_cond;
  assign bpu_d_is_call        = uc_f2_valid ? uc_f2_br_is_call     : d2_br.is_call;
  assign bpu_d_is_ret         = uc_f2_valid ? uc_f2_br_is_ret      : d2_br.is_ret;
  assign bpu_d_is_ind         = uc_f2_valid ? uc_f2_br_is_ind      : d2_br.is_ind;
  wire        d2_br_op32     = fe_cs_d_q ^ d2_p0.pfx_66;
  wire [31:0] d2_direct_tgt  = d2_br_op32 ? (d2_br_next_pc_w + d2_br.br_rel)
                                          : {16'd0, d2_br_next_pc_w[15:0] + d2_br.br_rel[15:0]};
  assign bpu_d_direct_target  = uc_f2_valid ? uc_f2_br_imm         : d2_direct_tgt;
  assign bpu_d_next_pc        = uc_f2_valid ? uc_f2_fall_pc        : d2_br_next_pc_w;
  assign bpu_d_f1_pred_taken  = uc_f2_valid ? uc_f2_pred_tkn       : (d2_end_pred && d2_end_at_end);
  assign bpu_d_f1_pred_target = uc_f2_valid ? uc_f2_pred_tgt       : d2_end_ptgt;

  // The direction of the branch is the last thing the predictor knows. Whatever depends on it is made for both directions and chosen at the very end, by one LUT (by_dir).
  // (bpu_d_ovr_* are 0 without a valid branch, so also with redirect_valid.)
  wire        uc_ovr_tkn_c    = uc_f2_valid && bpu_d_ovr_tkn;
  wire        uc_ovr_not_c    = uc_f2_valid && bpu_d_ovr_not;
  logic       uc_bpu_override;
  (* dont_touch = "true" *) by_dir u_dir_uc (.dir_known(bpu_d_dir_known), .dir_val(bpu_d_dir_val), .dir_cnt(bpu_d_dir_cnt), .if_tkn(uc_ovr_tkn_c), .if_not(uc_ovr_not_c), .y(uc_bpu_override));
  wire [31:0] uc_override_pc  = bpu_d_pred_taken ? bpu_d_pred_target : uc_f2_fall_pc;

  // 1-cycle registered UC prediction update from pure FFs (cuts u_bpu/u_scl1 -> u_uc LUTRAM!)
  assign uc_pred_upd_en  = uc_upd_en_q && !uc_wr_en && !smc_inval && !uc_evict_inval && !smc_hot_inval && !redirect_valid;
  assign uc_pred_upd_idx = uc_upd_idx_q;
  assign uc_pred_upd_tkn = d3_bpu_tkn;
  assign uc_pred_upd_tgt = d3_bpu_tgt;

  logic        d2_redirect;
  wire         d2_false_redir_c = !uc_f2_valid && d2_bpu_active && (d2_br.false_ftb_trunc || d2_false_ftb_nonbr);
  wire         d2_redir_tkn_c   = d2_false_redir_c || (!uc_f2_valid && bpu_d_ovr_tkn);
  wire         d2_redir_not_c   = d2_false_redir_c || (!uc_f2_valid && bpu_d_ovr_not);
  (* dont_touch = "true" *) by_dir u_dir_d2 (.dir_known(bpu_d_dir_known), .dir_val(bpu_d_dir_val), .dir_cnt(bpu_d_dir_cnt), .if_tkn(d2_redir_tkn_c), .if_not(d2_redir_not_c), .y(d2_redirect));

  // Effective BPU metadata for D2a -> D2b latch (ZERO path through u_dec0/u_dec1!)
  wire                   eff_bpu_tkn = d2_br.bpu_done ? d2_p0.pred_taken  : bpu_d_pred_taken;
  wire [31:0]            eff_bpu_tgt = d2_br.bpu_done ? d2_p0.pred_target : bpu_d_pred_target;
  wire [BR_TAG_BITS-1:0] eff_bpu_tag = d2_br.bpu_done ? d2_p0.pred_br_tag : bpu_d_br_tag;

  dec_uop_t   d2_u0 [0:6], d2_u1 [0:6];
  logic [2:0] d2_n0, d2_n1;

  // The MMX operations that both FP pipes can execute are divided so that the pipes get the same number of operations (the choice is cached with the uop).
  // Multiplies, MOVD r32 and stores (FP_PACK) only run in pipe 1: mx_bal_q counts how many more operations pipe 1 has got, plus 1; each of them is made good
  // by one more for pipe 0. (With a mere alternation the queue of pipe 1 was full and that of pipe 0 half empty in all MMX code.)
  logic [2:0] mx_bal_q;
  logic       mx_pipe1_q;      // (mx_bal_q == 0)

  // u_dec0 / u_dec1 run completely independent of u_bpu (pred_* stamped in D2b!)
  x86_uop_dec #(.SIMPLE_ONLY(1'b0)) u_dec0 (
    .valid_in(d2_p0.valid), .pc(d2_p0.pc), .next_pc(d2_p0.next_pc),
    .cs_d_mode(fe_cs_d_q), .ss_b_mode(fe_ss_b_q),
    .pfx_66(d2_p0.pfx_66), .pfx_67(d2_p0.pfx_67),
    .pfx_rep(d2_p0.pfx_rep), .pfx_f2(d2_p0.pfx_f2), .seg_ovr(d2_p0.seg_ovr),
    .is_0f(d2_p0.is_0f),
    .op(d2_p0.op), .has_modrm(d2_p0.has_modrm), .modrm(d2_p0.modrm),
    .has_sib(d2_p0.has_sib), .sib(d2_p0.sib), .disp(d2_p0.disp), .imm(d2_p0.imm),
    .pred_taken(1'b0), .pred_target(d2_p0.next_pc),
    .pred_br_tag('0),
    .df_flag(df_flag), .fpu_trap_nm(fe_fpu_nm_q), .fpu_trap_fwait(fe_fpu_fw_q),
    .vm_mode(fe_vm_q), .tsc_trap(fe_tsc_trap_q), .mx_pipe1(mx_pipe1_q), .u(d2_u0), .u_cnt(d2_n0)
  );

  x86_uop_dec #(.SIMPLE_ONLY(1'b1)) u_dec1 (
    .valid_in(d2_p1.valid), .pc(d2_p1.pc), .next_pc(d2_p1.next_pc),
    .cs_d_mode(1'b1), .ss_b_mode(fe_ss_b_q),
    .pfx_66(d2_p1.pfx_66), .pfx_67(1'b0),
    .pfx_rep(d2_p1.pfx_rep), .pfx_f2(d2_p1.pfx_f2), .seg_ovr(d2_p1.seg_ovr),
    .is_0f(d2_p1.is_0f),
    .op(d2_p1.op), .has_modrm(d2_p1.has_modrm), .modrm(d2_p1.modrm),
    .has_sib(d2_p1.has_sib), .sib(d2_p1.sib), .disp(d2_p1.disp), .imm(d2_p1.imm),
    .pred_taken(1'b0), .pred_target(d2_p1.next_pc),
    .pred_br_tag('0),
    .df_flag(df_flag), .fpu_trap_nm(fe_fpu_nm_q), .fpu_trap_fwait(fe_fpu_fw_q),
    .vm_mode(1'b0), .tsc_trap(1'b0), .mx_pipe1(1'b0), .u(d2_u1), .u_cnt(d2_n1)
  );

  // D2 has no time left behind the decoders: the exceptions below are decided from the bytes, in parallel, and take effect one stage later (d3_alt_q).
  // INT1 (F1): the decoder makes a NOP of it. LOCK: allowed in front of a read-modify-write of memory by ADD OR ADC SBB AND SUB XOR, INC DEC NOT NEG, XCHG XADD CMPXCHG
  // CMPXCHG8B, BTS BTR BTC, else #UD; the decoder does not see it (each of these is atomic anyway).
  // MMX instructions with CR0.EM = 1: #UD (the decoder makes #NM of them); all of 0F 6x, 7x, Dx, Ex and Fx are MMX or undefined.
  // More than 15 bytes: #GP. That takes three prefixes, so two of them were taken out alone (d1_peel) and there is no slot 1; behind the seventh time there are at least two bytes.
  function automatic logic lock_ok(input logic i0f, input logic [7:0] o, input logic [7:0] m);
    logic x;
    if (i0f)
      case (o)
        8'hAB, 8'hB0, 8'hB1, 8'hB3, 8'hBB, 8'hC0, 8'hC1: x = 1'b1;
        8'hBA:   x = m[5] && (m[4:3] != 2'd0);
        8'hC7:   x = (m[5:3] == 3'd1);
        default: x = 1'b0;
      endcase
    else
      case (o)
        8'h00, 8'h01, 8'h08, 8'h09, 8'h10, 8'h11, 8'h18, 8'h19, 8'h20, 8'h21, 8'h28, 8'h29, 8'h30, 8'h31, 8'h86, 8'h87: x = 1'b1;
        8'h80, 8'h81, 8'h82, 8'h83: x = (m[5:3] != 3'd7);
        8'hF6, 8'hF7: x = (m[5:4] == 2'd1);
        8'hFE, 8'hFF: x = (m[5:4] == 2'd0);
        default: x = 1'b0;
      endcase
    return x && (m[7:6] != 2'b11);
  endfunction
  logic       d2_lock_q;
  logic [2:0] d2_pk_q;
  wire        d2_long  = (&d2_pk_q) || ({1'b0, d2_pk_q, 1'b0} + d2_br.consumed > 5'd15);
  wire        d2_int1  = !d2_p0.is_0f && (d2_p0.op == 8'hF1);
  logic       fe_mmx_ud_q;
  always_ff @(posedge clk) fe_mmx_ud_q <= mmx_ud;
  wire        d2_mmx_ud = fe_mmx_ud_q && d2_p0.is_0f && (d2_p0.op[7:4] inside {4'h6, 4'h7, 4'hD, 4'hE, 4'hF});
  wire        d2_ud    = (d2_lock_q && !lock_ok(d2_p0.is_0f, d2_p0.op, d2_p0.modrm)) || d2_mmx_ud;
  wire        d2_alt   = d2_int1 || d2_ud || d2_long;

  dec_uop_t   d2_push_u [0:3];
  logic [2:0] d2_push_n;
  logic       d2_needs_hi;
  logic       d2_stall;

  // D2a Hardware Microcode Sequencer (PUSHA/POPA/ENTER/CMPS/LODS/SCAS/INS/OUTS)
  logic        d2_is_ucode, uc_done;
  dec_uop_t    uc_u [0:3];
  logic [2:0]  uc_n, uc_next_st;
  logic [4:0]  uc_next_cnt;

  ucode_seq u_ucode (
    .valid(d2_p0.valid), .pc(d2_p0.pc), .next_pc(d2_p0.next_pc),
    .cs_d_mode(fe_cs_d_q), .ss_b_mode(fe_ss_b_q), .df_flag(df_flag),
    .rio_blk(sys_mode && !df_flag && !rep_single_q && !tf_q),
    .pfx_66(d2_p0.pfx_66), .pfx_67(d2_p0.pfx_67),
    .pfx_rep(d2_p0.pfx_rep), .pfx_f2(d2_p0.pfx_f2), .seg_ovr(d2_p0.seg_ovr),
    .is_0f(d2_p0.is_0f), .op(d2_p0.op), .imm(d2_p0.imm),
    .st(uc_st_q), .cnt(uc_cnt_q),
    .uc_active(d2_is_ucode), .uc_u(uc_u), .uc_n(uc_n),
    .uc_next_st(uc_next_st), .uc_next_cnt(uc_next_cnt), .uc_done(uc_done)
  );

  wire d2_p0_cs_flt    = sys_mode && d2_p0.valid &&
                         ((d2_p0.pc > cs_limit) || ((d2_p0.next_pc - 32'd1) > cs_limit));
  wire d2_p1_cs_flt    = sys_mode && d2_p1.valid &&
                         ((d2_p1.pc > cs_limit) || ((d2_p1.next_pc - 32'd1) > cs_limit));
  wire d2_is_rep       = !d2_p0_cs_flt && d2_p0.valid && (d2_p0.pfx_rep || d2_p0.pfx_f2) && !d2_p0.is_0f &&
                         (d2_p0.op inside {8'hA4, 8'hA5, 8'hAA, 8'hAB});
  wire rep_is_copy     = (d2_p0.op == 8'hA4 || d2_p0.op == 8'hA5);
  wire rep_op32        = fe_cs_d_q ^ d2_p0.pfx_66;
  wire rep_addr32      = fe_cs_d_q ^ d2_p0.pfx_67;
  wire width_t rep_w   = !d2_p0.op[0] ? W8 : (rep_op32 ? W32 : W16);
  wire width_t rep_aw  = rep_addr32 ? W32 : W16;
  wire [2:0]   rep_sseg= (d2_p0.seg_ovr != 3'd7) ? d2_p0.seg_ovr : SEG_DS;
  wire         rh_hit       = (rh_e_q.tag == rh_tag_q) && rh_e_q.conf[1] && (rh_e_q.cnt != 9'h1FF);
  wire         rp_rd_hit    = rh_hit || ((rp_e_q.tag == d2_p0.pc[21:6]) && rp_e_q.conf[1] && (rp_e_q.cnt != 9'h1FF));
  wire [8:0]   rp_rd_cnt    = rh_hit ? rh_e_q.cnt : rp_e_q.cnt;
  always_ff @(posedge clk) begin
    if (rst || redirect_valid) hs_ok_q <= 1'b0;
    else if (d2_is_rep && !d3_stall && !rep_active_q) begin
      hs_ok_q <= eff_rep_pred && !rep_rinit_v_q;                                // without a prediction a flush will come
      hs_q    <= {hs_now[14:0], (rp_rd_cnt > 9'd31) ? 5'd31 : rp_rd_cnt[4:0]};
    end
  end
  wire         eff_rep_pred = rep_active_q ? rep_pred_en_q : (rep_rinit_v_q || (rp_rd_hit && !rep_pred_bypass_q));
  wire [8:0]   eff_rep_rem  = rep_active_q ? rep_rem_q     : rep_rinit_v_q ? {7'd0, rep_rinit_q} : rp_rd_cnt;
  wire         rep_exit_emit = d2_is_rep && eff_rep_pred && (eff_rep_rem == 9'd0) && (rep_st_q == 2'd0);
  wire         rep_use_4x   = (rep_w == W32) && rep_addr32 && !rep_single_q && !tf_q &&
                              (!eff_rep_pred || (eff_rep_rem >= 9'd4));

  function automatic dec_uop_t mk_rep_base(input uop_op_t op_i, input fu_t fu_i, input logic [31:0] p_i, input logic [31:0] np_i);
    dec_uop_t x;
    x         = '0;
    x.valid   = 1'b1;
    x.op      = op_i;
    x.fu      = fu_i;
    x.width   = W32;
    x.rs1     = REG_NONE;
    x.rs2     = REG_NONE;
    x.rd      = REG_NONE;
    x.pc      = p_i;
    x.next_pc = np_i;
    x.seg_id  = SEG_FLAT;
    x.addr16  = 1'b0;
    return x;
  endfunction

  always_comb begin
    logic [3:0] rem_uops;
    dec_uop_t   ham_u;
    logic [31:0] r_step1, r_step4, r_off1, r_off2, r_off3;
    for (int k = 0; k < 4; k++) d2_push_u[k] = '0;
    rem_uops       = 4'd0;
    d2_needs_hi    = 1'b0;
    ham_u          = '0;
    r_step1        = (rep_w == W8)  ? (df_flag ? -32'd1 : 32'd1) :
                     (rep_w == W16) ? (df_flag ? -32'd2 : 32'd2) :
                                      (df_flag ? -32'd4 : 32'd4);
    r_step4        = df_flag ? -32'd16 : 32'd16;
    r_off1         = df_flag ? -32'd4  : 32'd4;
    r_off2         = df_flag ? -32'd8  : 32'd8;
    r_off3         = df_flag ? -32'd12 : 32'd12;

    if (!d2_p0.valid) begin
      d2_push_n = 3'd0;
    end else if (d2_p0_cs_flt) begin
      d2_push_u[0]             = mk_rep_base(UOP_FAULT, FU_SYS, d2_p0.pc, d2_p0.next_pc);
      d2_push_u[0].imm         = {27'd0, EXC_GP};
      d2_push_u[0].is_last_uop = 1'b1;
      d2_push_n                = 3'd1;
    end else if (d2_is_ucode) begin
      for (int k = 0; k < 4; k++) d2_push_u[k] = uc_u[k];
      d2_push_n = uc_n;
    end else if (d2_is_rep) begin
      // Hardware D2a Micro-Loop Engine: 4x unrolled W32 (1.0c/dword!), 1x W8/W16/tail, & 0-flush exit guard!
      if (rep_exit_emit) begin
        d2_push_u[0] = mk_rep_base(UOP_JCC, FU_BR, d2_p0.pc, d2_p0.next_pc);
        d2_push_u[0].width = rep_aw; d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_ECX;
        d2_push_u[0].cc = 4'd0; d2_push_u[0].imm = d2_p0.next_pc;
        d2_push_u[0].is_branch = 1'b1; d2_push_u[0].pred_taken = 1'b1;
        d2_push_u[0].pred_target = d2_p0.next_pc;
        d2_push_n = 3'd1;
      end else if (rep_use_4x && !rep_is_copy) begin
        // Mode 1: REP STOSD 4x (7 uops / 4 dwords: st 0 -> 1 -> 0)
        if (rep_st_q == 2'd0) begin
          d2_push_u[0] = mk_rep_base(UOP_JCC, FU_BR, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_ECX; d2_push_u[0].cc = 4'd2;
          d2_push_u[0].imm = d2_p0.pc; d2_push_u[0].is_branch = 1'b1; d2_push_u[0].pred_target = d2_p0.pc;

          d2_push_u[1] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[1].has_base = 1'b1; d2_push_u[1].rs1 = REG_EDI; d2_push_u[1].seg_id = SEG_ES; d2_push_u[1].rs2 = REG_EAX; d2_push_u[1].imm = 32'd0;

          d2_push_u[2] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[2].has_base = 1'b1; d2_push_u[2].rs1 = REG_EDI; d2_push_u[2].seg_id = SEG_ES; d2_push_u[2].rs2 = REG_EAX; d2_push_u[2].imm = r_off1;

          d2_push_u[3] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[3].has_base = 1'b1; d2_push_u[3].rs1 = REG_EDI; d2_push_u[3].seg_id = SEG_ES; d2_push_u[3].rs2 = REG_EAX; d2_push_u[3].imm = r_off2;
          d2_push_n = 3'd4;
        end else begin
          d2_push_u[0] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_EDI; d2_push_u[0].seg_id = SEG_ES; d2_push_u[0].rs2 = REG_EAX; d2_push_u[0].imm = r_off3;

          d2_push_u[1] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[1].rs1 = REG_EDI; d2_push_u[1].rd = REG_EDI; d2_push_u[1].use_imm = 1'b1; d2_push_u[1].imm = r_step4;

          d2_push_u[2] = mk_rep_base(UOP_SUB, FU_ALU, d2_p0.pc, d2_p0.pc);
          d2_push_u[2].rs1 = REG_ECX; d2_push_u[2].rd = REG_ECX; d2_push_u[2].use_imm = 1'b1; d2_push_u[2].imm = 32'd4;
          d2_push_u[2].is_last_uop = 1'b1;
          d2_push_n = 3'd3;
        end
      end else if (rep_use_4x && rep_is_copy) begin
        // Mode 2: REP MOVSD 4x (st 0 entry overlap guard -> loop st 1 -> 2 -> 3 -> 1, 12 uops / 4 dwords!)
        if (rep_st_q == 2'd0) begin
          // The guard compares linear addresses, so any pair of segments may use the fast path
          d2_push_u[0] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].has_base = 1'b1; d2_push_u[0].use_imm = 1'b1; d2_push_u[0].rs1 = REG_EDI; d2_push_u[0].seg_id = SEG_ES; d2_push_u[0].rd = REG_T2;

          d2_push_u[1] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[1].has_base = 1'b1; d2_push_u[1].use_imm = 1'b1; d2_push_u[1].rs1 = REG_ESI; d2_push_u[1].seg_id = rep_sseg; d2_push_u[1].rd = REG_T3;

          d2_push_u[2] = mk_rep_base(UOP_SUB, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[2].rs1 = df_flag ? REG_T3 : REG_T2;
          d2_push_u[2].rs2 = df_flag ? REG_T2 : REG_T3;
          d2_push_u[2].rd  = REG_T2;

          d2_push_u[3] = mk_rep_base(UOP_JCC, FU_BR, d2_p0.pc, d2_p0.pc);
          d2_push_u[3].has_base = 1'b1; d2_push_u[3].rs1 = REG_T2; d2_push_u[3].cc = 4'd3;
          d2_push_u[3].imm = d2_p0.pc; d2_push_u[3].is_branch = 1'b1; d2_push_u[3].pred_target = d2_p0.pc;
          d2_push_u[3].is_last_uop = 1'b1;
          d2_push_n = 3'd4;
        end else if (rep_st_q == 2'd1) begin
          d2_push_u[0] = mk_rep_base(UOP_JCC, FU_BR, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_ECX; d2_push_u[0].cc = 4'd2;
          d2_push_u[0].imm = d2_p0.pc; d2_push_u[0].is_branch = 1'b1; d2_push_u[0].pred_target = d2_p0.pc;

          d2_push_u[1] = mk_rep_base(UOP_LD, FU_LD, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[1].has_base = 1'b1; d2_push_u[1].rs1 = REG_ESI; d2_push_u[1].seg_id = rep_sseg; d2_push_u[1].rd = REG_T0; d2_push_u[1].imm = 32'd0;

          d2_push_u[2] = mk_rep_base(UOP_LD, FU_LD, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[2].has_base = 1'b1; d2_push_u[2].rs1 = REG_ESI; d2_push_u[2].seg_id = rep_sseg; d2_push_u[2].rd = REG_T1; d2_push_u[2].imm = r_off1;

          d2_push_u[3] = mk_rep_base(UOP_LD, FU_LD, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[3].has_base = 1'b1; d2_push_u[3].rs1 = REG_ESI; d2_push_u[3].seg_id = rep_sseg; d2_push_u[3].rd = REG_T2; d2_push_u[3].imm = r_off2;
          d2_push_n = 3'd4;
        end else if (rep_st_q == 2'd2) begin
          d2_push_u[0] = mk_rep_base(UOP_LD, FU_LD, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_ESI; d2_push_u[0].seg_id = rep_sseg; d2_push_u[0].rd = REG_T3; d2_push_u[0].imm = r_off3;

          d2_push_u[1] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[1].has_base = 1'b1; d2_push_u[1].rs1 = REG_EDI; d2_push_u[1].seg_id = SEG_ES; d2_push_u[1].rs2 = REG_T0; d2_push_u[1].imm = 32'd0;

          d2_push_u[2] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[2].has_base = 1'b1; d2_push_u[2].rs1 = REG_EDI; d2_push_u[2].seg_id = SEG_ES; d2_push_u[2].rs2 = REG_T1; d2_push_u[2].imm = r_off1;

          d2_push_u[3] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[3].has_base = 1'b1; d2_push_u[3].rs1 = REG_EDI; d2_push_u[3].seg_id = SEG_ES; d2_push_u[3].rs2 = REG_T2; d2_push_u[3].imm = r_off2;
          d2_push_n = 3'd4;
        end else begin
          d2_push_u[0] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_EDI; d2_push_u[0].seg_id = SEG_ES; d2_push_u[0].rs2 = REG_T3; d2_push_u[0].imm = r_off3;

          d2_push_u[1] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[1].rs1 = REG_ESI; d2_push_u[1].rd = REG_ESI; d2_push_u[1].use_imm = 1'b1; d2_push_u[1].imm = r_step4;

          d2_push_u[2] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[2].rs1 = REG_EDI; d2_push_u[2].rd = REG_EDI; d2_push_u[2].use_imm = 1'b1; d2_push_u[2].imm = r_step4;

          d2_push_u[3] = mk_rep_base(UOP_SUB, FU_ALU, d2_p0.pc, d2_p0.pc);
          d2_push_u[3].rs1 = REG_ECX; d2_push_u[3].rd = REG_ECX; d2_push_u[3].use_imm = 1'b1; d2_push_u[3].imm = 32'd4;
          d2_push_u[3].is_last_uop = 1'b1;
          d2_push_n = 3'd4;
        end
      end else if (!rep_is_copy) begin
        // Mode 3: REP STOS 1x (W8/W16, 16-bit, segmented, or W32 tail: 4 uops / iter, 0 L1I fetches!)
        d2_push_u[0] = mk_rep_base(UOP_JCC, FU_BR, d2_p0.pc, d2_p0.next_pc);
        d2_push_u[0].width = rep_aw; d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_ECX; d2_push_u[0].cc = 4'd0;
        d2_push_u[0].imm = d2_p0.next_pc; d2_push_u[0].is_branch = 1'b1; d2_push_u[0].pred_target = d2_p0.next_pc;

        d2_push_u[1] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
        d2_push_u[1].width = rep_w; d2_push_u[1].has_base = 1'b1; d2_push_u[1].rs1 = REG_EDI; d2_push_u[1].rs2 = REG_EAX;
        d2_push_u[1].seg_id = SEG_ES; d2_push_u[1].addr16 = !rep_addr32;

        d2_push_u[2] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
        d2_push_u[2].width = rep_aw; d2_push_u[2].rs1 = REG_EDI; d2_push_u[2].rd = REG_EDI; d2_push_u[2].use_imm = 1'b1; d2_push_u[2].imm = r_step1;

        d2_push_u[3] = mk_rep_base(UOP_SUB, FU_ALU, d2_p0.pc, d2_p0.pc);
        d2_push_u[3].width = rep_aw; d2_push_u[3].rs1 = REG_ECX; d2_push_u[3].rd = REG_ECX; d2_push_u[3].use_imm = 1'b1; d2_push_u[3].imm = 32'd1;
        d2_push_u[3].is_last_uop = 1'b1;
        d2_push_n = 3'd4;
      end else begin
        // Mode 4: REP MOVS 1x (W8/W16, 16-bit, segmented, overlapping W32, or W32 tail: 6 uops / iter)
        if (rep_st_q == 2'd0) begin
          d2_push_u[0] = mk_rep_base(UOP_JCC, FU_BR, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].width = rep_aw; d2_push_u[0].has_base = 1'b1; d2_push_u[0].rs1 = REG_ECX; d2_push_u[0].cc = 4'd0;
          d2_push_u[0].imm = d2_p0.next_pc; d2_push_u[0].is_branch = 1'b1; d2_push_u[0].pred_target = d2_p0.next_pc;

          d2_push_u[1] = mk_rep_base(UOP_LD, FU_LD, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[1].width = rep_w; d2_push_u[1].has_base = 1'b1; d2_push_u[1].rs1 = REG_ESI; d2_push_u[1].rd = REG_T0;
          d2_push_u[1].seg_id = rep_sseg; d2_push_u[1].addr16 = !rep_addr32;

          d2_push_u[2] = mk_rep_base(UOP_ST, FU_ST, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[2].width = rep_w; d2_push_u[2].has_base = 1'b1; d2_push_u[2].rs1 = REG_EDI; d2_push_u[2].rs2 = REG_T0;
          d2_push_u[2].seg_id = SEG_ES; d2_push_u[2].addr16 = !rep_addr32;

          d2_push_u[3] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[3].width = rep_aw; d2_push_u[3].rs1 = REG_ESI; d2_push_u[3].rd = REG_ESI; d2_push_u[3].use_imm = 1'b1; d2_push_u[3].imm = r_step1;
          d2_push_n = 3'd4;
        end else begin
          d2_push_u[0] = mk_rep_base(UOP_ADD, FU_ALU, d2_p0.pc, d2_p0.next_pc);
          d2_push_u[0].width = rep_aw; d2_push_u[0].rs1 = REG_EDI; d2_push_u[0].rd = REG_EDI; d2_push_u[0].use_imm = 1'b1; d2_push_u[0].imm = r_step1;

          d2_push_u[1] = mk_rep_base(UOP_SUB, FU_ALU, d2_p0.pc, d2_p0.pc);
          d2_push_u[1].width = rep_aw; d2_push_u[1].rs1 = REG_ECX; d2_push_u[1].rd = REG_ECX; d2_push_u[1].use_imm = 1'b1; d2_push_u[1].imm = 32'd1;
          d2_push_u[1].is_last_uop = 1'b1;
          d2_push_n = 3'd2;
        end
      end
    end else begin
      if (d2_p1.valid && d2_p1_cs_flt) begin
        // Slot 0 ok, Slot 1 crosses CS limit -> emit Slot 0 uops + #GP(0) at d2_p1.pc!
        rem_uops     = {1'b0, d2_n0} + 4'd1;
        d2_push_u[0] = d2_u0[0];
        d2_push_u[1] = (d2_n0 == 3'd1) ? mk_rep_base(UOP_FAULT, FU_SYS, d2_p1.pc, d2_p1.next_pc) : d2_u0[1];
        if (d2_n0 == 3'd1) begin
          d2_push_u[1].imm = {27'd0, EXC_GP}; d2_push_u[1].is_last_uop = 1'b1;
        end else begin
          d2_push_u[2] = mk_rep_base(UOP_FAULT, FU_SYS, d2_p1.pc, d2_p1.next_pc);
          d2_push_u[2].imm = {27'd0, EXC_GP}; d2_push_u[2].is_last_uop = 1'b1;
        end
      end else if (d2_p1.valid && d2_br.is_hammock) begin
        // Dynamic 1-Insn Hammock If-Conversion: Jcc +len; 1-uop reg-ALU -> 1 predicated ALU uop!
        ham_u             = d2_u1[0];
        ham_u.is_pred     = 1'b1;
        ham_u.cc          = d2_u0[0].cc ^ 4'd1;
        ham_u.pc          = d2_p0.pc;
        ham_u.next_pc     = d2_p1.next_pc;
        ham_u.is_last_uop = 1'b1;
        if ((ham_u.rd != REG_NONE) && (ham_u.rs1 == REG_NONE)) begin
          ham_u.rs1     = ham_u.rd;
          ham_u.rs1_hi8 = ham_u.rd_hi8;
        end
        ham_u.reads_flags = ham_u.reads_flags || ham_u.writes_flags || (ham_u.cc[3:1] != 3'd1);
        ham_u.reads_cf    = ham_u.reads_cf    || ham_u.writes_cf    ||
                            (ham_u.cc[3:1] == 3'd1) || (ham_u.cc[3:1] == 3'd3);
        d2_push_u[0]      = ham_u;
        rem_uops          = 4'd1;
      end else if (d2_p1.valid) begin
        // Branches are deferred out of Slot 1 -> cross-cycle CMP+Jcc macro-fusion happens in D2b uc_b_can_fuse!
        rem_uops     = {1'b0, d2_n0} + {1'b0, d2_n1};
        d2_push_u[0] = d2_u0[0];
        d2_push_u[1] = (d2_n0 == 3'd1) ? d2_u1[0] : d2_u0[1];
        d2_push_u[2] = (d2_n0 == 3'd1) ? d2_u1[1] : d2_u1[0];
        d2_push_u[3] = d2_u1[1];
      end else if (!d2_emit_hi) begin
        rem_uops     = {1'b0, d2_n0};
        d2_push_u[0] = d2_u0[0];
        d2_push_u[1] = d2_u0[1];
        d2_push_u[2] = d2_u0[2];
        d2_push_u[3] = d2_u0[3];
        d2_needs_hi  = (d2_n0 > 3'd4);
      end else begin
        rem_uops     = ({1'b0, d2_n0} > 4'd4) ? ({1'b0, d2_n0} - 4'd4) : 4'd0;
        d2_push_u[0] = d2_u0[4];
        d2_push_u[1] = d2_u0[5];
        d2_push_u[2] = d2_u0[6];
        d2_push_u[3] = '0;
      end
      d2_push_n = (rem_uops > 4'd4) ? 3'd4 : rem_uops[2:0];
    end
    d2_stall = d3_stall || d2_needs_hi || (d2_is_rep && !rep_exit_emit) || (!d2_p0_cs_flt && d2_is_ucode && !uc_done);
  end

  // D2b: Stamp registered BPU prediction + Intra-bundle backward Dead-Flag Elimination
  //      (Moved DFE from D2a -> pure-FF D2b: cuts ~8 LUT levels / ~1.5 ns off u_fe critical path!)
  dec_uop_t d3_push_u [0:3];
  always_comb begin
    logic dfe_spazo_dead, dfe_cf_dead, dfe_bar, dfe_krf, dfe_krc;
    dfe_spazo_dead = 1'b0;
    dfe_cf_dead    = 1'b0;
    dfe_bar        = 1'b0;
    dfe_krf        = 1'b0;
    dfe_krc        = 1'b0;
    for (int k = 0; k < 4; k++) begin
      d3_push_u[k] = d3_u[k];
      if (d3_u[k].is_branch) begin
        d3_push_u[k].pred_br_tag = d3_bpu_tag;
        if (d3_u[k].is_last_uop && d3_br_valid) begin
          d3_push_u[k].pred_taken  = d3_bpu_tkn;
          d3_push_u[k].pred_target = d3_bpu_tgt;
        end
      end
    end
    if (d3_alt_q != ALT_NO) begin
      d3_push_u[0]             = mk_rep_base((d3_alt_q == ALT_INT1) ? UOP_SYS_OP : UOP_FAULT, FU_SYS, d3_u[0].pc, d3_u[0].next_pc);
      d3_push_u[0].imm         = (d3_alt_q == ALT_INT1) ? {16'd1, 3'b101, 7'd0, SYS_INT_SW} : {27'd0, (d3_alt_q == ALT_GP) ? EXC_GP : EXC_UD};         // vector 1; bit 15: as INT3, no look at the IOPL
      d3_push_u[0].is_last_uop = 1'b1;
    end
    // Gate DFE off in sys_mode so #PF/#GP/#SS/#DE and external IRQ frames ALWAYS capture precise EFLAGS!
    if (d3_from_dec && !sys_mode) begin
      for (int k = 3; k >= 0; k--) begin
        if (3'(k) < d3_n) begin
          dfe_bar = d3_push_u[k].is_branch || (d3_push_u[k].fu == FU_SYS);
          if (!dfe_bar) begin
            if (dfe_spazo_dead && d3_push_u[k].writes_flags) d3_push_u[k].writes_flags = 1'b0;
            if (dfe_cf_dead    && d3_push_u[k].writes_cf)    d3_push_u[k].writes_cf    = 1'b0;
            dfe_krf = !d3_push_u[k].is_pred &&
                      (d3_push_u[k].op inside {UOP_SHL, UOP_SHR, UOP_SAR, UOP_ROL, UOP_ROR,
                                               UOP_IMUL, UOP_MUL_LO, UOP_SAHF});
            dfe_krc = !d3_push_u[k].is_pred &&
                      (d3_push_u[k].op inside {UOP_SHL, UOP_SHR, UOP_SAR, UOP_ROL, UOP_ROR});
            if (dfe_krf && !d3_push_u[k].writes_flags) d3_push_u[k].reads_flags = 1'b0;
            if (dfe_krc && !d3_push_u[k].writes_cf)    d3_push_u[k].reads_cf    = 1'b0;
          end else begin
            dfe_spazo_dead = 1'b0;
            dfe_cf_dead    = 1'b0;
          end
          if (d3_push_u[k].fu == FU_SYS) begin
            dfe_spazo_dead = 1'b0;
            dfe_cf_dead    = 1'b0;
          end else begin
            if (d3_push_u[k].reads_flags)       dfe_spazo_dead = 1'b0;
            else if (d3_push_u[k].writes_flags) dfe_spazo_dead = 1'b1;
            if (d3_push_u[k].reads_cf)          dfe_cf_dead    = 1'b0;
            else if (d3_push_u[k].writes_cf)    dfe_cf_dead    = 1'b1;
          end
        end
      end
    end
  end

  // --------------------------------------------------------------------------
  // 4. D1 Stage: Direct FF Read from Pre-Aligned `ibuf_b[0:31]` (0-LUT align!)
  // --------------------------------------------------------------------------
  logic [3:0]  s0_len, s0_ad_nc, s0_ai_nc;
  logic [2:0]  s0_dl_nc, s0_il_nc, s0_pseg;
  logic        s0_p66, s0_p67, s0_prep, s0_pf2, s0_0f, s0_hmrm, s0_hsib;
  logic        s0_br, s0_brc, s0_brcall, s0_brret, s0_brind, s0_multi, s0_ser;
  logic [1:0]  s0_plen;
  logic [7:0]  s0_op, s0_mrm, s0_sib;
  logic [31:0] s0_disp, s0_imm, s0_brel;

  x86_len_dec #(.LIGHT_ONLY(1'b0), .ADDR16_EN(1'b1)) u_len0 (
    .b(ibuf_b[12:0]),
    .cs_d_mode(fe_cs_d_q),
    .acc_pfx_66(d1_pfx_acc_q.has_66), .acc_pfx_67(d1_pfx_acc_q.has_67),
    .acc_pfx_f3(d1_pfx_acc_q.has_f3), .acc_pfx_f2(d1_pfx_acc_q.has_f2),
    .acc_pfx_seg(d1_pfx_acc_q.seg),
    .in_pfx_any(ibuf_pa[1:0]), .in_pfx_66(ib_p66[1:0]), .in_pfx_67(ib_p67[1:0]),
    .in_pfx_f3(ib_pf3[1:0]), .in_pfx_f2(ib_pf2[1:0]), .in_pfx_seg(ib_pseg[1:0]),
    .in_is_0f(ibuf_0f[2:0]), .in_mrm_1b(ibuf_mrm[2:0]),
    .len(s0_len), .pfx_66(s0_p66), .pfx_67(s0_p67), .pfx_rep(s0_prep), .pfx_f2(s0_pf2),
    .pfx_seg(s0_pseg), .pfx_len(s0_plen),
    .is_0f(s0_0f), .op(s0_op), .has_modrm(s0_hmrm), .modrm(s0_mrm),
    .has_sib(s0_hsib), .sib(s0_sib),
    .abs_disp_off(s0_ad_nc), .disp_len_out(s0_dl_nc),
    .abs_imm_off(s0_ai_nc),  .imm_len_out(s0_il_nc),
    .disp(s0_disp), .imm(s0_imm),
    .is_branch(s0_br), .br_is_cond(s0_brc), .br_is_call(s0_brcall),
    .br_is_ret(s0_brret), .br_is_ind(s0_brind), .br_rel(s0_brel),
    .is_multi_uop(s0_multi), .is_serial(s0_ser)
  );

  // 4 lightweight speculative Slot 1 predecoders (32-bit only: ADDR16_EN=0 -> 0 LUTs added to gen_len1!)
  logic [3:0]  s1_len_a [1:4], s1_ado_a [1:4], s1_aio_a [1:4];
  logic [2:0]  s1_dlen_a [1:4], s1_ilen_a [1:4], s1_pseg_a [1:4];
  logic        s1_p66_a [1:4], s1_p67_a [1:4], s1_prep_a [1:4], s1_pf2_a [1:4];
  logic        s1_0f_a [1:4], s1_hmrm_a [1:4], s1_hsib_a [1:4];
  logic        s1_br_a [1:4], s1_brc_a [1:4], s1_brcall_a [1:4], s1_brret_a [1:4], s1_brind_a [1:4];
  logic        s1_multi_a [1:4], s1_ser_a [1:4];
  logic [1:0]  s1_plen_a [1:4];
  logic [7:0]  s1_op_a [1:4], s1_mrm_a [1:4], s1_sib_a [1:4];
  logic [31:0] s1_d_nc [1:4], s1_i_nc [1:4], s1_r_nc [1:4];
  logic [4:1]  s1_pair_ok;
  logic [4:0]  s1_tot_a [1:4], s1_eff_a [1:4];
  logic [3:0]  s1_dpos_a [1:4], s1_ipos_a [1:4];

  genvar g;
  generate
    for (g = 1; g <= 4; g = g + 1) begin : gen_len1
      wire [12:0][7:0] b_slice = {56'd0, ibuf_b[g+5 : g]};
      x86_len_dec #(.LIGHT_ONLY(1'b1), .ADDR16_EN(1'b0)) u_len1 (
        .b(b_slice),
        .cs_d_mode(1'b1),
        .acc_pfx_66(1'b0), .acc_pfx_67(1'b0), .acc_pfx_f3(1'b0), .acc_pfx_f2(1'b0), .acc_pfx_seg(3'd7),
        .in_pfx_any(ibuf_pa[g+1 : g]), .in_pfx_66(ib_p66[g+1 : g]), .in_pfx_67(ib_p67[g+1 : g]),
        .in_pfx_f3(ib_pf3[g+1 : g]), .in_pfx_f2(ib_pf2[g+1 : g]), .in_pfx_seg(ib_pseg[g+1 : g]),
        .in_is_0f(ibuf_0f[g+2 : g]), .in_mrm_1b(ibuf_mrm[g+2 : g]),
        .len(s1_len_a[g]), .pfx_66(s1_p66_a[g]), .pfx_67(s1_p67_a[g]), .pfx_rep(s1_prep_a[g]),
        .pfx_f2(s1_pf2_a[g]), .pfx_seg(s1_pseg_a[g]), .pfx_len(s1_plen_a[g]),
        .is_0f(s1_0f_a[g]), .op(s1_op_a[g]), .has_modrm(s1_hmrm_a[g]), .modrm(s1_mrm_a[g]),
        .has_sib(s1_hsib_a[g]), .sib(s1_sib_a[g]),
        .abs_disp_off(s1_ado_a[g]), .disp_len_out(s1_dlen_a[g]),
        .abs_imm_off(s1_aio_a[g]),  .imm_len_out(s1_ilen_a[g]),
        .disp(s1_d_nc[g]), .imm(s1_i_nc[g]),
        .is_branch(s1_br_a[g]), .br_is_cond(s1_brc_a[g]), .br_is_call(s1_brcall_a[g]),
        .br_is_ret(s1_brret_a[g]), .br_is_ind(s1_brind_a[g]), .br_rel(s1_r_nc[g]),
        .is_multi_uop(s1_multi_a[g]), .is_serial(s1_ser_a[g])
      );
      assign s1_tot_a[g]   = 5'(g) + {1'b0, s1_len_a[g]};
      // Pre-add constant g in parallel with s0_len (when pair_ok, tot<=15 so dpos/ipos<=14 -> 4-bit!)
      assign s1_dpos_a[g]  = 4'(g) + s1_ado_a[g];
      assign s1_ipos_a[g]  = 4'(g) + s1_aio_a[g];
      // Disable Slot 1 pairing on 16-bit CS, 0x67 addr16, 3+ prefixes, or branches (zero extra LUTs!)
      wire   s1_only0      = ib_only0[g] || (ibuf_pa[g] && (ib_only0[g+1] || (ibuf_pa[g+1] && ib_only0[g+2])));
      assign s1_pair_ok[g] = fe_cs_d_q && !d1_pfx_acc_q.active && !s1_only0 &&
                             !(ibuf_pa[g] && ibuf_pa[g+1] && ibuf_pa[g+2]) &&
                             !s1_ser_a[g] && !s1_br_a[g] && (s1_tot_a[g] <= 5'd15) &&
                             (ibuf_cnt >= {1'b0, s1_tot_a[g]});
      assign s1_eff_a[g]   = s1_pair_ok[g] ? s1_tot_a[g] : 5'(g);
    end
  endgenerate

  // Mux selected Slot 1 fields + 0-adder 16:1 disp/imm extractor directly from FF ibuf_b!
  logic [3:0]  s1_dpos, s1_ipos;
  logic [2:0]  s1_dlen, s1_ilen, s1_pseg;
  logic        s1_p66, s1_prep, s1_pf2, s1_0f, s1_hmrm, s1_hsib, s1_br, s1_brc, s1_brcall, s1_brret, s1_brind;
  logic        s1_ok_sel;
  logic [4:0]  s1_tot_sel, s1_eff_sel;
  logic [7:0]  s1_op, s1_mrm, s1_sib;
  logic [31:0] s1_disp, s1_imm;

  // Shifted 16-byte views of ibuf_b[0..18] -> pure 4-bit F7/F8 mux, ZERO +1/+2/+3 adders!
  wire [15:0][7:0] ib_v0 = ibuf_b[15:0];
  wire [15:0][7:0] ib_v1 = ibuf_b[16:1];
  wire [15:0][7:0] ib_v2 = ibuf_b[17:2];
  wire [15:0][7:0] ib_v3 = ibuf_b[18:3];

  always_comb begin
    logic [7:0] d_b0, i_b0;
    s1_dpos = 4'd0; s1_ipos = 4'd0; s1_dlen = 3'd0; s1_ilen = 3'd0; s1_pseg = 3'd7;
    s1_p66 = 1'b0; s1_prep = 1'b0; s1_pf2 = 1'b0; s1_0f = 1'b0;
    s1_hmrm = 1'b0; s1_hsib = 1'b0; s1_br = 1'b0; s1_brc = 1'b0;
    s1_brcall = 1'b0; s1_brret = 1'b0; s1_brind = 1'b0;
    s1_ok_sel = 1'b0; s1_tot_sel = {1'b0, s0_len}; s1_eff_sel = {1'b0, s0_len};
    s1_op = 8'h90; s1_mrm = 8'd0; s1_sib = 8'd0;

    case (s0_len)
      4'd1: begin s1_ok_sel=s1_pair_ok[1]; s1_tot_sel=s1_tot_a[1]; s1_eff_sel=s1_eff_a[1]; s1_dpos=s1_dpos_a[1]; s1_ipos=s1_ipos_a[1]; s1_dlen=s1_dlen_a[1]; s1_ilen=s1_ilen_a[1]; s1_p66=s1_p66_a[1]; s1_prep=s1_prep_a[1]; s1_pf2=s1_pf2_a[1]; s1_pseg=s1_pseg_a[1]; s1_0f=s1_0f_a[1]; s1_hmrm=s1_hmrm_a[1]; s1_hsib=s1_hsib_a[1]; s1_br=s1_br_a[1]; s1_brc=s1_brc_a[1]; s1_brcall=s1_brcall_a[1]; s1_brret=s1_brret_a[1]; s1_brind=s1_brind_a[1]; s1_op=s1_op_a[1]; s1_mrm=s1_mrm_a[1]; s1_sib=s1_sib_a[1]; end
      4'd2: begin s1_ok_sel=s1_pair_ok[2]; s1_tot_sel=s1_tot_a[2]; s1_eff_sel=s1_eff_a[2]; s1_dpos=s1_dpos_a[2]; s1_ipos=s1_ipos_a[2]; s1_dlen=s1_dlen_a[2]; s1_ilen=s1_ilen_a[2]; s1_p66=s1_p66_a[2]; s1_prep=s1_prep_a[2]; s1_pf2=s1_pf2_a[2]; s1_pseg=s1_pseg_a[2]; s1_0f=s1_0f_a[2]; s1_hmrm=s1_hmrm_a[2]; s1_hsib=s1_hsib_a[2]; s1_br=s1_br_a[2]; s1_brc=s1_brc_a[2]; s1_brcall=s1_brcall_a[2]; s1_brret=s1_brret_a[2]; s1_brind=s1_brind_a[2]; s1_op=s1_op_a[2]; s1_mrm=s1_mrm_a[2]; s1_sib=s1_sib_a[2]; end
      4'd3: begin s1_ok_sel=s1_pair_ok[3]; s1_tot_sel=s1_tot_a[3]; s1_eff_sel=s1_eff_a[3]; s1_dpos=s1_dpos_a[3]; s1_ipos=s1_ipos_a[3]; s1_dlen=s1_dlen_a[3]; s1_ilen=s1_ilen_a[3]; s1_p66=s1_p66_a[3]; s1_prep=s1_prep_a[3]; s1_pf2=s1_pf2_a[3]; s1_pseg=s1_pseg_a[3]; s1_0f=s1_0f_a[3]; s1_hmrm=s1_hmrm_a[3]; s1_hsib=s1_hsib_a[3]; s1_br=s1_br_a[3]; s1_brc=s1_brc_a[3]; s1_brcall=s1_brcall_a[3]; s1_brret=s1_brret_a[3]; s1_brind=s1_brind_a[3]; s1_op=s1_op_a[3]; s1_mrm=s1_mrm_a[3]; s1_sib=s1_sib_a[3]; end
      4'd4: begin s1_ok_sel=s1_pair_ok[4]; s1_tot_sel=s1_tot_a[4]; s1_eff_sel=s1_eff_a[4]; s1_dpos=s1_dpos_a[4]; s1_ipos=s1_ipos_a[4]; s1_dlen=s1_dlen_a[4]; s1_ilen=s1_ilen_a[4]; s1_p66=s1_p66_a[4]; s1_prep=s1_prep_a[4]; s1_pf2=s1_pf2_a[4]; s1_pseg=s1_pseg_a[4]; s1_0f=s1_0f_a[4]; s1_hmrm=s1_hmrm_a[4]; s1_hsib=s1_hsib_a[4]; s1_br=s1_br_a[4]; s1_brc=s1_brc_a[4]; s1_brcall=s1_brcall_a[4]; s1_brret=s1_brret_a[4]; s1_brind=s1_brind_a[4]; s1_op=s1_op_a[4]; s1_mrm=s1_mrm_a[4]; s1_sib=s1_sib_a[4]; end
      default: ;
    endcase

    d_b0    = ib_v0[s1_dpos];
    i_b0    = ib_v0[s1_ipos];
    s1_disp = 32'd0;
    if (s1_dlen == 3'd1)
      s1_disp = {{24{d_b0[7]}}, d_b0};
    else if (s1_dlen == 3'd4)
      s1_disp = {ib_v3[s1_dpos], ib_v2[s1_dpos], ib_v1[s1_dpos], d_b0};

    s1_imm = 32'd0;
    if (s1_ilen == 3'd1) begin
      if (!s1_0f && (s1_op == 8'h83 || s1_op == 8'h6A || s1_op == 8'h6B ||
                     s1_op[7:4] == 4'h7 || s1_op == 8'hEB || (s1_op[7:2] == 6'b1110_00)))
        s1_imm = {{24{i_b0[7]}}, i_b0};
      else
        s1_imm = {24'd0, i_b0};
    end else if (s1_ilen == 3'd2) begin
      s1_imm = {16'd0, ib_v1[s1_ipos], i_b0};
    end else if (s1_ilen == 3'd4) begin
      s1_imm = {ib_v3[s1_ipos], ib_v2[s1_ipos], ib_v1[s1_ipos], i_b0};
    end
  end

  // Dynamic 1-Instruction Hammock Pre-Check (pure FF ibuf_b[0..1] + gen_len1[2] — 0 path on s0_len!)
  function automatic logic is_hammock_op(input logic i0f, input logic [7:0] op_b, input logic [7:0] mrm_b);
    logic m11;
    logic [2:0] rf;
    m11 = (mrm_b[7:6] == 2'b11);
    rf  = mrm_b[5:3];
    if (i0f) begin
      return m11 && (op_b inside {8'hB6, 8'hB7, 8'hBE, 8'hBF});
    end else begin
      casez (op_b)
        8'b00??_?0??: return m11;
        8'b00??_?10?: return 1'b1;
        8'b0100_????: return 1'b1;
        8'h80, 8'h81, 8'h82, 8'h83, 8'h84, 8'h85,
        8'h88, 8'h89, 8'h8A, 8'h8B,
        8'hC0, 8'hC1,
        8'hD0, 8'hD1, 8'hD2, 8'hD3: return m11;
        8'hC6, 8'hC7: return m11 && (rf == 3'd0);
        8'hA8, 8'hA9: return 1'b1;
        8'b1011_????: return 1'b1;
        8'hF6, 8'hF7: return m11 && (rf <= 3'd3);
        default:      return 1'b0;
      endcase
    end
  endfunction

  wire        cs_full_4g         = !sys_mode || (&cs_limit);
  wire        s0_is_jcc2         = fe_cs_d_q && cs_full_4g && !d1_pfx_acc_q.active && !ibuf_pa[0] && (ibuf_b[0][7:4] == 4'h7);
  wire        s1_ham_ok2         = s1_pair_ok[2] && !s1_br_a[2] && !s1_multi_a[2] && !s1_prep_a[2] &&
                                   !(s1_0f_a[2] && s1_p66_a[2]) &&
                                   is_hammock_op(s1_0f_a[2], s1_op_a[2], s1_mrm_a[2]) &&
                                   (ibuf_b[1][7:4] == 4'd0) && (ibuf_b[1][3:0] == s1_len_a[2]);

  // 1-cycle D1 prefix peel for >=3 prefix bytes (1-LUT6 pure FF check -> 0 ps on Wall 2!)
  wire        d1_peel            = (ibuf_cnt >= 6'd3) && ibuf_pa[0] && ibuf_pa[1] && ibuf_pa[2];
  // Ultra-lean D1 Issue Decision (pure FF ibuf_cnt!)
  wire        d1_v0              = !d1_peel && (ibuf_cnt >= {2'b0, s0_len});
  wire        d1_hammock         = d1_v0 && s0_is_jcc2 && s1_ham_ok2 && !tf_q;
  wire        d1_v1              = (d1_v0 && fe_cs_d_q && !d1_pfx_acc_q.active && !s0_p67 && !s0_ser && !s0_br && s1_ok_sel) || d1_hammock;
  wire [4:0]  d1_consumed        = !d1_v0 ? 5'd0 :
                                   d1_hammock ? s1_tot_a[2] :
                                   (fe_cs_d_q && !d1_pfx_acc_q.active && !s0_p67 && !s0_ser && !s0_br) ? s1_eff_sel : {1'b0, s0_len};
  wire        d1_false_ftb_trunc = ibuf_has_taken && (ibuf_cnt != 6'd0) && !d1_v0 && !d1_peel;
  // Split 5-bit low + pre-incremented 27-bit high PC adder (1 CARRY8 instead of 3!)
  wire [26:0] ibuf_pc_hi_p1      = ibuf_pc[31:5] + 27'd1;
  wire [5:0]  d1_pc0_lo          = {1'b0, ibuf_pc[4:0]} + {2'b0, s0_len};
  wire [5:0]  d1_pc1_lo          = {1'b0, ibuf_pc[4:0]} + {1'b0, s1_tot_sel};
  wire [31:0] d1_pc0_next        = {d1_pc0_lo[5] ? ibuf_pc_hi_p1 : ibuf_pc[31:5], d1_pc0_lo[4:0]};
  wire [31:0] d1_pc1_next        = {d1_pc1_lo[5] ? ibuf_pc_hi_p1 : ibuf_pc[31:5], d1_pc1_lo[4:0]};

  // Pre-splice up to 2 chunks (fb_q[fb_head] & fb_q[fb_head+1]) into merged[0:47]
  // IN PARALLEL with u_len0/gen_len1! (Eliminates 1-cycle stall on short line-end stubs!)
  fb_entry_t fh, fh1;
  assign fh  = fb_q[fb_head];
  assign fh1 = fb_q[fb_head + 2'd1];

  wire [5:0] splice2_base   = ibuf_cnt + {1'b0, fh.len};
  wire       ibuf_can_sp1   = (fb_cnt >= 3'd1) && (ibuf_cnt <= 6'd16);
  wire       ibuf_can_sp2   = ibuf_can_sp1 && !fh.pred_taken && (fb_cnt >= 3'd2);

  logic [47:0][7:0] merged_b;
  logic [47:0]      merged_pa, merged_0f, merged_mrm;
  always_comb begin
    logic [3:0] fi;
    fi = 4'd0;
    for (int i = 0; i < 48; i++) begin
      if (ibuf_can_sp1 && (6'(i) >= ibuf_cnt) && (6'(i) < splice2_base)) begin
        fi             = 4'(6'(i) - ibuf_cnt);
        merged_b[i]    = fh.bytes[fi];
        merged_pa[i]   = fh.pfx_any[fi];
        merged_0f[i]   = fh.is_0f[fi];
        merged_mrm[i]  = fh.mrm_1b[fi];
      end else if (ibuf_can_sp2 && (6'(i) >= splice2_base) && (6'(i) < (splice2_base + 6'd16))) begin
        fi             = 4'(6'(i) - splice2_base);
        merged_b[i]    = fh1.bytes[fi];
        merged_pa[i]   = fh1.pfx_any[fi];
        merged_0f[i]   = fh1.is_0f[fi];
        merged_mrm[i]  = fh1.mrm_1b[fi];
      end else if (i < 32) begin
        merged_b[i]    = ibuf_b[i];
        merged_pa[i]   = ibuf_pa[i];
        merged_0f[i]   = ibuf_0f[i];
        merged_mrm[i]  = ibuf_mrm[i];
      end else begin
        merged_b[i]    = 8'd0;
        merged_pa[i]   = 1'b0;
        merged_0f[i]   = 1'b0;
        merged_mrm[i]  = 1'b0;
      end
    end
  end

  // Single 16:1 shift left by d1_shift_amt[3:0] AFTER u_len0/1!
  // C2 (v6.3): Explicit 8x (* keep *) byte-group replicas cut fo=1056 net delay (-0.60 ns!)
  wire        d1_adv           = !d2_stall && d1_v0;
  wire        d1_peel_go       = !d2_stall && d1_peel;
  wire [3:0]  d1_shift_amt     = d1_peel_go ? 4'd2 : (d1_adv ? d1_consumed[3:0] : 4'd0);
  (* keep = "true" *) wire [3:0] d1_sh_r0 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_r1 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_r2 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_r3 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_r4 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_r5 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_r6 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_r7 = d1_shift_amt;
  (* keep = "true" *) wire [3:0] d1_sh_cm = d1_shift_amt; // dedicated replica for cm_*/ibuf_* LUTs (cuts fo=688!)
  // The last byte of the buffer is taken out: each length that d1_consumed can be is compared beside its decoder, the choice between them is the same (it decides about ibuf_pc,
  // which has no clock enable any more)
  wire        s0_to_end        = ({2'b0, s0_len} == ibuf_cnt);
  logic       s1_to_end;
  always_comb begin
    s1_to_end = s0_to_end;
    for (int k = 1; k <= 4; k++) if (s0_len == 4'(k)) s1_to_end = s1_pair_ok[k] ? ({1'b0, s1_tot_a[k]} == ibuf_cnt) : (6'(k) == ibuf_cnt);
  end
  wire        d1_to_end        = d1_hammock ? ({1'b0, s1_tot_a[2]} == ibuf_cnt) :
                                 (fe_cs_d_q && !d1_pfx_acc_q.active && !s0_p67 && !s0_ser && !s0_br) ? s1_to_end : s0_to_end;
  wire        d1_hit_taken_end = ibuf_has_taken && d1_adv && d1_to_end;
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && d1_v0 && (d1_to_end != ({1'b0, d1_consumed} == ibuf_cnt))) $fatal(1, "fetch: %0d bytes taken out of %0d, end %b", d1_consumed, ibuf_cnt, d1_to_end);
`endif
  // Pure-FF fb_q -> ibuf pop + pre-added ibuf_base_cnt (cuts 5 LUT levels from ibuf_cnt/D!)
  wire        norm_pop1        = !ibuf_has_taken && ibuf_can_sp1 && (cm_cnt < 3'd4);
  wire        norm_pop2        = norm_pop1 && ibuf_can_sp2 && (splice2_base <= 6'd16) && (cm_cnt < 3'd3);
  wire [1:0]  ibuf_pop_cnt     = norm_pop2 ? 2'd2 : norm_pop1 ? 2'd1 : 2'd0;
  wire [5:0]  ibuf_base_cnt    = (ibuf_pop_cnt == 2'd2) ? (splice2_base + {1'b0, fh1.len}) :
                                 (ibuf_pop_cnt == 2'd1) ? splice2_base : ibuf_cnt;

  logic [31:0][7:0] ibuf_next_b;
  logic [31:0]      ibuf_next_pa, ibuf_next_0f, ibuf_next_mrm;
  always_comb begin
    logic [5:0] mi;
    logic [3:0] sh;
    mi = 6'd0;
    sh = 4'd0;
    for (int i = 0; i < 32; i++) begin
      case (i >> 2)
        0: sh = d1_sh_r0;
        1: sh = d1_sh_r1;
        2: sh = d1_sh_r2;
        3: sh = d1_sh_r3;
        4: sh = d1_sh_r4;
        5: sh = d1_sh_r5;
        6: sh = d1_sh_r6;
        default: sh = d1_sh_r7;
      endcase
      mi = 6'(i) + {2'b0, sh};
      ibuf_next_b[i]    = merged_b[mi];
      ibuf_next_pa[i]   = merged_pa[mi];
      ibuf_next_0f[i]   = merged_0f[mi];
      ibuf_next_mrm[i]  = merged_mrm[mi];
    end
  end

  // Last chunk fetch_pc (for false_ftb_trunc clear) from circular cm_tail
  wire [31:0] last_cm_fpc = cm[cm_tail - 2'd1].fetch_pc;

  // What enters the micro-op queue in this clock: a line of the micro-op cache (F2) or a group of the decoder (D2b). The two never meet: F1 takes no line while the
  // decoder has something in D2b (uc_fill_busy).
  // The late answers of the predictor pass one LUT on this way: the target is given to every micro-op of the line (only the branch at its end looks at it, if it is
  // predicted as taken), and the direction, the last one of all, switches off pred_taken in uq_din.
  wire        uq_from_f2 = UC_DIRECT && uc_f2_valid;
  wire  [2:0] uq_push_n  = uq_from_f2 ? uc_f2_cnt : d3_stall ? 3'd0 : d3_n;
  dec_uop_t   uq_push_u [0:3];
  always_comb begin
    for (int k = 0; k < 4; k++) begin
      uq_push_u[k] = uq_from_f2 ? uc_f2_u[k] : d3_push_u[k];
      if (uq_from_f2) begin
        if (uc_f2_u[k].is_branch) uq_push_u[k].pred_br_tag = bpu_d_br_tag;
        uq_push_u[k].pred_taken  = uc_f2_u[k].is_branch && uc_f2_u[k].is_last_uop && uc_f2_has_br;
        uq_push_u[k].pred_target = bpu_d_tgt_taken;
      end
    end
  end
  logic       uq_dir;
  (* dont_touch = "true" *) by_dir u_dir_uq (.dir_known(bpu_d_dir_known), .dir_val(bpu_d_dir_val), .dir_cnt(bpu_d_dir_cnt), .if_tkn(1'b1), .if_not(!uq_from_f2), .y(uq_dir));
  function automatic dec_uop_t uq_din(input dec_uop_t u, input logic dir);
    uq_din            = u;
    uq_din.pred_taken = u.pred_taken && dir;
  endfunction
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && !redirect_valid) begin
    if (uq_from_f2 && (d3_n != 3'd0)) $fatal(1, "fetch: a line of the micro-op cache while D2b is not empty");
    if ({2'b0, uq_push_n} > uq_free) $fatal(1, "fetch: the micro-op queue overflows");
    if (uc_f2_valid && d3_stall) $fatal(1, "fetch: a line of the micro-op cache is lost");
    if (uq_from_f2 && uc_f2_has_br && ((uq_dir != bpu_d_pred_taken) || (uq_dir && (bpu_d_tgt_taken != bpu_d_pred_target)))) $fatal(1, "fetch: the micro-op queue gets another prediction than the fetch follows");
  end
`endif

  // Helper for cross-cycle macro-fusion in uop_cache line builder (16-bit fuse_imm!)
  function automatic logic is_fusable_alu(input dec_uop_t x);
    logic imm_ok;
    imm_ok = !x.use_imm || (x.imm[31:15] == 17'h00000) || (x.imm[31:15] == 17'h1FFFF);
    return x.writes_flags && !x.is_branch && !x.is_pred && !x.has_base && x.is_last_uop && imm_ok &&
           (x.op inside {UOP_CMP, UOP_TEST, UOP_ADD, UOP_SUB,
                         UOP_AND, UOP_OR, UOP_XOR, UOP_INC, UOP_DEC});
  endfunction

  // Uop Cache Line Builder running in D2b on 100% pure FFs d3_u[0:3] (ZERO u_dec0 path!)
  wire        d3_dec_pend    = d3_from_dec && (d3_n != 3'd0);
  wire        d3_fire        = !rst && !redirect_valid && !uc_f2_valid && !d3_stall && d3_dec_pend;
  // System uops are cached like all others: their decoding depends only on what is part of the code context (uc_ctx_key), and everything else
  // (CPL, IOPL, descriptors) is checked when they execute. Not cached: decode-time faults.
  wire        d3_has_flt     = ((d3_n >= 3'd1) && (d3_u[0].op == UOP_FAULT)) || ((d3_n >= 3'd2) && (d3_u[1].op == UOP_FAULT)) ||
                               ((d3_n >= 3'd3) && (d3_u[2].op == UOP_FAULT)) || ((d3_n >= 3'd4) && (d3_u[3].op == UOP_FAULT));
  // Lines (and single instructions) may cross a 4 KiB page. Such a line carries an xpage mark and only hits while the
  // next page is known to translate (np_* table below); otherwise it takes the DEC path, which checks (and faults) as usual.
  wire [11:0] d3_lin_lo      = seg_base_cs[11:0] + d3_start_pc[11:0];
  wire [6:0]  d3_len_w       = d3_end_pc[6:0] - d3_start_pc[6:0];
  wire        d3_xpg_w       = ({1'b0, d3_lin_lo} + {6'd0, d3_len_w}) > 13'h1000;
  logic       uc_b_xpg, uc_c_xpg;
  wire        d3_pkt_cache   = d3_cache_ok && !d3_has_flt && (d3_n >= 3'd1) && (d3_n <= 3'd4);
  dec_uop_t   uc_b_last;
  assign      uc_b_last      = (uc_b_cnt == 3'd4) ? uc_b_u[3] :
                               (uc_b_cnt == 3'd3) ? uc_b_u[2] :
                               (uc_b_cnt == 3'd2) ? uc_b_u[1] : uc_b_u[0];
  wire        uc_b_contig    = uc_b_valid && !uc_b_pend_commit && !uc_b_has_br &&
                               (d3_start_pc == uc_b_next_pc);
  wire        uc_b_can_fuse  = d3_fire && !tf_q && d3_pkt_cache && uc_b_contig &&
                               (d3_n == 3'd1) && (d3_u[0].op == UOP_JCC) &&
                               !d3_u[0].has_base && is_fusable_alu(uc_b_last);
  // Zero-Uop JMP rel Folding: absorb trailing unconditional JMP rel into uc_b_next_pc (0 uops, 0 BR!)
  wire        uc_b_can_jmp   = d3_fire && !tf_q && d3_pkt_cache && uc_b_contig &&
                               (d3_n == 3'd1) && (d3_u[0].op == UOP_JMP_REL) &&
                               !(sys_mode && (d3_u[0].imm > cs_limit));
  wire        uc_b_can_app   = d3_fire && d3_pkt_cache && uc_b_contig && !uc_b_can_fuse && !uc_b_can_jmp &&
                               ({1'b0, uc_b_cnt} + {1'b0, d3_n} <= 4'd4);
  wire        uc_inval_any   = smc_inval || uc_evict_inval || smc_hot_inval;
  // Pure-FF commit enable (NO dec_want_uc -> cuts f1_pc -> mmu_if_utlb_hit -> uc_c_u/CE path!)
  wire        uc_b_do_commit = !rst && !redirect_valid && !uc_inval_any && !uc_f2_valid && uc_b_valid &&
                               (uc_b_pend_commit ||
                                (d3_fire && !uc_b_can_fuse && !uc_b_can_jmp && !uc_b_can_app));
  // 1-cycle pure-FF commit stage -> 1-LUT u_uc write enable!
  assign      uc_wr_en       = !rst && !redirect_valid && !uc_inval_any && !uc_f2_valid && uc_c_valid && !uc_ctx_dirty;

  // Mode Switch & F1 Request Gating (UC_MODE vs DEC_MODE; seamless re-entry when pipe already empty!)
  wire if_tlb_ok      = !pg_en || mmu_if_utlb_hit;
  // Next-page table: {CPL3, page A} -> "page A+1 was fetched through the I-TLB and no I-TLB entry changed since"
  (* ram_style = "distributed" *) logic [17:0] np_mem [0:7];
  logic [7:0]  np_v;
  logic        np_set_q, np_cpl3_q;
  logic [19:0] np_pg_q;
  wire  [19:0] np_wpg   = np_pg_q - 20'd1;
  wire  [17:0] np_rd    = np_mem[f1_lin_pc[14:12]];
  wire         np_ok    = !pg_en || (np_v[f1_lin_pc[14:12]] && (np_rd == {cpl3, f1_lin_pc[31:15]}));
`ifdef SIMULATION
  initial for (int i = 0; i < 8; i++) np_mem[i] = '0;
`endif
  always_ff @(posedge clk) begin
    np_set_q  <= l1i_f1_req && !itlb_chg;          // (F1 request -> page translated OK)
    np_pg_q   <= f1_lin_pc[31:12];
    np_cpl3_q <= cpl3;
    if (np_set_q) np_mem[np_wpg[2:0]] <= {np_cpl3_q, np_wpg[19:3]};
    if (rst || itlb_chg) np_v <= '0;
    else if (np_set_q)   np_v[np_wpg[2:0]] <= 1'b1;
  end
  wire uc_f1_hit_eff  = uc_f1_hit && if_tlb_ok && (!uc_f1_xpage || np_ok);
  wire uc_fill_busy   = d3_dec_pend || uc_b_pend_commit || uc_c_valid;
  wire dec_pipe_empty = !f2_meta_valid && (fb_cnt == 3'd0) && (ibuf_cnt == 6'd0) &&
                        !d1_pfx_acc_q.active && !d2_p0.valid && !uc_fill_busy;
  wire dec_want_uc    = !uc_mode_q && (f1_came_from_taken_q || dec_pipe_empty) && uc_f1_hit_eff;

  // Decouple UC BRAM read enable from uc_bpu_override & redirect_valid (harmless unused read on override!)
  // Asked for with room for this line and for the one in F2, so nothing waits in front of the queue. (UC_DIRECT = 0: a line in D2b leaves it before the next one comes.)
  wire uc_f1_raw_req   = !rst && !redirect_valid && !uc_fill_busy &&
                         uc_mode_q && uc_f1_hit_eff && (uq_cnt <= (uc_f2_valid ? 5'(UQ_SIZE - 8) : 5'(UQ_SIZE - 4)));
  // A UC miss may start its L1I fetch while the last DEC line is still draining into the UC (saves 3-4 cycles per miss)
  // (stale: the arrays must be read again; the fetch waits one clock)
  wire uc_f1_raw_miss  = !rst && !redirect_valid && uc_mode_q && !uc_f1_hit_eff && !uc_f1_stale;
  wire uc_f1_miss      = uc_f1_raw_miss && !uc_bpu_override;
  assign uc_f1_read_en = uc_f1_raw_req;

  // 1-cycle-ahead BRAM TAGE/SC lookup launch from PURE FFs (zero redirect_valid/uc_f1_hit mux!)
  assign bpu_pre_en    = uc_mode_q || !d2_stall;
  wire [31:0] dec_pre_pc = d1_pfx_acc_q.active ? d1_pfx_acc_q.orig_pc : ibuf_pc;
  assign bpu_pre_pc    = uc_mode_q ? uc_f1_br_pc : dec_pre_pc;
  // The same address for the indices of the tables, as XOR sums in two halves: the hit of the micro-op cache is late, the rest is ready
  (* keep = "true" *) wire [$bits(bpu_x_t)-1:0] dec_pre_x = uc_mode_q ? '0 : bpu_x(dec_pre_pc);
  assign bpu_pre_xa    = uc_f1_br_xa;
  assign bpu_pre_xb    = uc_f1_br_xb | dec_pre_x;
`ifdef SIMULATION
  always_ff @(posedge clk) if (!rst && (!uc_mode_q || uc_f1_hit) && ((bpu_pre_xa | bpu_pre_xb) != bpu_x(bpu_pre_pc))) $fatal(1, "fetch: the predictor gets the sums of another address than %h", bpu_pre_pc);
`endif

  wire f1_uc_miss_req  = uc_f1_miss && !l1i_miss_busy && if_tlb_ok;
  wire f1_dec_can_req  = !rst && !redirect_valid && !d2_redirect && !uc_bpu_override &&
                         !uc_mode_q && !dec_want_uc && !uc_f1_stale && !l1i_miss_busy && if_tlb_ok &&
                         (fb_cnt < 3'd3) && ((fb_cnt + {2'b0, f2_meta_valid}) < 3'd4);
  assign l1i_f1_req    = f1_uc_miss_req || f1_dec_can_req;
  assign l1i_f1_addr   = mmu_if_paddr;
  assign mmu_if_vaddr  = f1_lin_pc;
  assign mmu_if_miss_req = pg_en && !rst && !redirect_valid && !d2_redirect && !uc_bpu_override &&
                           !d1_false_ftb_trunc && !d2_br.false_ftb_trunc &&
                           !mmu_if_utlb_hit &&
                           (uc_mode_q ? !uc_fill_busy :
                            (!dec_want_uc && !l1i_miss_busy && (fb_cnt < 3'd3) && ((fb_cnt + {2'b0, f2_meta_valid}) < 3'd4)));
  assign fe_if_drained   = !f2_meta_valid && (fb_cnt == 3'd0) && !d1_v0 && !d1_peel &&
                           !d1_false_ftb_trunc && !ibuf_has_taken && !d2_br.false_ftb_trunc &&
                           !d2_p0.valid && (d3_n == 3'd0) && (uq_cnt == 5'd0) && !uc_f2_valid &&
                           !l1i_miss_busy;
  assign fe_if_abort     = redirect_valid || d2_redirect || uc_bpu_override;
  assign fe_pf_eip       = (ibuf_cnt != 6'd0) ? (d1_pfx_acc_q.active ? d1_pfx_acc_q.orig_pc : ibuf_pc) : f1_pc;
  assign fe_pf_straddle  = (ibuf_cnt != 6'd0);

  // Pre-compute all 16 cm/ibuf next states for d1_shift_amt = 0..15 from PURE FFs
  // IN PARALLEL with u_len0/gen_len1 -> collapses 8 LUT levels after d1_shift_amt to 1 MUXF8!
  // (keep: to save LUTs the synthesis merges the entries with the selection, six levels behind the shift count, the end of the decoder's longest loop)
  (* keep = "true" *) logic [1:0] cm_head_lut  [0:15];
  (* keep = "true" *) logic [2:0] cm_cnt_lut   [0:15];
  (* keep = "true" *) logic [4:0] cm_rem0_lut  [0:15];
  (* keep = "true" *) logic [3:0] cm_off0_lut  [0:15];
  (* keep = "true" *) logic [5:0] ibuf_cnt_lut [0:15];
  (* keep = "true" *) logic       ibuf_ht_lut  [0:15];

  always_comb begin
    logic [4:0] c1_l, c2_l;
    logic [5:0] r01, r012;
    logic       next_ht_norm;
    c1_l         = cm[cm_head + 2'd1].len;
    c2_l         = cm[cm_head + 2'd2].len;
    r01          = {1'b0, cm_rem0_q} + {1'b0, c1_l};
    r012         = r01 + {1'b0, c2_l};
    next_ht_norm = (ibuf_pop_cnt == 2'd2) ? fh1.pred_taken :
                   (ibuf_pop_cnt == 2'd1) ? fh.pred_taken  : ibuf_has_taken;

    for (int k = 0; k < 16; k++) begin
      logic [1:0] kp;
      logic [4:0] kr;
      logic [3:0] ko;
      logic       ht_end;
      ht_end = ibuf_has_taken && (k != 0) && (6'(k) == ibuf_cnt);
      if (ht_end) begin
        cm_head_lut[k]  = cm_tail;
        cm_cnt_lut[k]   = 3'd0;
        cm_rem0_lut[k]  = 5'd0;
        cm_off0_lut[k]  = 4'd0;
        ibuf_cnt_lut[k] = 6'd0;
        ibuf_ht_lut[k]  = 1'b0;
      end else begin
        if (k == 0) begin
          kp = 2'd0;
          kr = (cm_cnt == 3'd0 && ibuf_pop_cnt != 2'd0) ? fh.len : cm_rem0_q;
          ko = (cm_cnt == 3'd0) ? 4'd0 : cm_off0_q;
        end else if (5'(k) < cm_rem0_q) begin
          kp = 2'd0;
          kr = cm_rem0_q - 5'(k);
          ko = cm_off0_q + 4'(k);
        end else if (5'(k) == cm_rem0_q) begin
          kp = 2'd1;
          kr = (cm_cnt >= 3'd2) ? c1_l : ((ibuf_pop_cnt != 2'd0) ? fh.len : 5'd0);
          ko = 4'd0;
        end else if (6'(k) < r01) begin
          kp = 2'd1;
          kr = 5'(r01 - 6'(k));
          ko = 4'(5'(k) - cm_rem0_q);
        end else if (6'(k) == r01) begin
          kp = 2'd2;
          kr = (cm_cnt >= 3'd3) ? c2_l : ((ibuf_pop_cnt != 2'd0) ? fh.len : 5'd0);
          ko = 4'd0;
        end else begin
          kp = 2'd2;
          kr = 5'(r012 - 6'(k));
          ko = 4'(6'(k) - r01);
        end
        cm_head_lut[k]  = cm_head + kp;
        cm_cnt_lut[k]   = cm_cnt - {1'b0, kp} + {1'b0, ibuf_pop_cnt};
        cm_rem0_lut[k]  = kr;
        cm_off0_lut[k]  = ko;
        ibuf_cnt_lut[k] = ibuf_base_cnt - 6'(k);
        ibuf_ht_lut[k]  = next_ht_norm;
      end
    end
  end

  // Pre-compute non-BPU next f1_pc & ibuf_pc; the final direction of the branch hits ONLY 1 final LUT6: x_d_c = direction ? (override if taken ? target : early) :
  // (override if not taken ? next address : early). Six inputs, each a net of its own (keep), so nothing is left to rearrange, and the registers have neither enable nor
  // reset (holding and the reset are in the early part). f1_pc and ibuf_pc have a copy of the direction each.
  (* keep = "true" *) wire f1_ovr_tkn_c = !rst && !d2_false_redir_c && bpu_d_ovr_tkn;
  (* keep = "true" *) wire f1_ovr_not_c = !rst && !d2_false_redir_c && bpu_d_ovr_not;
  (* keep = "true" *) wire ib_ovr_tkn_c = !rst && !d2_false_redir_c && !uc_f2_valid && bpu_d_ovr_tkn;
  (* keep = "true" *) wire ib_ovr_not_c = !rst && !d2_false_redir_c && !uc_f2_valid && bpu_d_ovr_not;
  logic       dir_f1, dir_ib;
  (* dont_touch = "true" *) by_dir u_dir_f1  (.dir_known(bpu_d_dir_known), .dir_val(bpu_d_dir_val), .dir_cnt(bpu_d_dir_cnt), .if_tkn(1'b1), .if_not(1'b0), .y(dir_f1));
  (* dont_touch = "true" *) by_dir u_dir_ib  (.dir_known(bpu_d_dir_known), .dir_val(bpu_d_dir_val), .dir_cnt(bpu_d_dir_cnt), .if_tkn(1'b1), .if_not(1'b0), .y(dir_ib));
  (* dont_touch = "true" *) by_dir u_dir_alt (.dir_known(bpu_d_dir_known), .dir_val(bpu_d_dir_val), .dir_cnt(bpu_d_dir_cnt), .if_tkn(f1_ovr_tkn_c), .if_not(f1_ovr_not_c), .y(f1_alt_go_c));
  wire [31:0] f1_bpu_fall_c    = uc_f2_valid ? uc_f2_fall_pc : d2_br_next_pc_w;
  wire [5:0]  ibuf_pc_adv_lo   = {1'b0, ibuf_pc[4:0]} + {2'b0, d1_shift_amt};
  wire [31:0] ibuf_pc_adv_c    = {ibuf_pc_adv_lo[5] ? ibuf_pc_hi_p1 : ibuf_pc[31:5], ibuf_pc_adv_lo[4:0]};
  wire        fb_push_c        = l1i_f2_valid && f2_meta_valid && l1i_f2_hit;
  wire        f2_byp_ibuf_c    = fb_push_c && (fb_cnt == 3'd0) && (ibuf_cnt == 6'd0);

  (* keep = "true" *) logic [31:0] f1_pc_early_c, ibuf_pc_early_c;
  wire  [31:0] f1_pc_d_c   = dir_f1 ? (f1_ovr_tkn_c ? bpu_d_tgt_taken : f1_pc_early_c)   : (f1_ovr_not_c ? f1_bpu_fall_c   : f1_pc_early_c);
  wire  [31:0] ibuf_pc_d_c = dir_ib ? (ib_ovr_tkn_c ? bpu_d_tgt_taken : ibuf_pc_early_c) : (ib_ovr_not_c ? d2_br_next_pc_w : ibuf_pc_early_c);
  wire  [UC_BITS-3:0] f1_set_d_c = dir_f1 ? (f1_ovr_tkn_c ? uc_hash(bpu_d_tgt_taken) : f1_set_early_c) : (f1_ovr_not_c ? uc_hash(f1_bpu_fall_c) : f1_set_early_c);
  // Where the final prediction sends the fetch if it changes the way: past a conditional branch that was predicted as taken, else to the target.
  // (Wrong only for a taken branch whose target was wrong in F1, more than 4 MB away: read again.)
  wire         f1_alt_fall_c = bpu_d_is_cond && bpu_d_f1_pred_taken;
  assign       f1_set_alt_c  = f1_alt_fall_c ? uc_hash(f1_bpu_fall_c) : uc_hash(bpu_d_tgt_taken);
  assign       f1_alt_bad_c  = f1_alt_fall_c && bpu_d_pred_taken;
`ifdef SIMULATION
  // The same with the direction first
  wire         sim_ovr_c   = bpu_d_br_valid && (bpu_d_pred_taken ? bpu_d_ovr_tkn : bpu_d_ovr_not);
  wire  [31:0] sim_ovr_pc  = bpu_d_pred_taken ? bpu_d_pred_target : f1_bpu_fall_c;
  always_ff @(posedge clk) if (!rst) begin
    if (sim_ovr_c && !d2_false_redir_c && !f1_alt_bad_c && (f1_set_alt_c != uc_hash(sim_ovr_pc))) $fatal(1, "fetch: the set of the changed address %h was guessed wrong", sim_ovr_pc);
    if (f1_pc_d_c != ((sim_ovr_c && !d2_false_redir_c) ? sim_ovr_pc : f1_pc_early_c)) $fatal(1, "fetch: next address %h, not as with the direction first", f1_pc_d_c);
    if (ibuf_pc_d_c != ((sim_ovr_c && !d2_false_redir_c && !uc_f2_valid) ? sim_ovr_pc : ibuf_pc_early_c)) $fatal(1, "fetch: next address %h of the decoder, not as with the direction first", ibuf_pc_d_c);
    if ((uc_bpu_override || d2_redirect) != (sim_ovr_c || d2_false_redir_c)) $fatal(1, "fetch: a branch changes the way in one place and not in the other");
  end
`endif
  wire         start_c     = rst || redirect_valid;
  wire  [31:0] start_pc_c  = rst ? entry_pc : redirect_pc;
  always_comb begin
    f1_pc_early_c  = f1_pc;
    f1_set_early_c = f1_set_q;
    if (start_c) begin
      f1_pc_early_c  = start_pc_c;
      f1_set_early_c = uc_hash(start_pc_c);
    end else if (d2_false_redir_c) begin
      f1_pc_early_c  = d2_nonbr_next_pc_w;
      f1_set_early_c = uc_hash(d2_nonbr_next_pc_w);
    end
    // An L1I miss sends the fetch back. It is found too late for the block RAMs of the micro-op cache: they get the set as if there was no miss, and the right one a clock later
    // (nx_bad -> uc_f1_stale), while the fetch waits for the line. So neither l1i_f2_hit nor l1i_miss_busy is in front of their address pins. The next line of the micro-op cache and
    // the sequential address are late as well: they come behind everything else (f1_go_* are exclusive).
    f1_set_nx_c = f1_set_early_c;
    if (f1_miss_c) begin
      f1_pc_early_c  = f2_meta_pc;
      f1_set_early_c = uc_hash(f2_meta_pc);
    end
    if (f1_go_nx_c) f1_set_nx_c = uc_hash(f1_next_pc);
    if (f1_go_nx_c && !f1_miss_c) begin
      f1_pc_early_c  = f1_next_pc;
      f1_set_early_c = uc_hash(f1_next_pc);
    end
    if (f1_go_uc_c) begin
      f1_pc_early_c  = uc_f1_next_pc;
      f1_set_early_c = uc_f1_next_set;
      f1_set_nx_c    = uc_f1_next_set;
    end

    ibuf_pc_early_c = ibuf_pc;
    if (start_c) begin
      ibuf_pc_early_c = start_pc_c;
    end else if (d2_false_redir_c) begin
      ibuf_pc_early_c = d2_nonbr_next_pc_w;
    end else if (!uc_f2_valid && !uc_mode_q) begin
      if (f2_byp_ibuf_c)
        ibuf_pc_early_c = f2_new.pc;
      else if (!d1_hit_taken_end)
        ibuf_pc_early_c = ((ibuf_pop_cnt != 2'd0) && (ibuf_cnt == 6'd0)) ? fh.pc : ibuf_pc_adv_c;
    end
  end
  assign       f1_go_uc_c  = uc_f1_raw_req && !d2_false_redir_c;
  assign       f1_go_nx_c  = !rst && !redirect_valid && !d2_false_redir_c && !uc_f1_stale && !l1i_refill_busy && if_tlb_ok &&
                             (uc_mode_q ? !uc_f1_hit_eff : (!dec_want_uc && (fb_cnt < 3'd3) && ((fb_cnt + {2'b0, f2_meta_valid}) < 3'd4)));
  assign       f1_miss_c   = !rst && !redirect_valid && !d2_false_redir_c && !uc_mode_q && l1i_f2_valid && f2_meta_valid && !l1i_f2_hit;
`ifdef SIMULATION
  // A line in F2 is always one that the decoder path has asked for: then l1i_miss_busy without f1_miss_c is l1i_refill_busy
  always_ff @(posedge clk) if (!rst && l1i_f2_valid && (uc_mode_q || !f2_meta_valid)) $fatal(1, "fetch: a line in F2 that nobody waits for");
  always_ff @(posedge clk) if (!rst && f1_go_uc_c && f1_go_nx_c) $fatal(1, "fetch: two next addresses");
`endif

  // 4-bank 1R1W LUTRAM UQ parallel read from pre-registered uq_ra0..3_q FFs (kills 2 LUT2 levels + fo=116 before RAMD32, -0.88 ns!)
  wire [1:0] uh_lo    = uq_head[1:0];
  dec_uop_t  ub_rd [0:3];
  uq_meta_t  um_rd [0:3];
  assign ub_rd[0] = dec_uop_t'(uq_b0[uq_ra0_q]);
  assign ub_rd[1] = dec_uop_t'(uq_b1[uq_ra1_q]);
  assign ub_rd[2] = dec_uop_t'(uq_b2[uq_ra2_q]);
  assign ub_rd[3] = dec_uop_t'(uq_b3[uq_ra3_q]);
  assign um_rd[0] = uq_meta_b0[uq_ra0_q];
  assign um_rd[1] = uq_meta_b1[uq_ra1_q];
  assign um_rd[2] = uq_meta_b2[uq_ra2_q];
  assign um_rd[3] = uq_meta_b3[uq_ra3_q];

  always_comb begin
    for (int i = 0; i < 3; i++) begin
      uq_out[i]       = ub_rd[uh_lo + 2'(i)];
      uq_out[i].valid = (5'(i) < uq_cnt) && ub_rd[uh_lo + 2'(i)].valid;
      uq_meta_out[i]  = um_rd[uh_lo + 2'(i)];
    end
  end

  // --------------------------------------------------------------------------
  // 5. Sequential Pipeline State Updates
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    f1_pc    <= f1_pc_d_c;
    f1_set_q <= f1_set_d_c;
    ibuf_pc  <= ibuf_pc_d_c;
    if (rst) begin
      f2_meta_valid        <= 1'b0;
      f2_meta_pc           <= 32'd0;
      f2_meta_len          <= 5'd0;
      f2_meta_pred_taken   <= 1'b0;
      f2_meta_pred_target  <= 32'd0;
      uc_mode_q            <= 1'b1;
      f1_came_from_taken_q <= 1'b0;
      uc_f2_valid          <= 1'b0;
      uc_f2_idx            <= '0;
      uc_f2_pred_tkn       <= 1'b0;
      uc_f2_pred_tgt       <= 32'd0;
      uc_f2_fall_pc        <= 32'd0;
      uc_f2_has_br         <= 1'b0;
      uc_f2_br_is_cond     <= 1'b0;
      uc_f2_br_is_call     <= 1'b0;
      uc_f2_br_is_ret      <= 1'b0;
      uc_f2_br_is_ind      <= 1'b0;
      uc_f2_br_pc          <= 32'd0;
      uc_upd_en_q          <= 1'b0;
      uc_upd_idx_q         <= '0;
      uc_b_valid           <= 1'b0;
      uc_b_pend_commit     <= 1'b0;
      uc_b_start_pc        <= 32'd0;
      uc_b_next_pc         <= 32'd0;
      uc_b_pred_tgt        <= 32'd0;
      uc_b_cnt             <= 3'd0;
      for (int k = 0; k < 4; k++) uc_b_u[k] <= '0;
      uc_b_has_br          <= 1'b0;
      uc_b_br_cond         <= 1'b0;
      uc_b_br_call         <= 1'b0;
      uc_b_br_ret          <= 1'b0;
      uc_b_br_ind          <= 1'b0;
      uc_b_pred_tkn        <= 1'b0;
      uc_b_jmp_fold        <= 1'b0;
      uc_c_valid           <= 1'b0;
      uc_c_start_pc        <= 32'd0;
      uc_c_next_pc         <= 32'd0;
      uc_c_pred_tgt        <= 32'd0;
      uc_c_cnt             <= 3'd0;
      for (int k = 0; k < 4; k++) uc_c_u[k] <= '0;
      uc_c_has_br          <= 1'b0;
      uc_c_br_cond         <= 1'b0;
      uc_c_br_call         <= 1'b0;
      uc_c_br_ret          <= 1'b0;
      uc_c_br_ind          <= 1'b0;
      uc_c_pred_tkn        <= 1'b0;
      uc_c_jmp_fold        <= 1'b0;
      fb_head              <= 2'd0;
      fb_tail              <= 2'd0;
      fb_cnt               <= 3'd0;
      fb_no_uc_q           <= 4'd0;
      ibuf_no_uc_q         <= 1'b0;
      d2_no_uc_q           <= 1'b0;
      ibuf_cnt             <= 6'd0;
      ibuf_has_taken       <= 1'b0;
      d1_pfx_acc_q         <= '{active: 1'b0, has_66: 1'b0, has_67: 1'b0, has_f3: 1'b0, has_f2: 1'b0, seg: 3'd7, orig_pc: 32'd0, hot: 1'b0};
      cm_head              <= 2'd0;
      cm_tail              <= 2'd0;
      cm_cnt               <= 3'd0;
      cm_rem0_q            <= 5'd0;
      cm_off0_q            <= 4'd0;
      d2_p0                <= '0;
      d2_p1                <= '0;
      d2_br                <= '0;
      d2_emit_hi           <= 1'b0;
      rep_st_q             <= 2'd0;
      rep_single_q         <= 1'b0;
      rep_rinit_v_q        <= 1'b0;
      rep_rinit_q          <= 2'd0;
      rep_active_q         <= 1'b0;
      rep_pred_en_q        <= 1'b0;
      rep_pred_bypass_q    <= 1'b0;
      rep_rem_q            <= 9'd0;
      uc_st_q              <= 3'd0;
      uc_cnt_q             <= 5'd0;
      for (int k = 0; k < 4; k++) d3_u[k] <= '0;
      d3_n                 <= 3'd0;
      d3_br_valid          <= 1'b0;
      d3_bpu_tkn           <= 1'b0;
      d3_bpu_tgt           <= 32'd0;
      d3_bpu_tag           <= '0;
      d3_from_dec          <= 1'b0;
      mx_bal_q             <= 3'd1;
      mx_pipe1_q           <= 1'b0;
      d3_cache_ok          <= 1'b0;
      d3_alt_q             <= ALT_NO;
      d3_start_pc          <= 32'd0;
      d3_end_pc            <= 32'd0;
      d3_br_cond           <= 1'b0;
      d3_br_call           <= 1'b0;
      d3_br_ret            <= 1'b0;
      d3_br_ind            <= 1'b0;
      uq_head              <= 4'd0;
      uq_ra0_q             <= 2'd0;
      uq_ra1_q             <= 2'd0;
      uq_ra2_q             <= 2'd0;
      uq_ra3_q             <= 2'd0;
      uq_tail              <= 4'd0;
      uq_cnt               <= 5'd0;
    end else if (redirect_valid) begin
      uc_mode_q            <= 1'b1;
      uc_f2_valid          <= 1'b0;
      f2_meta_valid        <= 1'b0;
      f1_came_from_taken_q <= 1'b0;
      uc_b_valid       <= 1'b0;
      uc_b_pend_commit <= 1'b0;
      uc_c_valid       <= 1'b0;
      uc_upd_en_q      <= 1'b0;
      fb_head          <= 2'd0;
      fb_tail          <= 2'd0;
      fb_cnt           <= 3'd0;
      fb_no_uc_q       <= 4'd0;
      ibuf_no_uc_q     <= 1'b0;
      d2_no_uc_q       <= 1'b0;
      ibuf_cnt         <= 6'd0;
      ibuf_has_taken   <= 1'b0;
      d1_pfx_acc_q     <= '{active: 1'b0, has_66: 1'b0, has_67: 1'b0, has_f3: 1'b0, has_f2: 1'b0, seg: 3'd7, orig_pc: 32'd0, hot: 1'b0};
      cm_head          <= 2'd0;
      cm_tail          <= 2'd0;
      cm_cnt           <= 3'd0;
      cm_rem0_q        <= 5'd0;
      cm_off0_q        <= 4'd0;
      d2_p0            <= '0;
      d2_p1            <= '0;
      d2_br            <= '0;
      d2_emit_hi       <= 1'b0;
      rep_st_q         <= 2'd0;
      rep_single_q     <= redirect_rep_1x;
      rep_rinit_v_q    <= redirect_rep_rem_v;
      rep_rinit_q      <= redirect_rep_rem;
      rep_active_q     <= 1'b0;
      rep_pred_en_q    <= 1'b0;
      rep_rem_q        <= 9'd0;
      // Direct backend rep_exit_under bypass: immune to speculative younger REP clobbering PC!
      rep_pred_bypass_q <= redirect_rep_1x || redirect_rep_bypass;
      uc_st_q          <= 3'd0;
      uc_cnt_q         <= 5'd0;
      d3_n             <= 3'd0;
      d3_br_valid      <= 1'b0;
      d3_from_dec      <= 1'b0;
      uq_head          <= 4'd0;
      uq_ra0_q         <= 2'd0;
      uq_ra1_q         <= 2'd0;
      uq_ra2_q         <= 2'd0;
      uq_ra3_q         <= 2'd0;
      uq_tail          <= 4'd0;
      uq_cnt           <= 5'd0;
    end else begin
      // ---- 1. D2b -> Uop Queue Pointers (4-bank LUTRAM uq_b0..b3 & uq_meta_b0..b3 written below!) ----
      begin
        logic [2:0] push_now;
        logic [3:0] next_uh;
        logic [1:0] n_hi, n_hi_p1, n_lo;
        push_now = uq_push_n;
        next_uh  = uq_head + {2'b0, uq_pop_cnt};
        n_hi     = next_uh[3:2];
        n_hi_p1  = n_hi + 2'd1;
        n_lo     = next_uh[1:0];
        uq_head  <= next_uh;
        uq_ra0_q <= (2'd0 < n_lo) ? n_hi_p1 : n_hi;
        uq_ra1_q <= (2'd1 < n_lo) ? n_hi_p1 : n_hi;
        uq_ra2_q <= (2'd2 < n_lo) ? n_hi_p1 : n_hi;
        uq_ra3_q <= n_hi;
        uq_tail  <= uq_tail + {1'b0, push_now};
        uq_cnt   <= uq_cnt - {3'b0, uq_pop_cnt} + {2'b0, push_now};
      end

      // 1-cycle registered UC prediction update capture (pure FF -> zero u_bpu -> u_uc path!)
      uc_upd_en_q  <= !uc_inval_any && uc_f2_valid && uc_f2_has_br && uc_f2_br_is_ind;
      uc_upd_idx_q <= uc_f2_idx;

      // ---- 2. UC_F2 / D2a -> D2b Latch (`uc_f2_valid` and `d2_p0.valid` mutually exclusive!) ----
      if (uc_f2_valid) begin
        // (UC_DIRECT: only the prediction, for the target that is kept in the line)
        if (!UC_DIRECT) for (int k = 0; k < 4; k++) d3_u[k] <= uc_f2_u[k];
        d3_n        <= UC_DIRECT ? 3'd0 : uc_f2_cnt;
        d3_br_valid <= !UC_DIRECT && uc_f2_has_br;
        d3_bpu_tkn  <= bpu_d_pred_taken;
        d3_bpu_tgt  <= bpu_d_pred_target;
        d3_bpu_tag  <= bpu_d_br_tag;
        d3_from_dec <= 1'b0;
        d3_alt_q    <= ALT_NO;
      end else if (!d3_stall) begin
        logic        d2_df_str;
        d2_df_str  = !d2_p0.is_0f && (d2_p0.op inside {8'hA4, 8'hA5, 8'hAA, 8'hAB});
        for (int k = 0; k < 4; k++) d3_u[k] <= d2_push_u[k];
        // (at most one of the uops pushed in a clock is an MMX operation: only the first decoder makes them)
        begin
          logic mx_a, mx_m;
          mx_a = 1'b0; mx_m = 1'b0;
          for (int k = 0; k < 4; k++)
            if (3'(k) < d2_push_n) begin
              if (d2_push_u[k].op == UOP_MMX_A)                         mx_a = 1'b1;
              if (d2_push_u[k].op inside {UOP_MMX_M, UOP_FP_PACK})      mx_m = 1'b1;
            end
          if (mx_a && !mx_pipe1_q)             mx_bal_q <= mx_bal_q - 3'd1;
          else if (mx_m && (mx_bal_q != 3'd7)) mx_bal_q <= mx_bal_q + 3'd1;
          mx_pipe1_q <= (mx_a && (mx_bal_q == 3'd1)) || (mx_pipe1_q && !mx_m);
        end
        d3_n        <= d2_push_n;
        d3_alt_q    <= (!d2_p0.valid || d2_p0_cs_flt) ? ALT_NO : d2_long ? ALT_GP : d2_ud ? ALT_UD : d2_int1 ? ALT_INT1 : ALT_NO;
        d3_br_valid <= d2_br.br_valid;
        d3_bpu_tkn  <= eff_bpu_tkn;
        d3_bpu_tgt  <= eff_bpu_tgt;
        d3_bpu_tag  <= eff_bpu_tag;
        d3_from_dec <= d2_p0.valid;
        d3_cache_ok <= d2_p0.valid && !d2_emit_hi && !d2_needs_hi &&
                       !d2_is_ucode && !d2_df_str && !d2_no_uc_q && !uc_inval_any &&
                       !d2_p0.pfx_rep && !d2_p0.pfx_f2 && !d2_br.false_ftb_trunc && !d2_alt;
        d3_hot_q    <= d2_hot_c;
        d3_start_pc <= d2_p0.pc;
        d3_end_pc   <= d2_p1.valid ? d2_p1.next_pc : d2_p0.next_pc;
        d3_br_cond  <= d2_br.is_cond;
        d3_br_call  <= d2_br.is_call;
        d3_br_ret   <= d2_br.is_ret;
        d3_br_ind   <= d2_br.is_ind;
      end else if (uc_inval_any) begin
        d3_cache_ok <= 1'b0;
      end

      // ---- 2b. Micro-Op Cache Line Builder (D2b pure-FF -> 0-CE uc_c_* payload commit stage!) ----
      // Latching 645b uc_c_* payload unconditionally (0-CE) while gating only 1-bit uc_c_valid eliminates
      // the 645-FF CE fanout completely! (uc_wr_en is gated by uc_c_valid so idle payload is ignored.)
      begin
        logic     uc_spazo_dead, uc_cf_dead, uc_bar, uc_krf, uc_krc;
        dec_uop_t uc_dfe [0:3];
        for (int k = 0; k < 4; k++) uc_dfe[k] = uc_b_u[k];
        uc_spazo_dead = 1'b0;
        uc_cf_dead    = 1'b0;
        // Gate DFE off in sys_mode for exact architectural EFLAGS across faults & external IRQs!
        if (!sys_mode) for (int k = 3; k >= 0; k--) begin
          if (3'(k) < uc_b_cnt) begin
            uc_bar = uc_dfe[k].is_branch || (uc_dfe[k].fu == FU_SYS);
            if (!uc_bar) begin
              if (uc_spazo_dead && uc_dfe[k].writes_flags) uc_dfe[k].writes_flags = 1'b0;
              if (uc_cf_dead    && uc_dfe[k].writes_cf)    uc_dfe[k].writes_cf    = 1'b0;
              uc_krf = !uc_dfe[k].is_pred &&
                       (uc_dfe[k].op inside {UOP_SHL, UOP_SHR, UOP_SAR, UOP_ROL, UOP_ROR,
                                             UOP_IMUL, UOP_MUL_LO, UOP_SAHF});
              uc_krc = !uc_dfe[k].is_pred &&
                       (uc_dfe[k].op inside {UOP_SHL, UOP_SHR, UOP_SAR, UOP_ROL, UOP_ROR});
              if (uc_krf && !uc_dfe[k].writes_flags) uc_dfe[k].reads_flags = 1'b0;
              if (uc_krc && !uc_dfe[k].writes_cf)    uc_dfe[k].reads_cf    = 1'b0;
            end else begin
              uc_spazo_dead = 1'b0;
              uc_cf_dead    = 1'b0;
            end
            if (uc_dfe[k].fu == FU_SYS) begin
              uc_spazo_dead = 1'b0;
              uc_cf_dead    = 1'b0;
            end else begin
              if (uc_dfe[k].reads_flags)       uc_spazo_dead = 1'b0;
              else if (uc_dfe[k].writes_flags) uc_spazo_dead = 1'b1;
              if (uc_dfe[k].reads_cf)          uc_cf_dead    = 1'b0;
              else if (uc_dfe[k].writes_cf)    uc_cf_dead    = 1'b1;
            end
          end
        end
        uc_c_valid    <= uc_b_do_commit;
        uc_c_start_pc <= uc_b_start_pc;
        uc_c_next_pc  <= uc_b_next_pc;
        uc_c_pred_tgt <= uc_b_pred_tgt;
        uc_c_br_pc    <= uc_b_br_pc;
        uc_c_cnt      <= uc_b_cnt;
        for (int k = 0; k < 4; k++) uc_c_u[k] <= uc_dfe[k];
        uc_c_has_br   <= uc_b_has_br;
        uc_c_hot      <= uc_b_hot;
        uc_c_xpg      <= uc_b_xpg;
        uc_c_br_cond  <= uc_b_br_cond;
        uc_c_br_call  <= uc_b_br_call;
        uc_c_br_ret   <= uc_b_br_ret;
        uc_c_br_ind   <= uc_b_br_ind;
        uc_c_pred_tkn <= uc_b_pred_tkn;
        uc_c_jmp_fold <= uc_b_jmp_fold;
      end

      // (an override of the predictor in UC mode is a case of uc_f2_valid: naming it here led the predictor's late answer to 130 clock enables)
      if (uc_inval_any || uc_f2_valid || (dec_want_uc && dec_pipe_empty)) begin
        uc_b_valid       <= 1'b0;
        uc_b_pend_commit <= 1'b0;
        uc_b_jmp_fold    <= 1'b0;
      end else if (d3_fire) begin
        if (!d3_pkt_cache) begin
          uc_b_valid       <= 1'b0;
          uc_b_pend_commit <= 1'b0;
          uc_b_jmp_fold    <= 1'b0;
        end else if (uc_b_can_fuse) begin
          uc_b_next_pc     <= d3_end_pc;
          uc_b_has_br      <= 1'b1;
          uc_b_br_cond     <= 1'b1;
          uc_b_br_call     <= 1'b0;
          uc_b_br_ret      <= 1'b0;
          uc_b_br_ind      <= 1'b0;
          uc_b_br_pc       <= d3_u[0].pc; // exact Jcc PC for BPU (matches DEC_MODE!)
          uc_b_pred_tkn    <= d3_bpu_tkn;
          uc_b_pred_tgt    <= d3_bpu_tgt;
          uc_b_jmp_fold    <= 1'b0;
          uc_b_pend_commit <= 1'b1;
        end else if (uc_b_can_jmp) begin
          // Zero-uop JMP rel folding: redirect fall_pc straight to static JMP target!
          uc_b_next_pc     <= d3_u[0].imm;
          uc_b_has_br      <= 1'b0;
          uc_b_jmp_fold    <= 1'b1;
          uc_b_pend_commit <= 1'b1;
        end else if (uc_b_can_app) begin
          logic [2:0] nc_b;
          dec_uop_t   last_u;
          nc_b   = uc_b_cnt + d3_n;
          last_u = (d3_n == 3'd3) ? d3_u[2] :
                   (d3_n == 3'd2) ? d3_u[1] : d3_u[0];
          uc_b_cnt         <= nc_b;
          uc_b_next_pc     <= d3_end_pc;
          uc_b_has_br      <= d3_br_valid;
          uc_b_br_cond     <= d3_br_cond;
          uc_b_br_call     <= d3_br_call;
          uc_b_br_ret      <= d3_br_ret;
          uc_b_br_ind      <= d3_br_ind;
          uc_b_br_pc       <= last_u.pc;
          uc_b_pred_tkn    <= d3_bpu_tkn;
          uc_b_pred_tgt    <= d3_bpu_tgt;
          uc_b_jmp_fold    <= 1'b0;
          uc_b_pend_commit <= d3_br_valid || ((nc_b == 3'd4) && !is_fusable_alu(last_u));
        end else begin
          dec_uop_t last_u;
          last_u           = (d3_n == 3'd4) ? d3_u[3] :
                             (d3_n == 3'd3) ? d3_u[2] :
                             (d3_n == 3'd2) ? d3_u[1] : d3_u[0];
          uc_b_valid       <= 1'b1;
          uc_b_start_pc    <= d3_start_pc;
          uc_b_next_pc     <= d3_end_pc;
          uc_b_cnt         <= d3_n;
          uc_b_has_br      <= d3_br_valid;
          uc_b_br_cond     <= d3_br_cond;
          uc_b_br_call     <= d3_br_call;
          uc_b_br_ret      <= d3_br_ret;
          uc_b_br_ind      <= d3_br_ind;
          uc_b_br_pc       <= last_u.pc;
          uc_b_pred_tkn    <= d3_bpu_tkn;
          uc_b_pred_tgt    <= d3_bpu_tgt;
          uc_b_jmp_fold    <= 1'b0;
          uc_b_pend_commit <= d3_br_valid || ((d3_n == 3'd4) && !is_fusable_alu(last_u));
        end
      end else if (uc_b_valid && uc_b_pend_commit) begin
        uc_b_valid       <= 1'b0;
        uc_b_pend_commit <= 1'b0;
        uc_b_jmp_fold    <= 1'b0;
      end

      if (d3_fire && d3_pkt_cache) uc_b_hot <= d3_hot_q || ((uc_b_can_fuse || uc_b_can_jmp || uc_b_can_app) && uc_b_hot);
      if (d3_fire && d3_pkt_cache)
        uc_b_xpg <= d3_xpg_w || ((uc_b_can_fuse || uc_b_can_jmp || uc_b_can_app) && (uc_b_xpg || (d3_lin_lo == 12'd0)));

      // Separate pure-FF data payload update for uc_b_u[0:3] (ZERO dependency on dec_want_uc / uc_f1_hit!)
      if (d3_fire && d3_pkt_cache) begin
        if (uc_b_can_fuse) begin
          dec_uop_t fu;
          fu             = uc_b_last;
          fu.fu          = FU_BR;
          fu.is_branch   = 1'b1;
          fu.is_fused    = 1'b1;
          fu.is_last_uop = 1'b1;
          fu.reads_flags = 1'b0;
          fu.reads_cf    = (uc_b_last.op inside {UOP_INC, UOP_DEC}) && d3_u[0].reads_cf;
          fu.cc          = d3_u[0].cc;
          fu.imm         = d3_u[0].imm;
          fu.fuse_imm    = uc_b_last.imm[15:0];
          // Keep architectural start PC of the fused ALU+Jcc pair (uc_b_last.pc, NOT d3_u[0].pc!)
          // so any ROB-head precise flush/IRQ (SMC, mem_viol, INTR) restarts AT the ALU op
          // rather than jumping mid-pair and skipping CMP/TEST/ADD/SUB!
          fu.pc          = uc_b_last.pc;
          fu.next_pc     = d3_u[0].next_pc;
          if (uc_b_cnt == 3'd4)      uc_b_u[3] <= fu;
          else if (uc_b_cnt == 3'd3) uc_b_u[2] <= fu;
          else if (uc_b_cnt == 3'd2) uc_b_u[1] <= fu;
          else                       uc_b_u[0] <= fu;
        end else if (uc_b_can_jmp) begin
          // Keep uc_b_u[0..3] untouched — trailing JMP rel folded into uc_b_next_pc!
        end else if (uc_b_can_app) begin
          for (int k = 0; k < 3; k++) begin
            if (3'(k) < d3_n) uc_b_u[2'(uc_b_cnt + 3'(k))] <= d3_u[k];
          end
        end else begin
          for (int k = 0; k < 4; k++) uc_b_u[k] <= d3_u[k];
        end
      end

      // ---- 3. D1 -> D2a Advance / Multi-Cycle Emit ----
      // Keep d2_redirect / uc_bpu_override ONLY on 1-bit valid flags (cuts ~700-FF CE/R load!)
      if (!d2_stall) begin
        d2_emit_hi            <= 1'b0;
        rep_st_q              <= 2'd0;
        rep_active_q          <= 1'b0;
        rep_pred_en_q         <= 1'b0;
        rep_rem_q             <= 9'd0;
        if (d2_p0.valid) begin
          rep_single_q      <= 1'b0;
          rep_rinit_v_q     <= 1'b0;
          rep_pred_bypass_q <= 1'b0;
        end
        uc_st_q               <= 3'd0;
        uc_cnt_q              <= 5'd0;
        d2_br.bpu_done        <= 1'b0;
        d2_br.valid_pkt       <= !d2_redirect && d1_v0;
        d2_br.br_valid        <= !d2_redirect && d1_v0 && s0_br && !d1_hammock;
        d2_br.is_hammock      <= !d2_redirect && d1_hammock;
        d2_br.false_ftb_trunc <= !d2_redirect && d1_false_ftb_trunc;
        d2_br.consumed        <= d1_consumed;
        d2_br.c0              <= '{rem: cm_rem0_q, off: cm_off0_q, len: cm[cm_head].len,
                                   fetch_pc: cm[cm_head].fetch_pc,
                                   pred_taken: cm[cm_head].pred_taken,
                                   pred_target: cm[cm_head].pred_target,
                                   hot: cm[cm_head].hot};
        d2_br.c1              <= '{rem: cm[cm_head + 2'd1].len, off: 4'd0, len: cm[cm_head + 2'd1].len,
                                   fetch_pc: cm[cm_head + 2'd1].fetch_pc,
                                   pred_taken: cm[cm_head + 2'd1].pred_taken,
                                   pred_target: cm[cm_head + 2'd1].pred_target,
                                   hot: cm[cm_head + 2'd1].hot};
        d2_br.c2              <= '{rem: cm[cm_head + 2'd2].len, off: 4'd0, len: cm[cm_head + 2'd2].len,
                                   fetch_pc: cm[cm_head + 2'd2].fetch_pc,
                                   pred_taken: cm[cm_head + 2'd2].pred_taken,
                                   pred_target: cm[cm_head + 2'd2].pred_target,
                                   hot: cm[cm_head + 2'd2].hot};
        d2_br.trunc_pc        <= d1_pfx_acc_q.active ? d1_pfx_acc_q.orig_pc : ibuf_pc;
        d2_br.trunc_fpc       <= last_cm_fpc;
        d2_br.br_rel          <= s0_brel;
        d2_br.is_cond         <= s0_brc;
        d2_br.is_call         <= s0_brcall;
        d2_br.is_ret          <= s0_brret;
        d2_br.is_ind          <= s0_brind;

        d2_p0.valid        <= !d2_redirect && d1_v0;
        d2_no_uc_q         <= (!d2_redirect && d1_v0) ? (uc_inval_any || ibuf_no_uc_q) : 1'b0;
        d2_pfx_hot_q       <= d1_pfx_acc_q.hot;
        d2_lock_q          <= (d1_pfx_acc_q.active && d1_lock_q) || ib_pf0[0] || (ibuf_pa[0] && ib_pf0[1]);
        d2_pk_q            <= d1_pfx_acc_q.active ? d1_pk_q : 3'd0;
        d2_p0.pc           <= d1_pfx_acc_q.active ? d1_pfx_acc_q.orig_pc : ibuf_pc;
        rp_e_q             <= rp_mem_d[rp_ix(dec_pre_pc)];
        rh_e_q             <= rh_mem_d[rh_ix(dec_pre_pc, hs_now)];
        rh_tag_q           <= rh_tag(dec_pre_pc, hs_now);
        d2_p0.next_pc      <= d1_pc0_next;
        d2_p0.pfx_66       <= s0_p66;
        d2_p0.pfx_67       <= s0_p67;
        d2_p0.pfx_rep      <= s0_prep;
        d2_p0.pfx_f2       <= s0_pf2;
        d2_p0.seg_ovr      <= s0_pseg;
        d2_p0.is_0f        <= s0_0f;
        d2_p0.op           <= s0_op;
        d2_p0.has_modrm    <= s0_hmrm;
        d2_p0.modrm        <= s0_mrm;
        d2_p0.has_sib      <= s0_hsib;
        d2_p0.sib          <= s0_sib;
        d2_p0.disp         <= s0_disp;
        d2_p0.imm          <= s0_imm;
        d2_p0.pred_taken   <= 1'b0;
        d2_p0.pred_target  <= d1_pc0_next;
        d2_p0.pred_br_tag  <= '0;

        d2_p1.valid        <= !d2_redirect && d1_v1;
        d2_p1.pc           <= d1_pc0_next;
        d2_p1.next_pc      <= d1_pc1_next;
        d2_p1.pfx_66       <= s1_p66;
        d2_p1.pfx_67       <= 1'b0;
        d2_p1.pfx_rep      <= s1_prep;
        d2_p1.pfx_f2       <= s1_pf2;
        d2_p1.seg_ovr      <= s1_pseg;
        d2_p1.is_0f        <= s1_0f;
        d2_p1.op           <= s1_op;
        d2_p1.has_modrm    <= s1_hmrm;
        d2_p1.modrm        <= s1_mrm;
        d2_p1.has_sib      <= s1_hsib;
        d2_p1.sib          <= s1_sib;
        d2_p1.disp         <= s1_disp;
        d2_p1.imm          <= s1_imm;
        d2_p1.pred_taken   <= 1'b0;
        d2_p1.pred_target  <= d1_pc1_next;
        d2_p1.pred_br_tag  <= '0;
      end else begin
        // D2a held (either d3_stall or multi-cycle emit needs_hi)
        if (uc_inval_any && d2_p0.valid) d2_no_uc_q <= 1'b1;
        if (!d2_br.bpu_done) begin
          d2_br.bpu_done     <= 1'b1;
          d2_p0.pred_taken   <= eff_bpu_tkn;
          d2_p0.pred_target  <= eff_bpu_tgt;
          d2_p0.pred_br_tag  <= eff_bpu_tag;
        end
        if (!d3_stall && d2_needs_hi) begin
          d2_emit_hi <= 1'b1;
        end
        if (d2_is_ucode && !d3_stall) begin
          uc_st_q  <= uc_next_st;
          uc_cnt_q <= uc_next_cnt;
        end
        if (d2_is_rep) begin
          if (!d3_stall) begin
            rep_active_q  <= 1'b1;
            rep_pred_en_q <= eff_rep_pred;
            if (rep_use_4x && !rep_is_copy) begin
              rep_st_q  <= (rep_st_q == 2'd0) ? 2'd1 : 2'd0;
              rep_rem_q <= (rep_st_q == 2'd1) ? (eff_rep_rem - 9'd4) : eff_rep_rem;
            end else if (rep_use_4x && rep_is_copy) begin
              if (rep_st_q == 2'd3) begin
                rep_st_q  <= (eff_rep_pred && (eff_rep_rem <= 9'd7)) ? 2'd0 : 2'd1;
                rep_rem_q <= eff_rep_rem - 9'd4;
              end else begin
                rep_st_q  <= rep_st_q + 2'd1;
                rep_rem_q <= eff_rep_rem;
              end
            end else if (!rep_is_copy) begin
              rep_st_q  <= 2'd0;
              rep_rem_q <= eff_rep_rem - 9'd1;
            end else begin
              rep_st_q  <= (rep_st_q == 2'd0) ? 2'd1 : 2'd0;
              rep_rem_q <= (rep_st_q == 2'd1) ? (eff_rep_rem - 9'd1) : eff_rep_rem;
            end
          end
        end
      end

      // ---- 4. Pre-Aligned `ibuf` + Circular `cm` + Circular `fb_q` + F1/F2 + UC Mode ----
      // In UC_MODE (uc_bpu_override), legacy dec pipe is already empty -> cut 50+ FF reset fanout!
      if (uc_bpu_override) begin
        uc_f2_valid <= 1'b0;
      end else if (d2_redirect) begin
        uc_mode_q            <= 1'b1;
        uc_f2_valid          <= 1'b0;
        f2_meta_valid        <= 1'b0;
        f1_came_from_taken_q <= 1'b0;
        fb_head              <= 2'd0;
        fb_tail              <= 2'd0;
        fb_cnt               <= 3'd0;
        fb_no_uc_q           <= 4'd0;
        ibuf_no_uc_q         <= 1'b0;
        ibuf_cnt             <= 6'd0;
        ibuf_has_taken       <= 1'b0;
        d1_pfx_acc_q         <= '{active: 1'b0, has_66: 1'b0, has_67: 1'b0, has_f3: 1'b0, has_f2: 1'b0, seg: 3'd7, orig_pc: 32'd0, hot: 1'b0};
        cm_head              <= 2'd0;
        cm_tail              <= 2'd0;
        cm_cnt               <= 3'd0;
      end else if (uc_mode_q) begin
        // UC_MODE: 3-wide BRAM uop_cache streaming (legacy pipeline is guaranteed empty!)
        // (There is no override in this branch. Asking for it again, with uc_f1_miss and f1_uc_miss_req, made the late direction a data input of these flags.)
        if (uc_f1_raw_req) begin
          uc_f2_valid <= 1'b1;
        end else if (uc_f1_raw_miss) begin
          uc_mode_q   <= 1'b0;
          uc_f2_valid <= 1'b0;
          if (!l1i_miss_busy && if_tlb_ok) begin
            f2_meta_valid        <= 1'b1;
            f1_came_from_taken_q <= f1_use_ftb;
          end else begin
            f2_meta_valid        <= 1'b0;
            f1_came_from_taken_q <= 1'b0;
          end
        end else begin
          uc_f2_valid <= 1'b0;
        end
      end else begin
        uc_f2_valid <= 1'b0;

        if (f2_byp_ibuf_c) begin
          ibuf_cnt       <= {1'b0, f2_new.len};
          ibuf_has_taken <= f2_new.pred_taken;
          ibuf_no_uc_q   <= uc_inval_any;
          cm_head        <= cm_tail;
          cm_tail        <= cm_tail + 2'd1;
          cm_cnt         <= 3'd1;
        end else begin
          // Single 16:1 MUX from pure-FF parallel table (dedicated d1_sh_cm cuts fo=688!)
          cm_head        <= cm_head_lut[d1_sh_cm];
          cm_tail        <= cm_tail + ibuf_pop_cnt;
          cm_cnt         <= cm_cnt_lut[d1_sh_cm];
          ibuf_cnt       <= ibuf_cnt_lut[d1_sh_cm];
          ibuf_has_taken <= ibuf_ht_lut[d1_sh_cm];
          // (The flag of an empty buffer means nothing: it is looked at only together with an instruction, and dropped here. So it does not depend on the
          // number of bytes the decoder takes out.)
          ibuf_no_uc_q <= uc_inval_any || (ibuf_no_uc_q && (ibuf_cnt != 6'd0)) ||
                          ((ibuf_pop_cnt >= 2'd1) && fb_no_uc_q[fb_head]) ||
                          ((ibuf_pop_cnt == 2'd2) && fb_no_uc_q[fb_head + 2'd1]);
          if (d1_peel_go) begin
            d1_pfx_acc_q.active  <= 1'b1;
            d1_pfx_acc_q.orig_pc <= d1_pfx_acc_q.active ? d1_pfx_acc_q.orig_pc : ibuf_pc;
            d1_pfx_acc_q.has_66  <= d1_pfx_acc_q.has_66 || ib_p66[0] || ib_p66[1];
            d1_pfx_acc_q.has_67  <= d1_pfx_acc_q.has_67 || ib_p67[0] || ib_p67[1];
            d1_pfx_acc_q.has_f3  <= d1_pfx_acc_q.has_f3 || ib_pf3[0] || ib_pf3[1];
            d1_pfx_acc_q.has_f2  <= d1_pfx_acc_q.has_f2 || ib_pf2[0] || ib_pf2[1];
            d1_pfx_acc_q.hot     <= d1_pfx_acc_q.hot || cm[cm_head].hot || ((cm_cnt > 3'd1) && cm[cm_head + 2'd1].hot);
            if (ib_pseg[1] != 3'd7)      d1_pfx_acc_q.seg <= ib_pseg[1];
            else if (ib_pseg[0] != 3'd7) d1_pfx_acc_q.seg <= ib_pseg[0];
          end else if (d1_adv) begin
            d1_pfx_acc_q <= '{active: 1'b0, has_66: 1'b0, has_67: 1'b0, has_f3: 1'b0, has_f2: 1'b0, seg: 3'd7, orig_pc: 32'd0, hot: 1'b0};
          end
        end

        // fb_q[fb_tail] data payload written below outside redirect tree (kills 980-FF CE path!)
        if (uc_inval_any)
          fb_no_uc_q <= 4'hF;
        else if (fb_push_c && !f2_byp_ibuf_c)
          fb_no_uc_q[fb_tail] <= 1'b0;
        if (fb_push_c && !f2_byp_ibuf_c) begin
          fb_tail <= fb_tail + 2'd1;
        end else if (l1i_f2_valid && f2_meta_valid && !l1i_f2_hit) begin
          f2_meta_valid        <= 1'b0;
          f1_came_from_taken_q <= 1'b0;
        end
        fb_head <= fb_head + ibuf_pop_cnt;
        fb_cnt  <= fb_cnt + {2'b0, (fb_push_c && !f2_byp_ibuf_c)} - {1'b0, ibuf_pop_cnt};

        // F1 advance (or clean switch back to UC_MODE on taken target!)
        // Note: d2_redirect & uc_bpu_override already handled in outer if/else -> ZERO BPU path here!
        if (dec_want_uc && dec_pipe_empty) begin
          uc_mode_q            <= 1'b1;
          f1_came_from_taken_q <= 1'b0;
        end else if (!(l1i_f2_valid && f2_meta_valid && !l1i_f2_hit)) begin
          if (!dec_want_uc && !uc_f1_stale && !l1i_miss_busy && if_tlb_ok && (fb_cnt < 3'd3) && ((fb_cnt + {2'b0, f2_meta_valid}) < 3'd4)) begin
            f2_meta_valid        <= 1'b1;
            f1_came_from_taken_q <= f1_use_ftb;
          end else if (l1i_f2_valid && l1i_f2_hit) begin
            f2_meta_valid        <= 1'b0;
          end
        end
      end

      // Pure-FF-gated fb_q / cm / ibuf payload writes (ZERO path from bpu_d_override / d2_redirect!)
      // On redirect, fb_cnt/cm_cnt/ibuf_cnt reset to 0 so overwriting stale entries is harmless.
      if (!uc_mode_q) begin
        logic f2_byp_p;
        f2_byp_p = l1i_f2_valid && f2_meta_valid && l1i_f2_hit && (fb_cnt == 3'd0) && (ibuf_cnt == 6'd0);
        if (fb_cnt != 3'd4) fb_q[fb_tail] <= f2_new;
        if (f2_byp_p) begin
          ibuf_b[15:0]    <= f2_new.bytes;
          ibuf_pa[15:0]   <= f2_new.pfx_any;
          ibuf_0f[15:0]   <= f2_new.is_0f;
          ibuf_mrm[15:0]  <= f2_new.mrm_1b;
          cm[cm_tail]     <= '{len: f2_new.len, fetch_pc: f2_new.fetch_pc,
                               pred_taken: f2_new.pred_taken, pred_target: f2_new.pred_target, hot: f2_new.hot};
          cm_rem0_q       <= f2_new.len;
          cm_off0_q       <= 4'd0;
        end else begin
          ibuf_b    <= ibuf_next_b;
          ibuf_pa   <= ibuf_next_pa;
          ibuf_0f   <= ibuf_next_0f;
          ibuf_mrm  <= ibuf_next_mrm;
          cm_rem0_q <= cm_rem0_lut[d1_sh_cm];
          cm_off0_q <= cm_off0_lut[d1_sh_cm];
          if (cm_cnt < 3'd4)
            cm[cm_tail]        <= '{len: fh.len, fetch_pc: fh.fetch_pc,
                                    pred_taken: fh.pred_taken, pred_target: fh.pred_target, hot: fh.hot};
          if (cm_cnt < 3'd3)
            cm[cm_tail + 2'd1] <= '{len: fh1.len, fetch_pc: fh1.fetch_pc,
                                    pred_taken: fh1.pred_taken, pred_target: fh1.pred_target, hot: fh1.hot};
        end
      end
    end
    // Dedicated flat 0-CE payload updates (f1_pc, f1_set_q and ibuf_pc: at the top)
    if (!rst) begin
      f2_meta_pc          <= eff_f1_pc;
      f2_meta_len         <= f1_chunk_len;
      f2_meta_pred_taken  <= f1_use_ftb;
      f2_meta_pred_target <= bpu_f1_pred_target;
      uc_f2_idx           <= uc_f1_idx;
      uc_f2_pred_tkn      <= uc_f1_pred_tkn;
      uc_f2_pred_tgt      <= uc_f1_pred_tgt;
      uc_f2_fall_pc       <= uc_f1_fall_pc;
      uc_f2_has_br        <= uc_f1_has_br;
      uc_f2_br_is_cond    <= uc_f1_br_is_cond;
      uc_f2_br_is_call    <= uc_f1_br_is_call;
      uc_f2_br_is_ret     <= uc_f1_br_is_ret;
      uc_f2_br_is_ind     <= uc_f1_br_is_ind;
      uc_f2_br_pc         <= uc_f1_br_pc;
    end
    // The address of an instruction whose prefixes are taken out alone. It is read only while 'active' is set, so it follows ibuf_pc until then and depends
    // on nothing else (this last assignment counts, not the zeros above: they made a reset of the predictor's late redirect).
    d1_pfx_acc_q.orig_pc <= d1_pfx_acc_q.active ? d1_pfx_acc_q.orig_pc : ibuf_pc;
  end

  always_ff @(posedge clk) if (d1_peel_go) begin
    d1_lock_q <= (d1_pfx_acc_q.active && d1_lock_q) || (|ib_pf0);
    d1_pk_q   <= !d1_pfx_acc_q.active ? 3'd1 : (&d1_pk_q) ? 3'd7 : d1_pk_q + 3'd1;
  end

  // Dedicated reset-free 4-bank 1R1W LUTRAM write block for Uop Queue (`uq_b0..b3`) + 4-bank `uq_meta_b0..b3`
  always_ff @(posedge clk) begin
    if (!rst && !redirect_valid && (uq_push_n != 3'd0)) begin
      logic [1:0] ut_hi, ut_hi_p1, ut_lo, l0, l1, l2, l3;
      logic [1:0] wa0, wa1, wa2;
      ut_hi    = uq_tail[3:2];
      ut_hi_p1 = ut_hi + 2'd1;
      ut_lo    = uq_tail[1:0];
      l0       = 2'd0 - ut_lo;
      l1       = 2'd1 - ut_lo;
      l2       = 2'd2 - ut_lo;
      l3       = 2'd3 - ut_lo;
      wa0      = (2'd0 < ut_lo) ? ut_hi_p1 : ut_hi;
      wa1      = (2'd1 < ut_lo) ? ut_hi_p1 : ut_hi;
      wa2      = (2'd2 < ut_lo) ? ut_hi_p1 : ut_hi;
      if ({1'b0, l0} < uq_push_n) begin
        uq_b0[wa0]      <= uq_din(uq_push_u[l0], uq_dir);
        uq_meta_b0[wa0] <= calc_uq_meta(uq_push_u[l0]);
      end
      if ({1'b0, l1} < uq_push_n) begin
        uq_b1[wa1]      <= uq_din(uq_push_u[l1], uq_dir);
        uq_meta_b1[wa1] <= calc_uq_meta(uq_push_u[l1]);
      end
      if ({1'b0, l2} < uq_push_n) begin
        uq_b2[wa2]      <= uq_din(uq_push_u[l2], uq_dir);
        uq_meta_b2[wa2] <= calc_uq_meta(uq_push_u[l2]);
      end
      if ({1'b0, l3} < uq_push_n) begin
        uq_b3[ut_hi]      <= uq_din(uq_push_u[l3], uq_dir);
        uq_meta_b3[ut_hi] <= calc_uq_meta(uq_push_u[l3]);
      end
    end
  end

`ifdef PERF_PROBE
  `include "perf_probe_fe.svh"
`endif

endmodule
