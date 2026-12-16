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
module x86_k62_top (
  input  logic         clk,
  input  logic         rst,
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

  // External Backing Memory (DDR4 / System RAM) 256-bit Cache Line Port
  output logic         mem_req,
  output logic         mem_wr,
  output logic [31:5]  mem_addr,
  output logic [255:0] mem_wdata,
  input  logic         mem_ack,
  input  logic [255:0] mem_rdata,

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

  // Debug / Trace Retire Signals (for lockstep verification)
  output logic [2:0]   dbg_ret_insn_v,
  output logic [31:0]  dbg_ret_insn_pc0,
  output logic [31:0]  dbg_ret_insn_pc1,
  output logic [31:0]  dbg_ret_insn_pc2,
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
  output logic [31:0]  cnt_sq_forwards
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
  logic               bpu_d_br_valid, bpu_d_snap_req, bpu_d_ftb_ok, bpu_d_ftb_clear;
  logic [31:0]        bpu_d_br_pc, bpu_d_fetch_pc;
  logic [3:0]         bpu_d_br_end_off;
  logic               bpu_d_is_cond, bpu_d_is_call, bpu_d_is_ret, bpu_d_is_ind;
  logic [31:0]        bpu_d_direct_target, bpu_d_next_pc;
  logic               bpu_d_f1_pred_taken;
  logic [31:0]        bpu_d_f1_pred_target;
  logic               bpu_d_pred_taken, bpu_d_override;
  logic [31:0]        bpu_d_pred_target;
  logic [BR_TAG_BITS-1:0] bpu_d_br_tag;

  // Frontend <-> L1I
  logic               l1i_f1_req;
  logic [31:0]        l1i_f1_addr;
  logic               l1i_f2_valid, l1i_f2_hit;
  logic [255:0]       l1i_f2_line;
  logic [31:0]        l1i_f2_addr;
  logic               l1i_miss_busy;
  logic               smc_inval_pulse;

  // L1I/L1D <-> L2 URAM Cache
  logic               l1i_l2_req, l1i_l2_ack;
  logic [31:5]        l1i_l2_addr;
  logic [255:0]       l1i_l2_rdata;

  logic               l1d_l2_req, l1d_l2_wr, l1d_l2_ack;
  logic [31:5]        l1d_l2_addr;
  logic [255:0]       l1d_l2_wdata, l1d_l2_rdata;

  logic               smc_snoop_valid;
  logic [31:5]        smc_snoop_line_addr;
  logic               l1d_ic_checked, l1d_ic_hit_ack;
  logic [255:0]       l1d_ic_rdata;
  logic               smc_full_flush, smc_uc_inval, st_ready_smc;

  // Frontend <-> Backend
  dec_uop_t           uq_uops [0:2];
  uq_meta_t           uq_meta [0:2];
  logic [1:0]         uq_pop_cnt;
  logic               redirect_valid;
  logic [31:0]        redirect_pc;
  br_res_t            ex_br;
  logic               df_flag;

  // Backend <-> LSU
  logic               lsu_flush;
  logic [ROB_SIZE-1:0] lsu_flush_mask;
  logic [LQ_BITS:0]   lsu_ckpt_lq_tail, cur_lq_tail;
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

  logic               agu_ld_valid, agu_st_valid;
  logic [LQ_BITS-1:0] agu_ld_lq_idx;
  logic [SQ_BITS-1:0] agu_st_sq_idx;
  logic [31:0]        agu_ld_addr, agu_st_addr, agu_st_addr_p3, agu_st_wdata;
  logic [27:0]        agu_ld_addr_hi_p1;
  logic [1:0]         ret_st_cnt, ret_ld_cnt;
  logic               st_ready_valid;
  logic [ROB_BITS-1:0] st_ready_rob;
  logic               viol_chk_busy, mem_viol_valid;
  logic [ROB_BITS-1:0] viol_chk_rob, mem_viol_rob;
  logic               ld_wake_v, ld_s1_will_wb, ld_s1_cancel;
  logic [PRF_BITS-1:0] ld_wake_prd, ld_s1_prd;
  cdb_t               ld_int_wb;
  fp_cdb_t            ld_fp_wb;
  logic               sq_empty;

  // LSU <-> L1D
  logic               l1d_ld_req, l1d_ld_resp_valid, l1d_ld_resp_hit;
  logic [31:0]        l1d_ld_addr, l1d_ld_resp_rdata;
  logic [63:0]        l1d_ld_resp_rdata64;
  logic               l1d_st_req, l1d_st_ack, l1d_busy;
  logic [31:0]        l1d_st_addr, l1d_st_wdata, l1d_st_hi_wdata;
  logic [3:0]         l1d_st_be, l1d_st_hi_be;

  // Backend <-> MulDiv
  logic               muldiv_req_valid, muldiv_req_prd_en, muldiv_req_writes_flags, muldiv_req_writes_cf, muldiv_div_busy;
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
  logic [79:0]        fpu0_req_fa, fpu0_req_fb;
  logic [1:0]         fpu0_req_bypa, fpu0_req_bypb;

  logic               fpu1_req_valid, fpu1_req_fprd_en, fpu1_req_fp_writes_cc, fpu1_req_prd_en, fpu1_req_prd2_en;
  uop_op_t            fpu1_req_op;
  logic [3:0]         fpu1_req_cc, fpu1_req_fpcw_mode;
  logic [ROB_BITS-1:0] fpu1_req_rob_idx;
  logic [FPRF_BITS-1:0] fpu1_req_fprd;
  logic [FPCC_BITS-1:0] fpu1_req_fpcc_dst;
  logic [PRF_BITS-1:0] fpu1_req_prd, fpu1_req_prd2;
  logic [79:0]        fpu1_req_fa, fpu1_req_fb;
  logic [1:0]         fpu1_req_bypa, fpu1_req_bypb;

  logic               fpu_divsqrt_busy, fpu_wb0_stall, fpu_wb1_stall;
  logic               fp_wake0_v, fp_wake0m_v, fp_wake_cc_v, fp_wake1_v, fp_wake1d_v;
  logic               fp_s1_will_wb0, fp_s1_will_wb1;
  logic [FPRF_BITS-1:0] fp_wake0_fprd, fp_wake0m_fprd, fp_wake1_fprd, fp_wake1d_fprd;
  logic [FPRF_BITS-1:0] fp_s1_fprd0, fp_s1_fprd1;
  logic [FPCC_BITS-1:0] fp_wake_cc_dst;
  fp_cdb_t            fp_wb0, fp_wb1;

  // Simple I/O bus (minimal PIT stub)
  logic               io_rd, io_wr;
  logic [15:0]        io_port;
  logic [31:0]        io_wdata, io_rdata;
  logic [15:0]        pit_cnt;
  logic               pit_hi;

  always_ff @(posedge clk) begin
    if (rst) begin
      pit_cnt <= 16'hFFFF;
      pit_hi  <= 1'b0;
    end else begin
      pit_cnt <= pit_cnt - 16'd1;
      if (io_rd && (io_port == 16'h0040)) pit_hi <= ~pit_hi;
      if (io_wr && (io_port == 16'h0043)) pit_hi <= 1'b0;
    end
  end

  always_comb begin
    io_rdata = 32'd0;
    if (io_port == 16'h0040)
      io_rdata = {24'd0, pit_hi ? pit_cnt[15:8] : pit_cnt[7:0]};
  end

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

  // --------------------------------------------------------------------------
  // Submodule Instantiations
  // Keep ONLY top-level Pblock boundaries clean while allowing full rebuilt
  // flattening INSIDE each submodule (zero cross-Pblock cell leakage!).
  // --------------------------------------------------------------------------
  (* keep_hierarchy = "yes" *)
  bpu u_bpu (
    .clk(clk), .rst(rst),
    .f1_pc(bpu_f1_pc),
    .f1_ftb_hit(bpu_f1_ftb_hit),
    .f1_pred_taken(bpu_f1_pred_taken),
    .f1_pred_target(bpu_f1_pred_target),
    .f1_pred_end_off(bpu_f1_pred_end_off),
    .pre_en(bpu_pre_en),
    .pre_pc(bpu_pre_pc),
    .d_br_valid(bpu_d_br_valid),
    .d_snap_req(bpu_d_snap_req),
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
    .d_override(bpu_d_override),
    .d_br_tag(bpu_d_br_tag),
    .ex_br(ex_br)
  );

  (* keep_hierarchy = "yes" *)
  l1i_cache u_l1i (
    .clk(clk), .rst(rst),
    .f1_req(l1i_f1_req),
    .f1_addr(l1i_f1_addr),
    .f2_valid(l1i_f2_valid),
    .f2_hit(l1i_f2_hit),
    .f2_line(l1i_f2_line),
    .f2_addr(l1i_f2_addr),
    .miss_busy(l1i_miss_busy),
    .snoop_valid(smc_snoop_valid),
    .snoop_line_addr(smc_snoop_line_addr),
    .smc_inval_pulse(smc_inval_pulse),
    .l2_req(l1i_l2_req),
    .l2_addr(l1i_l2_addr),
    .l2_ack(l1d_ic_hit_ack || l1i_l2_ack),
    .l2_rdata(l1d_ic_hit_ack ? l1d_ic_rdata : l1i_l2_rdata),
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
    .busy(l1d_busy),
    .snoop_valid(smc_snoop_valid),
    .snoop_line_addr(smc_snoop_line_addr),
    .ic_snoop_req(l1i_l2_req),
    .ic_snoop_addr(l1i_l2_addr),
    .ic_snoop_checked(l1d_ic_checked),
    .ic_snoop_hit_ack(l1d_ic_hit_ack),
    .ic_snoop_rdata(l1d_ic_rdata),
    .l2_req(l1d_l2_req),
    .l2_wr(l1d_l2_wr),
    .l2_addr(l1d_l2_addr),
    .l2_wdata(l1d_l2_wdata),
    .l2_ack(l1d_l2_ack),
    .l2_rdata(l1d_l2_rdata),
    .cnt_ld_hits(cnt_l1d_ld_hits),
    .cnt_ld_misses(cnt_l1d_ld_misses),
    .cnt_st_hits(cnt_l1d_st_hits),
    .cnt_st_misses(cnt_l1d_st_misses)
  );

  (* keep_hierarchy = "yes" *)
  l2_uram_cache u_l2 (
    .clk(clk), .rst(rst),
    .d_req(l1d_l2_req),
    .d_wr(l1d_l2_wr),
    .d_addr(l1d_l2_addr),
    .d_wdata(l1d_l2_wdata),
    .d_ack(l1d_l2_ack),
    .d_rdata(l1d_l2_rdata),
    .i_req(l1i_l2_req && l1d_ic_checked && !l1d_ic_hit_ack),
    .i_addr(l1i_l2_addr),
    .i_ack(l1i_l2_ack),
    .i_rdata(l1i_l2_rdata),
    .mem_req(mem_req),
    .mem_wr(mem_wr),
    .mem_addr(mem_addr),
    .mem_wdata(mem_wdata),
    .mem_ack(mem_ack),
    .mem_rdata(mem_rdata),
    .cnt_l2_hits(cnt_l2_hits),
    .cnt_l2_misses(cnt_l2_misses)
  );

  logic [31:0] seg_base_arr [0:5];
  assign seg_base_arr[SEG_ES] = cfg_es_base;
  assign seg_base_arr[SEG_CS] = cfg_cs_base;
  assign seg_base_arr[SEG_SS] = cfg_ss_base;
  assign seg_base_arr[SEG_DS] = cfg_ds_base;
  assign seg_base_arr[SEG_FS] = cfg_fs_base;
  assign seg_base_arr[SEG_GS] = cfg_gs_base;
  wire seg_is_flat = (cfg_es_base == 32'd0) && (cfg_cs_base == 32'd0) &&
                     (cfg_ss_base == 32'd0) && (cfg_ds_base == 32'd0) &&
                     (cfg_fs_base == 32'd0) && (cfg_gs_base == 32'd0);

  (* keep_hierarchy = "yes" *)
  fetch_decode u_fe (
    .clk(clk), .rst(rst),
    .entry_pc(entry_pc),
    .df_flag(df_flag),
    .cs_d_mode(cfg_cs_d_mode),
    .ss_b_mode(cfg_ss_b_mode),
    .seg_base_cs(cfg_cs_base),
    .seg_is_flat(seg_is_flat),
    .redirect_valid(redirect_valid),
    .redirect_pc(redirect_pc),
    .l1i_f1_req(l1i_f1_req),
    .l1i_f1_addr(l1i_f1_addr),
    .l1i_f2_valid(l1i_f2_valid),
    .l1i_f2_hit(l1i_f2_hit),
    .l1i_f2_line(l1i_f2_line),
    .l1i_f2_addr(l1i_f2_addr),
    .l1i_miss_busy(l1i_miss_busy),
    .smc_inval(smc_inval_pulse || smc_uc_inval),
    .bpu_f1_pc(bpu_f1_pc),
    .bpu_f1_ftb_hit(bpu_f1_ftb_hit),
    .bpu_f1_pred_taken(bpu_f1_pred_taken),
    .bpu_f1_pred_target(bpu_f1_pred_target),
    .bpu_f1_pred_end_off(bpu_f1_pred_end_off),
    .bpu_pre_en(bpu_pre_en),
    .bpu_pre_pc(bpu_pre_pc),
    .bpu_d_br_valid(bpu_d_br_valid),
    .bpu_d_snap_req(bpu_d_snap_req),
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
    .bpu_d_override(bpu_d_override),
    .bpu_d_br_tag(bpu_d_br_tag),
    .uq_out(uq_uops),
    .uq_meta_out(uq_meta),
    .uq_pop_cnt(uq_pop_cnt),
    .dbg_f1_pc(dbg_f1_pc),
    .dbg_fb_cnt(dbg_fb_cnt),
    .dbg_uq_cnt(dbg_uq_cnt)
  );

  (* keep_hierarchy = "yes" *)
  ooo_backend u_be (
    .clk(clk), .rst(rst),
    .init_esp(init_esp),
    .seg_base(seg_base_arr),
    .uq_in(uq_uops),
    .uq_meta_in(uq_meta),
    .uq_pop_cnt(uq_pop_cnt),
    .redirect_valid(redirect_valid),
    .redirect_pc(redirect_pc),
    .ex_br_out(ex_br),
    .df_flag_out(df_flag),
    .lsu_flush(lsu_flush),
    .smc_full_flush_out(smc_full_flush),
    .smc_uc_inval_out(smc_uc_inval),
    .lsu_flush_mask(lsu_flush_mask),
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
    .agu_ld_valid(agu_ld_valid),
    .agu_ld_lq_idx(agu_ld_lq_idx),
    .agu_ld_addr(agu_ld_addr),
    .agu_ld_addr_hi_p1(agu_ld_addr_hi_p1),
    .agu_st_valid(agu_st_valid),
    .agu_st_sq_idx(agu_st_sq_idx),
    .agu_st_addr(agu_st_addr),
    .agu_st_addr_p3(agu_st_addr_p3),
    .agu_st_wdata(agu_st_wdata),
    .ret_st_cnt(ret_st_cnt),
    .ret_ld_cnt(ret_ld_cnt),
    .st_ready_valid(st_ready_valid),
    .st_ready_rob(st_ready_rob),
    .st_ready_smc(st_ready_smc),
    .viol_chk_busy(viol_chk_busy),
    .viol_chk_rob(viol_chk_rob),
    .mem_viol_valid(mem_viol_valid),
    .mem_viol_rob(mem_viol_rob),
    .smc_inval_in(smc_inval_pulse),
    .l1d_busy_in(l1d_busy),
    .ld_wake_v(ld_wake_v),
    .ld_wake_prd(ld_wake_prd),
    .ld_s1_will_wb(ld_s1_will_wb),
    .ld_s1_prd(ld_s1_prd),
    .ld_s1_cancel(ld_s1_cancel),
    .ld_int_wb(ld_int_wb),
    .ld_fp_wb(ld_fp_wb),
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
    .fpu1_req_prd2(fpu1_req_prd2),
    .fpu1_req_prd2_en(fpu1_req_prd2_en),
    .fpu1_req_fa(fpu1_req_fa),
    .fpu1_req_fb(fpu1_req_fb),
    .fpu1_req_bypa(fpu1_req_bypa),
    .fpu1_req_bypb(fpu1_req_bypb),
    .fpu_divsqrt_busy(fpu_divsqrt_busy),
    .fpu_wb0_stall(fpu_wb0_stall),
    .fpu_wb1_stall(fpu_wb1_stall),
    .fp_wake0_v(fp_wake0_v),
    .fp_wake0_fprd(fp_wake0_fprd),
    .fp_wake0m_v(fp_wake0m_v),
    .fp_wake0m_fprd(fp_wake0m_fprd),
    .fp_wake_cc_v(fp_wake_cc_v),
    .fp_wake_cc_dst(fp_wake_cc_dst),
    .fp_wake1_v(fp_wake1_v),
    .fp_wake1_fprd(fp_wake1_fprd),
    .fp_wake1d_v(fp_wake1d_v),
    .fp_wake1d_fprd(fp_wake1d_fprd),
    .fp_s1_will_wb0(fp_s1_will_wb0),
    .fp_s1_fprd0(fp_s1_fprd0),
    .fp_s1_will_wb1(fp_s1_will_wb1),
    .fp_s1_fprd1(fp_s1_fprd1),
    .fp_wb0(fp_wb0),
    .fp_wb1(fp_wb1),
    .io_rd(io_rd),
    .io_wr(io_wr),
    .io_port(io_port),
    .io_wdata(io_wdata),
    .io_rdata(io_rdata),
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
    .dbg_rob_head_op(dbg_rob_head_op)
  );

  (* keep_hierarchy = "yes" *)
  lsu u_lsu (
    .clk(clk), .rst(rst),
    .flush(lsu_flush),
    .smc_full_flush(smc_full_flush),
    .flush_mask(lsu_flush_mask),
    .ckpt_lq_tail(lsu_ckpt_lq_tail),
    .ckpt_sq_tail(lsu_ckpt_sq_tail),
    .l1i_f1_req_in(l1i_f2_valid && l1i_f2_hit),
    .l1i_f1_hash_in({l1i_f2_addr[19:12] ^ l1i_f2_addr[27:20],
                     l1i_f2_addr[15:8]  ^ l1i_f2_addr[23:16],
                     l1i_f2_addr[12:5]  ^ l1i_f2_addr[20:13],
                     {l1i_f2_addr[10:5], l1i_f2_addr[17:16]} ^ l1i_f2_addr[24:17]}),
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
    .agu_ld_valid(agu_ld_valid),
    .agu_ld_lq_idx(agu_ld_lq_idx),
    .agu_ld_addr(agu_ld_addr),
    .agu_ld_addr_hi_p1(agu_ld_addr_hi_p1),
    .agu_st_valid(agu_st_valid),
    .agu_st_sq_idx(agu_st_sq_idx),
    .agu_st_addr(agu_st_addr),
    .agu_st_addr_p3(agu_st_addr_p3),
    .agu_st_wdata(agu_st_wdata),
    .ret_st_cnt(ret_st_cnt),
    .ret_ld_cnt(ret_ld_cnt),
    .st_ready_valid(st_ready_valid),
    .st_ready_rob(st_ready_rob),
    .st_ready_smc(st_ready_smc),
    .viol_chk_busy(viol_chk_busy),
    .viol_chk_rob(viol_chk_rob),
    .mem_viol_valid(mem_viol_valid),
    .mem_viol_rob(mem_viol_rob),
    .l1d_ld_req(l1d_ld_req),
    .l1d_ld_addr(l1d_ld_addr),
    .l1d_ld_resp_valid(l1d_ld_resp_valid),
    .l1d_ld_resp_hit(l1d_ld_resp_hit),
    .l1d_ld_resp_rdata(l1d_ld_resp_rdata),
    .l1d_ld_resp_rdata64(l1d_ld_resp_rdata64),
    .l1d_st_req(l1d_st_req),
    .l1d_st_addr(l1d_st_addr),
    .l1d_st_wdata(l1d_st_wdata),
    .l1d_st_be(l1d_st_be),
    .l1d_st_hi_wdata(l1d_st_hi_wdata),
    .l1d_st_hi_be(l1d_st_hi_be),
    .l1d_st_ack(l1d_st_ack),
    .l1d_busy(l1d_busy),
    .ld_wake_v(ld_wake_v),
    .ld_wake_prd(ld_wake_prd),
    .ld_s1_will_wb(ld_s1_will_wb),
    .ld_s1_prd(ld_s1_prd),
    .ld_s1_cancel(ld_s1_cancel),
    .ld_int_wb(ld_int_wb),
    .ld_fp_wb(ld_fp_wb),
    .sq_empty(sq_empty),
    .cnt_sq_forwards(cnt_sq_forwards)
  );

  (* keep_hierarchy = "yes" *)
  int_muldiv u_muldiv (
    .clk(clk), .rst(rst),
    .flush(lsu_flush),
    .flush_mask(lsu_flush_mask),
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
    .wb_out(muldiv_wb)
  );

  (* keep_hierarchy = "yes" *)
  x87_fpu u_fpu (
    .clk(clk), .rst(rst),
    .flush(lsu_flush),
    .flush_mask(lsu_flush_mask),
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
    .req1_prd2(fpu1_req_prd2),
    .req1_prd2_en(fpu1_req_prd2_en),
    .req1_fa(fpu1_req_fa),
    .req1_fb(fpu1_req_fb),
    .req1_bypa(fpu1_req_bypa),
    .req1_bypb(fpu1_req_bypb),
    .divsqrt_busy(fpu_divsqrt_busy),
    .wb0_stall(fpu_wb0_stall),
    .wb1_stall(fpu_wb1_stall),
    .fp_wake0_v(fp_wake0_v),
    .fp_wake0_fprd(fp_wake0_fprd),
    .fp_wake0m_v(fp_wake0m_v),
    .fp_wake0m_fprd(fp_wake0m_fprd),
    .fp_wake_cc_v(fp_wake_cc_v),
    .fp_wake_cc_dst(fp_wake_cc_dst),
    .fp_wake1_v(fp_wake1_v),
    .fp_wake1_fprd(fp_wake1_fprd),
    .fp_wake1d_v(fp_wake1d_v),
    .fp_wake1d_fprd(fp_wake1d_fprd),
    .fp_s1_will_wb0(fp_s1_will_wb0),
    .fp_s1_fprd0(fp_s1_fprd0),
    .fp_s1_will_wb1(fp_s1_will_wb1),
    .fp_s1_fprd1(fp_s1_fprd1),
    .fp_wb0(fp_wb0),
    .fp_wb1(fp_wb1)
  );

endmodule
