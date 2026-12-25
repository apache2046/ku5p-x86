// ============================================================================
// sys_unit.sv — Complete x86-32 System / Protected-Mode / V86 / Interrupt Engine
// Executes strictly at ROB head (0 gates on OoO ALU0/IQ/Rename/LSU fast paths!).
//
// Features:
//   - Full CR0..CR4, DR0..DR7, 64-bit TSC, Architectural EFLAGS[21:0]
//   - 6 Segment Caches (ES,CS,SS,DS,FS,GS) + LDTR + TR + GDTR + IDTR + CPL
//   - Real Mode (16/32b), Protected Mode (16/32b), Virtual-8086 (V86) Mode
//   - Full descriptor table walk, privilege/DPL/RPL checks, Accessed/Busy WB
//   - Direct & Call-Gate JMP/CALL FAR (same-priv & inner-priv TSS stack switch + params)
//   - RETF / RETF imm16 (same-priv & outer-priv + nulling DPL<CPL data segs)
//   - INT n / INT3 / INTO / BOUND / Hardware Exceptions / External INTR & NMI
//   - IRET / IRETD (RM, V86, PM same-priv, PM outer-priv, PM->V86 return!)
//   - CLI/STI/PUSHF/POPF (exact CPL/IOPL/VM rules + 1-insn STI/SS shadow!)
//   - CPUID (586/K6-2), RDTSC, CLTS, MOV CR/DR, LGDT/LIDT/SGDT/SIDT,
//     LLDT/LTR/SLDT/STR, LMSW/SMSW, LAR/LSL/VERR/VERW/ARPL
//   - MOV Sreg / PUSH Sreg / POP Sreg / LES / LDS / LSS / LFS / LGS
//   - Port IN/OUT with IOPL & TSS I/O Permission Bitmap (IOPB) enforcement; REP INS / REP OUTS by blocks (S_RIO_*)
//   - Wakeable HLT (on INTR/NMI in sys_mode) & FSTENV/FLDENV/FSAVE/FRSTOR
// ============================================================================
module sys_unit #(
  parameter bit SYS_MODE_CONST  = 1'b0,
  parameter bit SYS_MODE_VAL    = 1'b0,
  parameter bit ENABLE_INIT_DBG = 1'b1
) (
  input  logic                  clk,
  input  logic                  rst,
  input  logic                  sys_mode_in,    // 0=flat benchmark/unit mode, 1=full x86 PC/PM mode
  // Flat-mode backward-compatible override inputs (used when sys_mode == 0)
  input  logic                  cfg_cs_d_mode,
  input  logic                  cfg_ss_b_mode,
  input  logic [31:0]           cfg_seg_base [0:5],

  // Optional 1-cycle Architectural State Injection (for 86Box JSON single-step harness)
  input  logic                  init_we_in,
  input  logic [31:0]           init_cr0,
  input  logic [31:0]           init_cr3,
  input  logic [31:0]           init_eflags,
  input  logic [31:0]           init_gdtr_base,
  input  logic [15:0]           init_gdtr_lim,
  input  logic [31:0]           init_idtr_base,
  input  logic [15:0]           init_idtr_lim,
  input  x86_k62_pkg::seg_desc_t init_segs [0:5],
  input  x86_k62_pkg::seg_desc_t init_ldtr,
  input  x86_k62_pkg::seg_desc_t init_tr,

  // Request from ROB Head (launched ONLY after ret_q & SQ are drained!)
  input  logic                  req_valid,
  input  x86_k62_pkg::sys_subop_t req_subop,
  input  x86_k62_pkg::width_t   req_width,
  input  logic [3:0]            req_cc,
  input  logic [2:0]            req_seg_id,     // operand memory segment (for LGDT/SGDT/ARPL/FENV...)
  input  logic                  req_addr16,
  input  logic [31:0]           req_v1,         // primary operand (EA, sel, offset, val, etc.)
  input  logic [31:0]           req_v2,         // secondary operand (sel for far ptr, reg src, etc.)
  input  logic [31:0]           req_imm,        // packed subop/reg/aux/flags/imm16
  input  logic [31:0]           req_pc,         // faulting/current instruction EIP
  input  logic [31:0]           req_next_pc,    // next instruction EIP
  // Architectural state snapshots from ooo_backend
  input  logic [31:0]           arch_gpr [0:7],
  input  logic [5:0]            arch_spazo_cf,  // {OF, SF, ZF, AF, PF, CF}
  input  logic [15:0]           arch_fpcw,
  input  logic [3:0]            arch_fpcc,
  input  logic [2:0]            arch_fp_top,
  input  logic [79:0]           arch_fp_rdata,   // the register at arch_fp_top + fp_ridx of a clock ago
  input  logic                  arch_fp_quiet,   // no result of the FP pipes is on its way: registers may be written
`ifdef SIMULATION
  input  logic [79:0]           arch_fp_rdata_c, // the register at arch_fp_top + fp_ridx (for a check)
`endif
  output logic [2:0]            fp_ridx,
  input  logic                  arch_df,
  // Exception / External Interrupt inputs
  input  logic [4:0]            req_exc_vec,
  input  logic [15:0]           req_exc_err,
  input  logic                  req_exc_has_err,
  input  logic [31:0]           req_pf_cr2,
  input  logic                  ext_intr,
  input  logic [7:0]            ext_intr_vec,
  input  logic                  ext_nmi,
  input  logic                  ret_insn_pulse, // 1-cycle pulse when a normal insn retires (clears int_shadow)
  output logic                  ext_inta,

  // Coherent Physical Memory Interface (muxed onto u_l1d while ROB/LSU idle!)
  output logic                  mem_req,
  output logic                  mem_wr,
  output logic [31:0]           mem_addr,
  output logic [31:0]           mem_wdata,
  output logic [3:0]            mem_be,
  output logic [31:0]           mem_wdata_hi,   // second dword of an 8-byte write (same cache line, RAM only)
  output logic [3:0]            mem_be_hi,
  input  logic                  mem_ack,
  input  logic [31:0]           mem_rdata,
  input  logic [31:0]           mem_rdata_hi,   // dword at mem_addr+4 (same 32B line, valid with mem_rd64_ok)
  input  logic                  mem_rd64_ok,    // RAM (not MMIO) access
  // Every store that reaches L1D (CPU, page walker, DMA): keeps the descriptor cache coherent
  input  logic                  snoop_valid,
  input  logic [31:5]           snoop_line_addr,

  // MMU Translation & TLB Flush Interface
  output logic                  mmu_flush_all,
  output logic                  mmu_flush_global,
  output logic                  mmu_invlpg_en,
  output logic [31:0]           mmu_invlpg_vaddr,
  output logic                  mmu_sys_req,
  output logic [31:0]           mmu_sys_vaddr,
  output logic                  mmu_sys_wr,
  output logic                  mmu_sys_user,
  output logic                  mmu_sys_no_alloc,
  input  logic                  mmu_sys_ack,
  input  logic [31:0]           mmu_sys_paddr,
  input  logic                  mmu_sys_fault,
  input  logic [31:0]           mmu_sys_pf_cr2,
  input  logic [15:0]           mmu_sys_pf_err,

  // Port I/O Bus (supports wait-states via io_ack)
  output logic                  io_rd,
  output logic                  io_wr,
  output logic [15:0]           io_port,
  output logic [1:0]            io_width,
  output logic [31:0]           io_wdata,
  input  logic [31:0]           io_rdata,
  input  logic                  io_ack,
  output logic [31:0]           io_in_data_out, // captured io_rdata for INS temp-reg WB; SYS_REP_IO: number of elements
  input  logic                  rio_stop,       // somebody else needs the L1D (DMA): REP INS / OUTS end their block early
  input  logic                  a20m,           // address bit 20 is forced to 0

  // Architectural Writeback Pulses -> ooo_backend (while ROB drained)
  output logic                  wb_gpr_we,
  output logic [2:0]            wb_gpr_idx,
  output logic [31:0]           wb_gpr_data,
  output logic                  wb_flg_we,      // writes SPAZO
  output logic                  wb_cf_we,       // writes CF
  output logic [5:0]            wb_flg_data,    // {OF, SF, ZF, AF, PF, CF}
  output logic                  wb_df_we,
  output logic                  wb_df_data,
  output logic                  wb_fpcw_we,
  output logic [15:0]           wb_fpcw_data,
  output logic                  wb_fp_we,
  output logic [2:0]            wb_fp_idx,
  output logic [79:0]           wb_fp_data,
  output logic                  wb_fp_st_we,
  output logic [2:0]            wb_fp_top,
  input  logic [7:0]            arch_fp_tag,    // x87 registers that hold a value
  output logic                  wb_fp_tag_we,
  output logic [7:0]            wb_fp_tag,
  output logic [3:0]            wb_fp_cc,

  // Completion & Control Outputs
  output logic                  busy,
  output logic                  done,           // 1-cycle completion pulse
  output logic                  done_redirect,  // 1 -> redirect fetch to done_eip
  output logic [31:0]           done_eip,
  output logic                  done_rep_1x,    // ... which is a REP INS / OUTS: one element at a time this time
  output logic                  done_inval_uc,  // 1 -> invalidate uop_cache + FTB (CS.D/SS.B/CR0/CR3/INVLPG/DF)
  output logic                  done_flush_bpu, // 1 -> flush RAS + FTB (true CR0/CR3/CR4/CS-mode switch only!)
  output logic                  done_set_halt,  // 1 -> enter halted state
  output logic                  done_faulted,   // 1 -> last op delivered an architectural fault (debug/TB)
  output logic [4:0]            done_fault_vec,
  output logic [15:0]           done_fault_err,
  output logic                  int_shadow_out, // 1 -> inhibit INTR on next 1 insn (STI / MOV SS)
  output logic                  tf_out,         // EFLAGS.TF
  output logic                  ss_ld_out,      // the last request loaded SS (no single-step trap behind it)
  output logic                  intr_ready,     // 1 -> unmasked INTR or NMI ready to take!

  // Live Architectural System State -> Fetch / Decode / AGU / MMU / TB
  output logic [31:0]           cr0_out,
  output logic [31:0]           cr2_out,
  output logic [31:0]           cr3_out,
  output logic [31:0]           cr4_out,
  output logic [31:0]           eflags_sys_out, // system EFLAGS bits (merged w/ SPAZO+CF outside)
  output logic [1:0]            cpl_out,
  output logic                  vm_out,
  output logic                  cs_d_out,
  output logic                  ss_b_out,
  output x86_k62_pkg::seg_desc_t seg_out [0:5],
  // Segment loads in the pipeline (UOP_SEGLD, see ooo_backend)
  input  logic [15:0]           sl_sel,         // selector to look up in the descriptor cache (combinational)
  input  logic                  sl_is_ss,
  output logic                  sl_ok,          // usable: cached or null, and all checks passed
  output x86_k62_pkg::seg_desc_t sl_desc,
  input  logic                  stk_valid,      // address of an executed store (one cycle after the AGU, before the store can retire)
  input  logic [31:5]           stk_line0,
  input  logic [31:5]           stk_line1,
  output logic                  seg_kill,       // a cached descriptor was overwritten: every lookup up to the last cycle is void
  input  logic                  seg_ci_valid,   // a segment load retires
  input  logic [2:0]            seg_ci_idx,
  input  x86_k62_pkg::seg_desc_t seg_ci_desc,
  output logic [5:0]            seg_dirty,      // registers changed by this unit that the segment file has not taken over yet
  input  logic [5:0]            seg_sync_ack,
  output x86_k62_pkg::seg_desc_t ldtr_out,
  output x86_k62_pkg::seg_desc_t tr_out,
  output logic [31:0]           gdtr_base_out,
  output logic [15:0]           gdtr_lim_out,
  output logic [31:0]           idtr_base_out,
  output logic [15:0]           idtr_lim_out,
  output logic [63:0]           tsc_out
);
  import x86_k62_pkg::*;

  wire sys_mode = SYS_MODE_CONST  ? SYS_MODE_VAL : sys_mode_in;
  wire init_we  = ENABLE_INIT_DBG ? init_we_in   : 1'b0;

  // --------------------------------------------------------------------------
  // Architectural System Registers
  // --------------------------------------------------------------------------
  logic [31:0] cr0_q, cr2_q, cr3_q, cr4_q;
  logic [31:0] dr_q [0:7];
  logic [63:0] tsc_q;
  // System EFLAGS register (holds TF=8, IF=9, IOPL=13:12, NT=14, RF=16, VM=17, AC=18, VIF=19, VIP=20, ID=21)
  logic [31:0] eflags_q;
  logic [1:0]  cpl_q;
  logic [1:0]  int_shadow_q;
  logic        nmi_latched_q, nmi_prev_q;
  logic        hlt_sleep_q;

  seg_desc_t   seg_q [0:5];
  seg_desc_t   ldtr_q, tr_q;
  logic [31:0] gdtr_base_q, idtr_base_q;
  logic [15:0] gdtr_lim_q,  idtr_lim_q;

  wire pe_w   = cr0_q[0];
  wire vm_w   = pe_w && eflags_q[17];
  wire [1:0] iopl_w = eflags_q[13:12];
  wire if_w   = eflags_q[9];
  wire pg_w   = sys_mode && cr0_q[31];

  // Full 32-bit EFLAGS merging architectural SPAZO+CF+DF with system EFLAGS bits
  wire [31:0] cur_eflags = {
    10'd0,
    eflags_q[21:16],   // ID, VIP, VIF, AC, VM, RF
    1'b0,              // bit 15 = 0
    eflags_q[14:12],   // NT, IOPL[1:0]
    arch_spazo_cf[5],  // 11: OF
    arch_df,           // 10: DF
    eflags_q[9:8],     // 9: IF, 8: TF
    arch_spazo_cf[4],  // 7: SF
    arch_spazo_cf[3],  // 6: ZF
    1'b0,              // 5: 0
    arch_spazo_cf[2],  // 4: AF
    1'b0,              // 3: 0
    arch_spazo_cf[1],  // 2: PF
    1'b1,              // 1: reserved 1
    arch_spazo_cf[0]   // 0: CF
  };

  // Live outputs (preserve 100% M1.1b flat-mode override when sys_mode == 0!)
  assign cr0_out        = cr0_q;
  assign cr2_out        = cr2_q;
  assign cr3_out        = cr3_q;
  assign cr4_out        = cr4_q;
  assign eflags_sys_out = cur_eflags;
  assign cpl_out        = cpl_q;
  assign vm_out         = vm_w;
  assign cs_d_out       = sys_mode ? (vm_w ? 1'b0 : seg_q[SEG_CS].flags[7]) : cfg_cs_d_mode;
  assign ss_b_out       = sys_mode ? (vm_w ? 1'b0 : seg_q[SEG_SS].flags[7]) : cfg_ss_b_mode;
  assign ldtr_out       = ldtr_q;
  assign tr_out         = tr_q;
  assign gdtr_base_out  = gdtr_base_q;
  assign gdtr_lim_out   = gdtr_lim_q;
  assign idtr_base_out  = idtr_base_q;
  assign idtr_lim_out   = idtr_lim_q;
  assign tsc_out        = tsc_q;
  assign int_shadow_out = (int_shadow_q != 2'd0);
  logic ss_ld_q;
  assign tf_out         = sys_mode && eflags_q[8];
  assign ss_ld_out      = ss_ld_q;
  assign intr_ready     = sys_mode && (nmi_latched_q || (ext_intr && if_w && (int_shadow_q == 2'd0)));

  always_comb begin
    for (int i = 0; i < 6; i++) begin
      if (sys_mode) begin
        seg_out[i] = seg_q[i];
      end else begin
        seg_out[i]           = '0;
        seg_out[i].base      = cfg_seg_base[i];
        seg_out[i].limit_raw = 20'hFFFFF;
        seg_out[i].flags     = make_seg_flags((3'(i) == SEG_CS) ? 4'hB : 4'h3, 1'b1, 2'd0, 1'b1,
                                              (3'(i) == SEG_CS) ? cfg_cs_d_mode : cfg_ss_b_mode, 1'b1, 1'b1);
      end
    end
  end

  // The 4x-unrolled REP MOVSD compares raw ESI/EDI for overlap, so DS and ES must share one base. Limits, expand-down
  // (every Win32 process on Windows 9x: base 0, valid offsets 0xEE61..4G) and rights are checked per uop in the AGU.

  // --------------------------------------------------------------------------
  // Descriptor Unpack Helper
  // --------------------------------------------------------------------------
  function automatic seg_desc_t unpack_desc(input logic [15:0] sel, input logic [31:0] lo, input logic [31:0] hi);
    seg_desc_t d;
    d.sel       = sel;
    d.base      = {hi[31:24], hi[7:0], lo[31:16]};
    d.limit_raw = {hi[19:16], lo[15:0]};
    // flags = {type[3:0], S, DPL[1:0], P, D/B, G, A, 5'b0}
    // Note: bit 8 of hi is A (for S=1) or part of type (for S=0); 86Box sets A=1 for loaded segs/TR!
    d.flags     = make_seg_flags(hi[11:8], hi[12], hi[14:13], hi[15], hi[22], hi[23], hi[8]);
    return d;
  endfunction

  // Real/V86 Mode 16-bit segment cache builder
  function automatic seg_desc_t mk_rm_seg(input logic [15:0] sel, input logic is_cs, input logic is_v86);
    seg_desc_t d;
    d.sel       = sel;
    d.base      = {12'd0, sel, 4'd0};
    d.limit_raw = 20'h0FFFF;
    d.flags     = make_seg_flags(is_cs ? 4'hB : 4'h3, 1'b1, is_v86 ? 2'd3 : 2'd0, 1'b1, 1'b0, 1'b0, 1'b1);
    return d;
  endfunction

  // --------------------------------------------------------------------------
  // Micro-Engine State Machine
  // --------------------------------------------------------------------------
  typedef enum logic [6:0] {
    S_IDLE          = 7'd0,
    S_DISPATCH      = 7'd1,
    // Memory subroutine states (handles unaligned split automatically!)
    S_MEM_GO        = 7'd2,
    S_MEM_WAIT      = 7'd3,
    S_MEM_HI_GO     = 7'd4,
    S_MEM_HI_WAIT   = 7'd5,
    // Descriptor fetch subroutine (reads lo32 then hi32 from GDT/LDT)
    S_DESC_LO       = 7'd6,
    S_DESC_HI       = 7'd7,
    S_DESC_ACC_WB   = 7'd8,
    // Stack push/pop helpers
    S_PUSH_WAIT     = 7'd9,
    S_POP_WAIT      = 7'd10,
    // Instruction-specific continuation states
    S_LOAD_SEG_CHK  = 7'd11,
    S_LOAD_SEG_FIN  = 7'd12,
    S_POP_SEG_GOT   = 7'd13,
    S_PUSHF_DONE    = 7'd14,
    S_POPF_GOT      = 7'd15,
    S_LGDT_HI       = 7'd16,
    S_LGDT_DONE     = 7'd17,
    S_SGDT_HI       = 7'd18,
    S_SGDT_DONE     = 7'd19,
    S_LLDT_CHK      = 7'd20,
    S_LTR_CHK       = 7'd21,
    S_LTR_WB_DONE   = 7'd22,
    S_DESC_INSPECT  = 7'd23, // LAR / LSL / VERR / VERW
    S_ARPL_MEM_RD   = 7'd24,
    S_ARPL_MEM_WR   = 7'd25,
    S_CPUID_SEQ     = 7'd26,
    S_RDTSC_SEQ     = 7'd27,
    S_FAR_DESC_CHK  = 7'd28, // JMP FAR / CALL FAR initial desc check
    S_FAR_GATE_CS   = 7'd29, // Target CS from Call Gate
    S_FAR_TSS_GO    = 7'd30, // Launch TSS ESP_n read (after optional CS Accessed WB!)
    S_FAR_TSS_ESP   = 7'd31, // Read TSS ESP_n
    S_FAR_TSS_SS    = 7'd32, // Read TSS SS_n
    S_FAR_TSS_SS_CK = 7'd33, // Validate TSS SS descriptor
    S_FAR_PUSH_SEQ  = 7'd34, // Multi-push sequence for CALL FAR / CALL GATE / INT
    S_FAR_PARAM_RD  = 7'd35, // Copy Call Gate parameter from old stack
    S_RETF_POP_SEQ  = 7'd36, // Multi-pop sequence for RETF / IRET
    S_RETF_CS_CHK   = 7'd37, // Validate popped CS for RETF / IRET
    S_RETF_SS_CHK   = 7'd38, // Validate popped outer SS for RETF / IRET
    S_VEC_START     = 7'd39, // Start Exception / Software INT / Hardware INTR delivery
    S_VEC_RM_LO     = 7'd40, // Real Mode IVT read
    S_VEC_IDT_CHK   = 7'd41, // Validate IDT gate
    S_VEC_CS_CHK    = 7'd42, // Validate IDT target CS
    S_IO_IOPB_BASE  = 7'd43, // Read TSS iomap_base
    S_IO_IOPB_RD    = 7'd44, // Read IOPB word
    S_IO_EXEC       = 7'd45, // Execute Port IN/OUT
    S_HLT_WAIT      = 7'd46, // Wait for INTR/NMI
    S_FENV_SEQ      = 7'd47, // FSTENV / FLDENV / FSAVE / FRSTOR environment
    S_FREG_SEQ      = 7'd48, // FSAVE / FRSTOR 8x80-bit ST(0)..ST(7) stack
    S_WRITE_ESP     = 7'd49, // Commit updated ESP -> done
    S_FINISH        = 7'd50,
    S_MEM_TR        = 7'd51, // MMU translate low word of S_MEM_GO
    S_MEM_HI_PRETR  = 7'd52, // MMU pre-translate high page of cross-page write (atomicity!)
    S_MEM_HI_TR     = 7'd53, // MMU translate high page of cross-page read
    S_AAM_DIV       = 7'd54, // 8-cycle restoring 8-bit unsigned division for AAM imm8
    S_RDMSR_SEQ     = 7'd55, // 2-cycle RDMSR (EAX, EDX)
    S_CX8_RD_LO     = 7'd56, // CMPXCHG8B read low dword
    S_CX8_RD_HI     = 7'd57, // CMPXCHG8B read high dword & compare EDX:EAX
    S_CX8_WR_LO     = 7'd58, // CMPXCHG8B write low dword (EBX)
    S_CX8_WR_HI     = 7'd59, // CMPXCHG8B write high dword (ECX) & set ZF=1
    S_CX8_MIS_HI    = 7'd60, // CMPXCHG8B mismatch write EDX & set ZF=0
    S_INTA          = 7'd61, // 1-cycle synchronous PIC INTA vector capture (0-cycle skew w/ pic.v!)
    S_RETF_FIN      = 7'd62, // Atomic RETF/IRET commit strictly AFTER optional CS/SS Accessed WB!
    S_CX8_CHK_LO    = 7'd63, // Atomic cross-page CMPXCHG8B page-0 write permission check
    S_CX8_CHK_HI    = 7'd64, // Atomic cross-page CMPXCHG8B page-1 write permission check
    S_ENTER_SEQ     = 7'd65, // ENTER alloc16, nest>=2 sequencer (zero sq_xpage deadlock!)
    S_ENTER_RD      = 7'd66, // ENTER display read continuation
    S_FBCD          = 7'd67, // FBLD / FBSTP
    S_FTAG          = 7'd68, // FNSTENV / FNSAVE: the classes of the registers for the tag word
    S_RIO_ADR       = 7'd69, // REP INS / REP OUTS: linear address
    S_RIO_LEN       = 7'd70, // ... number of elements
    S_RIO_CHK       = 7'd71, // ... segment check
    S_RIO_TR        = 7'd72, // ... ask for the page
    S_RIO_TRW       = 7'd73, // ... wait for it
    S_RIO_GO        = 7'd74, // ... RAM?
    S_RIO_RUN       = 7'd75  // ... the transfer
  } st_t;

  st_t st_q, mem_ret_q, desc_ret_q, stk_ret_q;

  // Latched request fields
  sys_subop_t  op_q;
  width_t      w_q;
  logic [3:0]  cc_q;
  logic [2:0]  mseg_q;
  logic        ma16_q;
  logic [31:0] v1_q, v2_q, imm_q, pc_q, next_pc_q;
  logic [2:0]  treg_q, aux_sel_q;
  logic        is_mem_q, op32_q, addr32_q;
  logic [15:0] imm16_q;

  // Memory subroutine state (supports arbitrary byte alignment across 4B boundary!)
  logic        m_wr_q;
  logic [31:0] m_addr_q, m_wdata_q, m_rdata_q;
  logic [2:0]  m_size_q; // 1, 2, or 4 bytes
  logic [31:0] m_lo_rdata_q;

  // Descriptor subroutine state
  logic [15:0] d_sel_q;
  logic [31:0] d_addr_q, d_lo_q, d_hi_q;
  logic [4:0]  d_flt_vec_q;
  logic        d_ext_bit_q; // 1 -> set EXT bit 0 in error code
  logic        d_is_idt_q;  // 1 -> reading from IDTR instead of GDT/LDT

  // Stack push/pop working registers
  seg_desc_t   stk_seg_q;
  logic [31:0] stk_sp_q, stk_val_q;
  // Two stack elements in one access: 16-bit elements form a dword; 32-bit elements need a dword-aligned pair inside one cache line
  logic        stk2_q;                     // push: stk_val2_q follows stk_val_q; pop: the next element is wanted as well
  logic [31:0] stk_val2_q;
  logic        pair_push_q, pair_pop_q;    // possible at the current stack pointer
  logic        m_pair_q;                   // the memory access covers 8 bytes
  logic [31:0] m_wdhi_q, m_rdata2_q;       // its upper dword
  logic        m_got2_q;                   // m_rdata2_q holds the next element
  logic        stk_is32_q;

  // Far-call / INT / IRET / RETF working registers
  logic [31:0] cur_esp_q, new_esp_q, tgt_eip_q, new_efl_q, tss_esp_addr_q;
  logic [15:0] tgt_cs_sel_q, new_ss_sel_q, old_cs_sel_q, old_ss_sel_q;
  seg_desc_t   cand_cs_q, cand_ss_q;
  logic [1:0]  new_cpl_q, fault_cnt_q;
  logic        gate_is32_q, gate_is_int_q, is_far_call_q, is_iret_q, is_sw_int_q;
  logic        cross_priv_q, from_v86_q, to_v86_q, push_err_q;
  logic [4:0]  gate_pcnt_q, param_idx_q, seq_step_q;
  logic [7:0]  vec_num_q;
  logic [15:0] vec_err_q;
  logic        vec_ext_q;
  logic        in_fault_q;      // tracks nested fault -> #DF escalation!
  logic [31:0] save_eip_q, cpuid_leaf_q;
  logic [31:0] gdt_lo_tmp_q;
  logic [15:0] iopb_base_q;
  logic        fin_redir_q, fin_inval_q, fin_bpu_q, fin_halt_q, fin_1x_q;
  logic [31:0] fin_eip_q;
  logic        upd_esp_q;
  logic        last_faulted_q;
  logic [4:0]  last_fvec_q;
  logic [15:0] last_ferr_q;
  logic [15:0] v86_es_q, v86_ds_q, v86_fs_q, v86_gs_q;
  logic [2:0]  freg_idx_q;
  logic [1:0]  freg_chunk_q;
  logic        freg_done_q;
  logic [2:0]  fenv_top_q;
  logic [63:0] freg_buf_q;       // FRSTOR: lower 64 bits of a register; FBLD / FBSTP: the integer
  // FBLD / FBSTP: 18 BCD digits <-> integer, one bit per cycle ("double dabble" and its inverse)
  logic [71:0] bcd_q, bcd_l, bcd_r;
  logic [6:0]  bcnt_q;
  logic [14:0] bexp_q;
  logic        bsgn_q, bgrd_q, bstk_q, binv_q; // sign, guard bit, sticky bit, not representable in 18 digits
  always_comb begin
    logic [3:0]  d;
    logic [71:0] s;
    s = {1'b0, bcd_q[71:1]};
    for (int k = 0; k < 18; k++) begin
      d = bcd_q[4*k +: 4]; bcd_l[4*k +: 4] = (d >= 4'd5) ? (d + 4'd3) : d;   // before a shift to the left
      d = s[4*k +: 4];     bcd_r[4*k +: 4] = d[3] ? (d - 4'd3) : d;           // after a shift to the right
    end
  end
  // Rounding of the integer part (RC = 0: nearest even, 1: down, 2: up, 3: toward zero)
  wire         binc = (arch_fpcw[11:10] == 2'd0) ? (bgrd_q && (bstk_q || freg_buf_q[0])) :
                      (arch_fpcw[11:10] == 2'd1) ? (bsgn_q && (bgrd_q || bstk_q)) :
                      (arch_fpcw[11:10] == 2'd2) ? (!bsgn_q && (bgrd_q || bstk_q)) : 1'b0;
  wire  [60:0] bint_rnd = freg_buf_q[60:0] + {60'd0, binc};
  logic        m_cross_c;
  logic        m_supv_q;        // 1 -> current S_MEM_GO access is Supervisor (GDT/LDT/IDT/TSS/Ring0 stack)
  logic [31:0] m_lo_paddr_q;
  logic [31:0] m_hi_paddr_q;
  logic        desc64_q;             // current read is a descriptor within one cache line -> take both dwords at once
  // 4-entry translation latch for GDT/LDT/IDT/TSS/stack pages: hits skip the S_MEM_TR round trip through u_mmu
  localparam int TL_N = 4;
  logic [TL_N-1:0] tl_v, tl_wr, tl_us;

  // Descriptor caches, looked up by selector (present, accessed code / data descriptors): u_dcd serves segment loads in the pipeline
  // (UOP_SEGLD), u_dcs the operations of this unit (CS, stack switches). All entries die when a table or a page mapping changes; one entry
  // dies when a store hits the line it was read from. CPU stores are checked as soon as their address is known, because a younger segment
  // load must not retire with the old descriptor; everything else (this unit, page walker, DMA) is checked when it reaches the L1D. The
  // comparison takes two cycles: physical page against 8 page slots, then line within the page (inside desc_cache).
  localparam int DC_P = 8;
  logic [DC_P-1:0]  pg_v_q;
  logic [19:0]      pg_q    [0:DC_P-1];
  logic [2:0]       pg_rr_q;
  logic             dc_sn_v_q;
  logic [31:5]      dc_sn_line_q;
  wire              op_is_segld = (op_q inside {SYS_MOV_TO_SEG, SYS_POP_SEG, SYS_LOAD_FAR}) && !in_fault_q;
  // New entry: written at once, valid two cycles later when its page slot is known (not at all if a store came by in the meantime)
  logic             df1_v_q, df2_v_q;
  logic [31:5]      df_line_q;
  wire              dc_fill = (st_q == S_MEM_WAIT) && mem_ack && desc64_q && mem_rd64_ok && !d_is_idt_q &&
                              mem_rdata_hi[8] && mem_rdata_hi[12] && mem_rdata_hi[15] && !df1_v_q && !df2_v_q;
  wire              dc_clr  = rst || init_we || mmu_flush_all || mmu_flush_global || mmu_invlpg_en ||
                              ((st_q == S_FINISH) && ((op_q == SYS_LGDT) || (op_q == SYS_LLDT)));
  // First cycle: page slots. A store that touches two lines kills everything if one of its pages holds descriptors.
  logic [DC_P-1:0]  ka_hit_q, kb_hit_q, ka_hit_c, kb_hit_c, kx_hit_c;
  logic [6:0]       ka_of_q, kb_of_q;
  logic             ka_st_q, k_all_q;
  wire              st_wide = stk_line0[5] ^ stk_line1[5];
  wire  [19:0]      ka_page = df1_v_q ? df_line_q[31:12] : stk_line0[31:12];
  always_comb
    for (int p = 0; p < DC_P; p++) begin
      ka_hit_c[p] = pg_v_q[p] && (pg_q[p] == ka_page);
      kx_hit_c[p] = pg_v_q[p] && (pg_q[p] == stk_line1[31:12]);
      kb_hit_c[p] = pg_v_q[p] && (pg_q[p] == dc_sn_line_q[31:12]);
    end
  // Second cycle: entries
  wire              ka_any = ka_st_q && (|ka_hit_q);
  wire              kb_any = |kb_hit_q;
  wire  [DC_P-1:0]  k_hit  = ka_any ? ka_hit_q : kb_hit_q;
  wire  [6:0]       k_of   = ka_any ? ka_of_q  : kb_of_q;
  wire              k_all  = k_all_q || (ka_any && kb_any);
  // Page slot of a new entry
  wire              df_pg_hit = |ka_hit_q;
  wire              df_ok     = df2_v_q && !snoop_valid && !dc_sn_v_q;
  logic [2:0]       df_slot;
  always_comb begin
    df_slot = pg_rr_q;
    for (int p = 0; p < DC_P; p++) if (ka_hit_q[p]) df_slot = 3'(p);
  end

  wire              dcd_killed, dcs_killed, dcs_hit, sl_hit;
  wire  [63:0]      dcs_rd, sl_rd;
  desc_cache #(.N(64), .IB(6), .HASH(1'b1)) u_dcd (
    .clk(clk), .clr(dc_clr), .sel(sl_sel), .hit(sl_hit), .desc(sl_rd),
    .fill(dc_fill && op_is_segld), .fill_sel(d_sel_q), .fill_desc({mem_rdata_hi, mem_rdata}),
    .fin(df_ok), .fin_slot(df_slot), .fin_of(df_line_q[11:5]), .die(df2_v_q && !df_pg_hit), .die_slot(pg_rr_q),
    .k_all(k_all), .k_hit(k_hit), .k_of(k_of), .killed(dcd_killed)
  );
  desc_cache #(.N(32), .IB(5), .HASH(1'b0)) u_dcs (
    .clk(clk), .clr(dc_clr), .sel(d_sel_q), .hit(dcs_hit), .desc(dcs_rd),
    .fill(dc_fill && !op_is_segld), .fill_sel(d_sel_q), .fill_desc({mem_rdata_hi, mem_rdata}),
    .fin(df_ok), .fin_slot(df_slot), .fin_of(df_line_q[11:5]), .die(df2_v_q && !df_pg_hit), .die_slot(pg_rr_q),
    .k_all(k_all), .k_hit(k_hit), .k_of(k_of), .killed(dcs_killed)
  );
  wire              dc_hit  = dcs_hit && !d_is_idt_q && !op_is_segld;   // a segment load comes here because its descriptor is not cached

  // Checks for the pipeline
  wire              sl_null = (sl_sel[15:2] == 14'd0);
  wire  [3:0]       sl_tp   = sl_rd[43:40];
  wire  [1:0]       sl_dpl  = sl_rd[46:45];
  assign sl_ok   = sl_null ? !sl_is_ss :
                   !sl_hit ? 1'b0 :
                   sl_is_ss ? ((sl_sel[1:0] == cpl_q) && (sl_dpl == cpl_q) && !sl_tp[3] && sl_tp[1]) :
                              (!(sl_tp[3] && !sl_tp[1]) && ((sl_tp[3] && sl_tp[2]) || ((sl_dpl >= cpl_q) && (sl_dpl >= sl_sel[1:0]))));
  assign sl_desc = sl_null ? '{sel: sl_sel, base: 32'd0, limit_raw: 20'd0, flags: 16'd0} : unpack_desc(sl_sel, sl_rd[31:0], sl_rd[63:32]);

  always_ff @(posedge clk) begin
    seg_kill     <= dcd_killed && !rst;
    dc_sn_v_q    <= snoop_valid && !rst;
    dc_sn_line_q <= snoop_line_addr;
    ka_st_q      <= stk_valid && !df1_v_q && !rst;
    k_all_q      <= stk_valid && !df1_v_q && st_wide && ((|ka_hit_c) || (|kx_hit_c)) && !rst;
    ka_hit_q     <= ka_hit_c;
    ka_of_q      <= stk_line0[11:5];
    kb_hit_q     <= (dc_sn_v_q && !rst) ? kb_hit_c : '0;
    kb_of_q      <= dc_sn_line_q[11:5];
    df1_v_q      <= dc_fill && !snoop_valid && !dc_sn_v_q && !dc_clr;
    df2_v_q      <= df1_v_q && !snoop_valid && !dc_sn_v_q && !dc_clr;
    if (dc_fill) df_line_q <= mem_addr[31:5];
    if (df2_v_q && !df_pg_hit) begin
      pg_q[pg_rr_q]   <= df_line_q[31:12];
      pg_v_q[pg_rr_q] <= 1'b1;
      pg_rr_q         <= pg_rr_q + 3'd1;
    end
    if (rst) begin
      pg_v_q  <= '0;
      pg_rr_q <= 3'd0;
    end
  end
  logic [19:0]     tl_vpn [0:TL_N-1];
  logic [19:0]     tl_pfn [0:TL_N-1];
  logic [1:0]      tl_rr_q;
  wire             m_user_c   = !m_supv_q && (cpl_q == 2'd3);
  wire             m_xpage_c  = m_cross_c && (m_addr_q[11:2] == 10'h3FF);
  logic [TL_N-1:0] tl_same;
  logic            tl_hit;
  logic [19:0]     tl_pfn_c;
  always_comb begin
    tl_hit = 1'b0; tl_pfn_c = 20'd0;
    for (int e = 0; e < TL_N; e++) begin
      tl_same[e] = tl_v[e] && (tl_vpn[e] == m_addr_q[31:12]);   // at most one entry per page
      if (tl_same[e] && (!m_wr_q || tl_wr[e]) && (!m_user_c || tl_us[e])) tl_hit = 1'b1;
      tl_pfn_c |= tl_same[e] ? tl_pfn[e] : 20'd0;
    end
  end
  logic [7:0]  aam_q_q, aam_r_q, aam_n_q;
  logic [3:0]  aam_cnt_q;

  assign fp_ridx          = arch_fp_top + freg_idx_q;
  // Its data a clock later (every use is at least two clocks behind the last change of the index)
  wire  [79:0] fpr_q = arch_fp_rdata;
`ifdef SIMULATION
  always_ff @(posedge clk)
    if (!rst && (((st_q == S_FREG_SEQ) && (op_q == SYS_FSAVE) && !freg_done_q) || ((st_q == S_FBCD) && (((op_q == SYS_FBSTP) && (seq_step_q == 5'd0) && seg_chk_done_q) || (seq_step_q == 5'd14)))) && (fpr_q != arch_fp_rdata_c))
      $fatal(1, "sys_unit: floating point register read too early");
`endif
  logic [15:0] ftagw_q;               // tag word: 00 = valid, 01 = zero, 10 = denormal, infinity, NaN, MMX, 11 = empty
  assign mmu_sys_no_alloc = (op_q == SYS_IN_OP);

  assign busy           = (st_q != S_IDLE);
  assign done_faulted   = last_faulted_q;
  assign done_fault_vec = last_fvec_q;
  assign done_fault_err = last_ferr_q;

  // Helper task-like functions for byte-enable / shift alignment in S_MEM_*
  logic [3:0]  m_lo_be_c, m_hi_be_c;
  logic [31:0] m_lo_wd_c, m_hi_wd_c;
  always_comb begin
    logic [7:0] raw_be;
    logic [63:0] raw_wd;
    raw_be = (m_size_q == 3'd1) ? 8'b0000_0001 :
             (m_size_q == 3'd2) ? 8'b0000_0011 : 8'b0000_1111;
    raw_be = raw_be << m_addr_q[1:0];
    raw_wd = {32'd0, m_wdata_q} << {m_addr_q[1:0], 3'b000};
    m_lo_be_c = raw_be[3:0];
    m_hi_be_c = raw_be[7:4];
    m_lo_wd_c = raw_wd[31:0];
    m_hi_wd_c = raw_wd[63:32];
    m_cross_c = (m_hi_be_c != 4'd0);
  end

  // --------------------------------------------------------------------------
  // REP INS / REP OUTS by blocks (SYS_REP_IO, S_RIO_*)
  //   A block is what is left of the page, at most rCX elements. All that can fail is looked at before the first access to the port: I/O permission,
  //   segment, page. Then the port and the memory work side by side. INS: the elements are collected in rio_d_q; the 8 bytes move on to the registers
  //   of the memory port and are written while the next ones arrive. OUTS: 8 bytes stay in the registers of the bridge to the L1D (nobody else reads
  //   while this unit works) and leave one element at a time. The block ends early, behind an element, for an interrupt or a DMA request: the number
  //   of elements that were moved is the answer, rCX and rDI / rSI follow from it, so nothing is ever done twice.
  // --------------------------------------------------------------------------
  logic [11:0] rio_nm1_q;          // elements of the block - 1
  logic [12:0] rio_cnt_q;          // elements read from the port / given to the port
  logic [11:0] rio_off_q;          // offset of the next one in the page
  logic [63:0] rio_d_q;            // INS: bytes on their way to the memory, which of them, whose they are (address), complete
  logic [7:0]  rio_be_q;
  logic [11:3] rio_ca_q;
  logic        rio_full_q;
  logic        rio_dv_q;           // OUTS: the bridge holds bytes for the port
  logic        rio_end_q;          // no further element
  logic        rio_stop_q, rio_wrap_c, rio_wrap_q;
`ifdef SIMULATION
  logic [63:0] rio_chk_q;
`endif
  wire         rio_in   = cc_q[2];
  wire  [11:0] rio_onx  = rio_off_q + ((w_q == W8) ? 12'd1 : (w_q == W16) ? 12'd2 : 12'd4);
  wire         rio_e8   = (w_q == W8) ? (&rio_off_q[2:0]) : (w_q == W16) ? (&rio_off_q[2:1]) : rio_off_q[2];      // last element of 8 bytes
  wire         rio_last = (rio_cnt_q[11:0] == rio_nm1_q);
  wire  [7:0]  rio_lane = ((w_q == W8) ? 8'h01 : (w_q == W16) ? 8'h03 : 8'h0F) << rio_off_q[2:0];
  wire  [31:0] rio_rep  = (w_q == W8) ? {4{io_rdata[7:0]}} : (w_q == W16) ? {2{io_rdata[15:0]}} : io_rdata;
  wire  [31:0] rio_dw   = rio_off_q[2] ? mem_rdata_hi : mem_rdata;
  wire  [15:0] rio_hw   = rio_off_q[1] ? rio_dw[31:16] : rio_dw[15:0];
  wire  [31:0] rio_el   = (w_q == W32) ? rio_dw : (w_q == W16) ? {16'd0, rio_hw} : {24'd0, rio_off_q[0] ? rio_hw[15:8] : rio_hw[7:0]};
  // INS: rio_x an element arrives, rio_mv 8 bytes (or the rest) go to the memory port. The next access to the port starts only when its answer will find room
  wire         rio_x    = io_rd && io_ack;
  wire         rio_xl   = rio_x && (rio_last || rio_stop_q);
  wire         rio_mv   = rio_full_q && !mem_req;
  wire         rio_fn   = (rio_x && (rio_e8 || rio_last || rio_stop_q)) || (rio_full_q && !rio_mv);
  wire         rio_mbn  = rio_mv || (mem_req && !mem_ack);
  wire         rio_rdn  = (io_rd && !io_ack) || (rio_in && !rio_end_q && !rio_xl && (!rio_fn || !rio_mbn));
  // OUTS: rio_ld an element goes into the register of the port, rio_rq the next 8 bytes are asked for
  wire         rio_dv   = !rio_in && (rio_dv_q || (mem_req && mem_ack));
  wire         rio_cut  = rio_stop_q && (rio_cnt_q != 13'd0);
  wire         rio_ld   = rio_dv && !rio_end_q && !rio_cut && (!io_wr || io_ack);
  wire         rio_en   = rio_in ? (rio_end_q || rio_xl) : (rio_end_q || rio_cut || (rio_ld && rio_last));
  wire         rio_dvn  = rio_dv && !(rio_ld && rio_e8);
  wire         rio_rq   = !rio_in && !rio_en && !rio_dvn && !mem_req;

  // Single Shared Segment Limit/Permission Checker across ALL 12 FSM sites (-1.5K to -2K LUTs!)
  // C2 (v6.4): 1-cycle registered seg_chk_fault_q breaks 21-level op32_q -> st_q timing path!
  logic seg_chk_fault_c, seg_chk_fault_q, seg_chk_done_q;
  always_comb begin
    seg_desc_t   cs_seg;
    logic [31:0] cs_off, cs_lim, cs_ea, cs_sz, cs_sp, cs_poff;
    logic [7:0]  cs_lm1;
    logic [3:0]  cs_lm1h;                                      // (more than 256 bytes: blocks of REP INS / OUTS only)
    logic        cs_wr, cs_vm, cs_is_code, cs_is_expdn, cs_is_save;
    logic [32:0] cs_end_off, cs_upper;
    cs_ea      = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
    cs_sz      = 32'd4;
    cs_sp      = 32'd0;
    cs_poff    = 32'd0;
    cs_is_save = (op_q == SYS_FSAVE) || (op_q == SYS_FRSTOR);
    cs_seg     = seg_q[mseg_q];
    cs_off     = cs_ea;
    cs_lm1     = 8'd1;
    cs_lm1h    = 4'd0;
    cs_wr      = 1'b1;
    cs_vm      = vm_w;
    case (st_q)
      S_DISPATCH: begin
        cs_seg = seg_q[mseg_q];
        cs_off = cs_ea;
        cs_lm1 = (op_q inside {SYS_LGDT, SYS_LIDT, SYS_SGDT_LIM, SYS_SIDT_LIM}) ? 8'd5 :
                 (op_q == SYS_CMPXCHG8B) ? 8'd7 : 8'd1;
        cs_wr  = !(op_q inside {SYS_LGDT, SYS_LIDT});
        cs_vm  = vm_w;
      end
      S_PUSH_WAIT: begin
        cs_sz  = (stk2_q && pair_push_q) ? (stk_is32_q ? 32'd8 : 32'd4) : (stk_is32_q ? 32'd4 : 32'd2);
        cs_sp  = stk_seg_q.flags[7] ? (stk_sp_q - cs_sz) : {stk_sp_q[31:16], stk_sp_q[15:0] - cs_sz[15:0]};
        cs_seg = stk_seg_q;
        cs_off = stk_seg_q.flags[7] ? cs_sp : {16'd0, cs_sp[15:0]};
        cs_lm1 = (stk2_q && pair_push_q) ? (stk_is32_q ? 8'd7 : 8'd3) : (stk_is32_q ? 8'd3 : 8'd1);
        cs_wr  = 1'b1;
        cs_vm  = vm_w && !cross_priv_q;
      end
      S_POP_WAIT: begin
        cs_seg = stk_seg_q;
        cs_off = stk_seg_q.flags[7] ? stk_sp_q : {16'd0, stk_sp_q[15:0]};
        cs_lm1 = (stk2_q && pair_pop_q && stk_is32_q) ? 8'd7 : stk_is32_q ? 8'd3 : 8'd1;
        cs_wr  = 1'b0;
        cs_vm  = vm_w;
      end
      S_ENTER_SEQ: begin
        cs_sz  = op32_q ? 32'd4 : 32'd2;
        cs_sp  = stk_seg_q.flags[7] ? (new_esp_q - cs_sz) : {new_esp_q[31:16], new_esp_q[15:0] - cs_sz[15:0]};
        cs_seg = stk_seg_q;
        cs_off = stk_seg_q.flags[7] ? cs_sp : {16'd0, cs_sp[15:0]};
        cs_lm1 = op32_q ? 8'd3 : 8'd1;
        cs_wr  = 1'b0;
        cs_vm  = vm_w;
      end
      S_FAR_PUSH_SEQ: begin
        cs_poff = gate_is32_q ? {25'd0, (param_idx_q - 5'd1), 2'b00}
                              : {26'd0, (param_idx_q - 5'd1), 1'b0};
        cs_seg  = seg_q[SEG_SS];
        cs_off  = seg_q[SEG_SS].flags[7] ? (cur_esp_q + cs_poff) : {16'd0, cur_esp_q[15:0] + cs_poff[15:0]};
        cs_lm1  = gate_is32_q ? 8'd3 : 8'd1;
        cs_wr   = 1'b0;
        cs_vm   = vm_w;
      end
      S_FENV_SEQ: begin
        cs_seg = seg_q[mseg_q];
        cs_off = cs_ea;
        cs_lm1 = cs_is_save ? (op32_q ? 8'd107 : 8'd93) : (op32_q ? 8'd27 : 8'd13);
        cs_wr  = (op_q == SYS_FSTENV) || (op_q == SYS_FSAVE);
        cs_vm  = vm_w;
      end
      S_FBCD: begin
        cs_seg = seg_q[mseg_q];
        cs_off = cs_ea;
        cs_lm1 = 8'd9;
        cs_wr  = (op_q == SYS_FBSTP);
        cs_vm  = vm_w;
      end
      S_RIO_CHK: begin
        {cs_lm1h, cs_lm1} = (w_q == W8) ? rio_nm1_q : (w_q == W16) ? {rio_nm1_q[10:0], 1'b1} : {rio_nm1_q[9:0], 2'b11};
        cs_wr             = rio_in;
      end
      default: ;
    endcase
    cs_lim      = seg_byte_limit(cs_seg);
    cs_is_code  = cs_seg.flags[15];
    cs_is_expdn = !cs_is_code && cs_seg.flags[14];
    cs_end_off  = {1'b0, cs_off} + {21'd0, cs_lm1h, cs_lm1};
    rio_wrap_c  = ma16_q && cs_end_off[16];                    // (16-bit addresses: beyond 64 KB)
    cs_upper    = cs_seg.flags[7] ? 33'h0_FFFF_FFFF : 33'h0_0000_FFFF;
    if (pe_w && !cs_vm) begin
      if (!cs_seg.flags[8] || (cs_seg.sel[15:2] == 14'd0))       seg_chk_fault_c = 1'b1;
      else if (cs_wr && (cs_is_code || !cs_seg.flags[13]))       seg_chk_fault_c = 1'b1;
      else if (!cs_wr && cs_is_code && !cs_seg.flags[13])        seg_chk_fault_c = 1'b1;
      else if (cs_is_expdn)
        seg_chk_fault_c = ({1'b0, cs_off} <= {1'b0, cs_lim}) || (cs_end_off > cs_upper);
      else
        seg_chk_fault_c = (cs_end_off > {1'b0, cs_lim});
    end else begin
      seg_chk_fault_c = (cs_end_off > {1'b0, cs_lim});
    end
  end

  logic [5:0] sd_q;            // segment registers changed here that the segment file of the backend has not taken over yet
  assign seg_dirty = sd_q;

  // Helper to assemble unaligned read data from m_lo_rdata_q & mem_rdata
  function automatic logic [31:0] merge_rd(input logic [31:0] lo, input logic [31:0] hi, input logic [1:0] off, input logic [2:0] sz);
    logic [63:0] comb;
    logic [31:0] v;
    comb = {hi, lo} >> {off, 3'b000};
    v    = comb[31:0];
    if (sz == 3'd1)      return {24'd0, v[7:0]};
    else if (sz == 3'd2) return {16'd0, v[15:0]};
    else                 return v;
  endfunction

  // Helper: raise an architectural fault cleanly!
  // (Used inline in always_ff by setting vec_num_q, vec_err_q, push_err_q, st_q <= S_VEC_START)

  // Helper: check if exception vector pushes an error code in Protected Mode
  function automatic logic exc_pushes_err(input logic [4:0] vec);
    return (vec inside {EXC_DF, EXC_TS, EXC_NP, EXC_SS, EXC_GP, EXC_PF, EXC_AC});
  endfunction

  // Helper: apply EFLAGS update rules for POPF / IRET
  function automatic logic [31:0] mask_eflags_update(
    input logic [31:0] old_e,
    input logic [31:0] new_e,
    input logic        is_32,
    input logic        pe,
    input logic        vm,
    input logic [1:0]  cpl,
    input logic [1:0]  iopl,
    input logic        allow_vm_set
  );
    logic [31:0] r;
    r = old_e;
    // Lower 16 bits: CF(0), PF(2), AF(4), ZF(6), SF(7), TF(8), DF(10), OF(11), NT(14)
    r[0]  = new_e[0];
    r[1]  = 1'b1;
    r[2]  = new_e[2];
    r[3]  = 1'b0;
    r[4]  = new_e[4];
    r[5]  = 1'b0;
    r[6]  = new_e[6];
    r[7]  = new_e[7];
    r[8]  = new_e[8];
    r[10] = new_e[10];
    r[11] = new_e[11];
    r[14] = new_e[14];
    r[15] = 1'b0;
    // IF(9): updated if Real Mode, or CPL <= IOPL (in V86 IOPL==3 already checked!)
    if (!pe || vm || (cpl <= iopl)) r[9] = new_e[9];
    // IOPL(13:12): updated ONLY if Real Mode or (PM && !VM && CPL == 0)
    if (!pe || (!vm && (cpl == 2'd0))) r[13:12] = new_e[13:12];
    if (is_32) begin
      r[16] = allow_vm_set ? new_e[16] : 1'b0; // RF: POPF clears, IRET loads!
      r[17] = (allow_vm_set && pe && !vm && (cpl == 2'd0)) ? new_e[17] : old_e[17];
      r[18] = new_e[18]; // AC
      r[21] = new_e[21]; // ID
    end
    return r;
  endfunction

  // --------------------------------------------------------------------------
  // Main Sequential FSM
  // --------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      st_q           <= S_IDLE;
      seg_chk_done_q <= 1'b0;
      seg_chk_fault_q <= 1'b0;
      mem_ret_q      <= S_IDLE;
      desc_ret_q     <= S_IDLE;
      stk_ret_q      <= S_IDLE;
      tsc_q          <= 64'd0;
      cr0_q          <= 32'h0000_0010; // ET=1, PE=0, PG=0
      cr2_q          <= 32'd0;
      cr3_q          <= 32'd0;
      cr4_q          <= 32'd0;
      for (int i = 0; i < 8; i++) dr_q[i] <= (i == 6) ? 32'hFFFF_0FF0 : (i == 7) ? 32'h0000_0400 : 32'd0;
      eflags_q       <= 32'h0000_0002;
      cpl_q          <= 2'd0;
      int_shadow_q   <= 2'd0;
      ss_ld_q        <= 1'b0;
      nmi_latched_q  <= 1'b0;
      nmi_prev_q     <= 1'b0;
      hlt_sleep_q    <= 1'b0;
      // Default reset segment caches (80386 Real Mode; overridden by init_we or !sys_mode!)
      sd_q           <= 6'h3F;
      seg_q[SEG_CS]  <= '{sel: 16'hF000, base: 32'hFFFF_0000, limit_raw: 20'h0FFFF,
                          flags: make_seg_flags(4'hB, 1'b1, 2'd0, 1'b1, 1'b0, 1'b0, 1'b1)};
      for (int i = 0; i < 6; i++) begin
        if (3'(i) != SEG_CS)
          seg_q[i] <= '{sel: 16'h0000, base: 32'h0000_0000, limit_raw: 20'h0FFFF,
                        flags: make_seg_flags(4'h3, 1'b1, 2'd0, 1'b1, 1'b0, 1'b0, 1'b1)};
      end
      ldtr_q         <= '{sel: 16'd0, base: 32'd0, limit_raw: 20'h0FFFF,
                          flags: make_seg_flags(4'h2, 1'b0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b0)};
      tr_q           <= '{sel: 16'd0, base: 32'd0, limit_raw: 20'h0FFFF,
                          flags: make_seg_flags(4'hB, 1'b0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b1)};
      gdtr_base_q    <= 32'd0;
      gdtr_lim_q     <= 16'hFFFF;
      idtr_base_q    <= 32'd0;
      idtr_lim_q     <= 16'h03FF;

      mem_req        <= 1'b0;
      mem_wr         <= 1'b0;
      mem_addr       <= 32'd0;
      mem_wdata      <= 32'd0;
      mem_be         <= 4'd0;
      io_rd          <= 1'b0;
      io_wr          <= 1'b0;
      io_port        <= 16'd0;
      io_width       <= 2'd0;
      io_wdata       <= 32'd0;
      ext_inta       <= 1'b0;
      wb_gpr_we      <= 1'b0;
      wb_gpr_idx     <= 3'd0;
      wb_gpr_data    <= 32'd0;
      wb_flg_we      <= 1'b0;
      wb_cf_we       <= 1'b0;
      wb_flg_data    <= 6'd0;
      wb_df_we       <= 1'b0;
      wb_df_data     <= 1'b0;
      wb_fpcw_we     <= 1'b0;
      wb_fpcw_data   <= 16'h037F;
      wb_fp_we       <= 1'b0;
      wb_fp_idx      <= 3'd0;
      wb_fp_data     <= 80'd0;
      wb_fp_st_we    <= 1'b0;
      wb_fp_tag_we   <= 1'b0;
      wb_fp_tag      <= 8'd0;
      wb_fp_top      <= 3'd0;
      wb_fp_cc       <= 4'd0;
      freg_idx_q     <= 3'd0;
      freg_chunk_q   <= 2'd0;
      freg_done_q    <= 1'b0;
      fenv_top_q     <= 3'd0;
      freg_buf_q     <= 64'd0;
      m_supv_q       <= 1'b0;
      tl_v           <= '0;
      tl_rr_q        <= 2'd0;
      stk2_q         <= 1'b0;
      m_pair_q       <= 1'b0;
      m_got2_q       <= 1'b0;
      mem_be_hi      <= 4'd0;
      mem_wdata_hi   <= 32'd0;
      desc64_q       <= 1'b0;
      m_lo_paddr_q   <= 32'd0;
      m_hi_paddr_q   <= 32'd0;
      mmu_flush_all    <= 1'b0;
      mmu_flush_global <= 1'b0;
      mmu_invlpg_en    <= 1'b0;
      mmu_invlpg_vaddr <= 32'd0;
      mmu_sys_req    <= 1'b0;
      mmu_sys_vaddr  <= 32'd0;
      mmu_sys_wr     <= 1'b0;
      mmu_sys_user   <= 1'b0;
      done           <= 1'b0;
      done_redirect  <= 1'b0;
      done_rep_1x    <= 1'b0;
      done_eip       <= 32'd0;
      done_inval_uc  <= 1'b0;
      done_flush_bpu <= 1'b0;
      done_set_halt  <= 1'b0;
      io_in_data_out <= 32'd0;
      last_faulted_q <= 1'b0;
      last_fvec_q    <= 5'd0;
      last_ferr_q    <= 16'd0;
      in_fault_q     <= 1'b0;
      fault_cnt_q    <= 2'd0;
      cross_priv_q   <= 1'b0;
      from_v86_q     <= 1'b0;
      to_v86_q       <= 1'b0;
      tss_esp_addr_q <= 32'd0;
      cpuid_leaf_q   <= 32'd0;
    end else begin
      // Writes of the segment registers: the state machine sets these in the clock of the write, the data are put together once at its end
      logic [5:0]  sw_we;               // ES, SS, DS, FS, GS: write from the common source
      logic [5:0]  sw_zero;             // ... clear
      logic        sw_ci, sw_cand;      // common source: load that retires; cand_ss_q; otherwise a selector
      logic        sw_rm;               // ... of real mode: base = selector * 16, limit and flags stay (else: null, everything else 0)
      logic [15:0] sw_sel;
      logic        sw_v86;              // all six for the way into V86 mode
      logic        sc_cand, sc_rm;      // CS: cand_cs_q; a selector of real mode
      logic [15:0] sc_sel;
      tsc_q        <= tsc_q + 64'd1;
      nmi_prev_q   <= ext_nmi;
      if (ext_nmi && !nmi_prev_q) nmi_latched_q <= 1'b1;

      // Clear 1-cycle pulses
      mem_req       <= 1'b0;
      io_rd         <= 1'b0;
      io_wr         <= 1'b0;
      ext_inta      <= 1'b0;
      wb_gpr_we     <= 1'b0;
      wb_flg_we     <= 1'b0;
      wb_cf_we      <= 1'b0;
      wb_df_we      <= 1'b0;
      wb_fpcw_we    <= 1'b0;
      wb_fp_we      <= 1'b0;
      wb_fp_st_we   <= 1'b0;
      wb_fp_tag_we  <= 1'b0;
      mmu_flush_all    <= 1'b0;
      mmu_flush_global <= 1'b0;
      mmu_invlpg_en    <= 1'b0;
      done          <= 1'b0;
      seg_chk_fault_q <= seg_chk_fault_c;
      rio_wrap_q    <= rio_wrap_c;
      rio_stop_q    <= intr_ready || rio_stop;
      if (mmu_flush_all || mmu_flush_global || mmu_invlpg_en) tl_v <= '0;
      done_redirect <= 1'b0;
      done_rep_1x   <= 1'b0;
      done_inval_uc  <= 1'b0;
      done_flush_bpu <= 1'b0;
      done_set_halt  <= 1'b0;
      sd_q           <= sd_q & ~seg_sync_ack;
      mem_wdata_hi   <= m_wdhi_q;
      mem_be_hi      <= {4{m_pair_q && m_wr_q}};
      begin
        logic [4:0] l;
        l           = stk_sp_q[4:0] + stk_seg_q.base[4:0];
        pair_push_q <= (!gate_is32_q || ((l[1:0] == 2'd0) && (l[4:2] != 3'd1))) && (stk_seg_q.flags[7] || (|stk_sp_q[15:3]));
        pair_pop_q  <= (l[1:0] == 2'd0) && (l[4:2] != 3'd7) && (stk_seg_q.flags[7] || !(&stk_sp_q[15:3]));
      end
      sw_we   = 6'd0;
      sw_zero = 6'd0;
      sw_ci   = 1'b0;
      sw_cand = 1'b0;
      sw_rm   = 1'b0;
      sw_sel  = 16'd0;
      sw_v86  = 1'b0;
      sc_cand = 1'b0;
      sc_rm   = 1'b0;
      sc_sel  = 16'd0;
      if (seg_ci_valid) begin
        sw_we[seg_ci_idx] = 1'b1;
        sw_ci             = 1'b1;
        if (seg_ci_idx == SEG_SS) int_shadow_q <= 2'd1;    // no interrupt before the instruction behind MOV / POP SS has retired
      end

      // Optional 1-cycle state injection (86Box JSON harness / snapshot load)
      if (init_we) begin
        cr0_q        <= init_cr0 | 32'h0000_0010;
        cr3_q        <= init_cr3;
        eflags_q     <= init_eflags | 32'h0000_0002;
        gdtr_base_q  <= init_gdtr_base;
        gdtr_lim_q   <= init_gdtr_lim;
        idtr_base_q  <= init_idtr_base;
        idtr_lim_q   <= init_idtr_lim;
        for (int i = 0; i < 6; i++) seg_q[i] <= init_segs[i];
        sd_q <= 6'h3F;
        ldtr_q       <= init_ldtr;
        tr_q         <= init_tr;
        cpl_q        <= (!init_cr0[0]) ? 2'd0 : (init_eflags[17] ? 2'd3 : init_segs[SEG_CS].sel[1:0]);
        int_shadow_q <= 2'd0;
        hlt_sleep_q  <= 1'b0;
        cross_priv_q <= 1'b0;
        from_v86_q   <= 1'b0;
        to_v86_q     <= 1'b0;
        st_q         <= S_IDLE;
        tl_v         <= '0;
        // Also propagate SPAZO/CF/DF into ooo_backend PRFs!
        wb_flg_we    <= 1'b1;
        wb_cf_we     <= 1'b1;
        wb_flg_data  <= {init_eflags[11], init_eflags[7], init_eflags[6],
                         init_eflags[4],  init_eflags[2], init_eflags[0]};
        wb_df_we     <= 1'b1;
        wb_df_data   <= init_eflags[10];
      end else begin
        case (st_q)
          // ==================================================================
          // S_IDLE: Wait for ROB-head system op, exception, or external INTR
          // ==================================================================
          S_IDLE: begin
            if (req_valid) begin
              op_q           <= req_subop;
              w_q            <= (req_subop == SYS_REP_IO) ? width_t'(req_cc[1:0]) : req_width;
              cc_q           <= req_cc;
              mseg_q         <= req_seg_id;
              ma16_q         <= req_addr16;
              v1_q           <= req_v1;
              v2_q           <= req_v2;
              imm_q          <= req_imm;
              pc_q           <= req_pc;
              save_eip_q     <= req_pc; // C13: default fault EIP for all ops (cuts 35+ CE terms!)
              next_pc_q      <= req_next_pc;
              treg_q         <= req_imm[8:6];
              aux_sel_q      <= req_imm[11:9];
              is_mem_q       <= req_imm[12];
              op32_q         <= req_imm[13];
              addr32_q       <= req_imm[14];
              imm16_q        <= req_imm[31:16];
              cur_esp_q      <= arch_gpr[4];
              upd_esp_q      <= 1'b0;
              fin_redir_q    <= 1'b0;
              fin_inval_q    <= 1'b0;
              fin_bpu_q      <= 1'b0;
              fin_halt_q     <= 1'b0;
              fin_1x_q       <= 1'b0;
              fin_eip_q      <= req_next_pc;
              desc64_q       <= 1'b0;
              stk2_q         <= 1'b0;
              m_pair_q       <= 1'b0;
              m_got2_q       <= 1'b0;
              last_faulted_q <= 1'b0;
              in_fault_q     <= 1'b0;
              fault_cnt_q    <= 2'd0;
              ss_ld_q        <= 1'b0;
              is_sw_int_q    <= 1'b0;
              is_far_call_q  <= 1'b0;
              is_iret_q      <= 1'b0;
              cross_priv_q   <= 1'b0;
              from_v86_q     <= 1'b0;
              to_v86_q       <= 1'b0;
              vec_ext_q      <= 1'b0;
              if (req_subop == SYS_EXC_TRAP) begin
                if (req_exc_vec == EXC_PF) cr2_q <= req_pf_cr2;
                if (req_exc_vec == EXC_DB) dr_q[6][14] <= 1'b1;            // BS: single step
                vec_num_q  <= {3'd0, req_exc_vec};
                vec_err_q  <= req_exc_err;
                push_err_q <= req_exc_has_err || exc_pushes_err(req_exc_vec);
                save_eip_q <= req_pc;
                in_fault_q <= 1'b1;
                last_faulted_q <= 1'b1;
                last_fvec_q    <= req_exc_vec;
                last_ferr_q    <= req_exc_err;
                st_q       <= S_VEC_START;
              end else if (req_subop == SYS_EXT_INTR) begin
                vec_err_q  <= 16'd0;
                push_err_q <= 1'b0;
                vec_ext_q  <= 1'b1;
                save_eip_q <= req_pc;
                if (nmi_latched_q) begin
                  nmi_latched_q <= 1'b0;
                  vec_num_q     <= 8'd2;
                  st_q          <= S_VEC_START;
                end else begin
                  ext_inta <= 1'b1;
                  st_q     <= S_INTA;
                end
              end else begin
                // Clear 1-insn interrupt shadow on any normal system instruction unless STI/MOV SS sets it
                int_shadow_q <= 2'd0;
                st_q         <= S_DISPATCH;
              end
            end else if (ret_insn_pulse && (int_shadow_q != 2'd0)) begin
              int_shadow_q <= int_shadow_q - 2'd1;
            end
          end

          // ==================================================================
          // S_DISPATCH: Decode & Execute System Sub-Operation
          // ==================================================================
          S_DISPATCH: begin
            case (op_q)
              // ---- CLI / STI ----
              SYS_CLI, SYS_STI: begin
                if (pe_w && ((vm_w && (iopl_w < 2'd3)) || (!vm_w && (cpl_q > iopl_w)))) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  eflags_q[9] <= (op_q == SYS_STI);
                  // STI is non-flushing (retires via ret_q[0] -> 1st pulse 2->1, next insn -> 1->0!)
                  if (op_q == SYS_STI) int_shadow_q <= 2'd2;
                  st_q <= S_FINISH;
                end
              end

              // ---- PUSHF / PUSHFD ----
              SYS_PUSHF: begin
                if (vm_w && (iopl_w < 2'd3)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  stk_seg_q  <= seg_q[SEG_SS];
                  stk_sp_q   <= cur_esp_q;
                  stk_val_q  <= cur_eflags & 32'h00FC_FFFF; // clear VM(17), RF(16)
                  stk_is32_q <= op32_q;
                  stk_ret_q  <= S_PUSHF_DONE;
                  st_q       <= S_PUSH_WAIT;
                end
              end

              // ---- POPF / POPFD ----
              SYS_POPF: begin
                if (vm_w && (iopl_w < 2'd3)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (is_mem_q) begin
                  // v6.4 Zero-Flush POPF/POPFD (!vm_mode): value already popped into v1_q & ESP updated OoO!
                  logic [31:0] ne;
                  logic        df_chg;
                  ne     = mask_eflags_update(cur_eflags, v1_q, op32_q, pe_w, vm_w, cpl_q, iopl_w, 1'b0);
                  df_chg = (ne[10] != arch_df) || (ne[8] != eflags_q[8]);    // (or TF: part of the code context of the uop cache)
                  eflags_q       <= ne;
                  io_in_data_out <= {26'd0, ne[11], ne[7], ne[6], ne[4], ne[2], ne[0]};
                  if (df_chg) begin
                    wb_flg_we   <= 1'b1;
                    wb_cf_we    <= 1'b1;
                    wb_flg_data <= {ne[11], ne[7], ne[6], ne[4], ne[2], ne[0]};
                    wb_df_we    <= 1'b1;
                    wb_df_data  <= ne[10];
                    fin_redir_q <= 1'b1; // DF-dependent string uops are never cached in the UC
                  end
                  st_q <= S_FINISH;
                end else begin
                  stk_seg_q  <= seg_q[SEG_SS];
                  stk_sp_q   <= cur_esp_q;
                  stk_is32_q <= op32_q;
                  stk_ret_q  <= S_POPF_GOT;
                  st_q       <= S_POP_WAIT;
                end
              end

              // ---- CLTS ----
              SYS_CLTS: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  cr0_q[3]    <= 1'b0; // CR0.TS is part of the UC context key (uc_ctx)
                  st_q        <= S_FINISH;
                end
              end

              // ---- MOV CRn, r32 / MOV r32, CRn ----
              SYS_MOV_TO_CR: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if ((aux_sel_q == 3'd0) && v1_q[31] && !v1_q[0]) begin
                  // PG=1 with PE=0 -> #GP(0)
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  case (aux_sel_q)
                    3'd0: begin cr0_q <= (v1_q & 32'hE005_003F) | 32'h0000_0010; mmu_flush_all <= 1'b1; mmu_flush_global <= 1'b1; fin_inval_q <= 1'b1; fin_bpu_q <= 1'b1; fin_redir_q <= 1'b1; end
                    3'd2: cr2_q <= v1_q;
                    3'd3: begin cr3_q <= v1_q & 32'hFFFF_F018; mmu_flush_all <= 1'b1; fin_inval_q <= 1'b1; fin_redir_q <= 1'b1; end
                    3'd4: begin cr4_q <= v1_q & 32'h0000_009F; mmu_flush_all <= 1'b1; mmu_flush_global <= 1'b1; fin_inval_q <= 1'b1; fin_bpu_q <= 1'b1; fin_redir_q <= 1'b1; end
                    default: ;
                  endcase
                  st_q <= S_FINISH;
                end
              end
              SYS_MOV_FRM_CR: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  wb_gpr_we  <= 1'b1;
                  wb_gpr_idx <= treg_q;
                  case (aux_sel_q)
                    3'd0: wb_gpr_data <= cr0_q;
                    3'd2: wb_gpr_data <= cr2_q;
                    3'd3: wb_gpr_data <= cr3_q;
                    3'd4: wb_gpr_data <= cr4_q;
                    default: wb_gpr_data <= 32'd0;
                  endcase
                  st_q <= S_FINISH;
                end
              end

              // ---- MOV DRn, r32 / MOV r32, DRn ----
              SYS_MOV_TO_DR: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  dr_q[aux_sel_q] <= v1_q;
                  st_q <= S_FINISH;
                end
              end
              SYS_MOV_FRM_DR: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  wb_gpr_we   <= 1'b1;
                  wb_gpr_idx  <= treg_q;
                  wb_gpr_data <= dr_q[aux_sel_q];
                  st_q        <= S_FINISH;
                end
              end

              // ---- CPUID ----
              SYS_CPUID: begin
                cpuid_leaf_q <= arch_gpr[0];
                seq_step_q   <= 5'd0;
                st_q         <= S_CPUID_SEQ;
              end

              // ---- RDTSC ----
              SYS_RDTSC: begin
                if (pe_w && cr4_q[2] && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  seq_step_q <= 5'd0;
                  st_q       <= S_RDTSC_SEQ;
                end
              end

              // ---- LMSW / SMSW ----
              SYS_LMSW: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  cr0_q[3:0]  <= {v1_q[3:1], cr0_q[0] | v1_q[0]}; // LMSW cannot clear PE!
                  fin_inval_q <= 1'b1;
                  fin_bpu_q   <= v1_q[0] && !cr0_q[0];
                  fin_redir_q <= 1'b1;
                  st_q        <= S_FINISH;
                end
              end
              SYS_SMSW: begin
                if (is_mem_q) begin
                  logic [31:0] ea;
                  ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
                  if (!seg_chk_done_q) begin
                    seg_chk_done_q <= 1'b1;
                  end else begin
                    seg_chk_done_q <= 1'b0;
                    if (seg_chk_fault_q) begin
                      vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                      in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                      last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                      st_q <= S_VEC_START;
                    end else begin
                      m_wr_q <= 1'b1; m_addr_q <= seg_q[mseg_q].base + ea; m_wdata_q <= {16'd0, cr0_q[15:0]};
                      m_size_q <= 3'd2; mem_ret_q <= S_FINISH; st_q <= S_MEM_GO;
                    end
                  end
                end else begin
                  wb_gpr_we   <= 1'b1;
                  wb_gpr_idx  <= treg_q;
                  wb_gpr_data <= op32_q ? {16'd0, cr0_q[15:0]} : {arch_gpr[treg_q][31:16], cr0_q[15:0]};
                  st_q        <= S_FINISH;
                end
              end

              // ---- LGDT / LIDT ----
              SYS_LGDT, SYS_LIDT: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  logic [31:0] ea;
                  ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
                  if (!seg_chk_done_q) begin
                    seg_chk_done_q <= 1'b1;
                  end else begin
                    seg_chk_done_q <= 1'b0;
                    if (seg_chk_fault_q) begin
                      vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                      in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                      last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                      st_q <= S_VEC_START;
                    end else begin
                      m_wr_q <= 1'b0; m_addr_q <= seg_q[mseg_q].base + ea; m_size_q <= 3'd2;
                      mem_ret_q <= S_LGDT_HI; st_q <= S_MEM_GO;
                    end
                  end
                end
              end

              // ---- SGDT / SIDT ----
              SYS_SGDT_LIM, SYS_SIDT_LIM: begin
                logic [31:0] ea;
                ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
                if (!seg_chk_done_q) begin
                  seg_chk_done_q <= 1'b1;
                end else begin
                  seg_chk_done_q <= 1'b0;
                  if (seg_chk_fault_q) begin
                    vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    m_wr_q <= 1'b1; m_addr_q <= seg_q[mseg_q].base + ea; m_size_q <= 3'd2;
                    m_wdata_q <= {16'd0, (op_q == SYS_SGDT_LIM) ? gdtr_lim_q : idtr_lim_q};
                    mem_ret_q <= S_SGDT_HI; st_q <= S_MEM_GO;
                  end
                end
              end

              // ---- SLDT / STR ----
              SYS_SLDT, SYS_STR: begin
                if (!pe_w || vm_w) begin
                  vec_num_q <= {3'd0, EXC_UD}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_UD; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  logic [15:0] sv;
                  sv = (op_q == SYS_SLDT) ? ldtr_q.sel : tr_q.sel;
                  if (is_mem_q) begin
                    logic [31:0] ea;
                    ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
                    if (!seg_chk_done_q) begin
                      seg_chk_done_q <= 1'b1;
                    end else begin
                      seg_chk_done_q <= 1'b0;
                      if (seg_chk_fault_q) begin
                        vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                        in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                        last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                        st_q <= S_VEC_START;
                      end else begin
                        m_wr_q <= 1'b1; m_addr_q <= seg_q[mseg_q].base + ea; m_wdata_q <= {16'd0, sv};
                        m_size_q <= 3'd2; mem_ret_q <= S_FINISH; st_q <= S_MEM_GO;
                      end
                    end
                  end else begin
                    wb_gpr_we   <= 1'b1;
                    wb_gpr_idx  <= treg_q;
                    wb_gpr_data <= op32_q ? {16'd0, sv} : {arch_gpr[treg_q][31:16], sv};
                    st_q        <= S_FINISH;
                  end
                end
              end

              // ---- LLDT / LTR ----
              SYS_LLDT, SYS_LTR: begin
                if (!pe_w || vm_w) begin
                  vec_num_q <= {3'd0, EXC_UD}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_UD; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (cpl_q != 2'd0) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if ((op_q == SYS_LLDT) && (v1_q[15:2] == 14'd0)) begin
                  ldtr_q <= '{sel: v1_q[15:0], base: 32'd0, limit_raw: 20'd0, flags: 16'd0};
                  st_q   <= S_FINISH;
                end else if ((v1_q[15:2] == 14'd0) || v1_q[2]) begin
                  // LTR null or TI=1 (LDT) -> #GP(sel & ~3)
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= v1_q[15:0] & 16'hFFFC; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= v1_q[15:0] & 16'hFFFC;
                  st_q <= S_VEC_START;
                end else begin
                  d_sel_q     <= v1_q[15:0];
                  d_flt_vec_q <= EXC_GP;
                  d_ext_bit_q <= 1'b0;
                  d_is_idt_q  <= 1'b0;
                  desc_ret_q  <= (op_q == SYS_LLDT) ? S_LLDT_CHK : S_LTR_CHK;
                  st_q        <= S_DESC_LO;
                end
              end

              // ---- LAR / LSL / VERR / VERW ----
              SYS_LAR, SYS_LSL, SYS_VERR, SYS_VERW: begin
                if (!pe_w || vm_w) begin
                  vec_num_q <= {3'd0, EXC_UD}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_UD; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (v1_q[15:2] == 14'd0) begin
                  // Null selector -> ZF=0, no fault!
                  wb_flg_we   <= 1'b1;
                  wb_flg_data <= {arch_spazo_cf[5:4], 1'b0, arch_spazo_cf[2:0]};
                  st_q        <= S_FINISH;
                end else begin
                  logic [31:0] idx_b, tlim;
                  logic        t_ok;
                  idx_b = {16'd0, v1_q[15:3], 3'b000};
                  tlim  = v1_q[2] ? seg_byte_limit(ldtr_q) : {16'd0, gdtr_lim_q};
                  t_ok  = (!v1_q[2] || (ldtr_q.flags[8] && (ldtr_q.sel[15:2] != 14'd0))) &&
                          ((idx_b + 32'd7) <= tlim);
                  if (!t_ok) begin
                    wb_flg_we   <= 1'b1;
                    wb_flg_data <= {arch_spazo_cf[5:4], 1'b0, arch_spazo_cf[2:0]};
                    st_q        <= S_FINISH;
                  end else begin
                    d_sel_q     <= v1_q[15:0];
                    d_flt_vec_q <= EXC_GP;
                    d_ext_bit_q <= 1'b0;
                    d_is_idt_q  <= 1'b0;
                    desc_ret_q  <= S_DESC_INSPECT;
                    st_q        <= S_DESC_LO;
                  end
                end
              end

              // ---- ARPL r/m16, r16 ----
              SYS_ARPL: begin
                if (!pe_w || vm_w) begin
                  vec_num_q <= {3'd0, EXC_UD}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_UD; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (is_mem_q) begin
                  logic [31:0] ea;
                  ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
                  if (!seg_chk_done_q) begin
                    seg_chk_done_q <= 1'b1;
                  end else begin
                    seg_chk_done_q <= 1'b0;
                    if (seg_chk_fault_q) begin
                      vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                      in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                      last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                      st_q <= S_VEC_START;
                    end else begin
                      m_wr_q <= 1'b0; m_addr_q <= seg_q[mseg_q].base + ea; m_size_q <= 3'd2;
                      mem_ret_q <= S_ARPL_MEM_RD; st_q <= S_MEM_GO;
                    end
                  end
                end else begin
                  if (v1_q[1:0] < v2_q[1:0]) begin
                    wb_gpr_we   <= 1'b1;
                    wb_gpr_idx  <= treg_q;
                    wb_gpr_data <= {arch_gpr[treg_q][31:2], v2_q[1:0]};
                    wb_flg_we   <= 1'b1;
                    wb_flg_data <= {arch_spazo_cf[5:4], 1'b1, arch_spazo_cf[2:0]};
                  end else begin
                    wb_flg_we   <= 1'b1;
                    wb_flg_data <= {arch_spazo_cf[5:4], 1'b0, arch_spazo_cf[2:0]};
                  end
                  st_q <= S_FINISH;
                end
              end

              // ---- MOV r/m16, Sreg ----
              SYS_MOV_FM_SEG: begin
                logic [15:0] sv;
                sv = seg_q[aux_sel_q].sel;
                if (is_mem_q) begin
                  logic [31:0] ea;
                  ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
                  if (!seg_chk_done_q) begin
                    seg_chk_done_q <= 1'b1;
                  end else begin
                    seg_chk_done_q <= 1'b0;
                    if (seg_chk_fault_q) begin
                      vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                      in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                      last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                      st_q <= S_VEC_START;
                    end else begin
                      m_wr_q <= 1'b1; m_addr_q <= seg_q[mseg_q].base + ea; m_wdata_q <= {16'd0, sv};
                      m_size_q <= 3'd2; mem_ret_q <= S_FINISH; st_q <= S_MEM_GO;
                    end
                  end
                end else begin
                  wb_gpr_we   <= 1'b1;
                  wb_gpr_idx  <= treg_q;
                  wb_gpr_data <= op32_q ? {16'd0, sv} : {arch_gpr[treg_q][31:16], sv};
                  st_q        <= S_FINISH;
                end
              end

              // ---- PUSH Sreg ----
              SYS_PUSH_SEG: begin
                stk_seg_q  <= seg_q[SEG_SS];
                stk_sp_q   <= cur_esp_q;
                stk_val_q  <= {16'd0, seg_q[aux_sel_q].sel};
                stk_is32_q <= op32_q;
                stk_ret_q  <= S_PUSHF_DONE;
                st_q       <= S_PUSH_WAIT;
              end

              // ---- POP Sreg ----
              SYS_POP_SEG: begin
                stk_seg_q  <= seg_q[SEG_SS];
                stk_sp_q   <= cur_esp_q;
                stk_is32_q <= op32_q;
                stk_ret_q  <= S_POP_SEG_GOT;
                st_q       <= S_POP_WAIT;
              end

              // ---- MOV Sreg, r/m16  &  LES/LDS/LSS/LFS/LGS ----
              SYS_MOV_TO_SEG, SYS_LOAD_FAR: begin
                logic [15:0] sel;
                sel = (op_q == SYS_LOAD_FAR) ? v2_q[15:0] : v1_q[15:0];
                if (aux_sel_q == SEG_CS) begin
                  vec_num_q <= {3'd0, EXC_UD}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_UD; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (!pe_w || vm_w) begin
                  // Real / V86 Mode: update selector & base = sel<<4 (preserve RM limit/flags!)
                  sw_we[aux_sel_q] = 1'b1; sw_rm = 1'b1; sw_sel = sel;
                  sd_q[aux_sel_q]       <= 1'b1;
                  if (aux_sel_q == SEG_SS) begin int_shadow_q <= 2'd1; ss_ld_q <= 1'b1; end
                  if (op_q == SYS_LOAD_FAR) begin
                    wb_gpr_we   <= 1'b1;
                    wb_gpr_idx  <= treg_q;
                    wb_gpr_data <= op32_q ? v1_q : {arch_gpr[treg_q][31:16], v1_q[15:0]};
                  end
                  fin_redir_q <= 1'b1;
                  st_q        <= S_FINISH;
                end else if (sel[15:2] == 14'd0) begin
                  if (aux_sel_q == SEG_SS) begin
                    // Null selector into SS -> #GP(0)
                    vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    sw_we[aux_sel_q] = 1'b1; sw_sel = sel;
                    sd_q[aux_sel_q]  <= 1'b1;
                    if (op_q == SYS_LOAD_FAR) begin
                      wb_gpr_we   <= 1'b1;
                      wb_gpr_idx  <= treg_q;
                      wb_gpr_data <= op32_q ? v1_q : {arch_gpr[treg_q][31:16], v1_q[15:0]};
                    end
                    fin_redir_q <= 1'b1;
                    st_q        <= S_FINISH;
                  end
                end else begin
                  d_sel_q     <= sel;
                  d_flt_vec_q <= EXC_GP;
                  d_ext_bit_q <= 1'b0;
                  d_is_idt_q  <= 1'b0;
                  desc_ret_q  <= S_LOAD_SEG_CHK;
                  st_q        <= S_DESC_LO;
                end
              end

              // ---- JMP FAR / CALL FAR (v1=offset, v2=selector) ----
              SYS_FAR_JMP, SYS_FAR_CALL: begin
                is_far_call_q <= (op_q == SYS_FAR_CALL);
                tgt_eip_q     <= op32_q ? v1_q : {16'd0, v1_q[15:0]};
                tgt_cs_sel_q  <= v2_q[15:0];
                old_cs_sel_q  <= seg_q[SEG_CS].sel;
                old_ss_sel_q  <= seg_q[SEG_SS].sel;
                if (!pe_w || vm_w) begin
                  // Real / V86 Mode Far JMP/CALL
                  if (op_q == SYS_FAR_CALL) begin
                    cand_cs_q      <= seg_q[SEG_CS];
                    cand_cs_q.sel  <= v2_q[15:0];
                    cand_cs_q.base <= {12'd0, v2_q[15:0], 4'd0};
                    gate_is32_q    <= op32_q;
                    cross_priv_q <= 1'b0;
                    from_v86_q   <= 1'b0;
                    push_err_q   <= 1'b0;
                    gate_pcnt_q  <= 5'd0;
                    save_eip_q   <= next_pc_q;
                    stk_seg_q    <= seg_q[SEG_SS];
                    stk_sp_q     <= cur_esp_q;
                    seq_step_q   <= 5'd8; // push old_CS then next_pc
                    st_q         <= S_FAR_PUSH_SEQ;
                  end else begin
                    sc_rm = 1'b1; sc_sel = v2_q[15:0];
                    sd_q[SEG_CS]       <= 1'b1;
                    fin_eip_q          <= op32_q ? v1_q : {16'd0, v1_q[15:0]};
                    fin_redir_q        <= 1'b1;
                    st_q               <= S_FINISH;
                  end
                end else if (v2_q[15:2] == 14'd0) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  d_sel_q     <= v2_q[15:0];
                  d_flt_vec_q <= EXC_GP;
                  d_ext_bit_q <= 1'b0;
                  d_is_idt_q  <= 1'b0;
                  desc_ret_q  <= S_FAR_DESC_CHK;
                  st_q        <= S_DESC_LO;
                end
              end

              // ---- RETF / RETF imm16 & IRET / IRETD ----
              SYS_FAR_RET, SYS_IRET: begin
                is_iret_q <= (op_q == SYS_IRET);
                if ((op_q == SYS_IRET) && vm_w && (iopl_w < 2'd3)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  stk_seg_q  <= seg_q[SEG_SS];
                  stk_sp_q   <= cur_esp_q;
                  stk_is32_q <= op32_q;
                  seq_step_q <= 5'd0; // 0: pop EIP, 1: pop CS, (2: pop EFLAGS for IRET)
                  stk_ret_q  <= S_RETF_POP_SEQ;
                  st_q       <= S_POP_WAIT;
                  if (is_mem_q) begin
                    // Load uops of the same instruction have read EIP (v1) and CS (v2)
                    logic [31:0] sz2;
                    sz2          = op32_q ? 32'd8 : 32'd4;
                    stk_sp_q     <= seg_q[SEG_SS].flags[7] ? (cur_esp_q + sz2) : {cur_esp_q[31:16], cur_esp_q[15:0] + sz2[15:0]};
                    tgt_eip_q    <= op32_q ? v1_q : {16'd0, v1_q[15:0]};
                    tgt_cs_sel_q <= v2_q[15:0];
                    m_rdata_q    <= {16'd0, v2_q[15:0]};
                    seq_step_q   <= (op_q == SYS_IRET) ? 5'd2 : 5'd1;
                    if (op_q == SYS_FAR_RET) st_q <= S_RETF_POP_SEQ;
                  end
                end
              end

              // ---- INT n / INT3 / INTO ----
              SYS_INT_SW, SYS_INTO_CHK: begin
                if ((op_q == SYS_INTO_CHK) && !arch_spazo_cf[5]) begin
                  // OF == 0 -> INTO is a NOP!
                  st_q <= S_FINISH;
                end else if (vm_w && (iopl_w < 2'd3) && (op_q == SYS_INT_SW) && !imm_q[15]) begin
                  // V86 with IOPL < 3 on INT imm8 (CD ib) -> #GP(0); INT3 (CC, imm[15]=1) & INTO skip IOPL check!
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  is_sw_int_q <= !(imm_q[15] && !imm16_q[1]);   // INT1 (F1): not for the DPL of the gate and the bit EXT, as a trap of the hardware
                  vec_num_q   <= (op_q == SYS_INTO_CHK) ? 8'd4 : imm16_q[7:0];
                  vec_err_q   <= 16'd0;
                  push_err_q  <= 1'b0;
                  save_eip_q  <= next_pc_q;
                  st_q        <= S_VEC_START;
                end
              end

              // ---- BOUND r, m16&16 / m32&32 (v1=reg, v2=lo_bound? Actually v1=EA -> read bounds!) ----
              SYS_BOUND_CHK: begin
                // Check signed reg (arch_gpr[treg_q]) against [v1, v2] loaded by decoder!
                logic signed [31:0] idx_s, lo_s, hi_s;
                idx_s = op32_q ? $signed(arch_gpr[treg_q]) : {{16{arch_gpr[treg_q][15]}}, arch_gpr[treg_q][15:0]};
                lo_s  = op32_q ? $signed(v1_q)             : {{16{v1_q[15]}}, v1_q[15:0]};
                hi_s  = op32_q ? $signed(v2_q)             : {{16{v2_q[15]}}, v2_q[15:0]};
                if ((idx_s < lo_s) || (idx_s > hi_s)) begin
                  vec_num_q <= {3'd0, EXC_BR}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_BR; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  st_q <= S_FINISH;
                end
              end

              // ---- HLT ----
              SYS_HLT: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (sys_mode) begin
                  hlt_sleep_q <= 1'b1;
                  st_q        <= S_HLT_WAIT;
                end else begin
                  fin_halt_q <= 1'b1;
                  st_q       <= S_FINISH;
                end
              end

              // ---- Port IN / OUT / IO_CHK (with IOPL + TSS IOPB!) ----
              SYS_IN_OP, SYS_OUT_OP, SYS_IO_CHK, SYS_REP_IO: begin
                if (pe_w && (vm_w || (cpl_q > iopl_w))) begin
                  // Check TSS I/O Permission Bitmap!
                  if (!tr_q.flags[8] || !tr_q.flags[15] || (seg_byte_limit(tr_q) < 32'h67)) begin
                    vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    // Read 16-bit iomap_base at tr.base + 0x66
                    m_wr_q <= 1'b0; m_addr_q <= tr_q.base + 32'h66; m_size_q <= 3'd2;
                    m_supv_q <= 1'b1; mem_ret_q <= S_IO_IOPB_BASE; st_q <= S_MEM_GO;
                  end
                end else if (op_q == SYS_IO_CHK) begin
                  st_q <= S_FINISH;
                end else begin
                  seq_step_q <= 5'd0;
                  st_q <= (op_q == SYS_REP_IO) ? S_RIO_ADR : S_IO_EXEC;
                end
              end

              // ---- FWAIT / FNCLEX / FNINIT / INVLPG / WBINVD / INVD ----
              SYS_FWAIT: begin
                if (cr0_q[3] && cr0_q[1]) begin // TS && MP -> #NM
                  vec_num_q <= {3'd0, EXC_NM}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_NM; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  st_q <= S_FINISH;
                end
              end
              SYS_FNINIT: begin
                wb_fpcw_we   <= 1'b1;
                wb_fpcw_data <= 16'h037F;
                wb_fp_st_we  <= 1'b1;
                wb_fp_tag_we <= 1'b1;
                wb_fp_tag    <= 8'd0;
                wb_fp_top    <= 3'd0;
                wb_fp_cc     <= 4'd0;
                st_q         <= S_FINISH;
              end
              SYS_FNCLEX, SYS_INVD, SYS_WBINVD, SYS_INVLPG: begin
                if ((op_q inside {SYS_INVD, SYS_WBINVD, SYS_INVLPG}) && pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  if (op_q == SYS_INVLPG) begin
                    mmu_invlpg_en    <= 1'b1;
                    mmu_invlpg_vaddr <= seg_q[mseg_q].base + (ma16_q ? {16'd0, v1_q[15:0]} : v1_q);
                  end
                  fin_inval_q <= (op_q inside {SYS_INVD, SYS_WBINVD, SYS_INVLPG});
                  st_q        <= S_FINISH;
                end
              end

              // ---- FSTENV / FLDENV / FSAVE / FRSTOR (Win98 VMM lazy x87 context!), FBLD / FBSTP, MOVQ mm, mm from a register that holds an x87 number ----
              SYS_FSTENV, SYS_FLDENV, SYS_FSAVE, SYS_FRSTOR, SYS_FBLD, SYS_FBSTP, SYS_MMX_CPY: begin
                if (cr0_q[3] || cr0_q[2]) begin
                  vec_num_q <= {3'd0, EXC_NM}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_NM; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (arch_fp_quiet || !(op_q inside {SYS_FRSTOR, SYS_FBLD, SYS_MMX_CPY})) begin
                  seq_step_q <= (op_q == SYS_MMX_CPY) ? 5'd13 : 5'd0;
                  freg_idx_q <= (op_q == SYS_MMX_CPY) ? (aux_sel_q - arch_fp_top) : 3'd0;
                  st_q       <= (op_q inside {SYS_FBLD, SYS_FBSTP, SYS_MMX_CPY}) ? S_FBCD : S_FENV_SEQ;
                end
              end

              // ---- AAM imm8 (8-cycle restoring division: AH = AL / imm8, AL = AL % imm8) ----
              SYS_AAM: begin
                if (imm16_q[7:0] == 8'd0) begin
                  vec_num_q <= {3'd0, EXC_DE}; vec_err_q <= 16'd0; push_err_q <= 1'b0;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_DE; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  aam_q_q   <= 8'd0;
                  aam_r_q   <= 8'd0;
                  aam_n_q   <= arch_gpr[0][7:0];
                  aam_cnt_q <= 4'd8;
                  st_q      <= S_AAM_DIV;
                end
              end

              // ---- RDMSR (0F 32) / WRMSR (0F 30) ----
              SYS_RDMSR: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  seq_step_q <= 5'd0;
                  st_q       <= S_RDMSR_SEQ;
                end
              end

              SYS_WRMSR: begin
                if (pe_w && (cpl_q != 2'd0)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  if (arch_gpr[1] == 32'h0000_0010)
                    tsc_q <= {arch_gpr[2], arch_gpr[0]};
                  st_q <= S_FINISH;
                end
              end

              // ---- CMPXCHG8B m64 (0F C7 /1) ----
              SYS_CMPXCHG8B: begin
                logic [31:0] ea;
                ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
                if (!seg_chk_done_q) begin
                  seg_chk_done_q <= 1'b1;
                end else begin
                  seg_chk_done_q <= 1'b0;
                  if (seg_chk_fault_q) begin
                    vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    m_wr_q <= 1'b0; m_addr_q <= seg_q[mseg_q].base + ea; m_size_q <= 3'd4;
                    mem_ret_q <= S_CX8_RD_LO; st_q <= S_MEM_GO;
                  end
                end
              end

              // ---- ENTER alloc16, nest>=2 (runs in sys_unit -> zero sq_xpage deadlock!) ----
              SYS_ENTER: begin
                stk_seg_q   <= seg_out[SEG_SS];
                stk_sp_q    <= cur_esp_q;
                stk_is32_q  <= op32_q;
                stk_val_q   <= arch_gpr[5]; // old EBP/BP
                new_esp_q   <= arch_gpr[5]; // display walk pointer rBP
                param_idx_q <= imm_q[10:6] - 5'd1; // nest - 1 >= 1
                seq_step_q  <= 5'd0;
                stk_ret_q   <= S_ENTER_SEQ;
                st_q        <= S_PUSH_WAIT;
              end

              default: st_q <= S_FINISH;
            endcase
          end

          // ==================================================================
          // Shared Linear Memory Access Subroutine (handles unaligned 1/2/4B + Paging!)
          // ==================================================================
          S_MEM_GO: begin
            seg_chk_done_q <= 1'b0;
            if (seg_chk_done_q && seg_chk_fault_q) begin
              // Stack push/pop limit check (computed in S_PUSH_WAIT / S_POP_WAIT) failed -> #SS(0)
              m_supv_q  <= 1'b0;
              vec_num_q <= {3'd0, EXC_SS}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_SS; last_ferr_q <= 16'd0;
              st_q <= S_VEC_START;
            end else if (pg_w && tl_hit && !(m_wr_q && m_xpage_c)) begin
              m_lo_paddr_q <= {tl_pfn_c, m_addr_q[11:0]};
              mem_req      <= 1'b1;
              mem_wr       <= m_wr_q;
              mem_addr     <= {tl_pfn_c, m_addr_q[11:2], 2'b00};
              mem_wdata    <= m_lo_wd_c;
              mem_be       <= m_lo_be_c;
              st_q         <= S_MEM_WAIT;
            end else if (!pg_w) begin
              mem_req   <= 1'b1;
              mem_wr    <= m_wr_q;
              mem_addr  <= {m_addr_q[31:2], 2'b00};
              mem_wdata <= m_lo_wd_c;
              mem_be    <= m_lo_be_c;
              st_q      <= S_MEM_WAIT;
            end else begin
              mmu_sys_req   <= 1'b1;
              mmu_sys_vaddr <= m_addr_q;
              mmu_sys_wr    <= m_wr_q;
              mmu_sys_user  <= !m_supv_q && (cpl_q == 2'd3);
              st_q          <= S_MEM_TR;
            end
          end

          S_MEM_TR: begin
            if (mmu_sys_fault) begin
              mmu_sys_req <= 1'b0;
              m_supv_q    <= 1'b0;
              cr2_q       <= mmu_sys_pf_cr2;
              vec_num_q   <= {3'd0, EXC_PF};
              vec_err_q   <= mmu_sys_pf_err;
              push_err_q  <= 1'b1;
              save_eip_q  <= pc_q;
              in_fault_q  <= 1'b1;
              if (!last_faulted_q) begin
                last_faulted_q <= 1'b1;
                last_fvec_q    <= EXC_PF;
                last_ferr_q    <= mmu_sys_pf_err;
              end
              st_q        <= S_VEC_START;
            end else if (mmu_sys_ack) begin
              logic [1:0] tl_i;
              tl_i = tl_same[0] ? 2'd0 : tl_same[1] ? 2'd1 : tl_same[2] ? 2'd2 : tl_same[3] ? 2'd3 : tl_rr_q;
              tl_v[tl_i]   <= 1'b1;
              tl_vpn[tl_i] <= m_addr_q[31:12];
              tl_pfn[tl_i] <= mmu_sys_paddr[31:12];
              tl_wr[tl_i]  <= m_wr_q;
              tl_us[tl_i]  <= m_user_c;
              if (!(|tl_same)) tl_rr_q <= tl_rr_q + 2'd1;
              mmu_sys_req  <= 1'b0;
              m_lo_paddr_q <= mmu_sys_paddr;
              if (m_wr_q && m_cross_c && (m_addr_q[11:2] == 10'h3FF)) begin
                // Atomic cross-page write: verify high page BEFORE touching low page!
                mmu_sys_req   <= 1'b1;
                mmu_sys_vaddr <= {m_addr_q[31:2] + 30'd1, 2'b00};
                mmu_sys_wr    <= 1'b1;
                mmu_sys_user  <= !m_supv_q && (cpl_q == 2'd3);
                st_q          <= S_MEM_HI_PRETR;
              end else begin
                mem_req   <= 1'b1;
                mem_wr    <= m_wr_q;
                mem_addr  <= {mmu_sys_paddr[31:2], 2'b00};
                mem_wdata <= m_lo_wd_c;
                mem_be    <= m_lo_be_c;
                st_q      <= S_MEM_WAIT;
              end
            end
          end

          S_MEM_HI_PRETR: begin
            if (mmu_sys_fault) begin
              mmu_sys_req <= 1'b0;
              m_supv_q    <= 1'b0;
              cr2_q       <= mmu_sys_pf_cr2;
              vec_num_q   <= {3'd0, EXC_PF};
              vec_err_q   <= mmu_sys_pf_err;
              push_err_q  <= 1'b1;
              save_eip_q  <= pc_q;
              in_fault_q  <= 1'b1;
              if (!last_faulted_q) begin
                last_faulted_q <= 1'b1;
                last_fvec_q    <= EXC_PF;
                last_ferr_q    <= mmu_sys_pf_err;
              end
              st_q        <= S_VEC_START;
            end else if (mmu_sys_ack) begin
              mmu_sys_req  <= 1'b0;
              m_hi_paddr_q <= mmu_sys_paddr;
              mem_req      <= 1'b1;
              mem_wr       <= 1'b1;
              mem_addr     <= {m_lo_paddr_q[31:2], 2'b00};
              mem_wdata    <= m_lo_wd_c;
              mem_be       <= m_lo_be_c;
              st_q         <= S_MEM_WAIT;
            end
          end

          S_MEM_WAIT: begin
            if (mem_ack && desc64_q && mem_rd64_ok) begin
              // Whole 8-byte descriptor in one L1D access
              desc64_q  <= 1'b0;
              m_supv_q  <= 1'b0;
              d_lo_q    <= mem_rdata;
              m_rdata_q <= mem_rdata_hi;
              st_q      <= desc_ret_q;
            end else if (mem_ack) begin
              desc64_q     <= 1'b0;
              m_pair_q     <= 1'b0;
              m_rdata2_q   <= mem_rdata_hi;
              m_lo_rdata_q <= mem_rdata;
              if (m_cross_c) begin
                st_q <= S_MEM_HI_GO;
              end else begin
                m_supv_q <= 1'b0;
                if (!m_wr_q)
                  m_rdata_q <= merge_rd(mem_rdata, 32'd0, m_addr_q[1:0], m_size_q);
                st_q <= mem_ret_q;
              end
            end else begin
              mem_req <= 1'b1;
            end
          end

          S_MEM_HI_GO: begin
            if (!pg_w) begin
              mem_req   <= 1'b1;
              mem_wr    <= m_wr_q;
              mem_addr  <= {m_addr_q[31:2] + 30'd1, 2'b00};
              mem_wdata <= m_hi_wd_c;
              mem_be    <= m_hi_be_c;
              st_q      <= S_MEM_HI_WAIT;
            end else if (m_addr_q[11:2] != 10'h3FF) begin
              // Same 4 KiB page as low word
              mem_req   <= 1'b1;
              mem_wr    <= m_wr_q;
              mem_addr  <= {m_lo_paddr_q[31:2] + 30'd1, 2'b00};
              mem_wdata <= m_hi_wd_c;
              mem_be    <= m_hi_be_c;
              st_q      <= S_MEM_HI_WAIT;
            end else if (m_wr_q) begin
              // High page already pre-translated atomically!
              mem_req   <= 1'b1;
              mem_wr    <= 1'b1;
              mem_addr  <= {m_hi_paddr_q[31:2], 2'b00};
              mem_wdata <= m_hi_wd_c;
              mem_be    <= m_hi_be_c;
              st_q      <= S_MEM_HI_WAIT;
            end else begin
              mmu_sys_req   <= 1'b1;
              mmu_sys_vaddr <= {m_addr_q[31:2] + 30'd1, 2'b00};
              mmu_sys_wr    <= 1'b0;
              mmu_sys_user  <= !m_supv_q && (cpl_q == 2'd3);
              st_q          <= S_MEM_HI_TR;
            end
          end

          S_MEM_HI_TR: begin
            if (mmu_sys_fault) begin
              mmu_sys_req <= 1'b0;
              m_supv_q    <= 1'b0;
              cr2_q       <= mmu_sys_pf_cr2;
              vec_num_q   <= {3'd0, EXC_PF};
              vec_err_q   <= mmu_sys_pf_err;
              push_err_q  <= 1'b1;
              save_eip_q  <= pc_q;
              in_fault_q  <= 1'b1;
              if (!last_faulted_q) begin
                last_faulted_q <= 1'b1;
                last_fvec_q    <= EXC_PF;
                last_ferr_q    <= mmu_sys_pf_err;
              end
              st_q        <= S_VEC_START;
            end else if (mmu_sys_ack) begin
              mmu_sys_req <= 1'b0;
              mem_req     <= 1'b1;
              mem_wr      <= 1'b0;
              mem_addr    <= {mmu_sys_paddr[31:2], 2'b00};
              mem_wdata   <= m_hi_wd_c;
              mem_be      <= m_hi_be_c;
              st_q        <= S_MEM_HI_WAIT;
            end
          end

          S_MEM_HI_WAIT: begin
            if (mem_ack) begin
              m_supv_q <= 1'b0;
              if (!m_wr_q)
                m_rdata_q <= merge_rd(m_lo_rdata_q, mem_rdata, m_addr_q[1:0], m_size_q);
              st_q <= mem_ret_q;
            end else begin
              mem_req <= 1'b1;
            end
          end

          // ==================================================================
          // Shared GDT / LDT / IDT 8-Byte Descriptor Fetch Subroutine
          // ==================================================================
          S_DESC_LO: begin
            logic [31:0] idx_b, tbase, tlim;
            logic        t_ok;
            if (d_is_idt_q) begin
              idx_b = {21'd0, vec_num_q, 3'b000};
              tbase = idtr_base_q;
              tlim  = {16'd0, idtr_lim_q};
              t_ok  = ((idx_b + 32'd7) <= tlim);
            end else if (d_sel_q[2]) begin
              idx_b = {16'd0, d_sel_q[15:3], 3'b000};
              tbase = ldtr_q.base;
              tlim  = seg_byte_limit(ldtr_q);
              t_ok  = ldtr_q.flags[8] && (ldtr_q.sel[15:2] != 14'd0) && ((idx_b + 32'd7) <= tlim);
            end else begin
              idx_b = {16'd0, d_sel_q[15:3], 3'b000};
              tbase = gdtr_base_q;
              tlim  = {16'd0, gdtr_lim_q};
              t_ok  = (d_sel_q[15:3] != 13'd0) && ((idx_b + 32'd7) <= tlim);
            end
            if (!t_ok) begin
              logic [15:0] ec;
              ec = d_is_idt_q ? ({5'd0, vec_num_q, 3'b010} | {15'd0, d_ext_bit_q})
                              : ((d_sel_q & 16'hFFFC) | {15'd0, d_ext_bit_q});
              vec_num_q <= {3'd0, d_flt_vec_q}; vec_err_q <= ec; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= d_flt_vec_q; last_ferr_q <= ec;
              st_q <= S_VEC_START;
            end else begin
              d_addr_q  <= tbase + idx_b;
              m_wr_q    <= 1'b0;
              m_addr_q  <= tbase + idx_b;
              m_size_q  <= 3'd4;
              mem_ret_q <= S_DESC_HI;
              if (dc_hit) begin
                desc64_q  <= 1'b0;
                d_lo_q    <= dcs_rd[31:0];
                m_rdata_q <= dcs_rd[63:32];
                st_q      <= desc_ret_q;
              end else begin
                // One access if the 8 bytes lie in one cache line (the GDT of Windows 98 is only 4-byte aligned)
                desc64_q  <= (tbase[1:0] == 2'd0) && ((tbase[4:2] + {idx_b[4:3], 1'b0}) != 3'd7);
                m_supv_q  <= 1'b1;
                st_q      <= S_MEM_GO;
              end
            end
          end

          S_DESC_HI: begin
            d_lo_q    <= m_rdata_q;
            m_wr_q    <= 1'b0;
            m_addr_q  <= d_addr_q + 32'd4;
            m_size_q  <= 3'd4;
            m_supv_q  <= 1'b1;
            mem_ret_q <= desc_ret_q;
            st_q      <= S_MEM_GO;
          end

          S_DESC_ACC_WB: begin
            // Writeback Accessed bit (hi[8] = 1) to descriptor byte +5
            m_wr_q    <= 1'b1;
            m_addr_q  <= d_addr_q + 32'd5;
            m_wdata_q <= {24'd0, d_hi_q[15:8] | 8'h01};
            m_size_q  <= 3'd1;
            m_supv_q  <= 1'b1;
            mem_ret_q <= desc_ret_q;
            st_q      <= S_MEM_GO;
          end

          // ==================================================================
          // Shared Stack Push / Pop Subroutines (handles SS.B 16b/32b + #SS!)
          // ==================================================================
          S_PUSH_WAIT: begin
            logic [31:0] sz, nsp, eff_sp;
            sz        = (stk2_q && pair_push_q) ? (stk_is32_q ? 32'd8 : 32'd4) : (stk_is32_q ? 32'd4 : 32'd2);
            nsp       = stk_seg_q.flags[7] ? (stk_sp_q - sz) : {stk_sp_q[31:16], stk_sp_q[15:0] - sz[15:0]};
            eff_sp    = stk_seg_q.flags[7] ? nsp : {16'd0, nsp[15:0]};
            // When pushing to Ring-0 TSS SS0 from V86 (cross_priv_q==1), check SS0 under PM rules (!vm)!
            // The limit check is registered this cycle and evaluated in S_MEM_GO (0 extra cycles).
            m_wdata_q      <= !(stk2_q && pair_push_q) ? stk_val_q : stk_is32_q ? stk_val2_q : {stk_val_q[15:0], stk_val2_q[15:0]};
            m_wdhi_q       <= stk_val_q;
            m_pair_q       <= stk2_q && pair_push_q && stk_is32_q;
            seg_chk_done_q <= 1'b1;
            stk_sp_q       <= nsp;
            m_wr_q         <= 1'b1;
            m_addr_q       <= stk_seg_q.base + eff_sp;
            m_size_q       <= (stk_is32_q || (stk2_q && pair_push_q)) ? 3'd4 : 3'd2;
            m_supv_q       <= (stk_seg_q.flags[10:9] != 2'd3);
            // Two elements that cannot be written together: come back for the second one
            mem_ret_q      <= (stk2_q && !pair_push_q) ? S_PUSH_WAIT : stk_ret_q;
            stk_val_q      <= stk_val2_q;
            stk2_q         <= 1'b0;
            st_q           <= S_MEM_GO;
          end

          S_POP_WAIT: begin
            logic [31:0] sz, eff_sp, nsp;
            sz     = (stk2_q && pair_pop_q && stk_is32_q) ? 32'd8 : stk_is32_q ? 32'd4 : 32'd2;
            m_pair_q <= stk2_q && pair_pop_q && stk_is32_q;
            m_got2_q <= stk2_q && pair_pop_q && stk_is32_q;
            stk2_q   <= 1'b0;
            eff_sp = stk_seg_q.flags[7] ? stk_sp_q : {16'd0, stk_sp_q[15:0]};
            nsp    = stk_seg_q.flags[7] ? (stk_sp_q + sz) : {stk_sp_q[31:16], stk_sp_q[15:0] + sz[15:0]};
            seg_chk_done_q <= 1'b1;
            stk_sp_q       <= nsp;
            m_wr_q         <= 1'b0;
            m_addr_q       <= stk_seg_q.base + eff_sp;
            m_size_q       <= stk_is32_q ? 3'd4 : 3'd2;
            m_supv_q       <= (stk_seg_q.flags[10:9] != 2'd3);
            mem_ret_q      <= stk_ret_q;
            st_q           <= S_MEM_GO;
          end

          // ==================================================================
          // Segment Load Validation (MOV Sreg / POP Sreg / LES / LDS / LSS / LFS / LGS)
          // ==================================================================
          S_POP_SEG_GOT: begin
            // m_rdata_q holds popped selector; keep cur_esp_q unchanged until validated!
            logic [15:0] sel;
            sel       = m_rdata_q[15:0];
            new_esp_q <= stk_sp_q;
            upd_esp_q <= 1'b1;
            if (!pe_w || vm_w) begin
              sw_we[aux_sel_q] = 1'b1; sw_rm = 1'b1; sw_sel = sel;
              sd_q[aux_sel_q]       <= 1'b1;
              if (aux_sel_q == SEG_SS) begin int_shadow_q <= 2'd1; ss_ld_q <= 1'b1; end
              cur_esp_q   <= stk_sp_q;
              fin_redir_q <= 1'b1;
              st_q        <= S_WRITE_ESP;
            end else if (sel[15:2] == 14'd0) begin
              if (aux_sel_q == SEG_SS) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                st_q <= S_VEC_START;
              end else begin
                sw_we[aux_sel_q] = 1'b1; sw_sel = sel;
                sd_q[aux_sel_q]  <= 1'b1;
                cur_esp_q   <= stk_sp_q;
                fin_redir_q <= 1'b1;
                st_q        <= S_WRITE_ESP;
              end
            end else begin
              d_sel_q     <= sel;
              d_flt_vec_q <= EXC_GP;
              d_ext_bit_q <= 1'b0;
              d_is_idt_q  <= 1'b0;
              desc_ret_q  <= S_LOAD_SEG_CHK;
              st_q        <= S_DESC_LO;
            end
          end

          S_LOAD_SEG_CHK: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl, rpl;
            logic        s_bit, p_bit;
            logic [15:0] err_s;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            rpl   = d_sel_q[1:0];
            err_s = d_sel_q & 16'hFFFC;
            if (aux_sel_q == SEG_SS) begin
              if ((rpl != cpl_q) || !s_bit || tp[3] || !tp[1] || (dpl != cpl_q)) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else if (!p_bit) begin
                vec_num_q <= {3'd0, EXC_SS}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_SS; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else begin
                cand_ss_q <= unpack_desc(d_sel_q, d_lo_q, hi | 32'h0000_0100);
                if (!hi[8]) begin desc_ret_q <= S_LOAD_SEG_FIN; st_q <= S_DESC_ACC_WB; end
                else        st_q <= S_LOAD_SEG_FIN;
              end
            end else begin
              if (!s_bit || (tp[3] && !tp[1]) ||
                  ((!tp[3] || !tp[2]) && ((cpl_q > dpl) || (rpl > dpl)))) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else if (!p_bit) begin
                vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_NP; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else begin
                cand_ss_q <= unpack_desc(d_sel_q, d_lo_q, hi | 32'h0000_0100);
                if (!hi[8]) begin desc_ret_q <= S_LOAD_SEG_FIN; st_q <= S_DESC_ACC_WB; end
                else        st_q <= S_LOAD_SEG_FIN;
              end
            end
          end

          S_LOAD_SEG_FIN: begin
            sw_we[aux_sel_q] = 1'b1; sw_cand = 1'b1;
            sd_q[aux_sel_q]  <= 1'b1;
            if (aux_sel_q == SEG_SS) begin int_shadow_q <= 2'd1; ss_ld_q <= 1'b1; end
            fin_redir_q <= 1'b1;
            if (op_q == SYS_LOAD_FAR) begin
              wb_gpr_we   <= 1'b1;
              wb_gpr_idx  <= treg_q;
              wb_gpr_data <= op32_q ? v1_q : {arch_gpr[treg_q][31:16], v1_q[15:0]};
            end
            if (upd_esp_q) begin
              cur_esp_q <= new_esp_q;
              st_q      <= S_WRITE_ESP;
            end else begin
              st_q <= S_FINISH;
            end
          end

          // ==================================================================
          // PUSHF / POPF / LGDT / SGDT / LLDT / LTR / LAR / LSL / VERR / VERW / ARPL
          // ==================================================================
          S_PUSHF_DONE: begin
            cur_esp_q <= stk_sp_q;
            st_q      <= S_WRITE_ESP;
          end

          S_POPF_GOT: begin
            logic [31:0] ne;
            ne = mask_eflags_update(cur_eflags, m_rdata_q, op32_q, pe_w, vm_w, cpl_q, iopl_w, 1'b0);
            eflags_q    <= ne;
            wb_flg_we   <= 1'b1;
            wb_cf_we    <= 1'b1;
            wb_flg_data <= {ne[11], ne[7], ne[6], ne[4], ne[2], ne[0]};
            wb_df_we    <= 1'b1;
            wb_df_data  <= ne[10];
            cur_esp_q   <= stk_sp_q;
            fin_redir_q <= (ne[10] != arch_df); // flush if DF changed!
            st_q        <= S_WRITE_ESP;
          end

          S_LGDT_HI: begin
            gdt_lo_tmp_q <= m_rdata_q;
            m_wr_q       <= 1'b0;
            m_addr_q     <= m_addr_q + 32'd2;
            m_size_q     <= 3'd4;
            mem_ret_q    <= S_LGDT_DONE;
            st_q         <= S_MEM_GO;
          end

          S_LGDT_DONE: begin
            logic [31:0] bval;
            bval = op32_q ? m_rdata_q : {8'd0, m_rdata_q[23:0]};
            if (op_q == SYS_LGDT) begin
              gdtr_lim_q  <= gdt_lo_tmp_q[15:0];
              gdtr_base_q <= bval;
            end else begin
              idtr_lim_q  <= gdt_lo_tmp_q[15:0];
              idtr_base_q <= bval;
            end
            st_q <= S_FINISH;
          end

          S_SGDT_HI: begin
            m_wr_q    <= 1'b1;
            m_addr_q  <= m_addr_q + 32'd2;
            m_wdata_q <= (op_q == SYS_SGDT_LIM) ? gdtr_base_q : idtr_base_q;
            m_size_q  <= 3'd4;
            mem_ret_q <= S_SGDT_DONE;
            st_q      <= S_MEM_GO;
          end

          S_SGDT_DONE: st_q <= S_FINISH;

          S_LLDT_CHK: begin
            logic [31:0] hi;
            logic [15:0] err_s;
            hi    = m_rdata_q;
            err_s = d_sel_q & 16'hFFFC;
            if (hi[12] || (hi[11:8] != 4'd2)) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else if (!hi[15]) begin
              vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_NP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else begin
              ldtr_q <= unpack_desc(d_sel_q, d_lo_q, hi);
              st_q   <= S_FINISH;
            end
          end

          S_LTR_CHK: begin
            logic [31:0] hi;
            logic [15:0] err_s;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            err_s = d_sel_q & 16'hFFFC;
            if (hi[12] || !((hi[11:8] == 4'd1) || (hi[11:8] == 4'd9))) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else if (!hi[15]) begin
              vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_NP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else begin
              // Mark TSS busy (bit 9 = 1 -> type 1->3, 9->11) in GDT and load TR cache!
              tr_q <= unpack_desc(d_sel_q, d_lo_q, hi | 32'h0000_0200);
              m_wr_q    <= 1'b1;
              m_addr_q  <= d_addr_q + 32'd5;
              m_wdata_q <= {24'd0, hi[15:8] | 8'h02};
              m_size_q  <= 3'd1;
              m_supv_q  <= 1'b1;
              mem_ret_q <= S_LTR_WB_DONE;
              st_q      <= S_MEM_GO;
            end
          end

          S_LTR_WB_DONE: st_q <= S_FINISH;

          S_DESC_INSPECT: begin
            logic [31:0] hi, res_v;
            logic [3:0]  tp;
            logic [1:0]  dpl, rpl;
            logic        s_bit, conf, priv_ok, ok;
            seg_desc_t   tmp_d;
            hi      = m_rdata_q;
            tp      = hi[11:8];
            s_bit   = hi[12];
            dpl     = hi[14:13];
            rpl     = d_sel_q[1:0];
            conf    = s_bit && tp[3] && tp[2];
            priv_ok = conf || ((cpl_q <= dpl) && (rpl <= dpl));
            tmp_d   = unpack_desc(d_sel_q, d_lo_q, hi);
            ok      = 1'b0;
            res_v   = 32'd0;
            case (op_q)
              SYS_LAR: begin
                ok    = priv_ok && (s_bit || (tp inside {4'd1, 4'd2, 4'd3, 4'd4, 4'd5, 4'd9, 4'd11, 4'd12}));
                // Matches real 386/486/Pentium silicon & 86Box LAR.json (bits 19:16 pass through from hi)
                res_v = op32_q ? (hi & 32'h00FF_FF00) : {arch_gpr[treg_q][31:16], hi[15:8], 8'd0};
              end
              SYS_LSL: begin
                logic [31:0] lim_v;
                lim_v = seg_byte_limit(tmp_d);
                ok    = priv_ok && (s_bit || (tp inside {4'd1, 4'd2, 4'd3, 4'd9, 4'd11}));
                res_v = op32_q ? lim_v : {arch_gpr[treg_q][31:16], lim_v[15:0]};
              end
              SYS_VERR: begin
                ok = s_bit && (!tp[3] || tp[1]) && priv_ok;
              end
              default: begin // SYS_VERW
                ok = s_bit && !tp[3] && tp[1] && priv_ok;
              end
            endcase
            wb_flg_we   <= 1'b1;
            wb_flg_data <= {arch_spazo_cf[5:4], ok, arch_spazo_cf[2:0]};
            if (ok && (op_q == SYS_LAR || op_q == SYS_LSL)) begin
              wb_gpr_we   <= 1'b1;
              wb_gpr_idx  <= treg_q;
              wb_gpr_data <= res_v;
            end
            st_q <= S_FINISH;
          end

          S_ARPL_MEM_RD: begin
            if (m_rdata_q[1:0] < v2_q[1:0]) begin
              // Defer ZF=1 commit to S_ARPL_MEM_WR so a write #PF leaves EFLAGS untouched!
              m_wr_q      <= 1'b1;
              m_wdata_q   <= {16'd0, m_rdata_q[15:2], v2_q[1:0]};
              m_size_q    <= 3'd2;
              mem_ret_q   <= S_ARPL_MEM_WR;
              st_q        <= S_MEM_GO;
            end else begin
              wb_flg_we   <= 1'b1;
              wb_flg_data <= {arch_spazo_cf[5:4], 1'b0, arch_spazo_cf[2:0]};
              st_q        <= S_FINISH;
            end
          end
          S_ARPL_MEM_WR: begin
            wb_flg_we   <= 1'b1;
            wb_flg_data <= {arch_spazo_cf[5:4], 1'b1, arch_spazo_cf[2:0]};
            st_q        <= S_FINISH;
          end

          // ---- CPUID (4 cycles writing EAX, EBX, ECX, EDX) ----
          S_CPUID_SEQ: begin
            logic [31:0] leaf;
            leaf = cpuid_leaf_q;
            wb_gpr_we <= 1'b1;
            case (seq_step_q)
              5'd0: begin
                wb_gpr_idx  <= 3'd0; // EAX
                wb_gpr_data <= (leaf == 32'd0) ? 32'd1 : (leaf == 32'd1) ? 32'h0000_058C : 32'd0;
                seq_step_q  <= 5'd1;
              end
              5'd1: begin
                wb_gpr_idx  <= 3'd3; // EBX
                wb_gpr_data <= (leaf == 32'd0) ? 32'h756E_6547 : 32'd0; // "Genu"
                seq_step_q  <= 5'd2;
              end
              5'd2: begin
                wb_gpr_idx  <= 3'd2; // EDX
                // "ineI" for leaf 0; FPU(0) + PSE(3) + TSC(4) + CX8(8) + PGE(13) + CMOV(15) + MMX(23) for leaf 1
                wb_gpr_data <= (leaf == 32'd0) ? 32'h4965_6E69 : (leaf == 32'd1) ? 32'h0080_A119 : 32'd0;
                seq_step_q  <= 5'd3;
              end
              default: begin
                wb_gpr_idx  <= 3'd1; // ECX
                wb_gpr_data <= (leaf == 32'd0) ? 32'h6C65_746E : 32'd0; // "ntel"
                st_q        <= S_FINISH;
              end
            endcase
          end

          // ---- RDTSC (2 cycles writing EAX, EDX) ----
          S_RDTSC_SEQ: begin
            wb_gpr_we <= 1'b1;
            if (seq_step_q == 5'd0) begin
              wb_gpr_idx  <= 3'd0;
              wb_gpr_data <= tsc_q[31:0];
              seq_step_q  <= 5'd1;
            end else begin
              wb_gpr_idx  <= 3'd2;
              wb_gpr_data <= tsc_q[63:32];
              st_q        <= S_FINISH;
            end
          end

          // ---- RDMSR (2 cycles writing EAX, EDX; MSR 0x10 = TSC, others 0) ----
          S_RDMSR_SEQ: begin
            wb_gpr_we <= 1'b1;
            if (seq_step_q == 5'd0) begin
              wb_gpr_idx  <= 3'd0;
              wb_gpr_data <= (arch_gpr[1] == 32'h0000_0010) ? tsc_q[31:0] : 32'd0;
              seq_step_q  <= 5'd1;
            end else begin
              wb_gpr_idx  <= 3'd2;
              wb_gpr_data <= (arch_gpr[1] == 32'h0000_0010) ? tsc_q[63:32] : 32'd0;
              st_q        <= S_FINISH;
            end
          end

          // ---- CMPXCHG8B m64 (0F C7 /1) ----
          S_CX8_RD_LO: begin
            logic [31:0] ea;
            ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
            gdt_lo_tmp_q <= m_rdata_q;
            m_wr_q       <= 1'b0;
            m_addr_q     <= seg_q[mseg_q].base + ea + 32'd4;
            m_size_q     <= 3'd4;
            mem_ret_q    <= S_CX8_RD_HI;
            st_q         <= S_MEM_GO;
          end

          S_CX8_RD_HI: begin
            logic [31:0] ea, lin0;
            ea   = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
            lin0 = seg_q[mseg_q].base + ea;
            if ((gdt_lo_tmp_q == arch_gpr[0]) && (m_rdata_q == arch_gpr[2])) begin
              if (pg_w && (lin0[11:0] >= 12'hFF9)) begin
                // Cross-page 8-byte atomic write: verify BOTH pages writable before touching page 0!
                mmu_sys_req   <= 1'b1;
                mmu_sys_vaddr <= lin0;
                mmu_sys_wr    <= 1'b1;
                mmu_sys_user  <= (cpl_q == 2'd3);
                st_q          <= S_CX8_CHK_LO;
              end else begin
                m_wr_q    <= 1'b1;
                m_addr_q  <= lin0;
                m_wdata_q <= arch_gpr[3]; // EBX -> low dword
                m_size_q  <= 3'd4;
                mem_ret_q <= S_CX8_WR_LO;
                st_q      <= S_MEM_GO;
              end
            end else begin
              wb_gpr_we   <= 1'b1;
              wb_gpr_idx  <= 3'd0; // EAX <= mem[31:0]
              wb_gpr_data <= gdt_lo_tmp_q;
              st_q        <= S_CX8_MIS_HI;
            end
          end

          S_CX8_CHK_LO: begin
            logic [31:0] ea, lin0;
            ea   = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
            lin0 = seg_q[mseg_q].base + ea;
            if (mmu_sys_fault) begin
              mmu_sys_req <= 1'b0;
              cr2_q       <= mmu_sys_pf_cr2;
              vec_num_q   <= {3'd0, EXC_PF};
              vec_err_q   <= mmu_sys_pf_err;
              push_err_q  <= 1'b1;
              save_eip_q  <= pc_q;
              in_fault_q  <= 1'b1;
              if (!last_faulted_q) begin
                last_faulted_q <= 1'b1;
                last_fvec_q    <= EXC_PF;
                last_ferr_q    <= mmu_sys_pf_err;
              end
              st_q <= S_VEC_START;
            end else if (mmu_sys_ack) begin
              mmu_sys_req   <= 1'b1;
              mmu_sys_vaddr <= {lin0[31:12] + 20'd1, 12'h000};
              mmu_sys_wr    <= 1'b1;
              mmu_sys_user  <= (cpl_q == 2'd3);
              st_q          <= S_CX8_CHK_HI;
            end
          end

          S_CX8_CHK_HI: begin
            logic [31:0] ea, lin0;
            ea   = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
            lin0 = seg_q[mseg_q].base + ea;
            if (mmu_sys_fault) begin
              mmu_sys_req <= 1'b0;
              cr2_q       <= mmu_sys_pf_cr2;
              vec_num_q   <= {3'd0, EXC_PF};
              vec_err_q   <= mmu_sys_pf_err;
              push_err_q  <= 1'b1;
              save_eip_q  <= pc_q;
              in_fault_q  <= 1'b1;
              if (!last_faulted_q) begin
                last_faulted_q <= 1'b1;
                last_fvec_q    <= EXC_PF;
                last_ferr_q    <= mmu_sys_pf_err;
              end
              st_q <= S_VEC_START;
            end else if (mmu_sys_ack) begin
              mmu_sys_req <= 1'b0;
              m_wr_q      <= 1'b1;
              m_addr_q    <= lin0;
              m_wdata_q   <= arch_gpr[3]; // EBX -> low dword
              m_size_q    <= 3'd4;
              mem_ret_q   <= S_CX8_WR_LO;
              st_q        <= S_MEM_GO;
            end
          end

          // ---- ENTER alloc16, nest>=2 Sequencer ----
          S_ENTER_SEQ: begin
            case (seq_step_q)
              5'd0: begin
                // Capture FrameTemp after pushing old EBP
                tgt_eip_q  <= stk_seg_q.flags[7] ? stk_sp_q : {16'd0, stk_sp_q[15:0]};
                seq_step_q <= 5'd1;
              end
              5'd1: begin
                // Decrement display pointer rBP by op_sz and read [SS:rBP]
                logic [31:0] sz, nbp, eff_bp;
                sz     = op32_q ? 32'd4 : 32'd2;
                nbp    = stk_seg_q.flags[7] ? (new_esp_q - sz) : {new_esp_q[31:16], new_esp_q[15:0] - sz[15:0]};
                eff_bp = stk_seg_q.flags[7] ? nbp : {16'd0, nbp[15:0]};
                if (!seg_chk_done_q) begin
                  seg_chk_done_q <= 1'b1;
                end else begin
                  seg_chk_done_q <= 1'b0;
                  if (seg_chk_fault_q) begin
                    vec_num_q <= {3'd0, EXC_SS}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_SS; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    new_esp_q <= nbp;
                    m_wr_q    <= 1'b0;
                    m_addr_q  <= stk_seg_q.base + eff_bp;
                    m_size_q  <= op32_q ? 3'd4 : 3'd2;
                    m_supv_q  <= (stk_seg_q.flags[10:9] != 2'd3);
                    mem_ret_q <= S_ENTER_RD;
                    st_q      <= S_MEM_GO;
                  end
                end
              end
              5'd2: begin
                // Push FrameTemp
                stk_val_q  <= tgt_eip_q;
                seq_step_q <= 5'd3;
                stk_ret_q  <= S_ENTER_SEQ;
                st_q       <= S_PUSH_WAIT;
              end
              default: begin
                // Commit EBP <= FrameTemp & ESP <= stk_sp_q - alloc
                wb_gpr_we   <= 1'b1;
                wb_gpr_idx  <= 3'd5; // EBP
                wb_gpr_data <= op32_q ? tgt_eip_q : {arch_gpr[5][31:16], tgt_eip_q[15:0]};
                cur_esp_q   <= stk_seg_q.flags[7] ? (stk_sp_q - {16'd0, imm16_q})
                                                  : {stk_sp_q[31:16], stk_sp_q[15:0] - imm16_q};
                st_q        <= S_WRITE_ESP;
              end
            endcase
          end

          S_ENTER_RD: begin
            stk_val_q <= m_rdata_q;
            if (param_idx_q <= 5'd1) begin
              param_idx_q <= 5'd0;
              seq_step_q  <= 5'd2;
            end else begin
              param_idx_q <= param_idx_q - 5'd1;
              seq_step_q  <= 5'd1;
            end
            stk_ret_q <= S_ENTER_SEQ;
            st_q      <= S_PUSH_WAIT;
          end

          S_CX8_WR_LO: begin
            logic [31:0] ea;
            ea = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
            m_wr_q    <= 1'b1;
            m_addr_q  <= seg_q[mseg_q].base + ea + 32'd4;
            m_wdata_q <= arch_gpr[1]; // ECX -> high dword
            m_size_q  <= 3'd4;
            mem_ret_q <= S_CX8_WR_HI;
            st_q      <= S_MEM_GO;
          end

          S_CX8_WR_HI: begin
            wb_flg_we   <= 1'b1;
            wb_flg_data <= {arch_spazo_cf[5:4], 1'b1, arch_spazo_cf[2:0]}; // ZF=1
            st_q        <= S_FINISH;
          end

          S_CX8_MIS_HI: begin
            wb_gpr_we   <= 1'b1;
            wb_gpr_idx  <= 3'd2; // EDX <= mem[63:32]
            wb_gpr_data <= m_rdata_q;
            wb_flg_we   <= 1'b1;
            wb_flg_data <= {arch_spazo_cf[5:4], 1'b0, arch_spazo_cf[2:0]}; // ZF=0
            st_q        <= S_FINISH;
          end

          // ==================================================================
          // Far JMP / CALL & Call Gate (Protected Mode)
          // ==================================================================
          S_FAR_DESC_CHK: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl, rpl;
            logic        s_bit, p_bit;
            logic [15:0] err_s;
            seg_desc_t   cs_d;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            rpl   = d_sel_q[1:0];
            err_s = d_sel_q & 16'hFFFC;
            if (s_bit && tp[3]) begin
              // Direct Code Segment
              logic priv_ok;
              priv_ok = tp[2] ? (dpl <= cpl_q) : ((rpl <= cpl_q) && (dpl == cpl_q));
              if (!priv_ok) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else if (!p_bit) begin
                vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_NP; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else begin
                cs_d = unpack_desc({d_sel_q[15:2], cpl_q}, d_lo_q, hi | 32'h0000_0100);
                if (tgt_eip_q > seg_byte_limit(cs_d)) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  cand_cs_q    <= cs_d;
                  new_cpl_q    <= cpl_q;
                  gate_is32_q  <= op32_q;
                  cross_priv_q <= 1'b0;
                  from_v86_q   <= 1'b0;
                  push_err_q   <= 1'b0;
                  gate_pcnt_q  <= 5'd0;
                  save_eip_q   <= next_pc_q;
                  stk_seg_q    <= seg_q[SEG_SS];
                  stk_sp_q     <= cur_esp_q;
                  seq_step_q   <= is_far_call_q ? 5'd8 : 5'd11;
                  if (!hi[8]) begin desc_ret_q <= S_FAR_PUSH_SEQ; st_q <= S_DESC_ACC_WB; end
                  else        st_q <= S_FAR_PUSH_SEQ;
                end
              end
            end else if (!s_bit && ((tp == 4'd4) || (tp == 4'd12))) begin
              // 16-bit (4) or 32-bit (12) Call Gate!
              if ((cpl_q > dpl) || (rpl > dpl)) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else if (!p_bit) begin
                vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= err_s; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_NP; last_ferr_q <= err_s;
                st_q <= S_VEC_START;
              end else begin
                gate_is32_q  <= (tp == 4'd12);
                gate_pcnt_q  <= hi[4:0];
                tgt_cs_sel_q <= d_lo_q[31:16];
                tgt_eip_q    <= (tp == 4'd12) ? {hi[31:16], d_lo_q[15:0]} : {16'd0, d_lo_q[15:0]};
                if (d_lo_q[31:18] == 14'd0) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  d_sel_q     <= d_lo_q[31:16];
                  d_flt_vec_q <= EXC_GP;
                  d_ext_bit_q <= 1'b0;
                  d_is_idt_q  <= 1'b0;
                  desc_ret_q  <= S_FAR_GATE_CS;
                  st_q        <= S_DESC_LO;
                end
              end
            end else begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end
          end

          S_FAR_GATE_CS: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl, target_cpl;
            logic        s_bit, p_bit, do_xpriv;
            logic [15:0] err_s;
            seg_desc_t   cs_d;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            err_s = d_sel_q & 16'hFFFC;
            // JMP through call gate: non-conf requires dpl == cpl; CALL: requires dpl <= cpl!
            if (!s_bit || !tp[3] || (dpl > cpl_q) || (!is_far_call_q && !tp[2] && (dpl != cpl_q))) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else if (!p_bit) begin
              vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_NP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else begin
              do_xpriv   = is_far_call_q && !tp[2] && (dpl < cpl_q);
              target_cpl = do_xpriv ? dpl : cpl_q;
              cs_d       = unpack_desc({d_sel_q[15:2], target_cpl}, d_lo_q, hi | 32'h0000_0100);
              if (tgt_eip_q > seg_byte_limit(cs_d)) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                st_q <= S_VEC_START;
              end else begin
                cand_cs_q    <= cs_d;
                new_cpl_q    <= target_cpl;
                cross_priv_q <= do_xpriv;
                from_v86_q   <= 1'b0;
                push_err_q   <= 1'b0;
                save_eip_q   <= next_pc_q;
                if (do_xpriv) begin
                  // Need inner-ring stack from TSS!
                  logic [31:0] esp_off, ss_off;
                  esp_off = tr_q.flags[15] ? (32'd4 + {27'd0, target_cpl, 3'b000})
                                           : (32'd2 + {28'd0, target_cpl, 2'b00});
                  ss_off  = tr_q.flags[15] ? (esp_off + 32'd4) : (esp_off + 32'd2);
                  if (!tr_q.flags[8] || ((ss_off + 32'd1) > seg_byte_limit(tr_q))) begin
                    vec_num_q <= {3'd0, EXC_TS}; vec_err_q <= tr_q.sel & 16'hFFFC; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_TS; last_ferr_q <= tr_q.sel & 16'hFFFC;
                    st_q <= S_VEC_START;
                  end else begin
                    tss_esp_addr_q <= tr_q.base + esp_off;
                    if (!hi[8]) begin desc_ret_q <= S_FAR_TSS_GO; st_q <= S_DESC_ACC_WB; end
                    else        st_q <= S_FAR_TSS_GO;
                  end
                end else begin
                  stk_seg_q  <= seg_q[SEG_SS];
                  stk_sp_q   <= cur_esp_q;
                  seq_step_q <= is_far_call_q ? 5'd8 : 5'd11;
                  if (!hi[8]) begin desc_ret_q <= S_FAR_PUSH_SEQ; st_q <= S_DESC_ACC_WB; end
                  else        st_q <= S_FAR_PUSH_SEQ;
                end
              end
            end
          end

          // ---- Read TSS ESP_n & SS_n (shared by Cross-Priv Call Gate & INT/EXC!) ----
          S_FAR_TSS_GO: begin
            m_wr_q    <= 1'b0;
            m_addr_q  <= tss_esp_addr_q;
            m_size_q  <= tr_q.flags[15] ? 3'd4 : 3'd2;
            m_supv_q  <= 1'b1;
            m_pair_q  <= tr_q.flags[15] && (tss_esp_addr_q[1:0] == 2'd0) && (tss_esp_addr_q[4:2] != 3'd7);
            m_got2_q  <= tr_q.flags[15] && (tss_esp_addr_q[1:0] == 2'd0) && (tss_esp_addr_q[4:2] != 3'd7);
            mem_ret_q <= S_FAR_TSS_ESP;
            st_q      <= S_MEM_GO;
          end

          S_FAR_TSS_ESP: begin
            new_esp_q <= m_rdata_q;
            m_wr_q    <= 1'b0;
            m_addr_q  <= m_addr_q + (tr_q.flags[15] ? 32'd4 : 32'd2);
            m_size_q  <= 3'd2;
            m_supv_q  <= 1'b1;
            mem_ret_q <= S_FAR_TSS_SS;
            st_q      <= S_MEM_GO;
            if (m_got2_q) begin
              m_rdata_q <= m_rdata2_q;
              m_got2_q  <= 1'b0;
              st_q      <= S_FAR_TSS_SS;
            end
          end

          S_FAR_TSS_SS: begin
            new_ss_sel_q <= m_rdata_q[15:0];
            if (m_rdata_q[15:2] == 14'd0) begin
              vec_num_q <= {3'd0, EXC_TS}; vec_err_q <= {15'd0, vec_ext_q}; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_TS; last_ferr_q <= {15'd0, vec_ext_q};
              st_q <= S_VEC_START;
            end else begin
              d_sel_q     <= m_rdata_q[15:0];
              d_flt_vec_q <= EXC_TS;
              d_ext_bit_q <= vec_ext_q;
              d_is_idt_q  <= 1'b0;
              desc_ret_q  <= S_FAR_TSS_SS_CK;
              st_q        <= S_DESC_LO;
            end
          end

          S_FAR_TSS_SS_CK: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl, rpl;
            logic        s_bit, p_bit;
            logic [15:0] err_s;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            rpl   = d_sel_q[1:0];
            err_s = (d_sel_q & 16'hFFFC) | {15'd0, vec_ext_q};
            if ((rpl != new_cpl_q) || !s_bit || tp[3] || !tp[1] || (dpl != new_cpl_q)) begin
              vec_num_q <= {3'd0, EXC_TS}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_TS; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else if (!p_bit) begin
              vec_num_q <= {3'd0, EXC_SS}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_SS; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else begin
              cand_ss_q   <= unpack_desc(d_sel_q, d_lo_q, hi | 32'h0000_0100);
              stk_seg_q   <= unpack_desc(d_sel_q, d_lo_q, hi | 32'h0000_0100);
              stk_sp_q    <= new_esp_q;
              param_idx_q <= gate_pcnt_q;
              // Start push sequence: 0=GS(v86), 4=old_SS(xpriv)
              seq_step_q  <= from_v86_q ? 5'd0 : 5'd4;
              if (!hi[8]) begin desc_ret_q <= S_FAR_PUSH_SEQ; st_q <= S_DESC_ACC_WB; end
              else        st_q <= S_FAR_PUSH_SEQ;
            end
          end

          // ---- Unified Push Sequencer (CALL FAR / CALL GATE / INT / EXC!) ----
          // Steps: 0=GS+FS, 2=DS+ES (v86 only); 4=old SS+ESP (cross-priv only); 6=copy gate params (CALL GATE only);
          //        7=EFLAGS+CS (INT/EXC only); 8=CS+EIP (calls); 9=EIP (+error code); 10=error code; 11=commit
          S_FAR_PUSH_SEQ: begin
            stk_is32_q <= gate_is32_q;
            stk_ret_q  <= S_FAR_PUSH_SEQ;
            case (seq_step_q)
              5'd0: begin stk_val_q <= {16'd0, seg_q[SEG_GS].sel}; stk_val2_q <= {16'd0, seg_q[SEG_FS].sel}; stk2_q <= 1'b1; seq_step_q <= 5'd2; st_q <= S_PUSH_WAIT; end
              5'd2: begin stk_val_q <= {16'd0, seg_q[SEG_DS].sel}; stk_val2_q <= {16'd0, seg_q[SEG_ES].sel}; stk2_q <= 1'b1; seq_step_q <= 5'd4; st_q <= S_PUSH_WAIT; end
              5'd4: begin                  // SS, ESP
                stk_val_q  <= {16'd0, old_ss_sel_q};
                stk_val2_q <= cur_esp_q;
                stk2_q     <= 1'b1;
                seq_step_q <= (is_far_call_q && (gate_pcnt_q != 5'd0)) ? 5'd6 :
                              is_far_call_q ? 5'd8 : 5'd7;
                st_q       <= S_PUSH_WAIT;
              end
              5'd6: begin
                // Copy call-gate parameter (param_idx_q - 1) from old stack [old_SS : cur_esp_q + (idx-1)*sz]
                logic [31:0] poff, old_eff;
                poff    = gate_is32_q ? {25'd0, (param_idx_q - 5'd1), 2'b00}
                                      : {26'd0, (param_idx_q - 5'd1), 1'b0};
                old_eff = seg_q[SEG_SS].flags[7] ? (cur_esp_q + poff) : {16'd0, cur_esp_q[15:0] + poff[15:0]};
                if (!seg_chk_done_q) begin
                  seg_chk_done_q <= 1'b1;
                end else begin
                  seg_chk_done_q <= 1'b0;
                  if (seg_chk_fault_q) begin
                    vec_num_q <= {3'd0, EXC_SS}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_SS; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    m_wr_q <= 1'b0; m_addr_q <= seg_q[SEG_SS].base + old_eff;
                    m_size_q <= gate_is32_q ? 3'd4 : 3'd2;
                    mem_ret_q <= S_FAR_PARAM_RD;
                    st_q <= S_MEM_GO;
                  end
                end
              end
              5'd7: begin stk_val_q <= cur_eflags; stk_val2_q <= {16'd0, old_cs_sel_q}; stk2_q <= 1'b1; seq_step_q <= 5'd9; st_q <= S_PUSH_WAIT; end   // EFLAGS, CS
              5'd8: begin                  // CALL: CS, EIP
                stk_val_q  <= {16'd0, old_cs_sel_q};
                stk_val2_q <= save_eip_q;
                stk2_q     <= 1'b1;
                seq_step_q <= push_err_q ? 5'd10 : 5'd11;
                st_q       <= S_PUSH_WAIT;
              end
              5'd9: begin
                stk_val_q  <= save_eip_q;           // EIP, error code
                stk_val2_q <= {16'd0, vec_err_q};
                stk2_q     <= push_err_q;
                seq_step_q <= 5'd11;
                st_q       <= S_PUSH_WAIT;
              end
              5'd10: begin
                stk_val_q  <= {16'd0, vec_err_q};
                seq_step_q <= 5'd11;
                st_q       <= S_PUSH_WAIT;
              end
              default: begin // 11: Commit CS, SS, ESP, EFLAGS, CPL & jump!
                sc_cand = 1'b1;
                sd_q[SEG_CS]  <= 1'b1;
                if (cross_priv_q) begin
                  sw_we[SEG_SS] = 1'b1; sw_cand = 1'b1;
                  sd_q[SEG_SS]  <= 1'b1;
                  cpl_q         <= new_cpl_q;
                  if (from_v86_q) begin
                    // Nullify DS/ES/FS/GS on V86 -> Ring 0 transition!
                    sw_zero[SEG_DS] = 1'b1; sw_zero[SEG_ES] = 1'b1; sw_zero[SEG_FS] = 1'b1; sw_zero[SEG_GS] = 1'b1;
                    sd_q[SEG_ES] <= 1'b1; sd_q[SEG_DS] <= 1'b1; sd_q[SEG_FS] <= 1'b1; sd_q[SEG_GS] <= 1'b1;
                  end
                end
                if (in_fault_q || (!is_far_call_q && (op_q != SYS_FAR_JMP))) begin
                  // Interrupt / Exception EFLAGS updates: clear VM, TF, NT, RF (+ IF for Int Gate / RM!)
                  eflags_q[17] <= 1'b0; // VM
                  eflags_q[16] <= 1'b0; // RF
                  eflags_q[14] <= 1'b0; // NT
                  eflags_q[8]  <= 1'b0; // TF
                  if (gate_is_int_q) eflags_q[9] <= 1'b0; // IF
                end
                fin_eip_q   <= tgt_eip_q;
                fin_redir_q <= 1'b1;
            // UC, FTB & RAS are kept: uc_ctx selects the generation that belongs to the new CS/SS/mode
                if (in_fault_q || is_far_call_q || (op_q != SYS_FAR_JMP)) begin
                  cur_esp_q <= stk_sp_q;
                  st_q      <= S_WRITE_ESP;
                end else begin
                  st_q <= S_FINISH;
                end
              end
            endcase
          end

          S_FAR_PARAM_RD: begin
            stk_val_q <= m_rdata_q;
            if (param_idx_q <= 5'd1) begin
              param_idx_q <= 5'd0;
              seq_step_q  <= 5'd8;
            end else begin
              param_idx_q <= param_idx_q - 5'd1;
              seq_step_q  <= 5'd6;
            end
            stk_ret_q <= S_FAR_PUSH_SEQ;
            st_q      <= S_PUSH_WAIT;
          end

          // ==================================================================
          // RETF / RETF imm16 & IRET / IRETD
          // ==================================================================
          S_RETF_POP_SEQ: begin
            stk_ret_q <= S_RETF_POP_SEQ;
            case (seq_step_q)
              5'd0: begin // popped EIP
                tgt_eip_q  <= op32_q ? m_rdata_q : {16'd0, m_rdata_q[15:0]};
                seq_step_q <= 5'd1;
                st_q       <= S_POP_WAIT;
              end
              5'd1: begin // popped CS
                tgt_cs_sel_q <= m_rdata_q[15:0];
                if (is_iret_q) begin
                  seq_step_q <= 5'd2;
                  st_q       <= S_POP_WAIT;
                end else begin
                  // Apply RETF imm16 to current stack before privilege check
                  logic [31:0] sp_adj;
                  sp_adj   = stk_seg_q.flags[7] ? (stk_sp_q + {16'd0, imm16_q})
                                                : {stk_sp_q[31:16], stk_sp_q[15:0] + imm16_q};
                  stk_sp_q <= sp_adj;
                  if (!pe_w || vm_w) begin
                    sc_rm = 1'b1; sc_sel = m_rdata_q[15:0];
                    sd_q[SEG_CS]       <= 1'b1;
                    cur_esp_q          <= sp_adj;
                    fin_eip_q          <= tgt_eip_q;
                    fin_redir_q        <= 1'b1;
                    st_q               <= S_WRITE_ESP;
                  end else if (m_rdata_q[15:2] == 14'd0) begin
                    vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    d_sel_q <= m_rdata_q[15:0]; d_flt_vec_q <= EXC_GP; d_ext_bit_q <= 1'b0; d_is_idt_q <= 1'b0;
                    desc_ret_q <= S_RETF_CS_CHK; st_q <= S_DESC_LO;
                  end
                end
              end
              5'd2: begin // popped EFLAGS (IRET only)
                new_efl_q <= m_rdata_q;
                if (!pe_w || vm_w) begin
                  logic [31:0] ne;
                  ne = mask_eflags_update(cur_eflags, m_rdata_q, op32_q, pe_w, vm_w, cpl_q, iopl_w, 1'b1);
                  eflags_q           <= ne;
                  wb_flg_we          <= 1'b1;
                  wb_cf_we           <= 1'b1;
                  wb_flg_data        <= {ne[11], ne[7], ne[6], ne[4], ne[2], ne[0]};
                  wb_df_we           <= 1'b1;
                  wb_df_data         <= ne[10];
                  sc_rm = 1'b1; sc_sel = tgt_cs_sel_q;
                  sd_q[SEG_CS]       <= 1'b1;
                  cur_esp_q          <= stk_sp_q;
                  fin_eip_q          <= tgt_eip_q;
                  fin_redir_q        <= 1'b1;
                  st_q               <= S_WRITE_ESP;
                end else if (op32_q && m_rdata_q[17] && (cpl_q == 2'd0)) begin
                  // Return from Ring 0 Protected Mode -> Virtual-8086 Mode!
                  to_v86_q   <= 1'b1;
                  seq_step_q <= 5'd3; // pop v_esp, v_ss, v_es, v_ds, v_fs, v_gs!
                  stk2_q     <= 1'b1;
                  st_q       <= S_POP_WAIT;
                end else begin
                  to_v86_q <= 1'b0;
                  if (tgt_cs_sel_q[15:2] == 14'd0) begin
                    vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else begin
                    d_sel_q <= tgt_cs_sel_q; d_flt_vec_q <= EXC_GP; d_ext_bit_q <= 1'b0; d_is_idt_q <= 1'b0;
                    desc_ret_q <= S_RETF_CS_CHK; st_q <= S_DESC_LO;
                  end
                end
              end
              5'd3: begin // outer ESP (for outer-priv RETF/IRET or PM->V86 IRET)
                new_esp_q  <= m_rdata_q;
                seq_step_q <= 5'd4;
                if (m_got2_q) begin m_rdata_q <= m_rdata2_q; m_got2_q <= 1'b0; end
                else          st_q <= S_POP_WAIT;
              end
              5'd4: begin // outer SS
                new_ss_sel_q <= m_rdata_q[15:0];
                if (to_v86_q) begin
                  seq_step_q <= 5'd5; stk2_q <= 1'b1; st_q <= S_POP_WAIT; // pop ES
                end else if (m_rdata_q[15:2] == 14'd0) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  d_sel_q <= m_rdata_q[15:0]; d_flt_vec_q <= EXC_GP; d_ext_bit_q <= 1'b0; d_is_idt_q <= 1'b0;
                  desc_ret_q <= S_RETF_SS_CHK; st_q <= S_DESC_LO;
                end
              end
              5'd5: begin
                v86_es_q <= m_rdata_q[15:0]; seq_step_q <= 5'd6;
                if (m_got2_q) begin m_rdata_q <= m_rdata2_q; m_got2_q <= 1'b0; end
                else          st_q <= S_POP_WAIT;
              end
              5'd6: begin v86_ds_q <= m_rdata_q[15:0]; seq_step_q <= 5'd7; stk2_q <= 1'b1; st_q <= S_POP_WAIT; end
              5'd7: begin
                v86_fs_q <= m_rdata_q[15:0]; seq_step_q <= 5'd8;
                if (m_got2_q) begin m_rdata_q <= m_rdata2_q; m_got2_q <= 1'b0; end
                else          st_q <= S_POP_WAIT;
              end
              default: begin // 8: popped GS -> Enter V86 Mode (x86 SDM: #GP(0) if tempEIP > 0xFFFF!)
                if (tgt_eip_q[31:16] != 16'd0) begin
                  vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else begin
                  logic [31:0] ne;
                  ne = mask_eflags_update(cur_eflags, new_efl_q, 1'b1, 1'b1, 1'b0, 2'd0, iopl_w, 1'b1);
                  eflags_q      <= ne;
                  wb_flg_we     <= 1'b1;
                  wb_cf_we      <= 1'b1;
                  wb_flg_data   <= {ne[11], ne[7], ne[6], ne[4], ne[2], ne[0]};
                  wb_df_we      <= 1'b1;
                  wb_df_data    <= ne[10];
                  cpl_q         <= 2'd3;
                  sw_v86 = 1'b1;
                  sd_q          <= 6'h3F;
                  cur_esp_q     <= new_esp_q;
                  fin_eip_q     <= {16'd0, tgt_eip_q[15:0]};
                  fin_redir_q   <= 1'b1;
                  st_q          <= S_WRITE_ESP;
                end
              end
            endcase
          end

          S_RETF_CS_CHK: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl, rpl;
            logic        s_bit, p_bit, priv_ok;
            logic [15:0] err_s;
            seg_desc_t   cs_d;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            rpl   = d_sel_q[1:0];
            err_s = d_sel_q & 16'hFFFC;
            priv_ok = (rpl >= cpl_q) && (tp[2] ? (dpl <= rpl) : (dpl == rpl));
            if (!s_bit || !tp[3] || !priv_ok) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else if (!p_bit) begin
              vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_NP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else begin
              cs_d = unpack_desc(d_sel_q, d_lo_q, hi | 32'h0000_0100);
              if (tgt_eip_q > seg_byte_limit(cs_d)) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                st_q <= S_VEC_START;
              end else begin
                cand_cs_q <= cs_d;
                new_cpl_q <= rpl;
                if (rpl > cpl_q) begin
                  // Outer-privilege return -> pop outer ESP & SS!
                  seq_step_q <= 5'd3;
                  stk2_q     <= 1'b1;
                  stk_ret_q  <= S_RETF_POP_SEQ;
                  if (!hi[8]) begin desc_ret_q <= S_POP_WAIT; st_q <= S_DESC_ACC_WB; end
                  else        st_q <= S_POP_WAIT;
                end else begin
                  // Same-privilege return: defer architectural commit until optional Accessed WB completes!
                  cross_priv_q <= 1'b0;
                  if (!hi[8]) begin desc_ret_q <= S_RETF_FIN; st_q <= S_DESC_ACC_WB; end
                  else        st_q <= S_RETF_FIN;
                end
              end
            end
          end

          S_RETF_SS_CHK: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl, rpl;
            logic        s_bit, p_bit;
            logic [15:0] err_s;
            seg_desc_t   ss_d;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            rpl   = d_sel_q[1:0];
            err_s = d_sel_q & 16'hFFFC;
            if ((rpl != new_cpl_q) || !s_bit || tp[3] || !tp[1] || (dpl != new_cpl_q)) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else if (!p_bit) begin
              vec_num_q <= {3'd0, EXC_SS}; vec_err_q <= err_s; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_SS; last_ferr_q <= err_s;
              st_q <= S_VEC_START;
            end else begin
              ss_d         = unpack_desc(d_sel_q, d_lo_q, hi | 32'h0000_0100);
              cand_ss_q    <= ss_d;
              cross_priv_q <= 1'b1;
              if (!hi[8]) begin desc_ret_q <= S_RETF_FIN; st_q <= S_DESC_ACC_WB; end
              else        st_q <= S_RETF_FIN;
            end
          end

          S_RETF_FIN: begin
            sc_cand = 1'b1;
            sd_q[SEG_CS]  <= 1'b1;
            if (is_iret_q) begin
              logic [31:0] ne;
              ne = mask_eflags_update(cur_eflags, new_efl_q, op32_q, 1'b1, 1'b0, cpl_q, iopl_w, 1'b1);
              eflags_q    <= ne;
              wb_flg_we   <= 1'b1;
              wb_cf_we    <= 1'b1;
              wb_flg_data <= {ne[11], ne[7], ne[6], ne[4], ne[2], ne[0]};
              wb_df_we    <= 1'b1;
              wb_df_data  <= ne[10];
            end
            if (cross_priv_q) begin
              logic [31:0] outer_esp;
              sw_we[SEG_SS] = 1'b1; sw_cand = 1'b1;
              sd_q          <= 6'h3F;
              cpl_q         <= new_cpl_q;
              // Nullify ES/DS/FS/GS if non-conforming and DPL < new_cpl!
              for (int s = 0; s < 6; s++) begin
                if ((3'(s) != SEG_CS) && (3'(s) != SEG_SS)) begin
                  logic is_conf;
                  is_conf = seg_q[s].flags[15] && seg_q[s].flags[14];
                  if ((seg_q[s].sel[15:2] != 14'd0) && !is_conf && (seg_q[s].flags[10:9] < new_cpl_q))
                    sw_zero[s] = 1'b1;
                end
              end
              // 16-bit outer RETF/IRET to 16-bit SS (B=0) preserves ESP[31:16]!
              outer_esp = (!op32_q && !cand_ss_q.flags[7]) ? {cur_esp_q[31:16], new_esp_q[15:0]} : new_esp_q;
              cur_esp_q <= is_iret_q ? outer_esp :
                           cand_ss_q.flags[7] ? (outer_esp + {16'd0, imm16_q})
                                              : {outer_esp[31:16], outer_esp[15:0] + imm16_q};
            end else begin
              cur_esp_q <= stk_sp_q;
            end
            fin_eip_q   <= tgt_eip_q;
            fin_redir_q <= 1'b1;
            // UC, FTB & RAS are kept: uc_ctx selects the generation that belongs to the new CS/SS/mode
            st_q        <= S_WRITE_ESP;
          end

          // ==================================================================
          // Exception / Software INT / External Interrupt Vectoring Engine
          // ==================================================================
          S_VEC_START: begin
`ifdef TRACE_PM_EXC
            if (cr0_q[31] && (in_fault_q || (vec_num_q < 8'd32 && !is_sw_int_q))) begin
              if (vec_num_q != 8'd14 || (vec_err_q[0] && cpl_q == 2'd0)) begin
                $display("[EXC] vec=0x%02x err=0x%04x flt=%0d fcnt=%0d cpl=%0d vm=%0d CS=%04x(base=%08x D=%0d) EIP=%08x CR2=%08x EAX=%08x EBX=%08x ECX=%08x EDX=%08x ESP=%08x",
                         vec_num_q, vec_err_q, in_fault_q, fault_cnt_q, cpl_q, vm_w,
                         seg_q[SEG_CS].sel, seg_q[SEG_CS].base, seg_q[SEG_CS].flags[7],
                         save_eip_q, cr2_q, arch_gpr[0], arch_gpr[3], arch_gpr[1], arch_gpr[2], cur_esp_q);
              end
            end
`endif
            is_far_call_q <= 1'b0;
            m_pair_q      <= 1'b0;
            m_got2_q      <= 1'b0;
            stk2_q        <= 1'b0;
            old_cs_sel_q  <= seg_q[SEG_CS].sel;
            old_ss_sel_q  <= seg_q[SEG_SS].sel;
            if (in_fault_q) begin
              // Any hardware exception delivery is NOT a software INT — MUST clear is_sw_int_q
              // so CPL=3 IDT[vec] DPL=0 handlers (#GP/#PF/#SS/#TS) are never falsely rejected into #DF!
              is_sw_int_q <= 1'b0;
              save_eip_q  <= pc_q; // C13: single centralized fault EIP capture!
              if (fault_cnt_q == 2'd2) begin
                // Triple fault -> halt cleanly!
                fin_halt_q <= 1'b1;
                st_q       <= S_FINISH;
              end else if (fault_cnt_q == 2'd1) begin
                // Double fault (#DF, vector 8, err=0)
                fault_cnt_q <= 2'd2;
                vec_num_q   <= 8'd8;
                vec_err_q   <= 16'd0;
                push_err_q  <= 1'b1;
                d_is_idt_q  <= 1'b1;
                d_flt_vec_q <= EXC_DF;
                d_ext_bit_q <= 1'b1;
                desc_ret_q  <= S_VEC_IDT_CHK;
                st_q        <= pe_w ? S_DESC_LO : S_VEC_RM_LO;
              end else begin
                fault_cnt_q <= 2'd1;
                if (!pe_w) begin
                  logic [31:0] ivt_off;
                  ivt_off = {22'd0, vec_num_q, 2'b00};
                  if ((ivt_off + 32'd3) > {16'd0, idtr_lim_q}) begin
                    fin_halt_q <= 1'b1; st_q <= S_FINISH;
                  end else begin
                    m_wr_q <= 1'b0; m_addr_q <= idtr_base_q + ivt_off; m_size_q <= 3'd4;
                    mem_ret_q <= S_VEC_RM_LO; st_q <= S_MEM_GO;
                  end
                end else begin
                  d_is_idt_q  <= 1'b1;
                  d_flt_vec_q <= EXC_GP;
                  d_ext_bit_q <= 1'b1;
                  desc_ret_q  <= S_VEC_IDT_CHK;
                  st_q        <= S_DESC_LO;
                end
              end
            end else if (!pe_w) begin
              // Real Mode 4-byte IVT lookup at idtr_base + vec*4
              logic [31:0] ivt_off;
              ivt_off = {22'd0, vec_num_q, 2'b00};
              if ((ivt_off + 32'd3) > {16'd0, idtr_lim_q}) begin
                fin_halt_q <= 1'b1; st_q <= S_FINISH;
              end else begin
                m_wr_q <= 1'b0; m_addr_q <= idtr_base_q + ivt_off; m_size_q <= 3'd4;
                mem_ret_q <= S_VEC_RM_LO; st_q <= S_MEM_GO;
              end
            end else begin
              // Protected Mode / V86 Mode 8-byte IDT Gate lookup!
              d_is_idt_q  <= 1'b1;
              d_flt_vec_q <= EXC_GP;
              d_ext_bit_q <= vec_ext_q || !is_sw_int_q;
              desc_ret_q  <= S_VEC_IDT_CHK;
              st_q        <= S_DESC_LO;
            end
          end

          S_VEC_RM_LO: begin
            // Real Mode IVT: lo16 = IP, hi16 = CS
            tgt_eip_q     <= {16'd0, m_rdata_q[15:0]};
            cand_cs_q     <= mk_rm_seg(m_rdata_q[31:16], 1'b1, 1'b0);
            gate_is32_q   <= 1'b0;
            gate_is_int_q <= 1'b1; // Real Mode clears IF & TF!
            cross_priv_q  <= 1'b0;
            from_v86_q    <= 1'b0;
            push_err_q    <= 1'b0;
            stk_seg_q     <= seg_q[SEG_SS];
            stk_sp_q      <= cur_esp_q;
            seq_step_q    <= 5'd7; // push FLAGS, CS, IP
            st_q          <= S_FAR_PUSH_SEQ;
          end

          S_VEC_IDT_CHK: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl;
            logic        s_bit, p_bit;
            logic [15:0] ec;
            hi    = m_rdata_q;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            ec    = {5'd0, vec_num_q, 3'b010} | {15'd0, (vec_ext_q || !is_sw_int_q)};
            if (s_bit || !(tp inside {4'd6, 4'd7, 4'd14, 4'd15})) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= ec; push_err_q <= 1'b1;
              is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= ec;
              st_q <= S_VEC_START;
            end else if (is_sw_int_q && (cpl_q > dpl)) begin
              // Software INT/INT3/INTO DPL violation -> #GP(vec*8 + 2)
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= {5'd0, vec_num_q, 3'b010}; push_err_q <= 1'b1;
              is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= {5'd0, vec_num_q, 3'b010};
              st_q <= S_VEC_START;
            end else if (!p_bit) begin
              vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= ec; push_err_q <= 1'b1;
              is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_NP; last_ferr_q <= ec;
              st_q <= S_VEC_START;
            end else begin
              gate_is32_q   <= tp[3];       // 14,15 = 32-bit; 6,7 = 16-bit
              gate_is_int_q <= !tp[0];      // 6,14 = Int Gate (clear IF); 7,15 = Trap Gate
              tgt_cs_sel_q  <= d_lo_q[31:16];
              tgt_eip_q     <= tp[3] ? {hi[31:16], d_lo_q[15:0]} : {16'd0, d_lo_q[15:0]};
              if (d_lo_q[31:18] == 14'd0) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= {15'd0, (vec_ext_q || !is_sw_int_q)}; push_err_q <= 1'b1;
                is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= {15'd0, (vec_ext_q || !is_sw_int_q)};
                st_q <= S_VEC_START;
              end else begin
                d_is_idt_q  <= 1'b0;
                d_sel_q     <= d_lo_q[31:16];
                d_flt_vec_q <= EXC_GP;
                d_ext_bit_q <= vec_ext_q || !is_sw_int_q;
                desc_ret_q  <= S_VEC_CS_CHK;
                st_q        <= S_DESC_LO;
              end
            end
          end

          S_VEC_CS_CHK: begin
            logic [31:0] hi;
            logic [3:0]  tp;
            logic [1:0]  dpl, target_cpl;
            logic        s_bit, p_bit, do_xpriv;
            logic [15:0] ec;
            seg_desc_t   cs_d;
            hi    = m_rdata_q;
            d_hi_q <= hi;
            tp    = hi[11:8];
            s_bit = hi[12];
            dpl   = hi[14:13];
            p_bit = hi[15];
            ec    = (d_sel_q & 16'hFFFC) | {15'd0, d_ext_bit_q};
            if (!s_bit || !tp[3] || (dpl > cpl_q) || (vm_w && ((dpl != 2'd0) || tp[2]))) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= ec; push_err_q <= 1'b1;
              is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= ec;
              st_q <= S_VEC_START;
            end else if (!p_bit) begin
              vec_num_q <= {3'd0, EXC_NP}; vec_err_q <= ec; push_err_q <= 1'b1;
              is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_NP; last_ferr_q <= ec;
              st_q <= S_VEC_START;
            end else begin
              do_xpriv   = !tp[2] && (dpl < cpl_q);
              target_cpl = do_xpriv ? dpl : cpl_q;
              cs_d       = unpack_desc({d_sel_q[15:2], target_cpl}, d_lo_q, hi | 32'h0000_0100);
              if (tgt_eip_q > seg_byte_limit(cs_d)) begin
                vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
                st_q <= S_VEC_START;
              end else begin
                cand_cs_q    <= cs_d;
                new_cpl_q    <= target_cpl;
                cross_priv_q <= do_xpriv;
                from_v86_q   <= vm_w;
                gate_pcnt_q  <= 5'd0;
                if (do_xpriv) begin
                  logic [31:0] esp_off, ss_off;
                  esp_off = tr_q.flags[15] ? (32'd4 + {27'd0, target_cpl, 3'b000})
                                           : (32'd2 + {28'd0, target_cpl, 2'b00});
                  ss_off  = tr_q.flags[15] ? (esp_off + 32'd4) : (esp_off + 32'd2);
                  if (!tr_q.flags[8] || ((ss_off + 32'd1) > seg_byte_limit(tr_q))) begin
                    vec_num_q <= {3'd0, EXC_TS}; vec_err_q <= tr_q.sel & 16'hFFFC; push_err_q <= 1'b1;
                    is_sw_int_q <= 1'b0; in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= EXC_TS; last_ferr_q <= tr_q.sel & 16'hFFFC;
                    st_q <= S_VEC_START;
                  end else begin
                    tss_esp_addr_q <= tr_q.base + esp_off;
                    if (!hi[8]) begin desc_ret_q <= S_FAR_TSS_GO; st_q <= S_DESC_ACC_WB; end
                    else        st_q <= S_FAR_TSS_GO;
                  end
                end else begin
                  stk_seg_q  <= seg_q[SEG_SS];
                  stk_sp_q   <= cur_esp_q;
                  seq_step_q <= 5'd7; // push EFLAGS, CS, EIP, [err]
                  if (!hi[8]) begin desc_ret_q <= S_FAR_PUSH_SEQ; st_q <= S_DESC_ACC_WB; end
                  else        st_q <= S_FAR_PUSH_SEQ;
                end
              end
            end
          end

          // ==================================================================
          // Port I/O & TSS IOPB Enforcement
          // ==================================================================
          S_IO_IOPB_BASE: begin
            logic [31:0] byte_off;
            logic [15:0] port_w;
            port_w      = (imm_q[15]) ? imm16_q : v2_q[15:0];
            iopb_base_q <= m_rdata_q[15:0];
            byte_off    = {16'd0, m_rdata_q[15:0]} + {19'd0, port_w[15:3]};
            if ((byte_off + 32'd1) > seg_byte_limit(tr_q)) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
              st_q <= S_VEC_START;
            end else begin
              m_wr_q <= 1'b0; m_addr_q <= tr_q.base + byte_off; m_size_q <= 3'd2;
              m_supv_q <= 1'b1; mem_ret_q <= S_IO_IOPB_RD; st_q <= S_MEM_GO;
            end
          end

          S_IO_IOPB_RD: begin
            logic [15:0] port_w, bits_sh, mask_p;
            port_w  = (imm_q[15]) ? imm16_q : v2_q[15:0];
            bits_sh = m_rdata_q[15:0] >> port_w[2:0];
            mask_p  = (w_q == W8) ? 16'h0001 : (w_q == W16) ? 16'h0003 : 16'h000F;
            if ((bits_sh & mask_p) != 16'd0) begin
              vec_num_q <= {3'd0, EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
              in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
              last_fvec_q <= EXC_GP; last_ferr_q <= 16'd0;
              st_q <= S_VEC_START;
            end else if (op_q == SYS_IO_CHK) begin
              st_q <= S_FINISH;
            end else begin
              seq_step_q <= 5'd0;
              st_q <= (op_q == SYS_REP_IO) ? S_RIO_ADR : S_IO_EXEC;
            end
          end

          S_IO_EXEC: begin
            io_port  <= (imm_q[15]) ? imm16_q : v2_q[15:0];
            io_width <= w_q;
            io_wdata <= v1_q;
            if (seq_step_q == 5'd0) begin
              io_rd      <= (op_q == SYS_IN_OP);
              io_wr      <= (op_q == SYS_OUT_OP);
              seq_step_q <= 5'd1;
            end else if (io_ack) begin
              io_rd <= 1'b0;
              io_wr <= 1'b0;
              if (op_q == SYS_IN_OP) begin
                io_in_data_out <= io_rdata;
                if (!is_mem_q) begin
                  wb_gpr_we   <= 1'b1;
                  wb_gpr_idx  <= 3'd0;
                  wb_gpr_data <= (w_q == W8)  ? {arch_gpr[0][31:8],  io_rdata[7:0]} :
                                 (w_q == W16) ? {arch_gpr[0][31:16], io_rdata[15:0]} : io_rdata;
                end
              end
              st_q <= S_FINISH;
            end else begin
              io_rd <= (op_q == SYS_IN_OP);
              io_wr <= (op_q == SYS_OUT_OP);
            end
          end

          // ==================================================================
          // REP INS / REP OUTS: a block of elements (see rio_*)
          // ==================================================================
          S_RIO_ADR: begin
            m_addr_q <= seg_q[mseg_q].base + (ma16_q ? {16'd0, v1_q[15:0]} : v1_q);
            m_wr_q   <= rio_in;
            st_q     <= S_RIO_LEN;
          end

          S_RIO_LEN: begin
            logic [31:0] cx;
            logic [12:0] cm;                 // rCX - 1 (rCX is not 0: the micro-op before this one)
            logic [11:0] pm;                 // elements up to the end of the page - 1
            cx = ma16_q ? {16'd0, arch_gpr[1][15:0]} : arch_gpr[1];
            cm = cx[12:0] - 13'd1;
            pm = (w_q == W8) ? ~m_addr_q[11:0] : (w_q == W16) ? {1'b0, ~m_addr_q[11:1]} : {2'b00, ~m_addr_q[11:2]};
            rio_nm1_q  <= ((cx[31:13] == 19'd0) && (cm <= {1'b0, pm})) ? cm[11:0] : pm;
            rio_off_q  <= m_addr_q[11:0];
            rio_cnt_q  <= 13'd0;
            rio_be_q   <= 8'd0;
            rio_full_q <= 1'b0;
            rio_dv_q   <= 1'b0;
            rio_end_q  <= 1'b0;
            st_q       <= S_RIO_CHK;
`ifdef SIMULATION
            if (cx == 32'd0) $fatal(1, "sys_unit: REP INS / OUTS without a count");
`endif
          end

          S_RIO_CHK: st_q <= S_RIO_TR;

          S_RIO_TR: begin
            if (seg_chk_fault_q || rio_wrap_q || ((w_q == W32) && (m_addr_q[1:0] != 2'd0)) || ((w_q == W16) && m_addr_q[0])) begin
              fin_redir_q <= 1'b1;
              fin_1x_q    <= 1'b1;
              st_q        <= S_FINISH;
            end else begin
              mmu_sys_req   <= 1'b1;
              mmu_sys_vaddr <= m_addr_q;
              mmu_sys_wr    <= m_wr_q;
              mmu_sys_user  <= (cpl_q == 2'd3);
              st_q          <= S_RIO_TRW;
            end
          end

          S_RIO_TRW: begin
            if (mmu_sys_fault) begin
              mmu_sys_req <= 1'b0;
              fin_redir_q <= 1'b1;
              fin_1x_q    <= 1'b1;
              st_q        <= S_FINISH;
            end else if (mmu_sys_ack) begin
              mmu_sys_req  <= 1'b0;
              m_lo_paddr_q <= mmu_sys_paddr;
              st_q         <= S_RIO_GO;
            end
          end

          S_RIO_GO: begin
            io_port  <= v2_q[15:0];
            io_width <= w_q;
            if (({m_lo_paddr_q[31:21], m_lo_paddr_q[20] && !a20m, m_lo_paddr_q[19:17]} == 15'h0005) || (m_lo_paddr_q[31:30] == 2'b11)) begin      // devices in the address space
              fin_redir_q <= 1'b1;
              fin_1x_q    <= 1'b1;
              st_q        <= S_FINISH;
            end else begin
              st_q        <= S_RIO_RUN;
            end
          end

          S_RIO_RUN: begin
            io_rd      <= rio_rdn;
            io_wr      <= (io_wr && !io_ack) || rio_ld;
            if (rio_ld) io_wdata <= rio_el;
            for (int b = 0; b < 8; b++) if (rio_x && rio_lane[b]) rio_d_q[8*b +: 8] <= rio_rep[8*(b % 4) +: 8];
            rio_be_q   <= (rio_mv ? 8'd0 : rio_be_q) | (rio_x ? rio_lane : 8'd0);
            if (rio_x) rio_ca_q <= rio_off_q[11:3];
            if (rio_x || rio_ld) begin
              rio_off_q <= rio_onx;
              rio_cnt_q <= rio_cnt_q + 13'd1;
            end
            rio_full_q <= rio_fn;
            rio_dv_q   <= rio_dvn;
            rio_end_q  <= rio_en;
            mem_req      <= (mem_req && !mem_ack) || rio_mv || rio_rq;
            mem_wdata_hi <= mem_wdata_hi;
            mem_be_hi    <= mem_be_hi;
            if (rio_mv || rio_rq) begin
              mem_wr       <= rio_in;
              mem_addr     <= {m_lo_paddr_q[31:12], rio_in ? rio_ca_q : rio_ld ? rio_onx[11:3] : rio_off_q[11:3], 3'b000};
              mem_wdata    <= rio_d_q[31:0];
              mem_wdata_hi <= rio_d_q[63:32];
              mem_be       <= rio_be_q[3:0];
              mem_be_hi    <= rio_be_q[7:4];
            end
            if (rio_end_q && !io_rd && !io_wr && !rio_full_q && !mem_req) begin
              io_in_data_out <= {19'd0, rio_cnt_q};
              st_q           <= S_FINISH;
            end
`ifdef SIMULATION
            if (rio_x && rio_full_q && !rio_mv) $fatal(1, "sys_unit: REP INS: no room for an element");
            if (mem_req && mem_ack) rio_chk_q <= {mem_rdata_hi, mem_rdata};
            if (rio_ld && rio_dv_q && (rio_chk_q != {mem_rdata_hi, mem_rdata})) $fatal(1, "sys_unit: REP OUTS: somebody else has used the bridge to the L1D");
`endif
          end

          // ==================================================================
          // Wakeable HLT (in sys_mode)
          // ==================================================================
          S_HLT_WAIT: begin
            if (nmi_latched_q || (ext_intr && if_w)) begin
              hlt_sleep_q <= 1'b0;
              vec_err_q   <= 16'd0;
              push_err_q  <= 1'b0;
              vec_ext_q   <= 1'b1;
              save_eip_q  <= next_pc_q;
              if (nmi_latched_q) begin
                nmi_latched_q <= 1'b0;
                vec_num_q     <= 8'd2;
                st_q          <= S_VEC_START;
              end else begin
                ext_inta <= 1'b1;
                st_q     <= S_INTA;
              end
            end else if (eflags_q[8]) begin                                  // single step: HLT is over at once
              hlt_sleep_q <= 1'b0;
              st_q        <= S_FINISH;
            end
          end

          // ==================================================================
          // S_INTA: Capture ext_intr_vec on the exact posedge u_pic sees ext_inta==1
          // ==================================================================
          S_INTA: begin
            vec_num_q <= ext_intr_vec;
            st_q      <= S_VEC_START;
          end

          // ==================================================================
          // FSTENV / FLDENV / FSAVE / FRSTOR (Environment words 0..6 + ST(0..7))
          // ==================================================================
          S_FENV_SEQ: begin
            logic [31:0] ea, step_sz, off_b, total_sz, end_ea;
            logic        is_st, is_save;
            ea       = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
            step_sz  = op32_q ? 32'd4 : 32'd2;
            off_b    = {27'd0, seq_step_q} << (op32_q ? 2 : 1);
            is_st    = (op_q == SYS_FSTENV) || (op_q == SYS_FSAVE);
            is_save  = (op_q == SYS_FSAVE)  || (op_q == SYS_FRSTOR);
            total_sz = is_save ? (op32_q ? 32'd108 : 32'd94) : (op32_q ? 32'd28 : 32'd14);
            end_ea   = ea + total_sz - 32'd1;
            if (seq_step_q == 5'd0) begin
              // Check segment limits over [ea .. ea + total_sz - 1] (incl. 32-bit wraparound) via shared checker
              if (!seg_chk_done_q) begin
                seg_chk_done_q <= 1'b1;
              end else begin
                seg_chk_done_q <= 1'b0;
                if (seg_chk_fault_q) begin
                  vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                  in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                  last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                  st_q <= S_VEC_START;
                end else if (is_st) begin
                  m_wr_q <= 1'b1; m_addr_q <= seg_q[mseg_q].base + ea; m_size_q <= step_sz[2:0];
                  m_wdata_q <= {16'hFFFF, arch_fpcw};
                  freg_idx_q <= 3'd0; bcnt_q <= 7'd0;
                  seq_step_q <= 5'd1; mem_ret_q <= S_FTAG; st_q <= S_MEM_GO;
                end else begin
                  m_wr_q <= 1'b0; m_addr_q <= seg_q[mseg_q].base + ea; m_size_q <= step_sz[2:0];
                  seq_step_q <= 5'd1; mem_ret_q <= S_FENV_SEQ; st_q <= S_MEM_GO;
                end
              end
            end else if (is_st) begin
              if (seq_step_q < 5'd7) begin
                logic [15:0] sw16;
                sw16      = {1'b0, arch_fpcc[3], arch_fp_top, arch_fpcc[2:0], 8'h00};
                m_wr_q    <= 1'b1;
                m_addr_q  <= seg_q[mseg_q].base + ea + off_b;
                m_size_q  <= step_sz[2:0];
                m_wdata_q <= (seq_step_q == 5'd1) ? {16'hFFFF, sw16} :
                             (seq_step_q == 5'd2) ? {16'hFFFF, ftagw_q} : 32'd0;
                seq_step_q <= seq_step_q + 5'd1;
                mem_ret_q  <= S_FENV_SEQ;
                st_q       <= S_MEM_GO;
              end else if (op_q == SYS_FSAVE) begin
                freg_idx_q   <= 3'd0;
                freg_chunk_q <= 2'd0;
                freg_done_q  <= 1'b0;
                st_q         <= S_FREG_SEQ;
              end else begin
                st_q <= S_FINISH;
              end
            end else begin
              // FLDENV / FRSTOR: atomic across 4 KiB page boundary!
              // Step 1 reads FPCW (saves in d_lo_q without mutating x87); if end_ea lies on
              // the next 4 KiB page, Step 3 probes Page 1 BEFORE committing FPCW/FPSW/ST(0..7)!
              logic [31:0] start_lin, end_lin;
              start_lin = seg_q[mseg_q].base + ea;
              end_lin   = seg_q[mseg_q].base + end_ea;
              if (seq_step_q == 5'd1) begin
                d_lo_q[15:0] <= m_rdata_q[15:0];
                if (start_lin[31:12] != end_lin[31:12]) begin
                  // Probe first byte of Page 1 before modifying any x87 state
                  m_wr_q     <= 1'b0;
                  m_addr_q   <= {end_lin[31:12], 12'h000};
                  m_size_q   <= 3'd1;
                  seq_step_q <= 5'd3;
                  mem_ret_q  <= S_FENV_SEQ;
                  st_q       <= S_MEM_GO;
                end else begin
                  wb_fpcw_we   <= 1'b1;
                  wb_fpcw_data <= m_rdata_q[15:0];
                  m_wr_q       <= 1'b0;
                  m_addr_q     <= start_lin + step_sz;
                  m_size_q     <= step_sz[2:0];
                  seq_step_q   <= 5'd2;
                  mem_ret_q    <= S_FENV_SEQ;
                  st_q         <= S_MEM_GO;
                end
              end else if (seq_step_q == 5'd3) begin
                // Both Page 0 and Page 1 verified present/readable -> safe to commit FPCW & continue!
                wb_fpcw_we   <= 1'b1;
                wb_fpcw_data <= d_lo_q[15:0];
                m_wr_q       <= 1'b0;
                m_addr_q     <= start_lin + step_sz;
                m_size_q     <= step_sz[2:0];
                seq_step_q   <= 5'd2;
                mem_ret_q    <= S_FENV_SEQ;
                st_q         <= S_MEM_GO;
              end else if (seq_step_q == 5'd2) begin
                wb_fp_st_we  <= 1'b1;
                wb_fp_top    <= m_rdata_q[13:11];
                wb_fp_cc     <= {m_rdata_q[14], m_rdata_q[10:8]};
                fenv_top_q   <= m_rdata_q[13:11];
                m_wr_q       <= 1'b0;                          // the tag word
                m_addr_q     <= start_lin + (step_sz << 1);
                m_size_q     <= step_sz[2:0];
                seq_step_q   <= 5'd4;
                mem_ret_q    <= S_FENV_SEQ;
                st_q         <= S_MEM_GO;
              end else begin
                wb_fp_tag_we <= 1'b1;
                for (int i = 0; i < 8; i++) wb_fp_tag[i] <= !(m_rdata_q[2*i] && m_rdata_q[2*i+1]);
                if (op_q == SYS_FRSTOR) begin
                  freg_idx_q   <= 3'd0;
                  freg_chunk_q <= 2'd0;
                  m_wr_q       <= 1'b0;
                  m_addr_q     <= start_lin + (op32_q ? 32'd28 : 32'd14);
                  m_size_q     <= 3'd4;
                  mem_ret_q    <= S_FREG_SEQ;
                  st_q         <= S_MEM_GO;
                end else begin
                  st_q <= S_FINISH;
                end
              end
            end
          end

          S_FTAG: begin // fpr_q: the register of a clock ago
            logic [2:0] ph;
            ph = arch_fp_top + freg_idx_q - 3'd1;
            if (bcnt_q != 7'd0)
              ftagw_q[{ph, 1'b0} +: 2] <= !arch_fp_tag[ph]                                             ? 2'b11 :
                                          (fpr_q[78:0] == 79'd0)                                       ? 2'b01 :
                                          ((fpr_q[78:64] == 15'd0) || (&fpr_q[78:64]) || !fpr_q[63]) ? 2'b10 : 2'b00;
            freg_idx_q <= freg_idx_q + 3'd1;
            bcnt_q     <= bcnt_q + 7'd1;
            if (bcnt_q == 7'd8) begin
              freg_idx_q <= 3'd0;
              st_q       <= S_FENV_SEQ;
            end
          end

          S_FREG_SEQ: begin
            logic [31:0] ea, reg_base, chunk_off;
            ea        = ma16_q ? {16'd0, v1_q[15:0]} : v1_q;
            reg_base  = (op32_q ? 32'd28 : 32'd14) + ({26'd0, freg_idx_q, 3'b000} + {28'd0, freg_idx_q, 1'b0});
            chunk_off = (freg_chunk_q == 2'd0) ? 32'd0 : (freg_chunk_q == 2'd1) ? 32'd4 : 32'd8;
            if (op_q == SYS_FSAVE) begin
              if (freg_done_q) begin
                // FSAVE performs implicit FNINIT after writing all 8x80-bit registers
                wb_fpcw_we   <= 1'b1;
                wb_fpcw_data <= 16'h037F;
                wb_fp_st_we  <= 1'b1;
                wb_fp_tag_we <= 1'b1;
                wb_fp_tag    <= 8'd0;
                wb_fp_top    <= 3'd0;
                wb_fp_cc     <= 4'd0;
                st_q         <= S_FINISH;
              end else begin
                m_wr_q   <= 1'b1;
                m_addr_q <= seg_q[mseg_q].base + ea + reg_base + chunk_off;
                if (freg_chunk_q == 2'd0) begin
                  m_size_q     <= 3'd4;
                  m_wdata_q    <= fpr_q[31:0];
                  freg_chunk_q <= 2'd1;
                end else if (freg_chunk_q == 2'd1) begin
                  m_size_q     <= 3'd4;
                  m_wdata_q    <= fpr_q[63:32];
                  freg_chunk_q <= 2'd2;
                end else begin
                  m_size_q     <= 3'd2;
                  m_wdata_q    <= {16'd0, fpr_q[79:64]};
                  freg_chunk_q <= 2'd0;
                  if (freg_idx_q == 3'd7) freg_done_q <= 1'b1;
                  else                    freg_idx_q  <= freg_idx_q + 3'd1;
                end
                mem_ret_q <= S_FREG_SEQ;
                st_q      <= S_MEM_GO;
              end
            end else begin
              // SYS_FRSTOR: received chunk of ST(freg_idx_q) in m_rdata_q
              if (freg_chunk_q == 2'd0) begin
                freg_buf_q[31:0] <= m_rdata_q;
                freg_chunk_q     <= 2'd1;
                m_wr_q           <= 1'b0;
                m_addr_q         <= seg_q[mseg_q].base + ea + reg_base + 32'd4;
                m_size_q         <= 3'd4;
                mem_ret_q        <= S_FREG_SEQ;
                st_q             <= S_MEM_GO;
              end else if (freg_chunk_q == 2'd1) begin
                freg_buf_q[63:32] <= m_rdata_q;
                freg_chunk_q      <= 2'd2;
                m_wr_q            <= 1'b0;
                m_addr_q          <= seg_q[mseg_q].base + ea + reg_base + 32'd8;
                m_size_q          <= 3'd2;
                mem_ret_q         <= S_FREG_SEQ;
                st_q              <= S_MEM_GO;
              end else begin
                wb_fp_we   <= 1'b1;
                wb_fp_idx  <= fenv_top_q + freg_idx_q;
                wb_fp_data <= {m_rdata_q[15:0], freg_buf_q};
                if (freg_idx_q == 3'd7) begin
                  st_q <= S_FINISH;
                end else begin
                  freg_idx_q   <= freg_idx_q + 3'd1;
                  freg_chunk_q <= 2'd0;
                  m_wr_q       <= 1'b0;
                  m_addr_q     <= seg_q[mseg_q].base + ea + reg_base + 32'd10;
                  m_size_q     <= 3'd4;
                  mem_ret_q    <= S_FREG_SEQ;
                  st_q         <= S_MEM_GO;
                end
              end
            end
          end

          // ==================================================================
          // FBLD / FBSTP m80bcd: bytes 0..8 = 18 BCD digits, bit 79 = sign
          // ==================================================================
          S_FBCD: begin
            logic [31:0] ba;
            ba = seg_q[mseg_q].base + (ma16_q ? {16'd0, v1_q[15:0]} : v1_q);
            case (seq_step_q)
              5'd0: begin // segment check, then take ST(0) (FBSTP) or read the first dword (FBLD)
                if (!seg_chk_done_q) begin
                  seg_chk_done_q <= 1'b1;
                end else begin
                  seg_chk_done_q <= 1'b0;
                  if (seg_chk_fault_q) begin
                    vec_num_q <= {3'd0, (mseg_q == SEG_SS) ? EXC_SS : EXC_GP}; vec_err_q <= 16'd0; push_err_q <= 1'b1;
                    in_fault_q <= 1'b1; last_faulted_q <= 1'b1;
                    last_fvec_q <= (mseg_q == SEG_SS) ? EXC_SS : EXC_GP; last_ferr_q <= 16'd0;
                    st_q <= S_VEC_START;
                  end else if (op_q == SYS_FBSTP) begin
                    // Integer part = significand >> (16446 - exponent); at least 2^60 is more than 18 digits
                    bsgn_q <= fpr_q[79];
                    binv_q <= (fpr_q[78:64] >= 15'd16443);
                    bgrd_q <= 1'b0;
                    if (fpr_q[78:64] < 15'd16381) begin   // less than 1/4
                      freg_buf_q <= 64'd0;
                      bstk_q     <= |fpr_q[63:0];
                      bcnt_q     <= 7'd0;
                    end else begin
                      freg_buf_q <= fpr_q[63:0];
                      bstk_q     <= 1'b0;
                      bcnt_q     <= 7'(15'd16446 - fpr_q[78:64]);
                    end
                    seq_step_q <= 5'd1;
                  end else begin
                    m_wr_q <= 1'b0; m_addr_q <= ba; m_size_q <= 3'd4;
                    seq_step_q <= 5'd8; mem_ret_q <= S_FBCD; st_q <= S_MEM_GO;
                  end
                end
              end
              5'd1: begin // FBSTP: shift the fraction out, then round
                if (binv_q) begin
                  seq_step_q <= 5'd3;
                end else if (bcnt_q != 7'd0) begin
                  freg_buf_q <= {1'b0, freg_buf_q[63:1]};
                  bgrd_q     <= freg_buf_q[0];
                  bstk_q     <= bstk_q | bgrd_q;
                  bcnt_q     <= bcnt_q - 7'd1;
                end else begin
                  freg_buf_q <= {3'd0, bint_rnd};
                  binv_q     <= bint_rnd[60];
                  bcd_q      <= 72'd0;
                  bcnt_q     <= 7'd60;
                  seq_step_q <= 5'd2;
                end
              end
              5'd2: begin // FBSTP: 60 bits to BCD, most significant bit first
                if (bcnt_q != 7'd0) begin
                  bcd_q      <= {bcd_l[70:0], freg_buf_q[59]};
                  binv_q     <= binv_q | bcd_l[71];
                  freg_buf_q <= {freg_buf_q[62:0], 1'b0};
                  bcnt_q     <= bcnt_q - 7'd1;
                end else begin
                  seq_step_q <= 5'd3;
                end
              end
              5'd3, 5'd4, 5'd5: begin // FBSTP: write; "packed BCD indefinite" (FFFF C000 0000 0000 0000) when it does not fit
                m_wr_q     <= 1'b1;
                m_addr_q   <= ba + ((seq_step_q == 5'd3) ? 32'd0 : (seq_step_q == 5'd4) ? 32'd4 : 32'd8);
                m_size_q   <= (seq_step_q == 5'd5) ? 3'd2 : 3'd4;
                m_wdata_q  <= (seq_step_q == 5'd3) ? (binv_q ? 32'd0 : bcd_q[31:0]) :
                              (seq_step_q == 5'd4) ? (binv_q ? 32'hC000_0000 : bcd_q[63:32]) :
                                                     {16'd0, binv_q ? 16'hFFFF : {bsgn_q, 7'd0, bcd_q[71:64]}};
                seq_step_q <= seq_step_q + 5'd1;
                mem_ret_q  <= S_FBCD;
                st_q       <= S_MEM_GO;
              end
              5'd6: begin // FBSTP: pop
                wb_fp_st_we <= 1'b1;
                wb_fp_tag_we <= 1'b1;
                wb_fp_tag   <= arch_fp_tag & ~(8'd1 << arch_fp_top);
                wb_fp_top   <= arch_fp_top + 3'd1;
                wb_fp_cc    <= arch_fpcc;
                st_q        <= S_FINISH;
              end
              5'd8, 5'd9: begin // FBLD: next dword / the last word
                if (seq_step_q == 5'd8) bcd_q[31:0]  <= m_rdata_q;
                else                    bcd_q[63:32] <= m_rdata_q;
                m_wr_q     <= 1'b0;
                m_addr_q   <= ba + ((seq_step_q == 5'd8) ? 32'd4 : 32'd8);
                m_size_q   <= (seq_step_q == 5'd8) ? 3'd4 : 3'd2;
                seq_step_q <= seq_step_q + 5'd1;
                mem_ret_q  <= S_FBCD;
                st_q       <= S_MEM_GO;
              end
              5'd10: begin
                bcd_q[71:64] <= m_rdata_q[7:0];
                bsgn_q       <= m_rdata_q[15];
                bexp_q       <= 15'd16446;
                bcnt_q       <= 7'd64;
                seq_step_q   <= 5'd11;
              end
              5'd11: begin // FBLD: BCD to binary, least significant bit first
                if (bcnt_q != 7'd0) begin
                  bcd_q      <= bcd_r;
                  freg_buf_q <= {bcd_q[0], freg_buf_q[63:1]};
                  bcnt_q     <= bcnt_q - 7'd1;
                end else begin
                  seq_step_q <= 5'd12;
                end
              end
              5'd13: seq_step_q <= 5'd14;                  // copy of an MMX register: the source is read
              5'd14: begin
                freg_buf_q <= fpr_q[63:0];
                seq_step_q <= 5'd12;
              end
              default: begin // FBLD: normalise and push
                if (op_q == SYS_MMX_CPY) begin
                  wb_fp_we    <= 1'b1;
                  wb_fp_idx   <= treg_q;
                  wb_fp_data  <= {16'hFFFF, freg_buf_q};
                  wb_fp_st_we <= 1'b1;
                  wb_fp_tag_we <= 1'b1;
                  wb_fp_tag   <= 8'hFF;
                  wb_fp_top   <= 3'd0;
                  wb_fp_cc    <= arch_fpcc;
                  st_q        <= S_FINISH;
                end else if (!freg_buf_q[63] && (freg_buf_q != 64'd0)) begin
                  freg_buf_q <= {freg_buf_q[62:0], 1'b0};
                  bexp_q     <= bexp_q - 15'd1;
                end else begin
                  wb_fp_we    <= 1'b1;
                  wb_fp_idx   <= arch_fp_top - 3'd1;
                  wb_fp_data  <= {bsgn_q, freg_buf_q[63] ? bexp_q : 15'd0, freg_buf_q};
                  wb_fp_st_we <= 1'b1;
                  wb_fp_tag_we <= 1'b1;
                  wb_fp_tag   <= arch_fp_tag | (8'd1 << (arch_fp_top - 3'd1));
                  wb_fp_top   <= arch_fp_top - 3'd1;
                  wb_fp_cc    <= arch_fpcc;
                  st_q        <= S_FINISH;
                end
              end
            endcase
          end

          // ==================================================================
          // Write Updated ESP & Final Completion Pulse
          // ==================================================================
          S_WRITE_ESP: begin
            wb_gpr_we   <= 1'b1;
            wb_gpr_idx  <= 3'd4; // ESP
            wb_gpr_data <= cur_esp_q;
            done           <= 1'b1;
            done_redirect  <= fin_redir_q;
            done_eip       <= fin_eip_q;
            done_inval_uc  <= fin_inval_q;
            done_flush_bpu <= fin_bpu_q;
            done_set_halt  <= fin_halt_q;
            seg_chk_done_q <= 1'b0;
            st_q           <= S_IDLE;
          end

          S_AAM_DIV: begin
            logic [8:0] tr;
            logic [7:0] r_next, q_next;
            logic       q_bit;
            tr = {aam_r_q, aam_n_q[7]};
            if (tr >= {1'b0, imm16_q[7:0]}) begin
              r_next = 8'(tr - {1'b0, imm16_q[7:0]});
              q_bit  = 1'b1;
            end else begin
              r_next = tr[7:0];
              q_bit  = 1'b0;
            end
            q_next  = {aam_q_q[6:0], q_bit};
            aam_r_q <= r_next;
            aam_q_q <= q_next;
            aam_n_q <= {aam_n_q[6:0], 1'b0};
            if (aam_cnt_q == 4'd1) begin
              wb_gpr_we   <= 1'b1;
              wb_gpr_idx  <= 3'd0; // EAX
              wb_gpr_data <= {arch_gpr[0][31:16], q_next, r_next};
              wb_flg_we   <= 1'b1;
              wb_cf_we    <= 1'b1;
              wb_flg_data <= {1'b0, r_next[7], (r_next == 8'd0), 1'b0, ~^r_next, 1'b0};
              st_q        <= S_FINISH;
            end else begin
              aam_cnt_q <= aam_cnt_q - 4'd1;
            end
          end

          S_FINISH: begin
            done           <= 1'b1;
            done_redirect  <= fin_redir_q;
            done_rep_1x    <= fin_1x_q;
            done_eip       <= fin_eip_q;
            done_inval_uc  <= fin_inval_q;
            done_flush_bpu <= fin_bpu_q;
            done_set_halt  <= fin_halt_q;
            st_q           <= S_IDLE;
            seg_chk_done_q <= 1'b0;
          end

          default: st_q <= S_IDLE;
        endcase
      end

      begin
        seg_desc_t d, c;
        logic [15:0] vs [0:5];
        d = sw_ci   ? seg_ci_desc :
            sw_cand ? cand_ss_q   : '{sel: sw_sel, base: sw_rm ? {12'd0, sw_sel, 4'd0} : 32'd0, limit_raw: 20'd0, flags: 16'd0};
        c = sc_cand ? cand_cs_q : mk_rm_seg(sw_v86 ? tgt_cs_sel_q : sc_sel, 1'b1, 1'b1);
        vs[SEG_ES] = v86_es_q; vs[SEG_CS] = 16'd0;    vs[SEG_SS] = new_ss_sel_q;
        vs[SEG_DS] = v86_ds_q; vs[SEG_FS] = v86_fs_q; vs[SEG_GS] = m_rdata_q[15:0];
        for (int i = 0; i < 6; i++) begin
          if (3'(i) == SEG_CS) begin
            if (sc_cand || sc_rm || sw_v86) begin
              seg_q[i].sel  <= c.sel;
              seg_q[i].base <= c.base;
            end
            if (sc_cand || sw_v86) begin
              seg_q[i].limit_raw <= c.limit_raw;
              seg_q[i].flags     <= c.flags;
            end
          end else if (sw_v86)
            seg_q[i] <= mk_rm_seg(vs[i], 1'b0, 1'b1);
          else if (sw_zero[i])
            seg_q[i] <= '0;
          else if (sw_we[i]) begin
            seg_q[i].sel  <= d.sel;
            seg_q[i].base <= d.base;
            if (!sw_rm) begin
              seg_q[i].limit_raw <= d.limit_raw;
              seg_q[i].flags     <= d.flags;
            end
          end
        end
      end
`ifdef SIMULATION
      if (sw_ci && (sw_cand || sw_rm || (|sw_zero) || sw_v86 || (seg_ci_idx == SEG_CS))) $fatal(1, "sys_unit: a segment load retires while the unit writes segment registers");
`endif
    end
  end

endmodule

// Direct-mapped cache of code / data descriptors for sys_unit. An entry becomes valid when `fin` reports the page slot and the line of the
// last fill; it dies with its page slot or when a store hits its line.
module desc_cache #(parameter int N = 64, parameter int IB = 6, parameter bit HASH = 1'b1) (
  input  logic        clk,
  input  logic        clr,
  input  logic [15:0] sel,
  output logic        hit,
  output logic [63:0] desc,
  input  logic        fill,
  input  logic [15:0] fill_sel,
  input  logic [63:0] fill_desc,
  input  logic        fin,
  input  logic [2:0]  fin_slot,
  input  logic [6:0]  fin_of,
  input  logic        die,
  input  logic [2:0]  die_slot,
  input  logic        k_all,
  input  logic [7:0]  k_hit,
  input  logic [6:0]  k_of,
  output logic        killed
);
  localparam int TB = 13 - IB + 1;           // rest of the selector index, TI
  (* ram_style = "distributed" *) logic [TB+63:0] mem [0:N-1];
  logic [N-1:0]  v_q, kill;
  logic [2:0]    sl_q [0:N-1];
  logic [6:0]    of_q [0:N-1];
  logic          fb_q;                       // a fill of this cache is waiting for `fin`
  logic [IB-1:0] fx_q;
`ifdef SIMULATION
  initial for (int e = 0; e < N; e++) mem[e] = '0;
`endif
  function automatic logic [IB-1:0] ix(input logic [15:0] s);
    return s[3 +: IB] ^ (HASH ? IB'(s[15:3+IB]) : IB'(0));
  endfunction
  function automatic logic [TB-1:0] tag(input logic [15:0] s);
    return {s[15:3+IB], s[2]};
  endfunction
  wire [TB+63:0] rd = mem[ix(sel)];
  assign hit  = v_q[ix(sel)] && (rd[64 +: TB] == tag(sel));
  assign desc = rd[63:0];
  always_comb
    for (int e = 0; e < N; e++) kill[e] = v_q[e] && (k_all || (k_hit[sl_q[e]] && (k_of == of_q[e])));
  assign killed = |kill;
  always_ff @(posedge clk) begin
    if (fill) begin
      mem[ix(fill_sel)] <= {tag(fill_sel), fill_desc};
      fx_q              <= ix(fill_sel);
    end
    fb_q <= !clr && (fill || (fb_q && !fin));
    for (int e = 0; e < N; e++)
      if (clr || kill[e] || (die && (sl_q[e] == die_slot)) || (fill && (ix(fill_sel) == IB'(e)))) v_q[e] <= 1'b0;
      else if (fin && fb_q && (fx_q == IB'(e)))                                                   v_q[e] <= 1'b1;
    if (fin && fb_q) begin
      sl_q[fx_q] <= fin_slot;
      of_q[fx_q] <= fin_of;
    end
  end
endmodule
