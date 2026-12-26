// ============================================================================
// x86_k62_top.sv — Top-Level Clean-Slate Superscalar OoO x86-32 + ext80 x87 Core
// Target: Xilinx Kintex UltraScale+ XCKU5P (xcku5p-ffvb676-2-i) @ 200-250 MHz
// Hierarchy:
//   - Two-level BPU (128-entry FTB + 4096-entry GShare + 16-entry RAS + 64-entry ITB)
//   - 32 KiB 2-way BRAM L1I + 32 KiB 2-way BRAM L1D (dual-ported Ld + St commit)
//   - 1 MiB 4-way On-Chip URAM288 L2 Cache (32 URAM288 + 16 RAMB36E2)
//   - 2-wide parallel x86-32 + x87 Frontend -> 12-entry Uop Queue
//   - 3-wide OoO Backend (32 ROB, 64 Int PRF, 32 ext80 FP PRF, 8 Branch Checkpoints)
//   - 4 Execution Ports: ALU0+BR | ALU1+DSP48E2 Mul/Radix-4 Div | OoO LSU | Full-Clock ext80 FPU
// ============================================================================
module x86_k62_top #(
  parameter bit SYS_MODE_CONST  = 1'b0,
  parameter bit SYS_MODE_VAL    = 1'b0,
  parameter bit ENABLE_INIT_DBG = 1'b1
) (
  input  logic         clk,
  input  logic         rst,
  input  logic         warm_rst,       // Warm CPU reset (0x64 0xFE / 0x92): resets core, preserves dirty L1D/L2!
  input  logic [31:0]  entry_pc,
  input  logic [31:0]  init_esp,
  input  logic         cfg_cs_d_mode,
  input  logic         cfg_ss_b_mode,
  input  logic [31:0]  cfg_es_base,
  input  logic [31:0]  cfg_cs_base,
  input  logic [31:0]  cfg_ss_base,
  input  logic [31:0]  cfg_ds_base,
  input  logic [31:0]  cfg_fs_base,
  input  logic [31:0]  cfg_gs_base,
  // Protected-Mode / System Mode & External PC Controls (default 0 for flat benchmarks)
  input  logic         sys_mode,
  input  logic         ext_intr,
  input  logic [7:0]   ext_intr_vec,
  input  logic         ext_nmi,
  input  logic         ext_a20m,
  output logic         ext_inta,
  // External Port I/O Bus (when ext_io_en=1; else internal PIT stub handles port 0x40/0x43)
  input  logic         ext_io_en,
  output logic         ext_io_rd,
  output logic         ext_io_wr,
  output logic [15:0]  ext_io_port,
  output logic [1:0]   ext_io_width,
  output logic [31:0]  ext_io_wdata,
  input  logic [31:0]  ext_io_rdata,
  input  logic         ext_io_ack,
  // External Uncached MMIO Bus (when ext_mmio_en=1: VGA 0xA0000-BFFFF & PCI/S3 >= 0xC000_0000)
  input  logic         ext_mmio_en,
  output logic         ext_mmio_req,
  output logic         ext_mmio_wr,
  output logic [31:0]  ext_mmio_addr,
  output logic [31:0]  ext_mmio_wdata,
  output logic [3:0]   ext_mmio_be,
  input  logic         ext_mmio_ack,
  input  logic [31:0]  ext_mmio_rdata,
  // Posted LFB write port (registered; no handshake: ext_lfb_rdy = room for at least 4 more writes)
  input  logic         ext_lfb_en,
  input  logic [11:0]  ext_lfb_tag,
  input  logic         ext_lfb_4m = 1'b0,   // the window has 4 MB: tag bits [11:2] count
  input  logic         ext_lfb_rdy,
  output logic         ext_lfb_v,
  output logic [21:2]  ext_lfb_addr,
  output logic [31:0]  ext_lfb_wdata,
  output logic [3:0]   ext_lfb_be,
  // Writes into the window at A0000-BFFFF go the same way while ext_win_en (ext_lfb_win: this is one, address bits 16-2); order is kept
  input  logic         ext_win_en = 1'b0,
  output logic         ext_lfb_win,
  // ... and writes to the registers of the card's drawing engine (ext_lfb_tag's 64 MB + 16 MB, 64 KB; address bits 15-2) while ext_eng_en
  input  logic         ext_eng_en = 1'b0,
  output logic         ext_lfb_eng,
  // ... and writes into the 16 MB at ext_vd_tag (Voodoo) while ext_vd_en: ext_vd_v instead of ext_lfb_v, address bits 23-2 (22 and 23 in ext_vd_addr_hi); ext_vd_rdy = room for at least 4 more
  input  logic         ext_vd_en = 1'b0,
  input  logic [7:0]   ext_vd_tag = 8'd0,
  input  logic         ext_vd_rdy = 1'b0,
  output logic         ext_vd_v,
  output logic [23:22] ext_vd_addr_hi,
  // Line reads of the LFB window (lfb_rbuf): a pulse after the posted writes before it, then 4 rows of 8 bytes, beginning with ext_lfb_rrow
  input  logic         ext_lfb_rd_en = 1'b0,
  output logic         ext_lfb_rreq,
  output logic [21:5]  ext_lfb_rline,
  output logic [1:0]   ext_lfb_rrow,
  input  logic         ext_lfb_rv = 1'b0,
  input  logic [63:0]  ext_lfb_rdata = 64'd0,
  // Coherent DMA Snoop Port (for SB16 8237 DMA / Floppy DMA -> coherent L1D/L2!)
  input  logic         dma_req,
  input  logic         dma_wr,
  input  logic [31:0]  dma_addr,
  input  logic [31:0]  dma_wdata,
  input  logic [3:0]   dma_be,
  output logic         dma_ack,
  output logic [31:0]  dma_rdata,
  // Optional 1-cycle Architectural State Injection (for 86Box JSON single-step harness)
  input  logic         init_we,
  input  logic         init_gpr_en,
  input  logic         dbg_step_mode,
  input  logic [31:0]  init_eax,
  input  logic [31:0]  init_ecx,
  input  logic [31:0]  init_edx,
  input  logic [31:0]  init_ebx,
  input  logic [31:0]  init_ebp,
  input  logic [31:0]  init_esi,
  input  logic [31:0]  init_edi,
  input  logic [31:0]  init_cr0,
  input  logic [31:0]  init_cr3,
  input  logic [31:0]  init_eflags,
  input  logic [31:0]  init_gdtr_base,
  input  logic [15:0]  init_gdtr_lim,
  input  logic [31:0]  init_idtr_base,
  input  logic [15:0]  init_idtr_lim,
  input  logic [15:0]  init_seg_sel   [0:5],
  input  logic [31:0]  init_seg_base  [0:5],
  input  logic [19:0]  init_seg_lim   [0:5],
  input  logic [15:0]  init_seg_flags [0:5],
  input  logic [15:0]  init_ldtr_sel,
  input  logic [31:0]  init_ldtr_base,
  input  logic [19:0]  init_ldtr_lim,
  input  logic [15:0]  init_ldtr_flags,
  input  logic [15:0]  init_tr_sel,
  input  logic [31:0]  init_tr_base,
  input  logic [19:0]  init_tr_lim,
  input  logic [15:0]  init_tr_flags,

  // External Backing Memory (DDR4 / System RAM) 256-bit Cache Line Port
  output logic         mem_req,
  output logic         mem_wr,
  output logic [31:5]  mem_addr,
  output logic [255:0] mem_wdata,
  input  logic         mem_ack,
  input  logic [255:0] mem_rdata,
  input  logic         mem_pipe_en,
  input  logic         mem_cmd_ack,
  input  logic         mem_rd_valid,

  // Status & Architectural Registers
  output logic         halted,
  output logic [31:0]  arch_eax,
  output logic [31:0]  arch_ecx,
  output logic [31:0]  arch_edx,
  output logic [31:0]  arch_ebx,
  output logic [31:0]  arch_esp,
  output logic [31:0]  arch_ebp,
  output logic [31:0]  arch_esi,
  output logic [31:0]  arch_edi,
  output logic [31:0]  arch_eflags,
  output logic [31:0]  arch_cr0,
  output logic [31:0]  arch_cr2,
  output logic [31:0]  arch_cr3,
  output logic [31:0]  arch_cr4,
  output logic [1:0]   arch_cpl,
  output logic [15:0]  arch_seg_sel   [0:5],
  output logic [31:0]  arch_seg_base  [0:5],
  output logic [19:0]  arch_seg_lim   [0:5],
  output logic [15:0]  arch_seg_flags [0:5],
  output logic [15:0]  arch_ldtr_sel,
  output logic [31:0]  arch_ldtr_base,
  output logic [19:0]  arch_ldtr_lim,
  output logic [15:0]  arch_ldtr_flags,
  output logic [15:0]  arch_tr_sel,
  output logic [31:0]  arch_tr_base,
  output logic [19:0]  arch_tr_lim,
  output logic [15:0]  arch_tr_flags,
  output logic [31:0]  arch_gdtr_base,
  output logic [15:0]  arch_gdtr_lim,
  output logic [31:0]  arch_idtr_base,
  output logic [15:0]  arch_idtr_lim,

  // Debug / Trace Retire Signals (for lockstep & 86Box JSON verification)
  output logic [2:0]   dbg_ret_insn_v,
  output logic [31:0]  dbg_ret_insn_pc0,
  output logic [31:0]  dbg_ret_insn_pc1,
  output logic [31:0]  dbg_ret_insn_pc2,
  output logic [31:0]  dbg_last_ret_next_pc,
  output logic         dbg_step_done,
  output logic         dbg_sq_empty,
  output logic         dbg_st_commit_v,
  output logic [31:0]  dbg_st_commit_addr,
  output logic [31:0]  dbg_st_commit_wdata,
  output logic [3:0]   dbg_st_commit_be,
  output logic [31:0]  dbg_st_commit_hi_wdata,
  output logic [3:0]   dbg_st_commit_hi_be,
  output logic         dbg_sys_done,
  output logic         dbg_sys_faulted,
  output logic [4:0]   dbg_sys_fault_vec,
  output logic [15:0]  dbg_sys_fault_err,
  output logic [31:0]  dbg_sys_done_eip,
  output logic [31:0]  dbg_f1_pc,
  output logic [2:0]   dbg_fb_cnt,
  output logic [3:0]   dbg_uq_cnt,
  output logic [x86_k62_pkg::ROB_BITS:0] dbg_rob_cnt,
  output logic [31:0]  dbg_rob_head_pc,
  output logic [6:0]   dbg_rob_head_op,

  // Performance Counters
  output logic [31:0]  cnt_cycles,
  output logic [31:0]  cnt_retired_insns,
  output logic [31:0]  cnt_retired_uops,
  output logic [31:0]  cnt_branches,
  output logic [31:0]  cnt_mispredicts,
  output logic [31:0]  cnt_fp_ops,
  output logic [31:0]  cnt_l1i_hits,
  output logic [31:0]  cnt_l1i_misses,
  output logic [31:0]  cnt_l1d_ld_hits,
  output logic [31:0]  cnt_l1d_ld_misses,
  output logic [31:0]  cnt_l1d_st_hits,
  output logic [31:0]  cnt_l1d_st_misses,
  output logic [31:0]  cnt_l2_hits,
  output logic [31:0]  cnt_l2_misses,
  output logic [31:0]  cnt_sq_forwards,
  // Hardware PMU 1-bit Cycle/Event Probes (v6.2, zero critical-path cost!)
  output logic         pmu_l1d_miss_cyc,
  output logic         pmu_hum_hit,
  output logic         pmu_l2_miss_cyc,
  output logic         pmu_tlb_walk_busy,
  output logic         pmu_uc_hit_cyc,
  output logic         pmu_flush_cyc,
  output logic [6:0]   pmu_flush_vec
);
  import x86_k62_pkg::*;

  // --------------------------------------------------------------------------
  // Internal Interconnects
  // --------------------------------------------------------------------------
  // Frontend <-> BPU
  logic [31:0]        bpu_f1_pc;
  logic               bpu_f1_ftb_hit, bpu_f1_pred_taken;
  logic [31:0]        bpu_f1_pred_target;
  logic [3:0]         bpu_f1_pred_end_off;
  logic               bpu_pre_en;
  logic [31:0]        bpu_pre_pc;
  bpu_x_t             bpu_pre_xa, bpu_pre_xb;
  logic               bpu_d_br_valid, bpu_d_uc_br, bpu_d_snap_req, bpu_d_ftb_ok, bpu_d_ftb_clear;
  logic [31:0]        bpu_d_br_pc, bpu_d_fetch_pc;
  logic [3:0]         bpu_d_br_end_off;
  logic               bpu_d_is_cond, bpu_d_is_call, bpu_d_is_ret, bpu_d_is_ind;
  logic [31:0]        bpu_d_direct_target, bpu_d_next_pc;
  logic               bpu_d_f1_pred_taken;
  logic [31:0]        bpu_d_f1_pred_target;
  logic               bpu_d_pred_taken;
  logic               bpu_d_dir_known, bpu_d_dir_val, bpu_d_dir_cnt, bpu_d_ovr_tkn, bpu_d_ovr_not;
  logic [31:0]        bpu_d_pred_target, bpu_d_tgt_taken;
  logic [BR_TAG_BITS-1:0] bpu_d_br_tag;

  // Frontend <-> L1I
  logic               l1i_f1_req;
  logic [31:0]        l1i_f1_addr;
  logic               l1i_f2_valid, l1i_f2_hit;
  logic [255:0]       l1i_f2_line;
  logic [95:0]        l1i_f2_pd;
  logic [31:0]        l1i_f2_addr;
  logic               l1i_miss_busy, l1i_refill_busy;
  logic               smc_inval_pulse, l1i_evict_inval;
  logic               smc_hot_pulse, l1i_f2_hot;   // stores into marked lines (code that is changed again and again)
  logic [3:0]         l1i_meta_we;
  logic               l1i_miss_active, uc_cam_evict_inval, ev_snoop_hit, lsu_sq_hits_ic;
  logic [8:0]         l1i_meta_wi;
  logic [18:0]        l1i_meta_wd;
  logic [31:5]        l1i_miss_line, l1i_evict_line;
  wire                smc_any_snoop_pulse = smc_inval_pulse || ev_snoop_hit;
  logic               bpu_mode_flush, bpu_arch_restore, bpu_sys_redir, ret_br_valid;
  logic [BR_TAG_BITS-1:0] ret_br_tag;

  // L1I/L1D <-> L2 URAM Cache
  logic               l1i_l2_req, l1i_l2_ack, l1i_dc_req;
  logic [31:5]        l1i_l2_addr;
  logic [255:0]       l1i_l2_rdata;

  logic               l1d_l2_req, l1d_l2_wr, l1d_l2_is_pf, l1d_l2_ack, l1d_l2_ack_may, l1d_l2_pf_miss;
  logic [31:5]        l1d_l2_addr;
  logic [255:0]       l1d_l2_wdata, l1d_l2_rdata;

  logic               smc_snoop_valid;
  logic [31:5]        smc_snoop_line_addr;
  logic               l1d_ic_checked, l1d_ic_hit_ack;
  logic [255:0]       l1d_ic_rdata;
  logic               smc_full_flush, smc_uc_inval, sq_smc_inval;
  logic               uc_ctx_switch;
  // Segment loads in the pipeline: backend <-> descriptor cache (system unit), store addresses <- load/store unit
  logic [15:0]        sl_sel;
  logic               sl_is_ss, sl_ok, seg_kill, seg_ci_valid, stk_valid;
  seg_desc_t          sl_desc, seg_ci_desc;
  logic [2:0]         seg_ci_idx;
  logic [5:0]         seg_dirty, seg_sync_ack;
  logic [31:5]        stk_line0, stk_line1;
  logic               mmu_itlb_chg;
  logic [6:0]         bpu_ctx_gen;
  logic [7:0]         bpu_hist;
  logic [31:0]        bpu_ras_top;
  logic [2:0]         sq_smc_next;

  // Frontend <-> Backend
  dec_uop_t           uq_uops [0:2];
  uq_meta_t           uq_meta [0:2];
  logic [1:0]         uq_pop_cnt;
  logic               redirect_valid;
  logic [31:0]        redirect_pc;
  logic               redirect_rep_1x;
  logic               redirect_rep_bypass;
  logic               redirect_rep_rem_v;
  logic [1:0]         redirect_rep_rem;
  logic               rep_train_v;
  logic [31:0]        rep_train_pc;
  logic [8:0]         rep_train_cnt;
  logic [63:0]        sys_tsc_out;
  br_res_t            ex_br;
  logic               df_flag;

  // Backend <-> LSU
  logic               lsu_flush;
  flush_rng_t         lsu_flush_rng, fpu_flush_rng;
  logic [LQ_PB-1:0]   lsu_ckpt_lq_tail, cur_lq_tail;
  logic [SQ_BITS:0]   lsu_ckpt_sq_tail, cur_sq_tail;
  logic [2:0]         alloc_ld_en, alloc_st_en;
  logic [ROB_BITS-1:0] alloc_ld_rob [0:2], alloc_st_rob [0:2];
  logic [7:0]         alloc_ld_pc_hash [0:2];
  uop_op_t            alloc_ld_op [0:2];
  width_t             alloc_ld_w [0:2], alloc_st_w [0:2];
  logic [3:0]         alloc_ld_cc [0:2];
  logic [PRF_BITS-1:0] alloc_ld_prd [0:2];
  logic               alloc_ld_prd_en [0:2];
  logic [FPRF_BITS-1:0] alloc_ld_fprd [0:2];
  logic               alloc_ld_fprd_en [0:2];
  logic [LQ_BITS-1:0] alloc_lq_idx [0:2];
  logic [SQ_BITS-1:0] alloc_sq_idx [0:2];
  logic [LQ_BITS:0]   lq_free_cnt;
  logic [SQ_BITS:0]   sq_free_cnt;

  logic               agu_ld_en, agu_ld_valid, agu_st_en, agu_st_valid;
  logic [LQ_BITS-1:0] agu_ld_lq_idx;
  logic [SQ_BITS-1:0] agu_st_sq_idx;
  logic [31:0]        agu_ld_addr, agu_st_addr, agu_st_addr_px, agu_st_wdata;
  logic               agu_st_fpd, fps_v, fps_w64, fps_ev_v;
  logic [ROB_BITS-1:0] fps_rob;
  logic [SQ_BITS-1:0] fps_idx, fps_ev_idx;
  logic [63:0]        fps_data;
  logic [27:0]        agu_ld_addr_hi_p1;
  logic [19:0]        agu_ld_pfn1, agu_st_pfn1;
  logic               agu_ld_cross, agu_st_cross;
  logic [1:0]         ret_st_cnt, ret_ld_cnt;
  logic               st_ready_valid;
  logic [ROB_BITS-1:0] st_ready_rob;
  logic               viol_chk_busy, mem_viol_valid;
  logic [ROB_BITS-1:0] viol_chk_rob, mem_viol_rob;
  logic               ld_wake_v, ld_s1_will_wb, ld_s1_cancel;
  logic [PRF_BITS-1:0] ld_wake_prd, ld_s1_prd;
  cdb_t               ld_int_wb;
  fp_cdb_t            ld_fp_wb;
  logic               ld_fpw_v, ld_fpw_ok;
  logic [FPRF_BITS-1:0] ld_fpw_fprd;
  logic               sq_empty;

  // LSU <-> L1D & sys_unit Coherent L1D Bridge
  logic               lsu_l1d_ld_req, lsu_l1d_st_req;
  logic [31:0]        lsu_l1d_ld_addr, lsu_l1d_st_addr, lsu_l1d_st_wdata, lsu_l1d_st_hi_wdata;
  logic [3:0]         lsu_l1d_st_be, lsu_l1d_st_hi_be;
  logic               l1d_ld_req, l1d_ld_resp_valid, l1d_ld_resp_hit;
  logic [31:0]        l1d_ld_addr, l1d_ld_resp_rdata;
  logic [63:0]        l1d_ld_resp_rdata64;
  logic               l1d_st_req, l1d_st_ack, l1d_busy, l1d_lsu_busy, l1d_quiet_busy;
  logic               l1d_hum_ready, l1d_refill_done, hum_pf_valid;
  logic [9:0]         l1d_miss_set;
  logic [31:5]        hum_pf_addr;
  logic [31:0]        l1d_st_addr, l1d_st_wdata, l1d_st_hi_wdata;
  logic [3:0]         l1d_st_be, l1d_st_hi_be;

  // Backend <-> sys_unit (Protected Mode / V86 / Exceptions / Interrupts)
  logic               sys_req_valid, sys_req_addr16, sys_req_exc_has_err, ret_insn_pulse, sys_unit_hold_l1d;
  sys_subop_t         sys_req_subop;
  width_t             sys_req_width;
  logic [3:0]         sys_req_cc;
  logic [2:0]         sys_req_seg_id;
  logic [31:0]        sys_req_v1, sys_req_v2, sys_req_imm, sys_req_pc, sys_req_next_pc;
  logic [4:0]         sys_req_exc_vec;
  logic [15:0]        sys_req_exc_err;
  logic [5:0]         arch_spazo_cf;
  logic [15:0]        arch_fpcw;
  logic [3:0]         arch_fpcc;
  logic [2:0]         arch_fp_top;
  logic               sys_unit_busy, sys_unit_done, sys_done_redirect, sys_done_rep_1x, sys_done_inval_uc, sys_done_flush_bpu;
  logic               sys_done_set_halt, sys_done_faulted, sys_intr_ready;
  logic [31:0]        sys_done_eip, sys_io_in_data;
  logic [4:0]         sys_done_fault_vec;
  logic [15:0]        sys_done_fault_err;
  logic               sys_int_shadow, sys_tf, sys_ss_ld;
  logic               sys_wb_gpr_we, sys_wb_flg_we, sys_wb_cf_we, sys_wb_df_we, sys_wb_fpcw_we;
  logic [2:0]         sys_wb_gpr_idx;
  logic [31:0]        sys_wb_gpr_data;
  logic [5:0]         sys_wb_flg_data;
  logic               sys_wb_df_data;
  logic [15:0]        sys_wb_fpcw_data;
  logic               sys_mem_req, sys_mem_wr, sys_mem_ack;
  logic [31:0]        sys_mem_addr, sys_mem_wdata, sys_mem_rdata;
  logic [3:0]         sys_mem_be;
  logic [31:0]        sys_mem_wdata_hi;
  logic [3:0]         sys_mem_be_hi;
  logic               sys_io_rd, sys_io_wr;
  logic [15:0]        sys_io_port;
  logic [1:0]         sys_io_width;
  logic [31:0]        sys_io_wdata;
  logic               sys_vm_out, sys_cs_d_out, sys_ss_b_out;
  logic [2:0]         sys_fp_ridx;
  logic [79:0]        arch_fp_rdata;
`ifdef SIMULATION
  logic [79:0]        arch_fp_rdata_c;
`endif
  logic               sys_wb_fp_we, sys_wb_fp_st_we;
  logic [2:0]         sys_wb_fp_idx, sys_wb_fp_top;
  logic               sys_wb_fp_tag_we;
  logic [7:0]         sys_wb_fp_tag, arch_fp_tag;
  logic [79:0]        sys_wb_fp_data;
  logic [3:0]         sys_wb_fp_cc;
  logic [31:0]        sys_req_pf_cr2;
  // MMU / TLB Interconnects
  wire                pg_en_w = sys_mode && arch_cr0[31];
  logic               sys_mmu_flush_all, sys_mmu_flush_global, sys_mmu_invlpg_en;
  logic [31:0]        sys_mmu_invlpg_vaddr;
  logic               mmu_sys_req, mmu_sys_wr, mmu_sys_user, mmu_sys_no_alloc, mmu_sys_ack, mmu_sys_fault;
  logic [31:0]        mmu_sys_vaddr, mmu_sys_paddr, mmu_sys_pf_cr2;
  logic [15:0]        mmu_sys_pf_err;
  logic [31:0]        mmu_if_vaddr, mmu_if_paddr, mmu_if_pf_cr2, fe_pf_eip;
  logic               mmu_if_utlb_hit, mmu_if_miss_req, mmu_if_pf_pulse, fe_if_drained, fe_if_abort, be_if_drained, fe_pf_straddle;
  logic [15:0]        mmu_if_pf_err;
  logic [31:0]        mmu_d_ld_vaddr, mmu_d_ld_paddr, mmu_d_st_vaddr, mmu_d_st_paddr;
  logic [19:0]        mmu_d_ld_pfn1, mmu_d_st_pfn1;
  logic [19:0]        mmu_d_ld_pfn_p1, mmu_d_st_pfn_p1;
  logic               mmu_d_ld_dev;
  logic               mmu_d_ld_cross, mmu_d_ld_ok, mmu_d_st_cross, mmu_d_st_ok;
  logic               mmu_spec_d_req, mmu_spec_d_wr, mmu_spec_d_done, mmu_spec_d_hit;
  logic [31:0]        mmu_spec_d_vaddr;
  logic               mmu_dw_req, mmu_dw_is_wr, mmu_dw_is_cross, mmu_dw_busy, mmu_dw_done, mmu_dw_fault;
  logic [31:0]        mmu_dw_vaddr, mmu_dw_pf_cr2;
  logic [15:0]        mmu_dw_pf_err;
  logic               mmu_ptw_req, mmu_ptw_wr, mmu_ptw_ack;
  logic               mmu_hold_l1d /*verilator public_flat_rd*/;
  logic [31:0]        mmu_ptw_addr, mmu_ptw_wdata, mmu_ptw_rdata;
  logic [ROB_BITS-1:0] mmio_rob_head;
  logic               mmio_rob_head_v, dev_ld_go;
  logic               lsu_mmio_req, lsu_mmio_wr, lsu_mmio_busy;
  logic [31:0]        lsu_mmio_addr, lsu_mmio_wdata;
  logic [3:0]         lsu_mmio_be;
  logic               dma_grant_q, sys_sleeping;
  seg_desc_t          sys_seg_out [0:5], sys_ldtr_out, sys_tr_out;
  seg_desc_t          init_segs_arr [0:5], init_ldtr_s, init_tr_s;
  logic [31:0]        init_gpr_arr [0:7];
  logic [31:0]        cfg_seg_base_arr [0:5];

  // Backend <-> MulDiv
  logic               muldiv_req_valid, muldiv_req_prd_en, muldiv_req_writes_flags, muldiv_req_writes_cf, muldiv_div_busy, muldiv_prep_busy;
  uop_op_t            muldiv_req_op;
  width_t             muldiv_req_width;
  logic [ROB_BITS-1:0] muldiv_req_rob_idx;
  logic [PRF_BITS-1:0] muldiv_req_prd;
  logic [FLG_BITS-1:0] muldiv_req_pflg_dst;
  logic [CF_BITS-1:0]  muldiv_req_pcf_dst;
  logic [31:0]        muldiv_req_src1, muldiv_req_src2;
  logic [5:0]         muldiv_req_old_flags;
  cdb_t               muldiv_wb;

  // Backend <-> Dual-Issue x87 FPU (Pipe 0: ADD/MISC, Pipe 1: MUL/DIV/SQRT/PACK)
  logic               fpu0_req_valid, fpu0_req_fprd_en, fpu0_req_fp_writes_cc, fpu0_req_prd_en;
  uop_op_t            fpu0_req_op;
  logic [3:0]         fpu0_req_cc, fpu0_req_fpcc_in, fpu0_req_fpcw_mode;
  logic [ROB_BITS-1:0] fpu0_req_rob_idx;
  logic [FPRF_BITS-1:0] fpu0_req_fprd;
  logic [FPCC_BITS-1:0] fpu0_req_fpcc_dst;
  logic [PRF_BITS-1:0] fpu0_req_prd;
  logic [2:0]         fpu0_req_fp_top;
  logic [31:0]        fpu0_req_int_old;
  logic [1:0]         fpu0_req_width, fpu1_req_width;
  logic               fpu1_req_use_imm, fpu0_req_use_imm, fpu0_req_fnx, fpu1_req_fnx;
  logic [7:0]         fpu0_req_imm8;
  fp_cdb_t            fp_int1;
  logic               fp1_raw_v;
  logic [31:0]        fp1_raw32;
  logic               fp_wake1m_v;
  logic [FPRF_BITS-1:0] fp_wake1m_fprd;
  logic               fpu_fp0_int_pend;
  logic [3:0]         fpu_fp1_int_pend;
  logic [7:0]         fpu1_req_imm8;
  logic [79:0]        fpu0_req_fa, fpu0_req_fb;
  logic [1:0]         fpu0_req_bypa, fpu0_req_bypb;

  logic               fpu1_req_valid, fpu1_req_fprd_en, fpu1_req_fp_writes_cc, fpu1_req_prd_en;
  uop_op_t            fpu1_req_op;
  logic [3:0]         fpu1_req_cc, fpu1_req_fpcw_mode;
  logic [ROB_BITS-1:0] fpu1_req_rob_idx;
  logic [FPRF_BITS-1:0] fpu1_req_fprd;
  logic [FPCC_BITS-1:0] fpu1_req_fpcc_dst;
  logic [PRF_BITS-1:0] fpu1_req_prd;
  logic [SQ_BITS-1:0]  fpu1_req_sq;
  logic                fpu1_req_pks;
  logic [79:0]        fpu1_req_fa, fpu1_req_fb;
  logic [1:0]         fpu1_req_bypa, fpu1_req_bypb;

  logic               fpu_divsqrt_busy, fpu_wb0_stall, fpu_wb1_stall;
  logic               fp_wake0_v, fp_wake0m_v, fp_wake_cc_v, fp_wake1_v, fp_wake1d_v;
  logic               fp_s1_will_wb0, fp_s1_will_wb1;
  logic [FPRF_BITS-1:0] fp_wake0_fprd, fp_wake0m_fprd, fp_wake1_fprd, fp_wake1d_fprd;
  logic [FPRF_BITS-1:0] fp_s1_fprd0, fp_s1_fprd1;
  logic [FPCC_BITS-1:0] fp_wake_cc_dst;
  fp_cdb_t            fp_wb0, fp_wb1;

  // Port I/O Bus Mux (sys_unit in sys_mode vs fast sys_q in flat mode; external PC SoC vs internal PIT stub)
  logic               be_io_rd, be_io_wr;
  logic [15:0]        be_io_port;
  logic [31:0]        be_io_wdata;
  logic               io_rd, io_wr;
  logic [15:0]        io_port;
  logic [1:0]         io_width;
  logic [31:0]        io_wdata, io_rdata, pit_rdata;
  logic               io_ack;
  logic [15:0]        pit_cnt;
  logic               pit_hi;

  assign io_rd    = sys_mode ? sys_io_rd    : be_io_rd;
  assign io_wr    = sys_mode ? sys_io_wr    : be_io_wr;
  assign io_port  = sys_mode ? sys_io_port  : be_io_port;
  assign io_width = sys_mode ? sys_io_width : 2'd0;
  assign io_wdata = sys_mode ? sys_io_wdata : be_io_wdata;
  assign ext_io_rd    = ext_io_en ? io_rd    : 1'b0;
  assign ext_io_wr    = ext_io_en ? io_wr    : 1'b0;
  assign ext_io_port  = io_port;
  assign ext_io_width = io_width;
  assign ext_io_wdata = io_wdata;
  assign io_rdata     = ext_io_en ? ext_io_rdata : pit_rdata;
  assign io_ack       = ext_io_en ? ext_io_ack   : 1'b1;

  always_ff @(posedge clk) begin
    if (rst) begin
      pit_cnt <= 16'hFFFF;
      pit_hi  <= 1'b0;
    end else begin
      pit_cnt <= pit_cnt - 16'd1;
      if (!ext_io_en && io_rd && (io_port == 16'h0040)) pit_hi <= ~pit_hi;
      if (!ext_io_en && io_wr && (io_port == 16'h0043)) pit_hi <= 1'b0;
    end
  end

  always_comb begin
    pit_rdata = 32'd0;
    if (io_port == 16'h0040)
      pit_rdata = {24'd0, pit_hi ? pit_cnt[15:8] : pit_cnt[7:0]};
  end

  // Shared Coherent u_mmu PTW / u_sys / Coherent DMA <-> u_l1d Memory Bridge
  // Registered SM_ST_DONE & SM_LD_DONE cut BOTH u_mmu -> u_l1d -> u_mmu critical paths!
  typedef enum logic [2:0] {
    SM_IDLE    = 3'd0,
    SM_LD_S1   = 3'd1,
    SM_LD_MISS = 3'd2,
    SM_ST_WAIT = 3'd3,
    SM_ST_DONE = 3'd4,
    SM_LD_DONE = 3'd5
  } sm_st_t;
  sm_st_t      sm_st_q;
  logic [31:0] br_rdata_q, br_rdata_hi_q;
  logic        sys_l1d_ld_req, sys_l1d_st_req, br_ack;
  wire         eff_sys_mode  = SYS_MODE_CONST  ? SYS_MODE_VAL : sys_mode;
  wire         eff_init_we   = ENABLE_INIT_DBG ? init_we      : 1'b0;
  wire         eff_init_gpr  = ENABLE_INIT_DBG ? init_gpr_en  : 1'b0;
  wire         eff_dbg_step  = ENABLE_INIT_DBG ? dbg_step_mode: 1'b0;
  wire        sys_is_mmio_w = ext_mmio_en && ((sys_mem_addr[31:17] == 15'h0005) || (sys_mem_addr[31:30] == 2'b11));
  wire        sys_mem_ram_req = sys_mem_req && !sys_is_mmio_w;
  wire        sys_mem_mmio_req = sys_mem_req && sys_is_mmio_w;
  // Lock DMA bridge ownership once granted so mmu_hold_l1d can NEVER hijack an in-flight DMA beat!
  wire        br_is_dma  = dma_grant_q;
  wire        br_is_ptw  = !dma_grant_q && mmu_hold_l1d;
  wire        br_req     = br_is_ptw ? mmu_ptw_req   : br_is_dma ? dma_req   : sys_mem_ram_req;
  wire        br_wr      = br_is_ptw ? mmu_ptw_wr    : br_is_dma ? dma_wr    : sys_mem_wr;
  wire [31:0] br_addr    = br_is_ptw ? mmu_ptw_addr  : br_is_dma ? dma_addr  : sys_mem_addr;
  wire [31:0] br_wdata   = br_is_ptw ? mmu_ptw_wdata : br_is_dma ? dma_wdata : sys_mem_wdata;
  wire [3:0]  br_be      = br_is_ptw ? 4'b1111       : br_is_dma ? dma_be    : sys_mem_be;
  wire        sys_use_l1d = (br_req && !l1d_hum_ready) || (sm_st_q != SM_IDLE);
  wire [31:0] a20_mask = {11'h7FF, ~ext_a20m, 20'hFFFFF};

  // Mux LSU & sys_unit onto External MMIO Bus (mutually exclusive: sys_unit only runs when LSU drained!)
  logic lsu_lfb_post_v, lsu_lfb_post_win, lsu_lfb_post_eng, lsu_lfb_post_vd;
  always_ff @(posedge clk) begin
    ext_lfb_v     <= lsu_lfb_post_v && !lsu_lfb_post_vd && !rst;
    ext_vd_v      <= lsu_lfb_post_v && lsu_lfb_post_vd && !rst;
    ext_vd_addr_hi <= lsu_mmio_addr[23:22];
    ext_lfb_addr  <= lsu_mmio_addr[21:2];
    ext_lfb_wdata <= lsu_mmio_wdata;
    ext_lfb_be    <= lsu_mmio_be;
    ext_lfb_win   <= lsu_lfb_post_win;
    ext_lfb_eng   <= lsu_lfb_post_eng;
  end
  // Read buffer of the frame buffer. Any other access to a device can change the video memory
  logic        lfb_rd_req, lfb_rd_hit, lfb_rd_busy, lfb_rd_wait, rob_has_sys;
  logic [31:0] lfb_rd_data;
  lfb_rbuf u_lfb_rbuf (
    .clk(clk), .rst(core_rst),
    .rd_req(lfb_rd_req), .rd_addr(lsu_mmio_addr[21:2]), .rd_hit(lfb_rd_hit), .rd_data(lfb_rd_data), .busy(lfb_rd_busy), .wait_first(lfb_rd_wait),
    .wr_v(ext_lfb_v && !ext_lfb_win && !ext_lfb_eng), .wr_addr(ext_lfb_addr), .wr_data(ext_lfb_wdata), .wr_be(ext_lfb_be),
    .inval(ext_mmio_req || io_rd || io_wr || !ext_lfb_en || (ext_lfb_v && (ext_lfb_win || ext_lfb_eng))),
    .ln_req(ext_lfb_rreq), .ln_line(ext_lfb_rline), .ln_row(ext_lfb_rrow), .ln_v(ext_lfb_rv), .ln_d(ext_lfb_rdata)
  );
  assign ext_mmio_req   = sys_mem_mmio_req ? 1'b1          : lsu_mmio_req;
  assign ext_mmio_wr    = sys_mem_mmio_req ? sys_mem_wr    : lsu_mmio_wr;
  assign ext_mmio_addr  = sys_mem_mmio_req ? sys_mem_addr  : lsu_mmio_addr;
  assign ext_mmio_wdata = sys_mem_mmio_req ? sys_mem_wdata : lsu_mmio_wdata;
  assign ext_mmio_be    = sys_mem_mmio_req ? sys_mem_be    : lsu_mmio_be;

  always_comb begin
    sys_l1d_ld_req = 1'b0;
    sys_l1d_st_req = 1'b0;
    br_ack         = 1'b0;
    sys_mem_rdata  = sys_mem_mmio_req ? ext_mmio_rdata : br_rdata_q;
    mmu_ptw_rdata  = br_rdata_q;
    dma_rdata      = br_rdata_q;
    case (sm_st_q)
      SM_IDLE: begin
        if (br_req && !l1d_quiet_busy) begin
          if (br_wr) sys_l1d_st_req = 1'b1;
          else       sys_l1d_ld_req = 1'b1;
        end
      end
      SM_ST_WAIT: begin
        // Wait for l1d_st_ack -> transition to pure-FF SM_ST_DONE
      end
      SM_ST_DONE: begin
        br_ack = 1'b1;
      end
      SM_LD_S1: begin
        // Wait for l1d_ld_resp_valid -> latch br_rdata_q into pure-FF SM_LD_DONE
      end
      SM_LD_DONE: begin
        br_ack = 1'b1;
      end
      SM_LD_MISS: begin
        if (!l1d_quiet_busy) sys_l1d_ld_req = 1'b1;
      end
      default: ;
    endcase
  end
  assign sys_mem_ack = sys_mem_mmio_req ? ext_mmio_ack : (!br_is_ptw && !br_is_dma && br_ack);
  assign mmu_ptw_ack =  br_is_ptw && br_ack;
  assign dma_ack     =  br_is_dma && br_ack;

  always_ff @(posedge clk) begin
    if (rst) begin
      sm_st_q     <= SM_IDLE;
      br_rdata_q  <= 32'd0;
      dma_grant_q <= 1'b0;
    end else begin
      if (!dma_grant_q) begin
        // Require sq_empty so 8237 DMA (SB16) always sees all committed SQ stores in L1D!
        // (HLT: the system unit is busy until the interrupt comes, the DMA has to go on: 2 s of sound took 56 s in Linux. Its first access after waking up waits for the end of the DMA's)
        if (dma_req && sq_empty && (!sys_unit_hold_l1d || sys_sleeping) && !mmu_hold_l1d && !l1d_quiet_busy &&
            !mmio_rob_head_v && !lsu_l1d_ld_req && !lsu_l1d_st_req && (sm_st_q == SM_IDLE))
          dma_grant_q <= 1'b1;
      end else if (dma_ack || !dma_req) begin
        dma_grant_q <= 1'b0;
      end

      case (sm_st_q)
        SM_IDLE: begin
          if (br_req && !l1d_quiet_busy) begin
            if (br_wr) begin
              sm_st_q <= l1d_st_ack ? SM_ST_DONE : SM_ST_WAIT;
            end else begin
              sm_st_q <= SM_LD_S1;
            end
          end
        end
        SM_ST_WAIT: begin
          if (l1d_st_ack) sm_st_q <= SM_ST_DONE;
        end
        SM_ST_DONE: begin
          sm_st_q <= SM_IDLE;
        end
        SM_LD_S1: begin
          if (l1d_ld_resp_valid && l1d_ld_resp_hit) begin
            br_rdata_q    <= l1d_ld_resp_rdata;
            br_rdata_hi_q <= l1d_ld_resp_rdata64[63:32];
            sm_st_q    <= SM_LD_DONE;
          end else begin
            sm_st_q    <= SM_LD_MISS;
          end
        end
        SM_LD_DONE: begin
          sm_st_q <= SM_IDLE;
        end
        SM_LD_MISS: begin
          if (!l1d_quiet_busy) sm_st_q <= SM_LD_S1;
        end
        default: sm_st_q <= SM_IDLE;
      endcase
    end
  end

  assign l1d_ld_req      = sys_use_l1d ? sys_l1d_ld_req : lsu_l1d_ld_req;
  assign l1d_ld_addr     = (sys_use_l1d ? br_addr : lsu_l1d_ld_addr) & a20_mask;
  assign l1d_st_req      = sys_use_l1d ? sys_l1d_st_req : lsu_l1d_st_req;
  assign l1d_st_addr     = (sys_use_l1d ? br_addr : lsu_l1d_st_addr) & a20_mask;
  assign l1d_st_wdata    = sys_use_l1d ? br_wdata : lsu_l1d_st_wdata;
  assign l1d_st_be       = sys_use_l1d ? br_be    : lsu_l1d_st_be;
  assign l1d_st_hi_wdata = sys_use_l1d ? sys_mem_wdata_hi : lsu_l1d_st_hi_wdata;
  assign l1d_st_hi_be    = !sys_use_l1d ? lsu_l1d_st_hi_be : (br_is_ptw || br_is_dma) ? 4'd0 : sys_mem_be_hi;

  // Pack / Unpack Init & Live Architectural State Arrays
  assign init_gpr_arr[0] = init_eax;
  assign init_gpr_arr[1] = init_ecx;
  assign init_gpr_arr[2] = init_edx;
  assign init_gpr_arr[3] = init_ebx;
  assign init_gpr_arr[4] = init_esp;
  assign init_gpr_arr[5] = init_ebp;
  assign init_gpr_arr[6] = init_esi;
  assign init_gpr_arr[7] = init_edi;

  assign cfg_seg_base_arr[SEG_ES] = cfg_es_base;
  assign cfg_seg_base_arr[SEG_CS] = cfg_cs_base;
  assign cfg_seg_base_arr[SEG_SS] = cfg_ss_base;
  assign cfg_seg_base_arr[SEG_DS] = cfg_ds_base;
  assign cfg_seg_base_arr[SEG_FS] = cfg_fs_base;
  assign cfg_seg_base_arr[SEG_GS] = cfg_gs_base;

  always_comb begin
    for (int i = 0; i < 6; i++) begin
      init_segs_arr[i]  = '{sel: init_seg_sel[i], base: init_seg_base[i],
                            limit_raw: init_seg_lim[i], flags: init_seg_flags[i]};
      arch_seg_sel[i]      = sys_seg_out[i].sel;
      arch_seg_base[i]     = sys_seg_out[i].base;
      arch_seg_lim[i]      = sys_seg_out[i].limit_raw;
      arch_seg_flags[i]    = sys_seg_out[i].flags;
    end
    init_ldtr_s = '{sel: init_ldtr_sel, base: init_ldtr_base, limit_raw: init_ldtr_lim, flags: init_ldtr_flags};
    init_tr_s   = '{sel: init_tr_sel,   base: init_tr_base,   limit_raw: init_tr_lim,   flags: init_tr_flags};
  end
  assign arch_ldtr_sel   = sys_ldtr_out.sel;
  assign arch_ldtr_base  = sys_ldtr_out.base;
  assign arch_ldtr_lim   = sys_ldtr_out.limit_raw;
  assign arch_ldtr_flags = sys_ldtr_out.flags;
  assign arch_tr_sel     = sys_tr_out.sel;
  assign arch_tr_base    = sys_tr_out.base;
  assign arch_tr_lim     = sys_tr_out.limit_raw;
  assign arch_tr_flags   = sys_tr_out.flags;
  assign dbg_sys_done      = sys_unit_done;
  assign dbg_sys_faulted   = sys_done_faulted;
  assign dbg_sys_fault_vec = sys_done_fault_vec;
  assign dbg_sys_fault_err = sys_done_fault_err;
  assign dbg_sys_done_eip       = sys_done_eip;
  assign dbg_sq_empty           = sq_empty && !l1d_busy && !mmu_hold_l1d;
  assign dbg_st_commit_v        = l1d_st_ack && (l1d_st_req || (sm_st_q == SM_ST_WAIT));
  assign dbg_st_commit_addr     = l1d_st_addr;
  assign dbg_st_commit_wdata    = l1d_st_wdata;
  assign dbg_st_commit_be       = l1d_st_be;
  assign dbg_st_commit_hi_wdata = l1d_st_hi_wdata;
  assign dbg_st_commit_hi_be    = l1d_st_hi_be;

  logic [31:0] arch_regs [0:7];
  logic [31:0] dbg_ret_pc_arr [0:2];

  assign arch_eax = arch_regs[0];
  assign arch_ecx = arch_regs[1];
  assign arch_edx = arch_regs[2];
  assign arch_ebx = arch_regs[3];
  assign arch_esp = arch_regs[4];
  assign arch_ebp = arch_regs[5];
  assign arch_esi = arch_regs[6];
  assign arch_edi = arch_regs[7];
  assign dbg_ret_insn_pc0 = dbg_ret_pc_arr[0];
  assign dbg_ret_insn_pc1 = dbg_ret_pc_arr[1];
  assign dbg_ret_insn_pc2 = dbg_ret_pc_arr[2];

  wire                core_rst = rst || warm_rst;

  // --------------------------------------------------------------------------
  // Submodule Instantiations
  // Keep ONLY top-level Pblock boundaries clean while allowing full rebuilt
  // flattening INSIDE each submodule (zero cross-Pblock cell leakage!).
  // --------------------------------------------------------------------------
  (* keep_hierarchy = "yes" *)
  bpu u_bpu (
    .clk(clk), .rst(core_rst),
    .bpu_flush(bpu_mode_flush || init_we),
    .bpu_ftb_flush(smc_any_snoop_pulse || smc_uc_inval),
    .ctx_gen(bpu_ctx_gen),
    .f1_hist(bpu_hist),
    .f1_ras_top(bpu_ras_top),
    .bpu_arch_restore(bpu_arch_restore),
    .sys_redir(bpu_sys_redir),
    .redirect_valid(redirect_valid),
    .redirect_pc(redirect_pc),
    .ret_br_valid(ret_br_valid),
    .ret_br_tag(ret_br_tag),
    .f1_pc(bpu_f1_pc),
    .f1_ftb_hit(bpu_f1_ftb_hit),
    .f1_pred_taken(bpu_f1_pred_taken),
    .f1_pred_target(bpu_f1_pred_target),
    .f1_pred_end_off(bpu_f1_pred_end_off),
    .pre_en(bpu_pre_en),
    .pre_pc(bpu_pre_pc),
    .pre_xa(bpu_pre_xa),
    .pre_xb(bpu_pre_xb),
    .d_br_valid(bpu_d_br_valid),
    .d_snap_req(bpu_d_snap_req),
    .d_uc_br(bpu_d_uc_br),
    .d_ftb_ok(bpu_d_ftb_ok),
    .d_ftb_clear(bpu_d_ftb_clear),
    .d_br_pc(bpu_d_br_pc),
    .d_fetch_pc(bpu_d_fetch_pc),
    .d_br_end_off(bpu_d_br_end_off),
    .d_is_cond(bpu_d_is_cond),
    .d_is_call(bpu_d_is_call),
    .d_is_ret(bpu_d_is_ret),
    .d_is_ind(bpu_d_is_ind),
    .d_direct_target(bpu_d_direct_target),
    .d_next_pc(bpu_d_next_pc),
    .d_f1_pred_taken(bpu_d_f1_pred_taken),
    .d_f1_pred_target(bpu_d_f1_pred_target),
    .d_pred_taken(bpu_d_pred_taken),
    .d_pred_target(bpu_d_pred_target),
    .d_tgt_taken(bpu_d_tgt_taken),
    .d_dir_known(bpu_d_dir_known),
    .d_dir_val(bpu_d_dir_val),
    .d_dir_cnt(bpu_d_dir_cnt),
    .d_ovr_tkn(bpu_d_ovr_tkn),
    .d_ovr_not(bpu_d_ovr_not),
    .d_br_tag(bpu_d_br_tag),
    .ex_br(ex_br)
  );

  // Write-back of the line that L1I is fetching (registered: the L1D probe that decides follows at least 2 cycles later)
  logic l1i_dc_wb_line_q;
  always_ff @(posedge clk)
    l1i_dc_wb_line_q <= l1i_dc_req && l1d_l2_req && l1d_l2_wr && (l1d_l2_addr == l1i_l2_addr);

  (* keep_hierarchy = "yes" *)
  l1i_cache u_l1i (
    .clk(clk), .rst(rst),
    .f1_req(l1i_f1_req),
    .f1_addr(l1i_f1_addr & a20_mask),
    .f2_valid(l1i_f2_valid),
    .f2_hit(l1i_f2_hit),
    .f2_line(l1i_f2_line),
    .f2_pd(l1i_f2_pd),
    .f2_addr(l1i_f2_addr),
    .miss_busy(l1i_miss_busy),
    .refill_busy(l1i_refill_busy),
    .snoop_valid(smc_snoop_valid),
    .snoop_line_addr(smc_snoop_line_addr),
    .smc_inval_pulse(smc_inval_pulse),
    .smc_hot_pulse(smc_hot_pulse),
    .f2_hot(l1i_f2_hot),
    .evict_inval_pulse(l1i_evict_inval),
    .meta_we_out(l1i_meta_we),
    .meta_wi_out(l1i_meta_wi),
    .meta_wd_out(l1i_meta_wd),
    .miss_active_out(l1i_miss_active),
    .miss_line_out(l1i_miss_line),
    .evict_line_out(l1i_evict_line),
    .l2_req(l1i_l2_req),
    .l2_addr(l1i_l2_addr),
    .l2_ack(l1i_l2_ack),
    .l2_rdata(l1i_l2_rdata),
    .dc_req(l1i_dc_req),
    .dc_checked(l1d_ic_checked),
    .dc_hit_ack(l1d_ic_hit_ack),
    .dc_rdata(l1d_ic_rdata),
    .dc_wb_line(l1i_dc_wb_line_q),
    .cnt_hits(cnt_l1i_hits),
    .cnt_misses(cnt_l1i_misses)
  );

  (* keep_hierarchy = "yes" *)
  l1d_cache u_l1d (
    .clk(clk), .rst(rst),
    .ld_req(l1d_ld_req),
    .ld_addr(l1d_ld_addr),
    .ld_resp_valid(l1d_ld_resp_valid),
    .ld_resp_hit(l1d_ld_resp_hit),
    .ld_resp_rdata(l1d_ld_resp_rdata),
    .ld_resp_rdata64(l1d_ld_resp_rdata64),
    .st_req(l1d_st_req),
    .st_addr(l1d_st_addr),
    .st_wdata(l1d_st_wdata),
    .st_be(l1d_st_be),
    .st_hi_wdata(l1d_st_hi_wdata),
    .st_hi_be(l1d_st_hi_be),
    .st_ack(l1d_st_ack),
    .sys_use_l1d_in(sys_use_l1d),
    .busy(l1d_busy),
    .lsu_busy(l1d_lsu_busy),
    .quiet_busy(l1d_quiet_busy),
    .hum_ready(l1d_hum_ready),
    .hum_miss_set(l1d_miss_set),
    .refill_done(l1d_refill_done),
    .hum_pf_valid(hum_pf_valid),
    .hum_pf_addr(hum_pf_addr),
    .snoop_valid(smc_snoop_valid),
    .snoop_line_addr(smc_snoop_line_addr),
    .sq_empty_in(!lsu_sq_hits_ic),
    .ic_snoop_req(l1i_dc_req),
    .ic_snoop_addr(l1i_l2_addr),
    .ic_snoop_checked(l1d_ic_checked),
    .ic_snoop_hit_ack(l1d_ic_hit_ack),
    .ic_snoop_rdata(l1d_ic_rdata),
    .l2_req(l1d_l2_req),
    .l2_wr(l1d_l2_wr),
    .l2_is_pf(l1d_l2_is_pf),
    .l2_addr(l1d_l2_addr),
    .l2_wdata(l1d_l2_wdata),
    .l2_ack(l1d_l2_ack),
    .l2_ack_may(l1d_l2_ack_may),
    .l2_pf_miss(l1d_l2_pf_miss),
    .l2_rdata(l1d_l2_rdata),
    .cnt_ld_hits(cnt_l1d_ld_hits),
    .cnt_ld_misses(cnt_l1d_ld_misses),
    .cnt_st_hits(cnt_l1d_st_hits),
    .cnt_st_misses(cnt_l1d_st_misses),
    .pmu_l1d_miss_cyc(pmu_l1d_miss_cyc),
    .pmu_hum_hit(pmu_hum_hit)
  );

  (* keep_hierarchy = "yes" *)
  l2_uram_cache u_l2 (
    .clk(clk), .rst(rst),
    .d_req(l1d_l2_req),
    .d_wr(l1d_l2_wr),
    .d_is_pf(l1d_l2_is_pf),
    .d_addr(l1d_l2_addr),
    .d_wdata(l1d_l2_wdata),
    .d_ack(l1d_l2_ack),
    .d_ack_may(l1d_l2_ack_may),
    .d_pf_miss(l1d_l2_pf_miss),
    .d_rdata(l1d_l2_rdata),
    .hum_pf_valid(hum_pf_valid),
    .hum_pf_addr(hum_pf_addr),
    .i_req(l1i_l2_req),
    .i_addr(l1i_l2_addr),
    .i_ack(l1i_l2_ack),
    .i_rdata(l1i_l2_rdata),
    .mem_req(mem_req),
    .mem_wr(mem_wr),
    .mem_addr(mem_addr),
    .mem_wdata(mem_wdata),
    .mem_ack(mem_ack),
    .mem_rdata(mem_rdata),
    .mem_pipe_en(mem_pipe_en),
    .mem_cmd_ack(mem_cmd_ack),
    .mem_rd_valid(mem_rd_valid),
    .cnt_l2_hits(cnt_l2_hits),
    .cnt_l2_misses(cnt_l2_misses),
    .pmu_l2_miss_cyc(pmu_l2_miss_cyc)
  );

  (* keep_hierarchy = "yes" *)
  sys_unit #(
    .SYS_MODE_CONST  (SYS_MODE_CONST),
    .SYS_MODE_VAL    (SYS_MODE_VAL),
    .ENABLE_INIT_DBG (ENABLE_INIT_DBG)
  ) u_sys (
    .clk(clk), .rst(core_rst),
    .sys_mode_in(eff_sys_mode),
    .cfg_cs_d_mode(cfg_cs_d_mode),
    .cfg_ss_b_mode(cfg_ss_b_mode),
    .cfg_seg_base(cfg_seg_base_arr),
    .init_we_in(eff_init_we),
    .init_cr0(init_cr0),
    .init_cr3(init_cr3),
    .init_eflags(init_eflags),
    .init_gdtr_base(init_gdtr_base),
    .init_gdtr_lim(init_gdtr_lim),
    .init_idtr_base(init_idtr_base),
    .init_idtr_lim(init_idtr_lim),
    .init_segs(init_segs_arr),
    .init_ldtr(init_ldtr_s),
    .init_tr(init_tr_s),
    .req_valid(sys_req_valid),
    .req_subop(sys_req_subop),
    .req_width(sys_req_width),
    .req_cc(sys_req_cc),
    .req_seg_id(sys_req_seg_id),
    .req_addr16(sys_req_addr16),
    .req_v1(sys_req_v1),
    .req_v2(sys_req_v2),
    .req_imm(sys_req_imm),
    .req_pc(sys_req_pc),
    .req_next_pc(sys_req_next_pc),
    .arch_gpr(arch_regs),
    .arch_spazo_cf(arch_spazo_cf),
    .arch_fpcw(arch_fpcw),
    .arch_fpcc(arch_fpcc),
    .arch_fp_top(arch_fp_top),
    .arch_fp_rdata(arch_fp_rdata),
`ifdef SIMULATION
    .arch_fp_rdata_c(arch_fp_rdata_c),
`endif
    .fp_ridx(sys_fp_ridx),
    .arch_df(df_flag),
    .req_exc_vec(sys_req_exc_vec),
    .req_exc_err(sys_req_exc_err),
    .req_exc_has_err(sys_req_exc_has_err),
    .req_pf_cr2(sys_req_pf_cr2),
    .ext_intr(ext_intr),
    .ext_intr_vec(ext_intr_vec),
    .ext_nmi(ext_nmi),
    .ret_insn_pulse(ret_insn_pulse),
    .ext_inta(ext_inta),
    .mem_req(sys_mem_req),
    .mem_wr(sys_mem_wr),
    .mem_addr(sys_mem_addr),
    .mem_wdata(sys_mem_wdata),
    .mem_be(sys_mem_be),
    .mem_wdata_hi(sys_mem_wdata_hi),
    .mem_be_hi(sys_mem_be_hi),
    .mem_ack(sys_mem_ack),
    .mem_rdata(sys_mem_rdata),
    .mem_rdata_hi(br_rdata_hi_q),
    .mem_rd64_ok(!sys_mem_mmio_req),
    .snoop_valid(smc_snoop_valid),
    .snoop_line_addr(smc_snoop_line_addr),
    .mmu_flush_all(sys_mmu_flush_all),
    .mmu_flush_global(sys_mmu_flush_global),
    .mmu_invlpg_en(sys_mmu_invlpg_en),
    .mmu_invlpg_vaddr(sys_mmu_invlpg_vaddr),
    .mmu_sys_req(mmu_sys_req),
    .mmu_sys_vaddr(mmu_sys_vaddr),
    .mmu_sys_wr(mmu_sys_wr),
    .mmu_sys_user(mmu_sys_user),
    .mmu_sys_no_alloc(mmu_sys_no_alloc),
    .mmu_sys_ack(mmu_sys_ack),
    .mmu_sys_paddr(mmu_sys_paddr),
    .mmu_sys_fault(mmu_sys_fault),
    .mmu_sys_pf_cr2(mmu_sys_pf_cr2),
    .mmu_sys_pf_err(mmu_sys_pf_err),
    .io_rd(sys_io_rd),
    .io_wr(sys_io_wr),
    .io_port(sys_io_port),
    .io_width(sys_io_width),
    .io_wdata(sys_io_wdata),
    .io_rdata(io_rdata),
    .io_ack(io_ack),
    .io_in_data_out(sys_io_in_data),
    .rio_stop(dma_req), .a20m(ext_a20m),
    .wb_gpr_we(sys_wb_gpr_we),
    .wb_gpr_idx(sys_wb_gpr_idx),
    .wb_gpr_data(sys_wb_gpr_data),
    .wb_flg_we(sys_wb_flg_we),
    .wb_cf_we(sys_wb_cf_we),
    .wb_flg_data(sys_wb_flg_data),
    .wb_df_we(sys_wb_df_we),
    .wb_df_data(sys_wb_df_data),
    .wb_fpcw_we(sys_wb_fpcw_we),
    .wb_fpcw_data(sys_wb_fpcw_data),
    .wb_fp_we(sys_wb_fp_we),
    .wb_fp_idx(sys_wb_fp_idx),
    .wb_fp_data(sys_wb_fp_data),
    .wb_fp_st_we(sys_wb_fp_st_we),
    .wb_fp_top(sys_wb_fp_top), .wb_fp_tag_we(sys_wb_fp_tag_we), .wb_fp_tag(sys_wb_fp_tag), .arch_fp_tag(arch_fp_tag),
    .wb_fp_cc(sys_wb_fp_cc),
    .busy(sys_unit_busy), .sleeping(sys_sleeping),
    .done(sys_unit_done),
    .done_redirect(sys_done_redirect),
    .done_rep_1x(sys_done_rep_1x),
    .done_eip(sys_done_eip),
    .done_inval_uc(sys_done_inval_uc),
    .done_flush_bpu(sys_done_flush_bpu),
    .done_set_halt(sys_done_set_halt),
    .done_faulted(sys_done_faulted),
    .done_fault_vec(sys_done_fault_vec),
    .done_fault_err(sys_done_fault_err),
    .int_shadow_out(sys_int_shadow), .tf_out(sys_tf), .ss_ld_out(sys_ss_ld),
    .intr_ready(sys_intr_ready),
    .cr0_out(arch_cr0),
    .cr2_out(arch_cr2),
    .cr3_out(arch_cr3),
    .cr4_out(arch_cr4),
    .eflags_sys_out(arch_eflags),
    .cpl_out(arch_cpl),
    .vm_out(sys_vm_out),
    .cs_d_out(sys_cs_d_out),
    .ss_b_out(sys_ss_b_out),
    .seg_out(sys_seg_out),
    .sl_sel(sl_sel), .sl_is_ss(sl_is_ss), .sl_ok(sl_ok), .sl_desc(sl_desc),
    .stk_valid(stk_valid), .stk_line0(stk_line0), .stk_line1(stk_line1), .seg_kill(seg_kill),
    .seg_ci_valid(seg_ci_valid), .seg_ci_idx(seg_ci_idx), .seg_ci_desc(seg_ci_desc),
    .seg_dirty(seg_dirty), .seg_sync_ack(seg_sync_ack),
    .ldtr_out(sys_ldtr_out),
    .tr_out(sys_tr_out),
    .gdtr_base_out(arch_gdtr_base),
    .gdtr_lim_out(arch_gdtr_lim),
    .idtr_base_out(arch_idtr_base),
    .idtr_lim_out(arch_idtr_lim),
    .tsc_out(sys_tsc_out)
  );

  (* keep_hierarchy = "yes" *)
  mmu_tlb u_mmu (
    .itlb_chg(mmu_itlb_chg),
    .clk(clk), .rst(core_rst),
    .pg_en(pg_en_w),
    .cr0_wp(arch_cr0[16]),
    .cr3(arch_cr3),
    .cr4_pse(arch_cr4[4]),
    .cr4_pge(arch_cr4[7]),
    .cpl(arch_cpl),
    .flush_all(sys_mmu_flush_all),
    .flush_global(init_we || sys_mmu_flush_global),
    .invlpg_en(sys_mmu_invlpg_en),
    .invlpg_vaddr(sys_mmu_invlpg_vaddr),
    .ret_insn(ret_insn_pulse),
    .if_vaddr(mmu_if_vaddr),
    .if_utlb_hit(mmu_if_utlb_hit),
    .if_paddr(mmu_if_paddr),
    .if_miss_req(mmu_if_miss_req),
    .if_pipe_drained(fe_if_drained && be_if_drained),
    .if_abort(redirect_valid),
    .if_pf_pulse(mmu_if_pf_pulse),
    .if_pf_cr2(mmu_if_pf_cr2),
    .if_pf_err(mmu_if_pf_err),
    .d_ld_en(agu_ld_en),
    .d_ld_vaddr(mmu_d_ld_vaddr),
    .d_ld_cross(mmu_d_ld_cross),
    .d_ld_ok(mmu_d_ld_ok),
    .d_ld_paddr(mmu_d_ld_paddr),
    .d_ld_pfn1(mmu_d_ld_pfn1),
    .d_ld_pfn_p1(mmu_d_ld_pfn_p1),
    .a20m(ext_a20m),
    .d_ld_dev(mmu_d_ld_dev),
    .d_st_en(agu_st_en),
    .d_st_vaddr(mmu_d_st_vaddr),
    .d_st_cross(mmu_d_st_cross),
    .d_st_ok(mmu_d_st_ok),
    .d_st_paddr(mmu_d_st_paddr),
    .d_st_pfn1(mmu_d_st_pfn1),
    .d_st_pfn_p1(mmu_d_st_pfn_p1),
    .spec_d_req(mmu_spec_d_req),
    .spec_d_vaddr(mmu_spec_d_vaddr),
    .spec_d_wr(mmu_spec_d_wr),
    .spec_d_done(mmu_spec_d_done),
    .spec_d_hit(mmu_spec_d_hit),
    .dw_req(mmu_dw_req),
    .dw_vaddr(mmu_dw_vaddr),
    .dw_is_wr(mmu_dw_is_wr),
    .dw_is_cross(mmu_dw_is_cross),
    .dw_busy(mmu_dw_busy),
    .dw_done(mmu_dw_done),
    .dw_fault(mmu_dw_fault),
    .dw_pf_cr2(mmu_dw_pf_cr2),
    .dw_pf_err(mmu_dw_pf_err),
    .sys_tr_req(mmu_sys_req),
    .sys_tr_vaddr(mmu_sys_vaddr),
    .sys_tr_wr(mmu_sys_wr),
    .sys_tr_user(mmu_sys_user),
    .sys_tr_no_alloc(mmu_sys_no_alloc),
    .sys_tr_ack(mmu_sys_ack),
    .sys_tr_paddr(mmu_sys_paddr),
    .sys_tr_fault(mmu_sys_fault),
    .sys_tr_pf_cr2(mmu_sys_pf_cr2),
    .sys_tr_pf_err(mmu_sys_pf_err),
    .ptw_mem_req(mmu_ptw_req),
    .ptw_mem_wr(mmu_ptw_wr),
    .ptw_mem_addr(mmu_ptw_addr),
    .ptw_mem_wdata(mmu_ptw_wdata),
    .ptw_mem_ack(mmu_ptw_ack),
    .ptw_mem_rdata(mmu_ptw_rdata),
    .mmu_hold_l1d(mmu_hold_l1d),
    .pmu_tlb_walk_busy(pmu_tlb_walk_busy)
  );

  (* keep_hierarchy = "yes" *)
  fetch_decode #(
    .SYS_MODE_CONST (SYS_MODE_CONST),
    .SYS_MODE_VAL   (SYS_MODE_VAL)
  ) u_fe (
    .clk(clk), .rst(core_rst),
    .entry_pc(entry_pc),
    .df_flag(df_flag),
    .cs_d_mode(sys_cs_d_out),
    .ss_b_mode(sys_ss_b_out),
    .seg_base_cs(sys_seg_out[SEG_CS].base),
    .cs_limit(seg_byte_limit(sys_seg_out[SEG_CS])),
    .sys_mode_in(eff_sys_mode),
    .fpu_trap_nm(eff_sys_mode && (arch_cr0[2] || arch_cr0[3])),
    .fpu_trap_fwait(eff_sys_mode && arch_cr0[3] && arch_cr0[1]),
    .mmx_ud(eff_sys_mode && arch_cr0[2]),
    .vm_mode(eff_sys_mode && sys_vm_out),
    .cpl3(arch_cpl == 2'd3),
    .itlb_chg(mmu_itlb_chg),
    .tf_mode(sys_tf),
    .tsc_trap(eff_sys_mode && arch_cr0[0] && arch_cr4[2] && (arch_cpl != 2'd0)),
    .pg_en(pg_en_w),
    .mmu_if_vaddr(mmu_if_vaddr),
    .mmu_if_utlb_hit(mmu_if_utlb_hit),
    .mmu_if_paddr(mmu_if_paddr),
    .mmu_if_miss_req(mmu_if_miss_req),
    .fe_if_drained(fe_if_drained),
    .fe_if_abort(fe_if_abort),
    .fe_pf_eip(fe_pf_eip),
    .fe_pf_straddle(fe_pf_straddle),
    .redirect_valid(redirect_valid),
    .redirect_pc(redirect_pc),
    .redirect_rep_1x(redirect_rep_1x),
    .redirect_rep_bypass(redirect_rep_bypass),
    .redirect_rep_rem_v(redirect_rep_rem_v),
    .redirect_rep_rem(redirect_rep_rem),
    .rep_train_v(rep_train_v),
    .rep_train_pc(rep_train_pc),
    .rep_train_cnt(rep_train_cnt),
    .l1i_f1_req(l1i_f1_req),
    .l1i_f1_addr(l1i_f1_addr),
    .l1i_f2_valid(l1i_f2_valid),
    .l1i_f2_hit(l1i_f2_hit),
    .l1i_f2_line(l1i_f2_line),
    .l1i_f2_pd(l1i_f2_pd),
    .l1i_f2_addr(l1i_f2_addr),
    .l1i_f2_hot(l1i_f2_hot),
    .l1i_miss_busy(l1i_miss_busy),
    .l1i_refill_busy(l1i_refill_busy),
    .smc_inval(smc_any_snoop_pulse || smc_uc_inval),
    .smc_hot_inval(smc_hot_pulse),
    .uc_evict_inval(uc_cam_evict_inval),
    .ctx_switch(uc_ctx_switch),
    .bpu_ctx_gen(bpu_ctx_gen),
    .bpu_hist(bpu_hist),
    .bpu_ras_top(bpu_ras_top),
    .bpu_f1_pc(bpu_f1_pc),
    .bpu_f1_ftb_hit(bpu_f1_ftb_hit),
    .bpu_f1_pred_taken(bpu_f1_pred_taken),
    .bpu_f1_pred_target(bpu_f1_pred_target),
    .bpu_f1_pred_end_off(bpu_f1_pred_end_off),
    .bpu_pre_en(bpu_pre_en),
    .bpu_pre_pc(bpu_pre_pc),
    .bpu_pre_xa(bpu_pre_xa),
    .bpu_pre_xb(bpu_pre_xb),
    .bpu_d_br_valid(bpu_d_br_valid),
    .bpu_d_snap_req(bpu_d_snap_req),
    .bpu_d_uc_br(bpu_d_uc_br),
    .bpu_d_ftb_ok(bpu_d_ftb_ok),
    .bpu_d_ftb_clear(bpu_d_ftb_clear),
    .bpu_d_br_pc(bpu_d_br_pc),
    .bpu_d_fetch_pc(bpu_d_fetch_pc),
    .bpu_d_br_end_off(bpu_d_br_end_off),
    .bpu_d_is_cond(bpu_d_is_cond),
    .bpu_d_is_call(bpu_d_is_call),
    .bpu_d_is_ret(bpu_d_is_ret),
    .bpu_d_is_ind(bpu_d_is_ind),
    .bpu_d_direct_target(bpu_d_direct_target),
    .bpu_d_next_pc(bpu_d_next_pc),
    .bpu_d_f1_pred_taken(bpu_d_f1_pred_taken),
    .bpu_d_f1_pred_target(bpu_d_f1_pred_target),
    .bpu_d_pred_taken(bpu_d_pred_taken),
    .bpu_d_pred_target(bpu_d_pred_target),
    .bpu_d_tgt_taken(bpu_d_tgt_taken),
    .bpu_d_dir_known(bpu_d_dir_known),
    .bpu_d_dir_val(bpu_d_dir_val),
    .bpu_d_dir_cnt(bpu_d_dir_cnt),
    .bpu_d_ovr_tkn(bpu_d_ovr_tkn),
    .bpu_d_ovr_not(bpu_d_ovr_not),
    .bpu_d_br_tag(bpu_d_br_tag),
    .uq_out(uq_uops),
    .uq_meta_out(uq_meta),
    .uq_pop_cnt(uq_pop_cnt),
    .dbg_f1_pc(dbg_f1_pc),
    .dbg_fb_cnt(dbg_fb_cnt),
    .dbg_uq_cnt(dbg_uq_cnt),
    .pmu_uc_hit_cyc(pmu_uc_hit_cyc)
  );

  (* keep_hierarchy = "yes" *)
  ooo_backend #(
    .SYS_MODE_CONST  (SYS_MODE_CONST),
    .SYS_MODE_VAL    (SYS_MODE_VAL),
    .ENABLE_INIT_DBG (ENABLE_INIT_DBG)
  ) u_be (
    .clk(clk), .rst(core_rst),
    .init_esp(init_esp),
    .init_gpr_en_in(eff_init_gpr),
    .init_gpr(init_gpr_arr),
    .init_we_in(eff_init_we),
    .init_entry_pc(entry_pc),
    .dbg_step_mode_in(eff_dbg_step),
    .sys_mode_in(eff_sys_mode),
    .cr0_pe(arch_cr0[0]),
    .vm_mode(sys_vm_out),
    .seg_desc(sys_seg_out),
    .sl_sel(sl_sel), .sl_is_ss(sl_is_ss), .sl_ok(sl_ok), .sl_desc(sl_desc),
    .seg_kill(seg_kill), .seg_ci_valid(seg_ci_valid), .seg_ci_idx(seg_ci_idx), .seg_ci_desc(seg_ci_desc),
    .seg_dirty(seg_dirty), .seg_sync_ack(seg_sync_ack),
    .uq_in(uq_uops),
    .uq_meta_in(uq_meta),
    .uq_pop_cnt(uq_pop_cnt),
    .redirect_valid(redirect_valid),
    .redirect_pc(redirect_pc),
    .redirect_rep_1x_out(redirect_rep_1x),
    .redirect_rep_bypass_out(redirect_rep_bypass),
    .redirect_rep_rem_v_out(redirect_rep_rem_v),
    .redirect_rep_rem_out(redirect_rep_rem),
    .rep_train_v(rep_train_v),
    .rep_train_pc(rep_train_pc),
    .rep_train_cnt(rep_train_cnt),
    .ex_br_out(ex_br),
    .df_flag_out(df_flag),
    .lsu_flush(lsu_flush),
    .smc_full_flush_out(smc_full_flush),
    .smc_uc_inval_out(smc_uc_inval),
    .uc_ctx_switch_out(uc_ctx_switch),
    .bpu_mode_flush_out(bpu_mode_flush),
    .bpu_arch_restore_out(bpu_arch_restore),
    .sys_redir_out(bpu_sys_redir),
    .ret_br_valid_out(ret_br_valid),
    .ret_br_tag_out(ret_br_tag),
    .lsu_flush_rng(lsu_flush_rng),
    .fpu_flush_rng(fpu_flush_rng),
    .lsu_ckpt_lq_tail(lsu_ckpt_lq_tail),
    .lsu_ckpt_sq_tail(lsu_ckpt_sq_tail),
    .alloc_ld_en(alloc_ld_en),
    .alloc_ld_rob(alloc_ld_rob),
    .alloc_ld_pc_hash(alloc_ld_pc_hash),
    .alloc_ld_op(alloc_ld_op),
    .alloc_ld_w(alloc_ld_w),
    .alloc_ld_cc(alloc_ld_cc),
    .alloc_ld_prd(alloc_ld_prd),
    .alloc_ld_prd_en(alloc_ld_prd_en),
    .alloc_ld_fprd(alloc_ld_fprd),
    .alloc_ld_fprd_en(alloc_ld_fprd_en),
    .alloc_lq_idx(alloc_lq_idx),
    .cur_lq_tail(cur_lq_tail),
    .lq_free_cnt(lq_free_cnt),
    .alloc_st_en(alloc_st_en),
    .alloc_st_rob(alloc_st_rob),
    .alloc_st_w(alloc_st_w),
    .alloc_sq_idx(alloc_sq_idx),
    .cur_sq_tail(cur_sq_tail),
    .sq_free_cnt(sq_free_cnt),
    .agu_ld_en(agu_ld_en),
    .agu_ld_valid(agu_ld_valid),
    .agu_ld_lq_idx(agu_ld_lq_idx),
    .agu_ld_addr(agu_ld_addr),
    .agu_ld_addr_hi_p1(agu_ld_addr_hi_p1),
    .agu_ld_cross_out(agu_ld_cross),
    .agu_ld_pfn1(agu_ld_pfn1),
    .agu_st_en(agu_st_en),
    .agu_st_valid(agu_st_valid),
    .agu_st_sq_idx(agu_st_sq_idx),
    .agu_st_addr(agu_st_addr),
    .agu_st_addr_px(agu_st_addr_px),
    .agu_st_fpd(agu_st_fpd),
    .fps_v(fps_v), .fps_rob(fps_rob),
    .agu_st_cross_out(agu_st_cross),
    .agu_st_pfn1(agu_st_pfn1),
    .agu_st_wdata(agu_st_wdata),
    .ret_st_cnt(ret_st_cnt),
    .ret_ld_cnt(ret_ld_cnt),
    .st_ready_valid(st_ready_valid),
    .st_ready_rob(st_ready_rob),
    .sq_smc_next(sq_smc_next),
    .viol_chk_busy(viol_chk_busy),
    .viol_chk_rob(viol_chk_rob),
    .mem_viol_valid(mem_viol_valid),
    .mem_viol_rob(mem_viol_rob),
    .smc_inval_in(smc_any_snoop_pulse || smc_hot_pulse || sq_smc_inval),
    .smc_hot_in(smc_hot_pulse),
    .l1d_busy_in(l1d_quiet_busy || lsu_mmio_busy || dma_req || dma_grant_q || mmu_hold_l1d || (sm_st_q != SM_IDLE)),
    .ld_wake_v(ld_wake_v),
    .ld_wake_prd(ld_wake_prd),
    .ld_s1_will_wb(ld_s1_will_wb),
    .ld_s1_prd(ld_s1_prd),
    .ld_s1_cancel(ld_s1_cancel),
    .ld_int_wb(ld_int_wb),
    .ld_fp_wb(ld_fp_wb),
    .ld_fpw_v(ld_fpw_v), .ld_fpw_fprd(ld_fpw_fprd), .ld_fpw_ok(ld_fpw_ok),
    .sq_empty(sq_empty),
    .muldiv_req_valid(muldiv_req_valid),
    .muldiv_req_op(muldiv_req_op),
    .muldiv_req_width(muldiv_req_width),
    .muldiv_req_rob_idx(muldiv_req_rob_idx),
    .muldiv_req_prd(muldiv_req_prd),
    .muldiv_req_prd_en(muldiv_req_prd_en),
    .muldiv_req_pflg_dst(muldiv_req_pflg_dst),
    .muldiv_req_writes_flags(muldiv_req_writes_flags),
    .muldiv_req_pcf_dst(muldiv_req_pcf_dst),
    .muldiv_req_writes_cf(muldiv_req_writes_cf),
    .muldiv_req_src1(muldiv_req_src1),
    .muldiv_req_src2(muldiv_req_src2),
    .muldiv_req_old_flags(muldiv_req_old_flags),
    .muldiv_div_busy(muldiv_div_busy),
    .muldiv_prep_busy(muldiv_prep_busy),
    .muldiv_wb(muldiv_wb),
    .fpu0_req_valid(fpu0_req_valid),
    .fpu0_req_op(fpu0_req_op),
    .fpu0_req_cc(fpu0_req_cc),
    .fpu0_req_fpcw_mode(fpu0_req_fpcw_mode),
    .fpu0_req_rob_idx(fpu0_req_rob_idx),
    .fpu0_req_fprd(fpu0_req_fprd),
    .fpu0_req_fprd_en(fpu0_req_fprd_en),
    .fpu0_req_fpcc_dst(fpu0_req_fpcc_dst),
    .fpu0_req_fp_writes_cc(fpu0_req_fp_writes_cc),
    .fpu0_req_prd(fpu0_req_prd),
    .fpu0_req_prd_en(fpu0_req_prd_en),
    .fpu0_req_fp_top(fpu0_req_fp_top),
    .fpu0_req_fpcc_in(fpu0_req_fpcc_in),
    .fpu0_req_int_old(fpu0_req_int_old),
    .fpu0_req_width(fpu0_req_width),
    .fpu0_req_fnx(fpu0_req_fnx),
    .fpu0_req_use_imm(fpu0_req_use_imm),
    .fpu0_req_imm8(fpu0_req_imm8),
    .fpu0_req_fa(fpu0_req_fa),
    .fpu0_req_fb(fpu0_req_fb),
    .fpu0_req_bypa(fpu0_req_bypa),
    .fpu0_req_bypb(fpu0_req_bypb),
    .fpu1_req_valid(fpu1_req_valid),
    .fpu1_req_op(fpu1_req_op),
    .fpu1_req_cc(fpu1_req_cc),
    .fpu1_req_fpcw_mode(fpu1_req_fpcw_mode),
    .fpu1_req_rob_idx(fpu1_req_rob_idx),
    .fpu1_req_fprd(fpu1_req_fprd),
    .fpu1_req_fprd_en(fpu1_req_fprd_en),
    .fpu1_req_fpcc_dst(fpu1_req_fpcc_dst),
    .fpu1_req_fp_writes_cc(fpu1_req_fp_writes_cc),
    .fpu1_req_prd(fpu1_req_prd),
    .fpu1_req_prd_en(fpu1_req_prd_en),
    .fpu1_req_sq(fpu1_req_sq), .fpu1_req_pks(fpu1_req_pks),
    .fpu1_req_width(fpu1_req_width),
    .fpu1_req_use_imm(fpu1_req_use_imm),
    .fpu1_req_fnx(fpu1_req_fnx),
    .fpu1_req_imm8(fpu1_req_imm8),
    .fpu1_req_fa(fpu1_req_fa),
    .fpu1_req_fb(fpu1_req_fb),
    .fpu1_req_bypa(fpu1_req_bypa),
    .fpu1_req_bypb(fpu1_req_bypb),
    .fpu_divsqrt_busy(fpu_divsqrt_busy),
    .fpu_wb0_stall(fpu_wb0_stall),
    .fpu_wb1_stall(fpu_wb1_stall),
    .fpu_fp0_int_pend(fpu_fp0_int_pend),
    .fpu_fp1_int_pend(fpu_fp1_int_pend),
    .fp_wake0_v(fp_wake0_v),
    .fp_wake0_fprd(fp_wake0_fprd),
    .fp_wake0m_v(fp_wake0m_v),
    .fp_wake0m_fprd(fp_wake0m_fprd),
    .fp_wake_cc_v(fp_wake_cc_v),
    .fp_wake_cc_dst(fp_wake_cc_dst),
    .fp_wake1_v(fp_wake1_v),
    .fp_wake1_fprd(fp_wake1_fprd),
    .fp_wake1d_v(fp_wake1d_v),
    .fp_wake1m_v(fp_wake1m_v),
    .fp_wake1m_fprd(fp_wake1m_fprd),
    .fp_wake1d_fprd(fp_wake1d_fprd),
    .fp_s1_will_wb0(fp_s1_will_wb0),
    .fp_s1_fprd0(fp_s1_fprd0),
    .fp_s1_will_wb1(fp_s1_will_wb1),
    .fp_s1_fprd1(fp_s1_fprd1),
    .fp_wb0(fp_wb0),
    .fp_int1(fp_int1), .fp1_raw_v(fp1_raw_v), .fp1_raw32(fp1_raw32),
    .fp_wb1(fp_wb1),
    .io_rd(be_io_rd),
    .io_wr(be_io_wr),
    .io_port(be_io_port),
    .io_wdata(be_io_wdata),
    .io_rdata(io_rdata),
    .sys_req_valid(sys_req_valid),
    .sys_req_subop(sys_req_subop),
    .sys_req_width(sys_req_width),
    .sys_req_cc(sys_req_cc),
    .sys_req_seg_id(sys_req_seg_id),
    .sys_req_addr16(sys_req_addr16),
    .sys_req_v1(sys_req_v1),
    .sys_req_v2(sys_req_v2),
    .sys_req_imm(sys_req_imm),
    .sys_req_pc(sys_req_pc),
    .sys_req_next_pc(sys_req_next_pc),
    .sys_req_exc_vec(sys_req_exc_vec),
    .sys_req_exc_err(sys_req_exc_err),
    .sys_req_exc_has_err(sys_req_exc_has_err),
    .sys_req_pf_cr2(sys_req_pf_cr2),
    .pg_en(pg_en_w),
    .mmu_d_ld_vaddr(mmu_d_ld_vaddr),
    .mmu_d_ld_cross(mmu_d_ld_cross),
    .mmu_d_ld_ok(mmu_d_ld_ok),
    .mmu_d_ld_paddr(mmu_d_ld_paddr),
    .mmu_d_ld_pfn1(mmu_d_ld_pfn1),
    .mmu_d_ld_pfn_p1(mmu_d_ld_pfn_p1),
    .mmu_d_st_vaddr(mmu_d_st_vaddr),
    .mmu_d_st_cross(mmu_d_st_cross),
    .mmu_d_st_ok(mmu_d_st_ok),
    .mmu_d_st_paddr(mmu_d_st_paddr),
    .mmu_d_st_pfn1(mmu_d_st_pfn1),
    .mmu_d_st_pfn_p1(mmu_d_st_pfn_p1),
    .mmu_spec_d_req(mmu_spec_d_req),
    .mmu_spec_d_vaddr(mmu_spec_d_vaddr),
    .mmu_spec_d_wr(mmu_spec_d_wr),
    .mmu_spec_d_done(mmu_spec_d_done),
    .mmu_spec_d_hit(mmu_spec_d_hit),
    .mmio_ext_block(sys_unit_hold_l1d || mmu_hold_l1d || dma_req || dma_grant_q),
    .mmu_dw_req(mmu_dw_req),
    .mmu_dw_vaddr(mmu_dw_vaddr),
    .mmu_dw_is_wr(mmu_dw_is_wr),
    .mmu_dw_is_cross(mmu_dw_is_cross),
    .mmu_dw_busy(mmu_dw_busy),
    .mmu_dw_done(mmu_dw_done),
    .mmu_dw_fault(mmu_dw_fault),
    .mmu_dw_pf_cr2(mmu_dw_pf_cr2),
    .mmu_dw_pf_err(mmu_dw_pf_err),
    .mmu_if_pf_pulse(mmu_if_pf_pulse),
    .mmu_if_pf_cr2(mmu_if_pf_cr2),
    .mmu_if_pf_err(mmu_if_pf_err),
    .fe_pf_eip(fe_pf_eip),
    .fe_pf_straddle(fe_pf_straddle),
    .be_if_drained(be_if_drained),
    .mmio_rob_head(mmio_rob_head),
    .mmio_rob_head_v(mmio_rob_head_v), .dev_ld_go(dev_ld_go),
    .rob_has_sys(rob_has_sys),
    .arch_spazo_cf(arch_spazo_cf),
    .arch_fpcw(arch_fpcw),
    .arch_fpcc(arch_fpcc),
    .arch_fp_top(arch_fp_top),
    .sys_fp_ridx(sys_fp_ridx),
    .arch_fp_rdata(arch_fp_rdata),
`ifdef SIMULATION
    .arch_fp_rdata_c(arch_fp_rdata_c),
`endif
    .ret_insn_pulse(ret_insn_pulse),
    .sys_unit_hold_l1d(sys_unit_hold_l1d),
    .sys_unit_busy(sys_unit_busy),
    .sys_unit_done(sys_unit_done),
    .sys_done_redirect(sys_done_redirect),
    .sys_done_rep_1x(sys_done_rep_1x),
    .sys_done_eip(sys_done_eip),
    .sys_done_inval_uc(sys_done_inval_uc),
    .sys_done_flush_bpu(sys_done_flush_bpu),
    .sys_done_set_halt(sys_done_set_halt),
    .sys_done_faulted(sys_done_faulted),
    .sys_eflags_in(arch_eflags),
    .sys_tsc_in(sys_tsc_out),
    .sys_int_shadow(sys_int_shadow), .sys_tf(sys_tf), .sys_ss_ld(sys_ss_ld),
    .sys_intr_ready(sys_intr_ready),
    .sys_io_in_data(sys_io_in_data),
    .sys_wb_gpr_we(sys_wb_gpr_we),
    .sys_wb_gpr_idx(sys_wb_gpr_idx),
    .sys_wb_gpr_data(sys_wb_gpr_data),
    .sys_wb_flg_we(sys_wb_flg_we),
    .sys_wb_cf_we(sys_wb_cf_we),
    .sys_wb_flg_data(sys_wb_flg_data),
    .sys_wb_df_we(sys_wb_df_we),
    .sys_wb_df_data(sys_wb_df_data),
    .sys_wb_fpcw_we(sys_wb_fpcw_we),
    .sys_wb_fpcw_data(sys_wb_fpcw_data),
    .sys_wb_fp_we(sys_wb_fp_we),
    .sys_wb_fp_idx(sys_wb_fp_idx),
    .sys_wb_fp_data(sys_wb_fp_data),
    .sys_wb_fp_st_we(sys_wb_fp_st_we),
    .sys_wb_fp_top(sys_wb_fp_top), .sys_wb_fp_tag_we(sys_wb_fp_tag_we), .sys_wb_fp_tag(sys_wb_fp_tag), .arch_fp_tag(arch_fp_tag),
    .sys_wb_fp_cc(sys_wb_fp_cc),
    .halted(halted),
    .arch_regs(arch_regs),
    .cnt_cycles(cnt_cycles),
    .cnt_retired_insns(cnt_retired_insns),
    .cnt_retired_uops(cnt_retired_uops),
    .cnt_branches(cnt_branches),
    .cnt_mispredicts(cnt_mispredicts),
    .cnt_fp_ops(cnt_fp_ops),
    .dbg_ret_insn_v(dbg_ret_insn_v),
    .dbg_ret_insn_pc(dbg_ret_pc_arr),
    .dbg_rob_cnt(dbg_rob_cnt),
    .dbg_rob_head_pc(dbg_rob_head_pc),
    .dbg_rob_head_op(dbg_rob_head_op),
    .dbg_last_ret_next_pc(dbg_last_ret_next_pc),
    .dbg_step_done(dbg_step_done),
    .pmu_flush_cyc(pmu_flush_cyc),
    .pmu_flush_vec(pmu_flush_vec)
  );

  wire        lsu_l1i_trk_v    = (l1i_f2_valid && l1i_f2_hit) || l1i_dc_req;
  wire [31:5] lsu_l1i_trk_line = l1i_dc_req ? l1i_l2_addr : l1i_f2_addr[31:5];

  (* keep_hierarchy = "yes" *)
  lsu u_lsu (
    .clk(clk), .rst(core_rst),
    .flush(lsu_flush),
    .smc_full_flush(smc_full_flush),
    .flush_rng(lsu_flush_rng),
    .ckpt_lq_tail(lsu_ckpt_lq_tail),
    .ckpt_sq_tail(lsu_ckpt_sq_tail),
    .l1i_f1_req_in(lsu_l1i_trk_v),
    .l1i_f1_line_in(lsu_l1i_trk_line),
    .l1i_meta_we_in(l1i_meta_we),
    .l1i_meta_wi_in(l1i_meta_wi),
    .l1i_meta_wd_in(l1i_meta_wd),
    .l1i_miss_active_in(l1i_miss_active),
    .l1i_miss_line_in(l1i_miss_line),
    .l1i_evict_pulse_in(l1i_evict_inval),
    .l1i_evict_line_in(l1i_evict_line),
    .l1d_snoop_valid_in(smc_snoop_valid),
    .l1d_snoop_line_in(smc_snoop_line_addr),
    .uc_inval_in(smc_any_snoop_pulse || smc_uc_inval),
    .ev_snoop_hit_out(ev_snoop_hit),
    .uc_cam_evict_out(uc_cam_evict_inval),
    .sq_smc_inval_out(sq_smc_inval),
    .sq_smc_next(sq_smc_next),
    .sq_hits_ic_out(lsu_sq_hits_ic),
    .alloc_ld_en(alloc_ld_en),
    .alloc_ld_rob(alloc_ld_rob),
    .alloc_ld_pc_hash(alloc_ld_pc_hash),
    .alloc_ld_op(alloc_ld_op),
    .alloc_ld_w(alloc_ld_w),
    .alloc_ld_cc(alloc_ld_cc),
    .alloc_ld_prd(alloc_ld_prd),
    .alloc_ld_prd_en(alloc_ld_prd_en),
    .alloc_ld_fprd(alloc_ld_fprd),
    .alloc_ld_fprd_en(alloc_ld_fprd_en),
    .alloc_lq_idx(alloc_lq_idx),
    .cur_lq_tail(cur_lq_tail),
    .lq_free_cnt(lq_free_cnt),
    .alloc_st_en(alloc_st_en),
    .alloc_st_rob(alloc_st_rob),
    .alloc_st_w(alloc_st_w),
    .alloc_sq_idx(alloc_sq_idx),
    .cur_sq_tail(cur_sq_tail),
    .sq_free_cnt(sq_free_cnt),
    .agu_ld_en(agu_ld_en),
    .agu_ld_valid(agu_ld_valid),
    .agu_ld_lq_idx(agu_ld_lq_idx),
    .agu_ld_addr(agu_ld_addr & a20_mask),
    .agu_ld_dev(mmu_d_ld_dev),
    .agu_ld_addr_hi_p1(agu_ld_addr_hi_p1 & a20_mask[31:4]),
    .agu_ld_cross(agu_ld_cross),
    .agu_ld_pfn1(agu_ld_pfn1 & a20_mask[31:12]),
    .agu_st_en(agu_st_en),
    .agu_st_valid(agu_st_valid),
    .agu_st_sq_idx(agu_st_sq_idx),
    .agu_st_addr(agu_st_addr & a20_mask),
    .agu_st_addr_px(agu_st_addr_px & a20_mask),
    .agu_st_fpd(agu_st_fpd),
    .fps_v(fps_v), .fps_rob(fps_rob), .fps_idx(fps_idx), .fps_w64(fps_w64), .fps_data(fps_data), .fps_ev_v(fps_ev_v), .fps_ev_idx(fps_ev_idx),
    .agu_st_cross(agu_st_cross),
    .agu_st_pfn1(agu_st_pfn1 & a20_mask[31:12]),
    .agu_st_wdata(agu_st_wdata),
    .ret_st_cnt(ret_st_cnt),
    .ret_ld_cnt(ret_ld_cnt),
    .st_ready_valid(st_ready_valid),
    .st_ready_rob(st_ready_rob),
    .stk_valid(stk_valid), .stk_line0(stk_line0), .stk_line1(stk_line1),
    .viol_chk_busy(viol_chk_busy),
    .viol_chk_rob(viol_chk_rob),
    .mem_viol_valid(mem_viol_valid),
    .mem_viol_rob(mem_viol_rob),
    .l1d_ld_req(lsu_l1d_ld_req),
    .l1d_ld_addr(lsu_l1d_ld_addr),
    .l1d_ld_resp_valid((sm_st_q != SM_IDLE) ? 1'b0 : l1d_ld_resp_valid),
    .l1d_ld_resp_hit(l1d_ld_resp_hit),
    .l1d_ld_resp_rdata(l1d_ld_resp_rdata),
    .l1d_ld_resp_rdata64(l1d_ld_resp_rdata64),
    .l1d_st_req(lsu_l1d_st_req),
    .l1d_st_addr(lsu_l1d_st_addr),
    .l1d_st_wdata(lsu_l1d_st_wdata),
    .l1d_st_be(lsu_l1d_st_be),
    .l1d_st_hi_wdata(lsu_l1d_st_hi_wdata),
    .l1d_st_hi_be(lsu_l1d_st_hi_be),
    .l1d_st_ack(sys_use_l1d ? 1'b0 : l1d_st_ack),
    .l1d_busy(l1d_lsu_busy || sys_unit_hold_l1d || mmu_hold_l1d || dma_req || dma_grant_q || (sm_st_q != SM_IDLE)),
    .l1d_hum_ready(l1d_hum_ready),
    .l1d_miss_set(l1d_miss_set),
    .l1d_refill_done(l1d_refill_done),
    .ext_mmio_en(ext_mmio_en),
    .mmio_rob_head(mmio_rob_head),
    .mmio_rob_head_v(mmio_rob_head_v), .dev_ld_go(dev_ld_go),
    .mmio_req(lsu_mmio_req),
    .mmio_wr(lsu_mmio_wr),
    .mmio_addr(lsu_mmio_addr),
    .mmio_wdata(lsu_mmio_wdata),
    .mmio_be(lsu_mmio_be),
    .mmio_ack(sys_mem_mmio_req ? 1'b0 : ext_mmio_ack),
    .lfb_en(ext_lfb_en),
    .lfb_tag(ext_lfb_tag),
    .lfb_4m(ext_lfb_4m),
    .lfb_rdy(ext_lfb_rdy),
    .lfb_post_v(lsu_lfb_post_v),
    .win_en(ext_win_en),
    .lfb_post_win(lsu_lfb_post_win),
    .eng_en(ext_eng_en),
    .lfb_post_eng(lsu_lfb_post_eng), .vd_en(ext_vd_en), .vd_tag(ext_vd_tag), .vd_rdy(ext_vd_rdy), .lfb_post_vd(lsu_lfb_post_vd),
    .lfb_rd_en(ext_lfb_rd_en),
    .lfb_rd_req(lfb_rd_req),
    .lfb_rd_hit(lfb_rd_hit),
    .lfb_rd_data(lfb_rd_data),
    .lfb_rd_busy(lfb_rd_busy),
    .lfb_rd_wait(lfb_rd_wait),
    .rob_has_sys(rob_has_sys),
    .mmio_rdata(ext_mmio_rdata),
    .ld_wake_v(ld_wake_v),
    .ld_wake_prd(ld_wake_prd),
    .ld_s1_will_wb(ld_s1_will_wb),
    .ld_s1_prd(ld_s1_prd),
    .ld_s1_cancel(ld_s1_cancel),
    .ld_int_wb(ld_int_wb),
    .ld_fp_wb(ld_fp_wb),
    .ld_fpw_v(ld_fpw_v), .ld_fpw_fprd(ld_fpw_fprd), .ld_fpw_ok(ld_fpw_ok),
    .sq_empty(sq_empty),
    .mmio_busy(lsu_mmio_busy),
    .cnt_sq_forwards(cnt_sq_forwards)
  );

  (* keep_hierarchy = "yes" *)
  int_muldiv u_muldiv (
    .clk(clk), .rst(core_rst),
    .flush(lsu_flush),
    .flush_rng(fpu_flush_rng),
    .req_valid(muldiv_req_valid),
    .req_op(muldiv_req_op),
    .req_width(muldiv_req_width),
    .req_rob_idx(muldiv_req_rob_idx),
    .req_prd(muldiv_req_prd),
    .req_prd_en(muldiv_req_prd_en),
    .req_pflg_dst(muldiv_req_pflg_dst),
    .req_writes_flags(muldiv_req_writes_flags),
    .req_pcf_dst(muldiv_req_pcf_dst),
    .req_writes_cf(muldiv_req_writes_cf),
    .req_src1(muldiv_req_src1),
    .req_src2(muldiv_req_src2),
    .req_old_flags(muldiv_req_old_flags),
    .div_busy(muldiv_div_busy),
    .prep_busy(muldiv_prep_busy),
    .wb_out(muldiv_wb)
  );

  (* keep_hierarchy = "yes" *)
  x87_fpu u_fpu (
    .clk(clk), .rst(core_rst),
    .flush(lsu_flush),
    .flush_rng(fpu_flush_rng),
    .req0_valid(fpu0_req_valid),
    .req0_op(fpu0_req_op),
    .req0_cc(fpu0_req_cc),
    .req0_fpcw_mode(fpu0_req_fpcw_mode),
    .req0_rob_idx(fpu0_req_rob_idx),
    .req0_fprd(fpu0_req_fprd),
    .req0_fprd_en(fpu0_req_fprd_en),
    .req0_fpcc_dst(fpu0_req_fpcc_dst),
    .req0_fp_writes_cc(fpu0_req_fp_writes_cc),
    .req0_prd(fpu0_req_prd),
    .req0_prd_en(fpu0_req_prd_en),
    .req0_fp_top(fpu0_req_fp_top),
    .req0_fpcc_in(fpu0_req_fpcc_in),
    .req0_int_old(fpu0_req_int_old),
    .req0_width(fpu0_req_width),
    .req0_fnx(fpu0_req_fnx),
    .req0_use_imm(fpu0_req_use_imm),
    .req0_imm8(fpu0_req_imm8),
    .req0_fa(fpu0_req_fa),
    .req0_fb(fpu0_req_fb),
    .req0_bypa(fpu0_req_bypa),
    .req0_bypb(fpu0_req_bypb),
    .req1_valid(fpu1_req_valid),
    .req1_op(fpu1_req_op),
    .req1_cc(fpu1_req_cc),
    .req1_fpcw_mode(fpu1_req_fpcw_mode),
    .req1_rob_idx(fpu1_req_rob_idx),
    .req1_fprd(fpu1_req_fprd),
    .req1_fprd_en(fpu1_req_fprd_en),
    .req1_fpcc_dst(fpu1_req_fpcc_dst),
    .req1_fp_writes_cc(fpu1_req_fp_writes_cc),
    .req1_prd(fpu1_req_prd),
    .req1_prd_en(fpu1_req_prd_en),
    .req1_sq(fpu1_req_sq), .req1_pks(fpu1_req_pks),
    .req1_width(fpu1_req_width),
    .req1_use_imm(fpu1_req_use_imm),
    .req1_fnx(fpu1_req_fnx),
    .req1_imm8(fpu1_req_imm8),
    .req1_fa(fpu1_req_fa),
    .req1_fb(fpu1_req_fb),
    .req1_bypa(fpu1_req_bypa),
    .req1_bypb(fpu1_req_bypb),
    .divsqrt_busy(fpu_divsqrt_busy),
    .wb0_stall(fpu_wb0_stall),
    .wb1_stall(fpu_wb1_stall),
    .fp0_int_pend(fpu_fp0_int_pend),
    .fp1_int_pend(fpu_fp1_int_pend),
    .fp_wake0_v(fp_wake0_v),
    .fp_wake0_fprd(fp_wake0_fprd),
    .fp_wake0m_v(fp_wake0m_v),
    .fp_wake0m_fprd(fp_wake0m_fprd),
    .fp_wake_cc_v(fp_wake_cc_v),
    .fp_wake_cc_dst(fp_wake_cc_dst),
    .fp_wake1_v(fp_wake1_v),
    .fp_wake1_fprd(fp_wake1_fprd),
    .fp_wake1d_v(fp_wake1d_v),
    .fp_wake1m_v(fp_wake1m_v),
    .fp_wake1m_fprd(fp_wake1m_fprd),
    .fp_wake1d_fprd(fp_wake1d_fprd),
    .fp_s1_will_wb0(fp_s1_will_wb0),
    .fp_s1_fprd0(fp_s1_fprd0),
    .fp_s1_will_wb1(fp_s1_will_wb1),
    .fp_s1_fprd1(fp_s1_fprd1),
    .fp_wb0(fp_wb0),
    .fp_int1(fp_int1), .fp1_raw_v(fp1_raw_v), .fp1_raw32(fp1_raw32),
    .fps_v(fps_v), .fps_rob(fps_rob), .fps_idx(fps_idx), .fps_w64(fps_w64), .fps_data(fps_data), .fps_ev_v(fps_ev_v), .fps_ev_idx(fps_ev_idx),
    .fp_wb1(fp_wb1)
  );

`ifdef PERF_PROBE
  `include "perf_probe_top.svh"
`endif

endmodule
