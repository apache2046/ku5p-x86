// ============================================================================
// x86_k62_pkg.sv — Architectural & Microarchitectural Package for x86_k62_ku5p
// Clean-slate superscalar Out-of-Order x86-32 + ext80 x87 core for XCKU5P
// ============================================================================
package x86_k62_pkg;

  // --------------------------------------------------------------------------
  // Sizing parameters (tuned for XCKU5P: high IPC + >=200 MHz Fmax)
  // --------------------------------------------------------------------------
  localparam int unsigned DISPATCH_W  = 3;   // 3 uops/cycle rename/dispatch/retire
  localparam int unsigned ROB_SIZE    = 64;  // 64-entry Reorder Buffer (4-bank LUTRAM + 64b valid/done)
  localparam int unsigned ROB_BITS    = 6;
  localparam int unsigned PRF_SIZE    = 64;  // 64 physical int registers (12 arch + 52 spec)
  localparam int unsigned PRF_BITS    = 6;
  localparam int unsigned FPRF_SIZE   = 64;  // 64 physical 80-bit x87 registers (power-of-2 FL)
  localparam int unsigned FPRF_BITS   = 6;
  localparam int unsigned FLG_SIZE    = 64;  // 64 physical 5-bit SPAZO EFLAGS registers (power-of-2 FL)
  localparam int unsigned FLG_BITS    = 6;
  localparam int unsigned CF_SIZE     = 64;  // 64 physical 1-bit CF registers (decouples INC/DEC from CF!)
  localparam int unsigned CF_BITS     = 6;
  localparam int unsigned FPCC_SIZE   = 32;  // 32 physical 4-bit x87 CC registers
  localparam int unsigned FPCC_BITS   = 5;
  localparam int unsigned FPCW_SIZE   = 16;  // 16 physical 16-bit x87 FPCW registers (OoO FLDCW/FNSTCW!)
  localparam int unsigned FPCW_BITS   = 4;
  localparam int unsigned ARCH_REGS   = 12;  // 0..7: EAX..EDI, 8..11: T0..T3 micro-temps
  localparam int unsigned ARCH_FPREGS = 9;   // 0..7: x87 R0..R7, 8: FP_T micro-temp
  localparam int unsigned CKPT_NUM    = 16;  // 16 branch checkpoints (1-cycle EX recovery)
  localparam int unsigned CKPT_BITS   = 4;

  localparam int unsigned IQ_ALU0_SZ  = 8;
  localparam int unsigned IQ_ALU1_SZ  = 8;
  localparam int unsigned IQ_ALU2_SZ  = 8;
  localparam int unsigned IQ_FP_SZ    = 8;
  localparam int unsigned LQ_SIZE     = 16;
  localparam int unsigned LQ_BITS     = 4;
  localparam int unsigned SQ_SIZE     = 16;
  localparam int unsigned SQ_BITS     = 4;

  // Branch Predictor parameters (BRAM 6-Table 128-bit TAGE-SC + 64-Loop + 3-Level ITTAGE + 32-LL-RAS!)
  localparam int unsigned GHR_BITS    = 128;
  localparam int unsigned PHT_BITS    = 12;  // 4096-entry Base Bimodal T0 (BRAM)
  localparam int unsigned BR_TAG_BITS = 5;   // 32-entry BPU snapshot buffer
  localparam int unsigned RAS_SIZE    = 32;  // 32-entry Linked-List RAS (zero wrong-path corruption!)
  localparam int unsigned RAS_BITS    = 5;

  // Architectural register indices
  localparam logic [3:0] REG_EAX = 4'd0;
  localparam logic [3:0] REG_ECX = 4'd1;
  localparam logic [3:0] REG_EDX = 4'd2;
  localparam logic [3:0] REG_EBX = 4'd3;
  localparam logic [3:0] REG_ESP = 4'd4;
  localparam logic [3:0] REG_EBP = 4'd5;
  localparam logic [3:0] REG_ESI = 4'd6;
  localparam logic [3:0] REG_EDI = 4'd7;
  localparam logic [3:0] REG_T0  = 4'd8;
  localparam logic [3:0] REG_T1  = 4'd9;
  localparam logic [3:0] REG_T2  = 4'd10;
  localparam logic [3:0] REG_T3  = 4'd11;
  localparam logic [3:0] REG_NONE= 4'd15;

  // Operand width encoding
  typedef enum logic [1:0] {
    W8  = 2'd0,
    W16 = 2'd1,
    W32 = 2'd2,
    W64 = 2'd3
  } width_t;

  // Execution unit routing class
  typedef enum logic [2:0] {
    FU_ALU  = 3'd0,  // Either ALU0 or ALU1
    FU_BR   = 3'd1,  // ALU0/Branch port
    FU_MUL  = 3'd2,  // ALU1/MulDiv port
    FU_LD   = 3'd3,  // LSU Load
    FU_ST   = 3'd4,  // LSU Store
    FU_FP   = 3'd5,  // Full-clock ext80 x87 FPU
    FU_SYS  = 3'd6   // ROB-head serialized (HLT, IN, OUT, FLDCW, FNSTCW, CLD/STD)
  } fu_t;

  // Internal RISC86 Micro-Operation Opcodes
  typedef enum logic [5:0] {
    UOP_NOP        = 6'd0,
    // Basic ALU (1 cycle)
    UOP_MOV        = 6'd1,   // dst = merge(src1, imm/src2)
    UOP_ADD        = 6'd2,
    UOP_ADC        = 6'd3,
    UOP_SUB        = 6'd4,
    UOP_SBB        = 6'd5,
    UOP_AND        = 6'd6,
    UOP_OR         = 6'd7,
    UOP_XOR        = 6'd8,
    UOP_CMP        = 6'd9,
    UOP_TEST       = 6'd10,
    UOP_INC        = 6'd11,  // preserves CF
    UOP_DEC        = 6'd12,  // preserves CF
    UOP_NEG        = 6'd13,
    UOP_NOT        = 6'd14,  // preserves all flags
    UOP_LEA        = 6'd15,  // base + (idx << scale) + imm
    UOP_SHL        = 6'd16,
    UOP_SHR        = 6'd17,
    UOP_SAR        = 6'd18,
    UOP_ROL        = 6'd19,
    UOP_ROR        = 6'd20,
    UOP_MOVZX      = 6'd21,  // zero-extend 8/16 -> 32
    UOP_MOVSX      = 6'd22,  // sign-extend 8/16 -> 32
    UOP_CDQ        = 6'd23,  // dst = {32{src1[31]}}
    UOP_SETCC      = 6'd24,  // dst8 = condition_met(cc, flags)
    UOP_XCHG_HL    = 6'd25,  // swap low/high byte of 16-bit reg (xchg ah, al)
    UOP_MERGE_BYTE = 6'd26,  // merge src2[7:0] into src1[7:0] or [15:8]
    UOP_MERGE_WORD = 6'd27,  // merge src2[15:0] into src1[15:0]
    // Multiply / Divide (Port 1)
    UOP_IMUL       = 6'd28,  // signed mul (16/32 -> low)
    UOP_IMUL_HI    = 6'd29,  // signed mul high half (1-op IMUL EDX:EAX)
    UOP_MUL_LO     = 6'd30,  // unsigned mul low
    UOP_MUL_HI     = 6'd31,  // unsigned mul high
    UOP_DIV_Q      = 6'd32,  // unsigned divide quotient (src1=lo, src2=divisor, imm/extra=hi via T2? -> 2-uop pair!)
    UOP_DIV_R      = 6'd33,  // unsigned divide remainder
    UOP_IDIV_Q     = 6'd34,  // signed divide quotient
    UOP_IDIV_R     = 6'd35,  // signed divide remainder
    UOP_DIV_PREP   = 6'd36,  // latches dividend_hi (EDX) for immediately following DIV/IDIV
    // Branches (Port 0)
    UOP_JCC        = 6'd37,  // conditional branch using flags
    UOP_JMP_REL    = 6'd38,  // unconditional direct jump (verify prediction)
    UOP_JMP_IND    = 6'd39,  // indirect jump / RET (target = src1)
    // Memory (LSU)
    UOP_LD         = 6'd40,  // integer load (8/16/32, zext/sext via subop)
    UOP_ST         = 6'd41,  // integer store (8/16/32)
    UOP_LD_FP      = 6'd42,  // load fp32/fp64/int32/int16/int64 -> expand to ext80 in FP PRF
    UOP_SAHF       = 6'd43,  // load SF/ZF/AF/PF/CF from AH
    UOP_LAHF       = 6'd44,  // store SF/ZF/0/AF/0/PF/1/CF into AH
    // x87 FPU (Full-clock ext80)
    UOP_FP_MOV     = 6'd45,  // copy ext80 reg (FLD ST(i))
    UOP_FP_CONST   = 6'd46,  // FLDZ (cc=0), FLD1 (cc=1)
    UOP_FP_CHS     = 6'd47,  // FCHS
    UOP_FP_ABS     = 6'd48,  // FABS
    UOP_FP_ADD     = 6'd49,  // a + b
    UOP_FP_SUB     = 6'd50,  // a - b
    UOP_FP_MUL     = 6'd51,  // a * b
    UOP_FP_DIV     = 6'd52,  // a / b
    UOP_FP_SQRT    = 6'd53,  // sqrt(a)
    UOP_FP_CMP     = 6'd54,  // FCOM/FCOMP/FUCOM/FUCOMPP/FTST -> writes FPCC
    UOP_FP_PACK    = 6'd55,  // convert ext80 -> fp32/fp64/int64 into int T0/T1!
    UOP_FP_FNSTSW  = 6'd56,  // read FP status word (TOP + FPCC) -> int AX
    UOP_FP_FLDCW   = 6'd57,  // load 16-bit FPCW from int src1 (ROB head)
    UOP_FP_FNSTCW  = 6'd58,  // store 16-bit FPCW into int dst
    // System / IO (ROB head)
    UOP_IN         = 6'd59,  // port I/O read
    UOP_OUT        = 6'd60,  // port I/O write
    UOP_CLD        = 6'd61,  // clear DF
    UOP_STD        = 6'd62,  // set DF
    UOP_HLT        = 6'd63   // halt
  } uop_op_t;

  // Packed flags: [5]=OF, [4]=SF, [3]=ZF, [2]=AF, [1]=PF, [0]=CF
  function automatic logic eval_cc(input logic [3:0] cc, input logic [5:0] flg);
    logic v;
    case (cc[3:1])
      3'd0: v = flg[5];                  // O / NO
      3'd1: v = flg[0];                  // B(C) / AE(NC)
      3'd2: v = flg[3];                  // E(Z) / NE(NZ)
      3'd3: v = flg[0] | flg[3];         // BE(NA) / A(NBE)
      3'd4: v = flg[4];                  // S / NS
      3'd5: v = flg[1];                  // P / NP
      3'd6: v = flg[4] ^ flg[5];         // L / GE
      default: v = flg[3] | (flg[4] ^ flg[5]); // LE / G
    endcase
    return v ^ cc[0];
  endfunction

  // Decoded uop leaving D2 -> Uop Queue -> Rename
  typedef struct packed {
    logic        valid;
    uop_op_t     op;
    fu_t         fu;
    width_t      width;
    logic [3:0]  rs1;          // architectural int src1 (0..11, 15=none)
    logic [3:0]  rs2;          // architectural int src2 (0..11, 15=none)
    logic [3:0]  rd;           // architectural int dst  (0..11, 15=none)
    logic        rs1_hi8;      // read AH/CH/DH/BH
    logic        rs2_hi8;      // read AH/CH/DH/BH
    logic        rd_hi8;       // write AH/CH/DH/BH
    logic        use_imm;      // src2 comes from imm
    logic        reads_flags;  // reads SPAZO flags (OF,SF,ZF,AF,PF)
    logic        writes_flags; // writes SPAZO flags
    logic        reads_cf;     // reads CF (ADC, SBB, JB/JAE/JBE/JA, SETB/AE/BE/A, LAHF, SHL/SHR CL)
    logic        writes_cf;    // writes CF (0 for INC/DEC!)
    logic [3:0]  cc;           // Jcc/SETcc condition OR sub-op (LD zext/sext, FP pack fmt, etc.)
    logic [1:0]  scale;        // SIB scale (0..3)
    logic        has_base;     // for LEA/LD/ST: add rs1
    logic        has_idx;      // for LEA/LD/ST: add rs2 << scale
    logic [31:0] imm;          // immediate / displacement / branch target
    // x87 FP fields
    logic        fp_src1_en;
    logic        fp_src2_en;
    logic        fp_dst_en;
    logic [2:0]  fp_src1_st;   // ST(i) offset (relative to fp_top) or temp=8 via flag
    logic [2:0]  fp_src2_st;
    logic [2:0]  fp_dst_st;
    logic        fp_src1_tmp;  // 1 -> use FP_T (arch slot 8)
    logic        fp_src2_tmp;  // 1 -> use FP_T (arch slot 8)
    logic        fp_dst_tmp;   // 1 -> write FP_T (arch slot 8)
    logic        fp_push;      // decrement fp_top BEFORE mapping fp_dst
    logic [1:0]  fp_pop;       // increment fp_top AFTER mapping sources (0, 1, or 2)
    logic        fp_xchg;      // rename-only FXCH ST(0), ST(fp_src2_st)
    logic        fp_writes_cc; // writes FPCC (FCOM/FTST)
    logic        fp_reads_cc;  // reads FPCC (FNSTSW)
    // Branch & retirement bookkeeping
    logic        is_branch;    // allocates checkpoint / updates BPU
    logic        is_call;
    logic        is_ret;
    logic        pred_taken;
    logic [31:0] pred_target;
    logic [BR_TAG_BITS-1:0] pred_br_tag; // index into BPU 32-entry 64b GHR/TAGE snapshot
    logic [31:0] pc;           // x86 instruction PC
    logic [31:0] next_pc;      // fall-through PC (pc + len)
    logic        is_last_uop;  // 1 for the final uop of an x86 instruction (counts toward retired_insns)
    logic        is_fused;     // 1 for macro-fused ALU/CMP/TEST + JCC (retires 2 x86 insns!)
    logic        is_pred;      // 1 for predicated 1-insn hammock ALU uop (preserves src1/flags if !cc)
    logic [15:0] fuse_imm;     // 16-bit signed immediate (-32768..+32767) for fused ALU/CMP/TEST + JCC
  } dec_uop_t;

  // Pre-decoded static dispatch metadata stored alongside uq[0:15] (cuts 3 LUT6 lvls off u_fe->u_be->u_lsu!)
  typedef struct packed {
    logic [3:0] qtype;    // 4'd8 = generic ALU; else 0=BR,1=MUL,2=LD,3=FP0,4=NOP/SYS,5=ST,6=FPCW,7=FP1
    logic       has_rd;
    logic       is_prd2;
    logic       is_fldcw;
    logic       is_ckpt;
  } uq_meta_t;

  function automatic uq_meta_t calc_uq_meta(input dec_uop_t u);
    uq_meta_t m;
    logic is_nop_l, is_fp_p1;
    m          = '0;
    m.has_rd   = (u.rd != REG_NONE);
    m.is_prd2  = (u.op == UOP_FP_PACK) && (u.cc == 4'd1 || u.cc == 4'd2);
    m.is_fldcw = (u.op == UOP_FP_FLDCW);
    m.is_ckpt  = u.is_branch || (u.op inside {UOP_CLD, UOP_STD});
    is_nop_l   = (u.op == UOP_NOP) || (u.fu == FU_SYS);
    is_fp_p1   = (u.op inside {UOP_FP_MUL, UOP_FP_DIV, UOP_FP_SQRT, UOP_FP_PACK});
    if (is_nop_l)                                      m.qtype = 4'd4;
    else if (u.fu == FU_BR)                            m.qtype = 4'd0;
    else if (u.fu == FU_MUL)                           m.qtype = 4'd1;
    else if (u.fu == FU_LD)                            m.qtype = 4'd2;
    else if (u.fu == FU_ST)                            m.qtype = 4'd5;
    else if (u.fu == FU_FP)                            m.qtype = is_fp_p1 ? 4'd7 : 4'd3;
    else if (u.op inside {UOP_FP_FLDCW, UOP_FP_FNSTCW})m.qtype = 4'd6;
    else                                               m.qtype = 4'd8;
    return m;
  endfunction

  // Renamed uop sent to Issue Queues & LSU
  typedef struct packed {
    logic                valid;
    uop_op_t             op;
    fu_t                 fu;
    width_t              width;
    logic [ROB_BITS-1:0] rob_idx;
    logic [PRF_BITS-1:0] prs1;
    logic                prs1_en;
    logic [PRF_BITS-1:0] prs2;
    logic                prs2_en;
    logic [PRF_BITS-1:0] prd;
    logic                prd_en;
    logic [PRF_BITS-1:0] prd2;        // secondary int dst (T1) for 64-bit UOP_FP_PACK
    logic                prd2_en;
    logic                rs1_hi8;
    logic                rs2_hi8;
    logic                rd_hi8;
    logic                use_imm;
    logic [FLG_BITS-1:0] pflg_src;
    logic                reads_flags;
    logic [FLG_BITS-1:0] pflg_dst;
    logic                writes_flags;
    logic [CF_BITS-1:0]  pcf_src;
    logic                reads_cf;
    logic [CF_BITS-1:0]  pcf_dst;
    logic                writes_cf;
    logic [3:0]          cc;
    logic [1:0]          scale;
    logic                has_base;
    logic                has_idx;
    logic [31:0]         imm;
    // FP renamed tags
    logic [FPRF_BITS-1:0] fprs1;
    logic                 fprs1_en;
    logic [FPRF_BITS-1:0] fprs2;
    logic                 fprs2_en;
    logic [FPRF_BITS-1:0] fprd;
    logic                 fprd_en;
    logic [FPCC_BITS-1:0] fpcc_src;
    logic                 fp_reads_cc;
    logic [FPCC_BITS-1:0] fpcc_dst;
    logic                 fp_writes_cc;
    logic [FPCW_BITS-1:0] pfpcw_src;
    logic                 reads_fpcw;
    logic [FPCW_BITS-1:0] pfpcw_dst;
    logic                 writes_fpcw;
    logic [2:0]           fp_top_snap; // architectural TOP for FNSTSW AX
    // Branch & Checkpoint info
    logic                 is_branch;
    logic                 is_call;
    logic                 is_ret;
    logic                 is_cond;
    logic                 is_fused;     // macro-fused ALU/CMP/TEST + JCC
    logic                 is_pred;      // predicated 1-insn hammock ALU uop
    logic [15:0]          fuse_imm;     // 16-bit signed immediate for fused op
    logic                 is_internal;  // REP JZ_REG guard (no BPU PHT pollution)
    logic [CKPT_BITS-1:0] ckpt_id;
    logic                 pred_taken;
    logic [31:0]          pred_target;
    logic [BR_TAG_BITS-1:0] pred_br_tag;
    logic [31:0]          pc;
    logic [31:0]          next_pc;
    // LSQ indices
    logic [LQ_BITS-1:0]   lq_idx;
    logic [SQ_BITS-1:0]   sq_idx;
    logic [SQ_BITS-1:0]   sq_tail_snap; // stores older than this load
    logic                 sq_wrap_snap;
  } ren_uop_t;

  // Common Data Bus (CDB) writeback broadcast
  typedef struct packed {
    logic                valid;
    logic [ROB_BITS-1:0] rob_idx;
    logic [PRF_BITS-1:0] prd;
    logic                prd_en;
    logic [31:0]         data;
    logic [FLG_BITS-1:0] pflg_dst;
    logic                writes_flags;
    logic [CF_BITS-1:0]  pcf_dst;
    logic                writes_cf;
    logic [FPCW_BITS-1:0] pfpcw_dst;
    logic                writes_fpcw;
    logic [5:0]          flags;
  } cdb_t;

  // FP CDB writeback broadcast
  typedef struct packed {
    logic                 valid;
    logic [ROB_BITS-1:0]  rob_idx;
    logic [FPRF_BITS-1:0] fprd;
    logic                 fprd_en;
    logic [79:0]          fdata;
    logic [FPCC_BITS-1:0] fpcc_dst;
    logic                 fp_writes_cc;
    logic [3:0]           fpcc;
    // Optional integer writeback (FNSTSW / FP_PACK_LO / FP_PACK_HI)
    logic [PRF_BITS-1:0]  prd;
    logic                 prd_en;
    logic [31:0]          idata;
    // Secondary integer writeback for 64-bit FP_PACK (writes T1 high dword)
    logic [PRF_BITS-1:0]  prd2;
    logic                 prd2_en;
    logic [31:0]          idata2;
  } fp_cdb_t;

  // Branch resolution packet from Port 0 -> Frontend + Backend
  typedef struct packed {
    logic                 valid;
    logic                 mispredict;
    logic                 taken;
    logic                 is_cond;
    logic                 is_call;
    logic                 is_ret;
    logic                 is_ind;
    logic                 is_internal;
    logic [ROB_BITS-1:0]  rob_idx;
    logic [CKPT_BITS-1:0] ckpt_id;
    logic [31:0]          pc;
    logic [31:0]          target;     // actual next PC
    logic [BR_TAG_BITS-1:0] br_tag;   // index into BPU snapshot buffer
  } br_res_t;

  // 256-bit (32-byte) cache line bus between L1I/L1D <-> L2 <-> Backing RAM
  localparam int unsigned LINE_BYTES = 32;
  localparam int unsigned LINE_BITS  = 256;

endpackage
