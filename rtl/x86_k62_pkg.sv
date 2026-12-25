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
  localparam int unsigned FPCW_SIZE   = 32;  // physical control registers: x87 FPCW and the segment registers share one pool
  localparam int unsigned FPCW_BITS   = 5;
  localparam int unsigned CWP_ARCH    = 6;   // committed: FPCW, ES, SS, DS, FS, GS
  localparam int unsigned CWP_FREE    = 24;  // 0..29 are renamed, 30 = CS, 31 = "no segment" (base 0)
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
  localparam int unsigned LQ_PB       = LQ_BITS + 3;  // LQ pointer width: entries are freed before commit, so a flush may go back up to 64 loads
  localparam int unsigned SQ_SIZE     = 16;
  localparam int unsigned SQ_BITS     = 4;

  // Branch Predictor parameters (BRAM 7-Table 128-bit TAGE-SC-L + 4-Level ITTAGE + 32-Circ-RAS!)
  localparam int unsigned GHR_BITS    = 128;
  localparam int unsigned PHT_BITS    = 13;  // 8192-entry Base Bimodal T0 (1x RAMB18E2 TDP)
  localparam int unsigned BR_TAG_BITS = 5;   // 32-entry BPU snapshot buffer
  localparam int unsigned RAS_SIZE    = 64;  // entries of the linked return stack
  localparam int unsigned RAS_BITS    = 6;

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

  // Segment register IDs (x86 architectural order + FLAT bypass)
  localparam logic [2:0] SEG_ES   = 3'd0;
  localparam logic [2:0] SEG_CS   = 3'd1;
  localparam logic [2:0] SEG_SS   = 3'd2;
  localparam logic [2:0] SEG_DS   = 3'd3;
  localparam logic [2:0] SEG_FS   = 3'd4;
  localparam logic [2:0] SEG_GS   = 3'd5;
  localparam logic [2:0] SEG_FLAT = 3'd6;

  // Architectural x86-32 Segment Descriptor Cache (84-bit, exact 86Box flags layout!)
  // flags[15:0] = {type[3:0], S, DPL[1:0], P, D_B, G, A, 5'b0}
  typedef struct packed {
    logic [15:0] sel;
    logic [31:0] base;
    logic [19:0] limit_raw;
    logic [15:0] flags;
  } seg_desc_t;

  function automatic logic [15:0] make_seg_flags(
    input logic [3:0] tp,
    input logic       s,
    input logic [1:0] dpl,
    input logic       p,
    input logic       db,
    input logic       g,
    input logic       a
  );
    return {tp, s, dpl, p, db, g, a, 5'b00000};
  endfunction

  function automatic logic [31:0] seg_byte_limit(input seg_desc_t s);
    return s.flags[6] ? {s.limit_raw, 12'hFFF} : {12'h000, s.limit_raw};
  endfunction

  function automatic logic seg_access_fault(
    input seg_desc_t   s,
    input logic [31:0] eff_off,
    input logic [3:0]  len_m1,
    input logic        is_write,
    input logic        pe,
    input logic        vm
  );
    logic        is_code, is_expdn;
    logic [31:0] lim;
    logic [32:0] end_off, upper;
    lim      = seg_byte_limit(s);
    is_code  = s.flags[15];
    is_expdn = !is_code && s.flags[14];
    end_off  = {1'b0, eff_off} + {29'd0, len_m1};
    upper    = s.flags[7] ? 33'h0_FFFF_FFFF : 33'h0_0000_FFFF;
    if (pe && !vm) begin
      if (!s.flags[8] || (s.sel[15:2] == 14'd0)) return 1'b1; // not present or null selector
      if (is_write) begin
        if (is_code || !s.flags[13]) return 1'b1;             // code or read-only data
      end else begin
        if (is_code && !s.flags[13]) return 1'b1;             // execute-only code
      end
      if (is_expdn)
        return ({1'b0, eff_off} <= {1'b0, lim}) || (end_off > upper);
      else
        return (end_off > {1'b0, lim});
    end else begin
      // Real Mode / V86 Mode: limit check (supports Unreal 4GB limits too!)
      return (end_off > {1'b0, lim});
    end
  endfunction

  // Exception vectors (architectural x86-32)
  localparam logic [4:0] EXC_DE = 5'd0;   // Divide Error
  localparam logic [4:0] EXC_DB = 5'd1;   // Debug
  localparam logic [4:0] EXC_NMI= 5'd2;   // NMI
  localparam logic [4:0] EXC_BP = 5'd3;   // Breakpoint (INT3)
  localparam logic [4:0] EXC_OF = 5'd4;   // Overflow (INTO)
  localparam logic [4:0] EXC_BR = 5'd5;   // BOUND Range Exceeded
  localparam logic [4:0] EXC_UD = 5'd6;   // Invalid Opcode
  localparam logic [4:0] EXC_NM = 5'd7;   // Device Not Available (x87 TS/EM)
  localparam logic [4:0] EXC_DF = 5'd8;   // Double Fault
  localparam logic [4:0] EXC_TS = 5'd10;  // Invalid TSS
  localparam logic [4:0] EXC_NP = 5'd11;  // Segment Not Present
  localparam logic [4:0] EXC_SS = 5'd12;  // Stack-Segment Fault
  localparam logic [4:0] EXC_GP = 5'd13;  // General Protection Fault
  localparam logic [4:0] EXC_PF = 5'd14;  // Page Fault
  localparam logic [4:0] EXC_MF       = 5'd16;  // x87 Floating-Point Exception
  localparam logic [4:0] EXC_AC       = 5'd17;  // Alignment Check
  localparam logic [4:0] EXC_TLB_WALK = 5'd31;  // Internal ROB-head D-TLB refill / #PF trigger

  // System sub-operations multiplexed through UOP_SYS_OP (imm[7:0])
  typedef enum logic [5:0] {
    SYS_NOP        = 6'd0,
    SYS_CLI        = 6'd1,
    SYS_STI        = 6'd2,
    SYS_PUSHF      = 6'd3,   // reads full EFLAGS -> rd
    SYS_POPF       = 6'd4,   // writes EFLAGS from rs1 (masking per CPL/IOPL/VM)
    SYS_CPUID      = 6'd5,   // CPUID(leaf=EAX) -> writes EAX/EBX/ECX/EDX via 4-uop or reg
    SYS_RDTSC      = 6'd6,   // RDTSC -> lo(cc=0) / hi(cc=1)
    SYS_MOV_TO_CR  = 6'd7,   // CR[cc[2:0]] <= rs1
    SYS_MOV_FRM_CR = 6'd8,   // rd <= CR[cc[2:0]]
    SYS_MOV_TO_DR  = 6'd9,   // DR[cc[2:0]] <= rs1
    SYS_MOV_FRM_DR = 6'd10,  // rd <= DR[cc[2:0]]
    SYS_LGDT       = 6'd11,  // GDTR <= {rs2(base), rs1[15:0](limit)}
    SYS_LIDT       = 6'd12,  // IDTR <= {rs2(base), rs1[15:0](limit)}
    SYS_SGDT_LIM   = 6'd13,  // rd <= {16'd0, GDTR.limit} (cc=0) or GDTR.base (cc=1)
    SYS_SIDT_LIM   = 6'd14,  // rd <= {16'd0, IDTR.limit} (cc=0) or IDTR.base (cc=1)
    SYS_LLDT       = 6'd15,
    SYS_SLDT       = 6'd16,
    SYS_LTR        = 6'd17,
    SYS_STR        = 6'd18,
    SYS_LMSW       = 6'd19,
    SYS_SMSW       = 6'd20,
    SYS_CLTS       = 6'd21,
    SYS_INVLPG     = 6'd22,
    SYS_INVD       = 6'd23,
    SYS_WBINVD     = 6'd24,
    SYS_MOV_TO_SEG = 6'd25,  // seg[cc[2:0]] <= rs1[15:0] (descriptor walk in PM)
    SYS_MOV_FM_SEG = 6'd26,  // rd <= {16'd0, seg_sel[cc[2:0]]}
    SYS_LAR        = 6'd27,
    SYS_LSL        = 6'd28,
    SYS_VERR       = 6'd29,
    SYS_VERW       = 6'd30,
    SYS_ARPL       = 6'd31,
    SYS_FAR_JMP    = 6'd32,
    SYS_FAR_CALL   = 6'd33,
    SYS_FAR_RET    = 6'd34,
    SYS_IRET       = 6'd35,
    SYS_INT_SW     = 6'd36,
    SYS_FWAIT      = 6'd37,
    SYS_FNINIT     = 6'd38,
    SYS_FNCLEX     = 6'd39,
    SYS_RDMSR      = 6'd40,
    SYS_WRMSR      = 6'd41,
    SYS_BOUND_CHK  = 6'd42,
    SYS_INTO_CHK   = 6'd43,
    SYS_IO_CHK     = 6'd44,  // IOPB / IOPL permission check before IN/OUT/INS/OUTS
    SYS_PUSH_SEG   = 6'd45,  // PUSH ES/CS/SS/DS/FS/GS
    SYS_POP_SEG    = 6'd46,  // POP ES/SS/DS/FS/GS (pops stack only if descriptor valid!)
    SYS_LOAD_FAR   = 6'd47,  // LES/LDS/LSS/LFS/LGS (writes dst GPR only if descriptor valid!)
    SYS_FSTENV     = 6'd48,  // FSTENV m14/28byte
    SYS_FLDENV     = 6'd49,  // FLDENV m14/28byte
    SYS_FSAVE      = 6'd50,  // FSAVE m94/108byte
    SYS_FRSTOR     = 6'd51,  // FRSTOR m94/108byte
    SYS_HLT        = 6'd52,  // HLT (CPL=0 check, wakes on INTR/NMI in sys_mode)
    SYS_IN_OP      = 6'd53,  // Port IN with IOPL/IOPB check
    SYS_OUT_OP     = 6'd54,  // Port OUT with IOPL/IOPB check
    SYS_EXC_TRAP   = 6'd55,  // Architectural exception vectoring (from ROB head)
    SYS_EXT_INTR   = 6'd56,  // External INTR / NMI delivery
    SYS_AAM        = 6'd57,  // AAM imm8 (8-cycle sequential div in sys_unit -> 0 critical path in ALU2!)
    SYS_CMPXCHG8B  = 6'd58,  // 0F C7 /1 CMPXCHG8B m64 (required by Win98 VMM32/NTKERN when CPUID.CX8=1!)
    SYS_ENTER      = 6'd59,  // C8 ENTER alloc16, nest>=2 (runs in sys_unit -> zero sq_xpage deadlock!)
    SYS_FBLD       = 6'd60,  // FBLD m80bcd  (serial BCD -> binary conversion, about 100 cycles)
    SYS_FBSTP      = 6'd61,  // FBSTP m80bcd (serial binary -> BCD conversion, about 130 cycles)
    SYS_REP_IO     = 6'd62,  // REP INS / REP OUTS: the elements up to the end of the page (UOP_IN with cc = {1, INS, element width})
    SYS_MMX_CPY    = 6'd63   // MOVQ mm, mm whose source was written by an x87 instruction (treg = destination, aux = source)
  } sys_subop_t;

  // Internal RISC86 Micro-Operation Opcodes (7-bit for clean system/x87/ALU2 expansion)
  typedef enum logic [6:0] {
    UOP_NOP        = 7'd0,
    // Basic ALU (1 cycle)
    UOP_MOV        = 7'd1,   // dst = merge(src1, imm/src2)
    UOP_ADD        = 7'd2,
    UOP_ADC        = 7'd3,
    UOP_SUB        = 7'd4,
    UOP_SBB        = 7'd5,
    UOP_AND        = 7'd6,
    UOP_OR         = 7'd7,
    UOP_XOR        = 7'd8,
    UOP_CMP        = 7'd9,
    UOP_TEST       = 7'd10,
    UOP_INC        = 7'd11,  // preserves CF
    UOP_DEC        = 7'd12,  // preserves CF
    UOP_NEG        = 7'd13,
    UOP_NOT        = 7'd14,  // preserves all flags
    UOP_LEA        = 7'd15,  // base + (idx << scale) + imm
    UOP_SHL        = 7'd16,
    UOP_SHR        = 7'd17,
    UOP_SAR        = 7'd18,
    UOP_ROL        = 7'd19,
    UOP_ROR        = 7'd20,
    UOP_MOVZX      = 7'd21,  // zero-extend 8/16 -> 32 (cc[0]=1 -> 16-bit dst)
    UOP_MOVSX      = 7'd22,  // sign-extend 8/16 -> 32 (cc[0]=1 -> 16-bit dst / CBW)
    UOP_CDQ        = 7'd23,  // cc=0: CDQ/CWD, 1:BSF, 2:BSR, 3:BSWAP, 4..7:BT/BTS/BTR/BTC
    UOP_SETCC      = 7'd24,  // dst8 = condition_met(cc, flags)
    UOP_XCHG_HL    = 7'd25,  // swap low/high byte of 16-bit reg (xchg ah, al)
    UOP_MERGE_BYTE = 7'd26,  // merge src2[7:0] into src1[7:0] or [15:8]
    UOP_MERGE_WORD = 7'd27,  // merge src2[15:0] into src1[15:0]
    // Multiply / Divide / 3-Operand Shift (Port 1)
    UOP_IMUL       = 7'd28,  // signed mul (16/32 -> low)
    UOP_IMUL_HI    = 7'd29,  // signed mul high half (1-op IMUL EDX:EAX)
    UOP_MUL_LO     = 7'd30,  // unsigned mul low
    UOP_MUL_HI     = 7'd31,  // unsigned mul high
    UOP_DIV_Q      = 7'd32,  // unsigned divide quotient
    UOP_DIV_R      = 7'd33,  // unsigned divide remainder
    UOP_IDIV_Q     = 7'd34,  // signed divide quotient
    UOP_IDIV_R     = 7'd35,  // signed divide remainder
    UOP_DIV_PREP   = 7'd36,  // latches 3rd operand (EDX for DIV/IDIV, ECX for SHLD/SHRD CL)
    // Branches (Port 0)
    UOP_JCC        = 7'd37,  // conditional branch using flags (or ECX/ZF for JCXZ/LOOP*)
    UOP_JMP_REL    = 7'd38,  // unconditional direct jump (verify prediction)
    UOP_JMP_IND    = 7'd39,  // indirect jump / RET (target = src1)
    // Memory (LSU)
    UOP_LD         = 7'd40,  // integer load (8/16/32, zext/sext via subop)
    UOP_ST         = 7'd41,  // store. cc = 8: the data comes from the FPU (the PACK in front of it), up to 64 bits; cc = 15: only a probe of the address
    UOP_LD_FP      = 7'd42,  // load fp32/fp64/int32/int16/int64/fp80 -> ext80 in FP PRF
    UOP_SAHF       = 7'd43,  // load SF/ZF/AF/PF/CF from AH
    UOP_LAHF       = 7'd44,  // store SF/ZF/0/AF/0/PF/1/CF into AH
    // x87 FPU (Full-clock ext80)
    UOP_FP_MOV     = 7'd45,  // copy ext80 reg (FLD ST(i))
    UOP_FP_CONST   = 7'd46,  // cc=0:0, 1:1, 2:L2T, 3:L2E, 4:PI, 5:LG2, 6:LN2
    UOP_FP_CHS     = 7'd47,  // FCHS
    UOP_FP_ABS     = 7'd48,  // FABS
    UOP_FP_ADD     = 7'd49,  // a + b
    UOP_FP_SUB     = 7'd50,  // a - b
    UOP_FP_MUL     = 7'd51,  // a * b
    UOP_FP_DIV     = 7'd52,  // a / b
    UOP_FP_SQRT    = 7'd53,  // sqrt(a)
    UOP_FP_CMP     = 7'd54,  // FCOM/FCOMP/FUCOM/FUCOMPP/FTST -> writes FPCC
    UOP_FP_PACK    = 7'd55,  // convert ext80 -> fp32/fp64/int16/32/64/fp80: data of the next store, or into an integer register (MOVD r32, mm)
    UOP_FP_FNSTSW  = 7'd56,  // read FP status word (TOP + FPCC + exc) -> int AX
    UOP_FP_FLDCW   = 7'd57,  // load 16-bit FPCW from int src1
    UOP_FP_FNSTCW  = 7'd58,  // store 16-bit FPCW into int dst
    // System / IO (ROB head)
    UOP_IN         = 7'd59,  // port I/O read
    UOP_OUT        = 7'd60,  // port I/O write
    UOP_CLD        = 7'd61,  // clear DF
    UOP_STD        = 7'd62,  // set DF
    UOP_HLT        = 7'd63,  // halt (wakes on INTR/NMI when sys_mode)
    // Extended ALU2-only & System/x87 ops (ZERO gates added to pblock_alu0!)
    UOP_RCL        = 7'd64,  // rotate left through CF (IQ_ALU2)
    UOP_RCR        = 7'd65,  // rotate right through CF (IQ_ALU2)
    UOP_SHLD_CL    = 7'd66,  // double-precision left shift by CL (IQ_ALU1 via div_hi_latch)
    UOP_SHRD_CL    = 7'd67,  // double-precision right shift by CL (IQ_ALU1 via div_hi_latch)
    UOP_CLC        = 7'd68,  // clear CF (writes CF only, IQ_ALU2)
    UOP_STC        = 7'd69,  // set CF (writes CF only, IQ_ALU2)
    UOP_CMC        = 7'd70,  // complement CF (reads/writes CF only, IQ_ALU2)
    UOP_BCD        = 7'd71,  // cc=0:DAA, 1:DAS, 2:AAA, 3:AAS, 4:AAM, 5:AAD (IQ_ALU2)
    UOP_FP_MISC    = 7'd72,  // Pipe0(4..7):FXAM/FP80_LD; Pipe1(0..3):FRNDINT/FXTRACT/FSCALE; Pipe1(8..15):FPREM/1/FSIN/FCOS/FPATAN/F2XM1/FLOG2/P1
    UOP_SYS_OP     = 7'd73,  // ROB-head serialized sys_unit op (subop in imm[5:0])
    UOP_FAULT      = 7'd74,  // precise architectural exception (vec=imm[4:0], err=imm[31:16])
    // MMX: {scale[0], cc} = function (0 = MXA_*, 1 = MXM_*), width = element size, fp_pop = 3 (absolute register numbers, TOP := 0)
    UOP_MMX_A      = 7'd75,  // FP pipe 0: everything except multiplies
    UOP_MMX_M      = 7'd76,  // FP pipe 1: everything except MOVD mm, r32
    // MOV / POP Sreg, LES..LGS: ALU2 looks the selector up in the descriptor cache and writes a renamed segment register. imm holds the
    // complete sys_unit operation: on a miss or any irregular case it runs at the ROB head as before (and flushes younger uops)
    UOP_SEGLD      = 7'd77,
    // Copy of an FP register (MOVQ mm, mm): the destination gets the physical register of source 2. Only the renaming sees it: no queue, no pipe, done at once.
    // If the source of a MOVQ holds an x87 number, imm is a complete operation of the system unit, which does the copy at the ROB head
    UOP_FP_CPY     = 7'd78
  } uop_op_t;

  // Functions of UOP_MMX_A / UOP_MMX_M: arithmetic and logic (MXA_*), multiply / shift / pack / unpack (MXM_*)
  localparam logic [3:0] MXA_ADD = 4'd0, MXA_ADDS = 4'd1, MXA_ADDUS = 4'd2, MXA_ZERO = 4'd3, MXA_SUB = 4'd4, MXA_SUBS = 4'd5,
                         MXA_SUBUS = 4'd6, MXA_ONES = 4'd7, MXA_CMPEQ = 4'd8, MXA_CMPGT = 4'd9, MXA_AND = 4'd10, MXA_ANDN = 4'd11,
                         MXA_OR = 4'd12, MXA_XOR = 4'd13, MXA_MOV = 4'd14, MXA_MOVD = 4'd15;
  localparam logic [3:0] MXM_MULL = 4'd0, MXM_MULH = 4'd1, MXM_MADD = 4'd2, MXM_SLL = 4'd4, MXM_SRL = 4'd5, MXM_SRA = 4'd6,
                         MXM_PKSSWB = 4'd8, MXM_PKSSDW = 4'd9, MXM_PKUSWB = 4'd10, MXM_UNPL = 4'd12, MXM_UNPH = 4'd13;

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
    logic [1:0]  fp_pop;       // increment fp_top AFTER mapping sources (0, 1, or 2); 3 = MMX: registers are absolute, fp_top := 0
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
    logic [2:0]  seg_id;       // segment selector index (0=ES..5=GS, 6=FLAT)
    logic        addr16;       // 1 -> 16-bit effective address wrap before seg_base
  } dec_uop_t;

  // Pre-decoded static dispatch metadata stored alongside uq[0:15] (cuts 3 LUT6 lvls off u_fe->u_be->u_lsu!)
  typedef struct packed {
    logic [3:0] qtype;    // 4'd8 = generic ALU; else 0=BR,1=MUL,2=LD,3=FP0,4=NOP/SYS,5=ST,6=FPCW,7=FP1
    logic       has_rd;
    logic       is_fpst;   // PACK whose result goes into the entry of the next store in the store queue: that entry must be free
    logic       is_cwp;    // allocates a control register: FLDCW or a segment load
    logic       is_ckpt;
    logic       is_seg;    // segment load: last uop of its dispatch group
    logic       is_cpy;    // UOP_FP_CPY
    logic       takes_fp;  // takes a free FP register: every FP result, but not a copy
  } uq_meta_t;

  function automatic uq_meta_t calc_uq_meta(input dec_uop_t u);
    uq_meta_t m;
    logic is_nop_l, is_fp_p1;
    m          = '0;
    m.has_rd   = (u.rd != REG_NONE);
    m.is_fpst  = (u.op == UOP_FP_PACK) && (u.rd == REG_NONE);
    m.is_cwp   = (u.op == UOP_FP_FLDCW) || (u.op == UOP_SEGLD);
    m.is_ckpt  = u.is_branch || (u.op inside {UOP_CLD, UOP_STD});
    m.is_seg   = (u.op == UOP_SEGLD);
    m.is_cpy   = (u.op == UOP_FP_CPY);
    m.takes_fp = u.fp_dst_en && (u.op != UOP_FP_CPY);
    is_nop_l   = (u.op == UOP_NOP) || (u.op == UOP_FP_CPY) || (u.fu == FU_SYS);
    is_fp_p1   = (u.op inside {UOP_FP_MUL, UOP_FP_DIV, UOP_FP_SQRT, UOP_FP_PACK, UOP_MMX_M}) ||
                 ((u.op == UOP_FP_MISC) && (u.cc[3] || !u.cc[2]));
    if (is_nop_l)                                      m.qtype = 4'd4;
    else if (u.fu == FU_BR)                            m.qtype = 4'd0;
    else if (u.fu == FU_MUL)                           m.qtype = 4'd1;
    else if (u.fu == FU_LD)                            m.qtype = 4'd2;
    else if (u.fu == FU_ST)                            m.qtype = 4'd5;
    else if (u.fu == FU_FP)                            m.qtype = is_fp_p1 ? 4'd7 : 4'd3;
    else if ((u.op inside {UOP_FP_FLDCW, UOP_FP_FNSTCW, UOP_RCL, UOP_RCR,
                           UOP_ROL, UOP_ROR, UOP_LAHF, UOP_SAHF, UOP_XCHG_HL,
                           UOP_CLC, UOP_STC, UOP_CMC, UOP_BCD, UOP_SEGLD}) ||
             ((u.op inside {UOP_SHL, UOP_SHR}) && u.has_base) ||
             ((u.op == UOP_ADD) && u.has_base) ||          // rs1 + segment base (REP MOVSD overlap guard)
             ((u.op == UOP_CDQ) && (u.cc[2:0] != 3'd0))) m.qtype = 4'd6;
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
    logic [FPCW_BITS-1:0] pfpcw_src;   // FPCW, or the segment register of a memory access / segment uop
    logic                 reads_fpcw;
    logic                 is_seg;      // segment load
    logic                 seg_add;     // ADD: second operand is the base of a segment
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
    logic [2:0]           seg_id;       // segment selector index (0=ES..5=GS, 6=FLAT)
    logic                 addr16;       // 1 -> 16-bit EA wrap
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
    logic                exc_valid;    // precise architectural exception raised during EX
    logic [4:0]          exc_vec;      // x86 exception vector (0=#DE, 6=#UD, 13=#GP, 14=#PF...)
    logic [15:0]         exc_err;      // error code (0 when none)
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
    // Optional integer writeback (FNSTSW, FCOMI, MOVD r32, mm)
    logic [PRF_BITS-1:0]  prd;
    logic                 prd_en;
    logic [31:0]          idata;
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

  // Which ROB entries a flush removes: those behind entry br, counted from the head hd (the entries between head and tail are in program order).
  // Equal to ((r - hd) mod ROB_SIZE) > ((br - hd) mod ROB_SIZE) for every r, with two comparators in place of a mask of ROB_SIZE wires and a mux per user
  typedef struct packed {
    logic                all;         // everything
    logic                wr;          // br >= hd
    logic [ROB_BITS-1:0] br;
    logic [ROB_BITS-1:0] hd;
  } flush_rng_t;
  function automatic logic rob_fl(input flush_rng_t f, input logic [ROB_BITS-1:0] r);
    return f.all || (f.wr ? ((r > f.br) || (r < f.hd)) : ((r > f.br) && (r < f.hd)));
  endfunction

  // 256-bit (32-byte) cache line bus between L1I/L1D <-> L2 <-> Backing RAM
  localparam int unsigned LINE_BYTES = 32;
  localparam int unsigned LINE_BITS  = 256;

  // The address of a branch is in the indices of the predictor tables (bpu.sv) only as these XOR sums: index(pc, histories) = sum ^ index(0, histories). The micro-op cache makes
  // the sums for every way beside the comparison of the tags, so that the late hit only has to select them.
  typedef struct packed {
    logic [13:0] t;       // tagged tables of the direction (fold_idx1..6)
    logic [10:0] g;       // corrector: global history
    logic [8:0]  b;       // corrector: address; tables of the indirect branches 1..3
    logic [5:0]  s;       // corrector: local history (upper bits)
    logic [5:0]  l;       // local histories, loop predictor
  } bpu_x_t;
  function automatic bpu_x_t bpu_x(input logic [31:0] pc);
    bpu_x_t x;
    x.t = {pc[13:12] ^ pc[1:0], pc[11:0] ^ pc[23:12]};
    x.g = pc[10:0] ^ pc[21:11];
    x.b = pc[8:0] ^ pc[17:9];
    x.s = pc[5:0] ^ pc[11:6] ^ pc[17:12];
    x.l = pc[5:0] ^ pc[11:6];
    return x;
  endfunction

endpackage
