// ============================================================================
// x86_uop_dec.sv — Full x86-32 + x87 -> RISC86 Micro-Op Translator
// Translates any predecoded x86 instruction into 1..7 clean internal uops
// (emitted in 1 cycle for 1-3 uop instructions, or 2 cycles for 4-7 uop ops
// via `step` input). Zero serial frontend hijacking!
// ============================================================================
module x86_uop_dec #(
  parameter bit SIMPLE_ONLY = 1'b0 // 1 -> Slot 1 fast decoder (<=2 uops only, omits serial/RMW/REP/DIV/CALL/RET)
) (
  input  logic                          valid_in,
  input  logic [31:0]                   pc,
  input  logic [31:0]                   next_pc,
  input  logic                          cs_d_mode,  // 1=32-bit CS, 0=16-bit CS
  input  logic                          ss_b_mode,  // 1=32-bit SS (ESP), 0=16-bit SS (SP)
  input  logic                          pfx_66,
  input  logic                          pfx_67,
  input  logic                          pfx_rep,
  input  logic                          pfx_f2,
  input  logic [2:0]                    seg_ovr,    // 0..5=ES..GS, 7=default
  input  logic                          is_0f,
  input  logic [7:0]                    op,
  input  logic                          has_modrm,
  input  logic [7:0]                    modrm,
  input  logic                          has_sib,
  input  logic [7:0]                    sib,
  input  logic [31:0]                   disp,
  input  logic [31:0]                   imm,
  // Branch prediction info attached to this instruction
  input  logic                          pred_taken,
  input  logic [31:0]                   pred_target,
  input  logic [x86_k62_pkg::BR_TAG_BITS-1:0] pred_br_tag,
  input  logic                          df_flag,    // architectural DF for REP string ops
  input  logic                          fpu_trap_nm,// CR0.EM || CR0.TS -> #NM on x87 D8..DF
  input  logic                          fpu_trap_fwait,// CR0.TS && CR0.MP -> #NM on FWAIT (9B)
  input  logic                          vm_mode,    // EFLAGS.VM && CR0.PE -> V86 mode (PUSHF/POPF IOPL check)
  input  logic                          tsc_trap,   // CR0.PE && CR4.TSD && CPL!=0 -> RDTSC #GP(0)
  input  logic                          mx_pipe1,   // FP pipe for the next MMX operation that both pipes can execute

  // Emits up to 7 uops statically; fetch_decode packs up to 3/cycle into UQ!
  output x86_k62_pkg::dec_uop_t         u [0:6],
  output logic [2:0]                    u_cnt       // 0..7
);
  import x86_k62_pkg::*;

  wire [1:0] mod   = modrm[7:6];
  wire [2:0] reg_f = modrm[5:3];
  wire [2:0] rm    = modrm[2:0];
  wire [1:0] ss    = sib[7:6];
  wire [2:0] idx_f = sib[5:3];
  wire [2:0] bas_f = sib[2:0];

  wire eff_op32    = SIMPLE_ONLY ? !pfx_66 : (cs_d_mode ^ pfx_66);
  wire eff_addr32  = SIMPLE_ONLY ? 1'b1    : (cs_d_mode ^ pfx_67);
  wire addr16      = !eff_addr32;
  wire [2:0] eff_ds_seg = (seg_ovr != 3'd7) ? seg_ovr : SEG_DS;

  // Addressing mode decode helper (supports BOTH 32-bit SIB & 16-bit ModR/M + default SS/DS!)
  logic        is_mem;
  logic        ea_has_base, ea_has_idx;
  logic [3:0]  ea_base, ea_idx;
  logic [1:0]  ea_scale;
  logic [31:0] ea_disp;
  logic [2:0]  ea_def_seg, eff_mrm_seg;

  always_comb begin
    is_mem      = has_modrm && (mod != 2'b11);
    ea_has_base = 1'b0;
    ea_has_idx  = 1'b0;
    ea_base     = REG_NONE;
    ea_idx      = REG_NONE;
    ea_scale    = 2'd0;
    ea_disp     = disp;
    ea_def_seg  = SEG_DS;
    if (is_mem) begin
      if (!SIMPLE_ONLY && addr16) begin
        case (rm)
          3'd0: begin ea_has_base = 1'b1; ea_base = REG_EBX; ea_has_idx = 1'b1; ea_idx = REG_ESI; end
          3'd1: begin ea_has_base = 1'b1; ea_base = REG_EBX; ea_has_idx = 1'b1; ea_idx = REG_EDI; end
          3'd2: begin ea_has_base = 1'b1; ea_base = REG_EBP; ea_has_idx = 1'b1; ea_idx = REG_ESI; ea_def_seg = SEG_SS; end
          3'd3: begin ea_has_base = 1'b1; ea_base = REG_EBP; ea_has_idx = 1'b1; ea_idx = REG_EDI; ea_def_seg = SEG_SS; end
          3'd4: begin ea_has_base = 1'b1; ea_base = REG_ESI; end
          3'd5: begin ea_has_base = 1'b1; ea_base = REG_EDI; end
          3'd6: begin
            if (mod != 2'b00) begin
              ea_has_base = 1'b1; ea_base = REG_EBP; ea_def_seg = SEG_SS;
            end
          end
          default: begin ea_has_base = 1'b1; ea_base = REG_EBX; end
        endcase
      end else if (has_sib) begin
        if (!(mod == 2'b00 && bas_f == 3'd5)) begin
          ea_has_base = 1'b1;
          ea_base     = {1'b0, bas_f};
          if (bas_f == 3'd4 || bas_f == 3'd5) ea_def_seg = SEG_SS;
        end
        if (idx_f != 3'd4) begin
          ea_has_idx = 1'b1;
          ea_idx     = {1'b0, idx_f};
          ea_scale   = ss;
        end
      end else begin
        if (!(mod == 2'b00 && rm == 3'd5)) begin
          ea_has_base = 1'b1;
          ea_base     = {1'b0, rm};
          if (rm == 3'd5) ea_def_seg = SEG_SS;
        end
      end
    end
    eff_mrm_seg = (seg_ovr != 3'd7) ? seg_ovr : ea_def_seg;
  end

  // Helper: map 3-bit reg field to (4-bit arch reg, hi8 flag) for W8/W16/W32
  function automatic logic [3:0] map_reg(input logic [2:0] r, input width_t w);
    return (w == W8) ? {2'b00, r[1:0]} : {1'b0, r};
  endfunction
  function automatic logic map_hi8(input logic [2:0] r, input width_t w);
    return (w == W8) && r[2];
  endfunction

  // Helper: ALU group 0..7 -> uop_op_t
  function automatic uop_op_t grp_alu_op(input logic [2:0] g);
    case (g)
      3'd0: return UOP_ADD;
      3'd1: return UOP_OR;
      3'd2: return UOP_ADC;
      3'd3: return UOP_SBB;
      3'd4: return UOP_AND;
      3'd5: return UOP_SUB;
      3'd6: return UOP_XOR;
      default: return UOP_CMP;
    endcase
  endfunction

  function automatic uop_op_t grp_sh_op(input logic [2:0] g);
    case (g)
      3'd0: return UOP_ROL;
      3'd1: return UOP_ROR;
      3'd2: return UOP_RCL;
      3'd3: return UOP_RCR;
      3'd4, 3'd6: return UOP_SHL;
      3'd5: return UOP_SHR;
      default: return UOP_SAR;
    endcase
  endfunction

  // Build blank template uop
  function automatic dec_uop_t mk_uop(input uop_op_t uop, input fu_t fu);
    dec_uop_t x;
    x = '0;
    x.valid        = 1'b1;
    x.op           = uop;
    x.fu           = fu;
    x.width        = W32;
    x.rs1          = REG_NONE;
    x.rs2          = REG_NONE;
    x.rd           = REG_NONE;
    x.pc           = pc;
    x.next_pc      = next_pc;
    x.pred_taken   = pred_taken;
    x.pred_target  = pred_target;
    x.pred_br_tag  = pred_br_tag;
    x.seg_id       = SEG_FLAT;
    x.addr16       = 1'b0;
    return x;
  endfunction

  // Build a Load uop into `dst` (auto-routes segment & addr16 for ModR/M vs Stack vs String!)
  function automatic dec_uop_t mk_ld(
    input logic [3:0] dst, input width_t w, input logic sext,
    input logic use_ea_reg, input logic [3:0] base_override, input logic [31:0] disp_override
  );
    dec_uop_t x;
    x          = mk_uop(UOP_LD, FU_LD);
    x.width    = w;
    x.rd       = dst;
    x.cc       = {3'd0, sext};
    if (use_ea_reg) begin
      x.has_base = 1'b1;
      x.rs1      = base_override;
      x.imm      = disp_override;
      if ((base_override == REG_ESP) || (base_override == REG_EBP)) begin
        x.seg_id = SEG_SS;
        x.addr16 = !ss_b_mode;
      end else if (base_override == REG_ESI) begin
        x.seg_id = eff_ds_seg;
        x.addr16 = addr16;
      end else begin
        x.seg_id = eff_mrm_seg;
        x.addr16 = addr16;
      end
    end else begin
      x.has_base = ea_has_base;
      x.rs1      = ea_base;
      x.has_idx  = ea_has_idx;
      x.rs2      = ea_idx;
      x.scale    = ea_scale;
      x.imm      = ea_disp;
      x.seg_id   = eff_mrm_seg;
      x.addr16   = addr16;
    end
    return x;
  endfunction

  // Build a Store uop from `val_reg` (supports 1-uop [base+disp] AND 1-uop [idx*scale+disp]!)
  // Only needs caller LEA when BOTH ea_has_base && ea_has_idx!
  function automatic dec_uop_t mk_st(
    input logic [3:0] val_reg, input logic val_hi8, input width_t w,
    input logic use_ea_reg, input logic [3:0] base_override, input logic [31:0] disp_override
  );
    dec_uop_t x;
    x          = mk_uop(UOP_ST, FU_ST);
    x.width    = w;
    x.rs2      = val_reg;
    x.rs2_hi8  = val_hi8;
    if (use_ea_reg) begin
      x.has_base = 1'b1;
      x.rs1      = base_override;
      x.imm      = disp_override;
      if (base_override == REG_ESP) begin
        x.seg_id = SEG_SS;
        x.addr16 = !ss_b_mode;
      end else if (base_override == REG_EDI) begin
        x.seg_id = SEG_ES;
        x.addr16 = addr16;
      end else begin
        x.seg_id = eff_mrm_seg;
        x.addr16 = addr16;
      end
    end else if (!ea_has_base && ea_has_idx) begin
      // 1-uop scaled-index store [idx*scale + disp] (sort8111, bits3, huff5000, emu3000!)
      x.has_base = 1'b0;
      x.has_idx  = 1'b1;
      x.rs1      = ea_idx;
      x.scale    = ea_scale;
      x.imm      = ea_disp;
      x.seg_id   = eff_mrm_seg;
      x.addr16   = addr16;
    end else begin
      x.has_base = ea_has_base;
      x.rs1      = ea_base;
      x.imm      = ea_disp;
      x.seg_id   = eff_mrm_seg;
      x.addr16   = addr16;
    end
    return x;
  endfunction

  // Build LEA into temp reg (cc[0]=1 -> 16-bit addr16 zero-extended EA wrap!)
  function automatic dec_uop_t mk_lea(input logic [3:0] dst);
    dec_uop_t x;
    x          = mk_uop(UOP_LEA, FU_ALU);
    x.rd       = dst;
    x.cc       = {3'd0, addr16};
    x.has_base = ea_has_base;
    x.rs1      = ea_base;
    x.has_idx  = ea_has_idx;
    x.rs2      = ea_idx;
    x.scale    = ea_scale;
    x.imm      = ea_disp;
    return x;
  endfunction

  // MMX opcode map (0F xx with operands mm, mm/m64): {valid, MXM_* function, 32-bit memory operand, operands swapped, function, element size}
  function automatic logic [9:0] mmx_tab(input logic [7:0] o);
    case (o)
      8'h60: return {4'b1110, MXM_UNPL,   W8};     // PUNPCKLBW
      8'h61: return {4'b1110, MXM_UNPL,   W16};    // PUNPCKLWD
      8'h62: return {4'b1110, MXM_UNPL,   W32};    // PUNPCKLDQ
      8'h63: return {4'b1100, MXM_PKSSWB, W16};    // PACKSSWB
      8'h64: return {4'b1001, MXA_CMPGT,  W8};     // PCMPGTB
      8'h65: return {4'b1001, MXA_CMPGT,  W16};    // PCMPGTW
      8'h66: return {4'b1001, MXA_CMPGT,  W32};    // PCMPGTD
      8'h67: return {4'b1100, MXM_PKUSWB, W16};    // PACKUSWB
      8'h68: return {4'b1100, MXM_UNPH,   W8};     // PUNPCKHBW
      8'h69: return {4'b1100, MXM_UNPH,   W16};    // PUNPCKHWD
      8'h6A: return {4'b1100, MXM_UNPH,   W32};    // PUNPCKHDQ
      8'h6B: return {4'b1100, MXM_PKSSDW, W32};    // PACKSSDW
      8'h74: return {4'b1000, MXA_CMPEQ,  W8};     // PCMPEQB
      8'h75: return {4'b1000, MXA_CMPEQ,  W16};    // PCMPEQW
      8'h76: return {4'b1000, MXA_CMPEQ,  W32};    // PCMPEQD
      8'hD1: return {4'b1100, MXM_SRL,    W16};    // PSRLW
      8'hD2: return {4'b1100, MXM_SRL,    W32};    // PSRLD
      8'hD3: return {4'b1100, MXM_SRL,    W64};    // PSRLQ
      8'hD5: return {4'b1100, MXM_MULL,   W16};    // PMULLW
      8'hD8: return {4'b1000, MXA_SUBUS,  W8};     // PSUBUSB
      8'hD9: return {4'b1000, MXA_SUBUS,  W16};    // PSUBUSW
      8'hDB: return {4'b1000, MXA_AND,    W32};    // PAND
      8'hDC: return {4'b1000, MXA_ADDUS,  W8};     // PADDUSB
      8'hDD: return {4'b1000, MXA_ADDUS,  W16};    // PADDUSW
      8'hDF: return {4'b1000, MXA_ANDN,   W32};    // PANDN
      8'hE1: return {4'b1100, MXM_SRA,    W16};    // PSRAW
      8'hE2: return {4'b1100, MXM_SRA,    W32};    // PSRAD
      8'hE5: return {4'b1100, MXM_MULH,   W16};    // PMULHW
      8'hE8: return {4'b1000, MXA_SUBS,   W8};     // PSUBSB
      8'hE9: return {4'b1000, MXA_SUBS,   W16};    // PSUBSW
      8'hEB: return {4'b1000, MXA_OR,     W32};    // POR
      8'hEC: return {4'b1000, MXA_ADDS,   W8};     // PADDSB
      8'hED: return {4'b1000, MXA_ADDS,   W16};    // PADDSW
      8'hEF: return {4'b1000, MXA_XOR,    W32};    // PXOR
      8'hF1: return {4'b1100, MXM_SLL,    W16};    // PSLLW
      8'hF2: return {4'b1100, MXM_SLL,    W32};    // PSLLD
      8'hF3: return {4'b1100, MXM_SLL,    W64};    // PSLLQ
      8'hF5: return {4'b1100, MXM_MADD,   W16};    // PMADDWD
      8'hF8: return {4'b1000, MXA_SUB,    W8};     // PSUBB
      8'hF9: return {4'b1000, MXA_SUB,    W16};    // PSUBW
      8'hFA: return {4'b1000, MXA_SUB,    W32};    // PSUBD
      8'hFC: return {4'b1000, MXA_ADD,    W8};     // PADDB
      8'hFD: return {4'b1000, MXA_ADD,    W16};    // PADDW
      8'hFE: return {4'b1000, MXA_ADD,    W32};    // PADDD
      default: return 10'd0;
    endcase
  endfunction

  width_t op_w, sp_w, addr_w;

  // Build ROB-head system uop (subop in imm[5:0], treg in [8:6], aux in [11:9],
  // is_mem=[12], op32=[13], addr32=[14], flag15=[15], imm16=[31:16])
  function automatic dec_uop_t mk_sys(
    input sys_subop_t subop, input logic [2:0] treg, input logic [2:0] aux,
    input logic mem_flag, input logic [15:0] imm16
  );
    dec_uop_t x;
    x       = mk_uop(UOP_SYS_OP, FU_SYS);
    x.width = op_w;
    x.imm   = {imm16, 1'b0, eff_addr32, eff_op32, mem_flag, aux, treg, subop};
    return x;
  endfunction

  // Segment load (selector in rs1, for LES..LGS in rs2)
  function automatic dec_uop_t mk_seg(input sys_subop_t subop, input logic [2:0] treg, input logic [2:0] seg);
    dec_uop_t x;
    x        = mk_sys(subop, treg, seg, 1'b0, 16'd0);
    x.op     = UOP_SEGLD;
    x.fu     = FU_ALU;
    x.seg_id = seg;
    return x;
  endfunction

  wire    need_lea = ea_has_base && ea_has_idx;
  wire [31:0] br_tgt_rel = eff_op32 ? (next_pc + imm) : {16'd0, next_pc[15:0] + imm[15:0]};
  wire [31:0] call_ret_ip = eff_op32 ? next_pc : {16'd0, next_pc[15:0]};
  always_comb begin
    logic [2:0]  n, d3, s3, lseg;
    logic [3:0]  bcc, r3, msrc, dsrc, tgt;
    logic [1:0]  fmt;
    logic [31:0] step_b;
    logic        bmod, sext, is_cmp, is_carry, is_copy;
    logic        by_cl, by_1, is_rot, is_rc, imm_nz;
    logic        sh_r_flg, sh_r_cf, sh_w_flg;
    logic [9:0]  mx;
    logic        mx_imm, mx_known;
    width_t      w, sw, cw, xw;
    uop_op_t     aop, sop, uop_un, uop_id;
    sys_subop_t  g6_op, g7_op;
    n = 3'd0; d3 = 3'd0; s3 = 3'd0; lseg = 3'd0;
    bcc = 4'd0; r3 = 4'd0; msrc = 4'd0; dsrc = 4'd0; tgt = 4'd0;
    fmt = 2'd0; step_b = 32'd0; mx = 10'd0; mx_imm = 1'b0; mx_known = 1'b0;
    bmod = 1'b0; sext = 1'b0; is_cmp = 1'b0; is_carry = 1'b0; is_copy = 1'b0;
    by_cl = 1'b0; by_1 = 1'b0; is_rot = 1'b0; is_rc = 1'b0; imm_nz = 1'b0;
    sh_r_flg = 1'b0; sh_r_cf = 1'b0; sh_w_flg = 1'b0;
    w = W32; sw = W32; cw = W32; xw = W32;
    aop = UOP_NOP; sop = UOP_NOP; uop_un = UOP_NOP; uop_id = UOP_NOP;
    g6_op = SYS_NOP; g7_op = SYS_NOP;
    for (int i = 0; i < 7; i++) u[i] = '0;
    u_cnt  = 3'd0;
    op_w   = eff_op32   ? W32 : W16;
    sp_w   = ss_b_mode  ? W32 : W16;
    addr_w = eff_addr32 ? W32 : W16;

    if (valid_in) begin
      if (is_0f) begin
        // ====================================================================
        // 0F xx Two-Byte Opcodes
        // ====================================================================
        casez (op)
          8'h00: if (!SIMPLE_ONLY) begin // 0F 00 Group 6: SLDT/STR/LLDT/LTR/VERR/VERW
            case (reg_f)
              3'd0, 3'd1: begin // SLDT (/0), STR (/1)
                if (is_mem) begin
                  u[0] = mk_lea(REG_T0);
                  u[1] = mk_sys((reg_f == 3'd0) ? SYS_SLDT : SYS_STR, 3'd0, 3'd0, 1'b1, 16'd0);
                  u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
                  u_cnt = 3'd2;
                end else begin
                  u[0]  = mk_sys((reg_f == 3'd0) ? SYS_SLDT : SYS_STR, rm, 3'd0, 1'b0, 16'd0);
                  u_cnt = 3'd1;
                end
              end
              3'd2, 3'd3, 3'd4, 3'd5: begin // LLDT (/2), LTR (/3), VERR (/4), VERW (/5)
                g6_op = (reg_f == 3'd2) ? SYS_LLDT : (reg_f == 3'd3) ? SYS_LTR :
                        (reg_f == 3'd4) ? SYS_VERR : SYS_VERW;
                if (is_mem) begin
                  u[0] = mk_ld(REG_T0, W16, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1] = mk_sys(g6_op, 3'd0, 3'd0, 1'b0, 16'd0);
                  u[1].rs1 = REG_T0;
                  u_cnt = 3'd2;
                end else begin
                  u[0] = mk_sys(g6_op, 3'd0, 3'd0, 1'b0, 16'd0);
                  u[0].rs1 = {1'b0, rm};
                  u_cnt = 3'd1;
                end
              end
              default: begin
                u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
              end
            endcase
          end

          8'h01: if (!SIMPLE_ONLY) begin // 0F 01 Group 7: SGDT/SIDT/LGDT/LIDT/SMSW/LMSW/INVLPG
            case (reg_f)
              3'd0, 3'd1, 3'd2, 3'd3, 3'd7: begin // SGDT/SIDT/LGDT/LIDT/INVLPG (memory only!)
                g7_op = (reg_f == 3'd0) ? SYS_SGDT_LIM : (reg_f == 3'd1) ? SYS_SIDT_LIM :
                        (reg_f == 3'd2) ? SYS_LGDT     : (reg_f == 3'd3) ? SYS_LIDT : SYS_INVLPG;
                if (!is_mem) begin
                  u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
                end else begin
                  u[0] = mk_lea(REG_T0);
                  u[1] = mk_sys(g7_op, 3'd0, 3'd0, 1'b1, 16'd0);
                  u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
                  u_cnt = 3'd2;
                end
              end
              3'd4: begin // SMSW r/m16
                if (is_mem) begin
                  u[0] = mk_lea(REG_T0);
                  u[1] = mk_sys(SYS_SMSW, 3'd0, 3'd0, 1'b1, 16'd0);
                  u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
                  u_cnt = 3'd2;
                end else begin
                  u[0]  = mk_sys(SYS_SMSW, rm, 3'd0, 1'b0, 16'd0);
                  u_cnt = 3'd1;
                end
              end
              3'd6: begin // LMSW r/m16
                if (is_mem) begin
                  u[0] = mk_ld(REG_T0, W16, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1] = mk_sys(SYS_LMSW, 3'd0, 3'd0, 1'b0, 16'd0);
                  u[1].rs1 = REG_T0;
                  u_cnt = 3'd2;
                end else begin
                  u[0] = mk_sys(SYS_LMSW, 3'd0, 3'd0, 1'b0, 16'd0);
                  u[0].rs1 = {1'b0, rm};
                  u_cnt = 3'd1;
                end
              end
              default: begin
                u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
              end
            endcase
          end

          8'h02, 8'h03: if (!SIMPLE_ONLY) begin // 0F 02 LAR / 0F 03 LSL r, r/m16
            if (is_mem) begin
              u[0] = mk_ld(REG_T0, W16, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1] = mk_sys((op == 8'h02) ? SYS_LAR : SYS_LSL, reg_f, 3'd0, 1'b0, 16'd0);
              u[1].rs1 = REG_T0;
              u_cnt = 3'd2;
            end else begin
              u[0] = mk_sys((op == 8'h02) ? SYS_LAR : SYS_LSL, reg_f, 3'd0, 1'b0, 16'd0);
              u[0].rs1 = {1'b0, rm};
              u_cnt = 3'd1;
            end
          end

          8'h06: if (!SIMPLE_ONLY) begin // 0F 06 CLTS
            u[0] = mk_sys(SYS_CLTS, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
          end

          8'h08, 8'h09: if (!SIMPLE_ONLY) begin // 0F 08 INVD / 0F 09 WBINVD
            u[0] = mk_sys((op == 8'h08) ? SYS_INVD : SYS_WBINVD, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
          end

          8'h0B: if (!SIMPLE_ONLY) begin // 0F 0B UD2
            u[0]     = mk_uop(UOP_FAULT, FU_SYS);
            u[0].imm = {27'd0, EXC_UD};
            u_cnt    = 3'd1;
          end

          8'h1F: begin // 0F 1F /0 Multi-byte NOP r/m
            u[0]  = mk_uop(UOP_NOP, FU_ALU);
            u_cnt = 3'd1;
          end

          8'h20, 8'h22: if (!SIMPLE_ONLY) begin // 0F 20 MOV r32, CRn / 0F 22 MOV CRn, r32
            if (!(reg_f inside {3'd0, 3'd2, 3'd3, 3'd4})) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
            end else begin
              u[0] = mk_sys((op == 8'h20) ? SYS_MOV_FRM_CR : SYS_MOV_TO_CR, rm, reg_f, 1'b0, 16'd0);
              if (op == 8'h22) u[0].rs1 = {1'b0, rm};
              u_cnt = 3'd1;
            end
          end

          8'h21, 8'h23: if (!SIMPLE_ONLY) begin // 0F 21 MOV r32, DRn / 0F 23 MOV DRn, r32
            u[0] = mk_sys((op == 8'h21) ? SYS_MOV_FRM_DR : SYS_MOV_TO_DR, rm, reg_f, 1'b0, 16'd0);
            if (op == 8'h23) u[0].rs1 = {1'b0, rm};
            u_cnt = 3'd1;
          end

          8'h30: if (!SIMPLE_ONLY) begin // 0F 30 WRMSR
            u[0] = mk_sys(SYS_WRMSR, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
          end

          8'h31: if (!SIMPLE_ONLY) begin // 0F 31 RDTSC (v6.4: 2-uop OoO ALU2 when !tsc_trap -> 0 flush!)
            if (tsc_trap) begin
              u[0] = mk_sys(SYS_RDTSC, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
            end else begin
              u[0] = mk_uop(UOP_FP_FNSTCW, FU_ALU); u[0].cc = 4'd3; u[0].rd = REG_EAX;
              u[1] = mk_uop(UOP_FP_FNSTCW, FU_ALU); u[1].cc = 4'd4; u[1].rs1 = REG_EAX; u[1].rd = REG_EDX;
              u_cnt = 3'd2;
            end
          end

          8'h32: if (!SIMPLE_ONLY) begin // 0F 32 RDMSR
            u[0] = mk_sys(SYS_RDMSR, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
          end

          8'b0100_????: begin // 0F 40..4F CMOVcc r, r/m (reuses predicated UOP_MOV!)
            if (!is_mem) begin
              u[0]             = mk_uop(UOP_MOV, FU_ALU);
              u[0].width       = op_w;
              u[0].rs1         = {1'b0, reg_f};
              u[0].rs2         = {1'b0, rm};
              u[0].rd          = {1'b0, reg_f};
              u[0].is_pred     = 1'b1;
              u[0].cc          = op[3:0];
              u[0].reads_flags = (op[3:1] != 3'd1);
              u[0].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
              u_cnt            = 3'd1;
            end else begin
              u[0]             = mk_ld(REG_T0, op_w, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]             = mk_uop(UOP_MOV, FU_ALU);
              u[1].width       = op_w;
              u[1].rs1         = {1'b0, reg_f};
              u[1].rs2         = REG_T0;
              u[1].rd          = {1'b0, reg_f};
              u[1].is_pred     = 1'b1;
              u[1].cc          = op[3:0];
              u[1].reads_flags = (op[3:1] != 3'd1);
              u[1].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
              u_cnt            = 3'd2;
            end
          end

          8'b1000_????: if (!SIMPLE_ONLY) begin // 0F 80..8F Jcc rel32/rel16
            u[0]             = mk_uop(UOP_JCC, FU_BR);
            u[0].reads_flags = (op[3:1] != 3'd1);
            u[0].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
            u[0].cc          = op[3:0];
            u[0].imm         = br_tgt_rel;
            u[0].is_branch   = 1'b1;
            u_cnt            = 3'd1;
          end

          8'b1001_????: begin // 0F 90..9F SETcc r/m8
            if (!is_mem) begin
              u[0]             = mk_uop(UOP_SETCC, FU_ALU);
              u[0].width       = W8;
              u[0].reads_flags = (op[3:1] != 3'd1);
              u[0].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
              u[0].cc          = op[3:0];
              u[0].rs1         = map_reg(rm, W8);
              u[0].rd          = map_reg(rm, W8);
              u[0].rd_hi8      = map_hi8(rm, W8);
              u_cnt            = 3'd1;
            end else if (!SIMPLE_ONLY) begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]             = mk_uop(UOP_SETCC, FU_ALU);
              u[n].width       = W8;
              u[n].reads_flags = (op[3:1] != 3'd1);
              u[n].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
              u[n].cc          = op[3:0];
              u[n].rd          = REG_T0;
              n++;
              u[n]             = mk_st(REG_T0, 1'b0, W8, need_lea, REG_T2, 32'd0);
              n++;
              u_cnt            = n;
            end
          end

          8'hA0, 8'hA8: if (!SIMPLE_ONLY) begin // 0F A0 PUSH FS / 0F A8 PUSH GS (v6.4: OoO ALU2 + ST + SUB ESP!)
            u[0]         = mk_uop(UOP_FP_FNSTCW, FU_ALU);
            u[0].cc      = 4'd1; u[0].width = W32; u[0].seg_id = (op == 8'hA0) ? SEG_FS : SEG_GS; u[0].rd = REG_T0;
            u[1]         = mk_st(REG_T0, 1'b0, op_w, 1'b1, REG_ESP, (op_w == W16) ? -32'd2 : -32'd4);
            u[2]         = mk_uop(UOP_SUB, FU_ALU);
            u[2].width   = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP;
            u[2].use_imm = 1'b1; u[2].imm = (op_w == W16) ? 32'd2 : 32'd4;
            u_cnt        = 3'd3;
          end
          8'hA1, 8'hA9: if (!SIMPLE_ONLY) begin // 0F A1 POP FS / 0F A9 POP GS
            // The increment of ESP comes last: a segment fault (or a descriptor-cache miss) restarts or replaces the whole instruction
            u[0]         = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);
            u[1]         = mk_seg(SYS_POP_SEG, 3'd0, (op == 8'hA1) ? SEG_FS : SEG_GS);
            u[1].rs1     = REG_T0;
            u[2]         = mk_uop(UOP_ADD, FU_ALU);
            u[2].width   = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP;
            u[2].use_imm = 1'b1; u[2].imm = (op_w == W16) ? 32'd2 : 32'd4;
            u_cnt        = 3'd3;
          end
          8'hA2: if (!SIMPLE_ONLY) begin // 0F A2 CPUID
            u[0] = mk_sys(SYS_CPUID, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
          end

          8'hA3, 8'hAB, 8'hB3, 8'hBB: if (!SIMPLE_ONLY) begin // BT / BTS / BTR / BTC r/m, r
            bcc  = (op == 8'hA3) ? 4'd4 : (op == 8'hAB) ? 4'd5 : (op == 8'hB3) ? 4'd6 : 4'd7;
            bmod = (op != 8'hA3);
            if (!is_mem) begin
              u[0]           = mk_uop(UOP_CDQ, FU_ALU);
              u[0].width     = op_w;
              u[0].cc        = bcc;
              u[0].rs1       = {1'b0, rm};
              u[0].rs2       = {1'b0, reg_f};
              u[0].rd        = bmod ? {1'b0, rm} : REG_NONE;
              u[0].writes_cf = 1'b1;
              u_cnt          = 3'd1;
            end else if (!SIMPLE_ONLY) begin
              n = 3'd0;
              u[n] = mk_lea(REG_T2); n++;
              if (op_w == W16) begin
                u[n]       = mk_uop(UOP_MOVSX, FU_ALU);
                u[n].width = W16; u[n].rs2 = {1'b0, reg_f}; u[n].rd = REG_T1; n++;
                u[n]       = mk_uop(UOP_SAR, FU_ALU);
                u[n].width = W32; u[n].rs1 = REG_T1; u[n].rd = REG_T1; u[n].use_imm = 1'b1; u[n].imm = 32'd4; n++;
                u[n]       = mk_uop(UOP_LEA, FU_ALU);
                u[n].rd = REG_T2; u[n].has_base = 1'b1; u[n].rs1 = REG_T2; u[n].has_idx = 1'b1; u[n].rs2 = REG_T1; u[n].scale = 2'd1; n++;
              end else begin
                u[n]       = mk_uop(UOP_SAR, FU_ALU);
                u[n].width = W32; u[n].rs1 = {1'b0, reg_f}; u[n].rd = REG_T1; u[n].use_imm = 1'b1; u[n].imm = 32'd5; n++;
                u[n]       = mk_uop(UOP_LEA, FU_ALU);
                u[n].rd = REG_T2; u[n].has_base = 1'b1; u[n].rs1 = REG_T2; u[n].has_idx = 1'b1; u[n].rs2 = REG_T1; u[n].scale = 2'd2; n++;
              end
              u[n]           = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_T2, 32'd0); n++;
              u[n]           = mk_uop(UOP_CDQ, FU_ALU);
              u[n].width     = op_w; u[n].cc = bcc;
              u[n].rs1       = REG_T0; u[n].rs2 = {1'b0, reg_f};
              u[n].rd        = bmod ? REG_T0 : REG_NONE;
              u[n].writes_cf = 1'b1; n++;
              if (bmod) begin
                u[n] = mk_st(REG_T0, 1'b0, op_w, 1'b1, REG_T2, 32'd0); n++;
              end
              u_cnt = n;
            end
          end

          8'hA4, 8'hAC: if (!SIMPLE_ONLY) begin // SHLD / SHRD r/m, r, imm8
            sop = (op == 8'hA4) ? UOP_SHL : UOP_SHR;
            if (!is_mem) begin
              u[0]              = mk_uop(sop, FU_ALU);
              u[0].width        = op_w;
              u[0].has_base     = 1'b1;
              u[0].rs1          = {1'b0, rm};
              u[0].rs2          = {1'b0, reg_f};
              u[0].rd           = {1'b0, rm};
              u[0].imm          = imm;
              u[0].reads_flags  = 1'b1;
              u[0].reads_cf     = 1'b1;
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u_cnt             = 3'd1;
            end else if (!SIMPLE_ONLY) begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_ld(REG_T0, op_w, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n]              = mk_uop(sop, FU_ALU);
              u[n].width        = op_w;
              u[n].has_base     = 1'b1;
              u[n].rs1          = REG_T0;
              u[n].rs2          = {1'b0, reg_f};
              u[n].rd           = REG_T1;
              u[n].imm          = imm;
              u[n].reads_flags  = 1'b1;
              u[n].reads_cf     = 1'b1;
              u[n].writes_flags = 1'b1;
              u[n].writes_cf    = 1'b1; n++;
              u[n]              = mk_st(REG_T1, 1'b0, op_w, need_lea, REG_T2, 32'd0); n++;
              u_cnt             = n;
            end
          end

          8'hA5, 8'hAD: if (!SIMPLE_ONLY) begin // SHLD / SHRD r/m, r, CL (via DIV_PREP + Port 1)
            sop = (op == 8'hA5) ? UOP_SHLD_CL : UOP_SHRD_CL;
            if (!is_mem) begin
              u[0]              = mk_uop(UOP_DIV_PREP, FU_MUL);
              u[0].rs1          = REG_ECX;
              u[1]              = mk_uop(sop, FU_MUL);
              u[1].width        = op_w;
              u[1].rs1          = {1'b0, rm};
              u[1].rs2          = {1'b0, reg_f};
              u[1].rd           = {1'b0, rm};
              u[1].reads_flags  = 1'b1;
              u[1].reads_cf     = 1'b1;
              u[1].writes_flags = 1'b1;
              u[1].writes_cf    = 1'b1;
              u_cnt             = 3'd2;
            end else begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_ld(REG_T0, op_w, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n]              = mk_uop(UOP_DIV_PREP, FU_MUL);
              u[n].rs1          = REG_ECX; n++;
              u[n]              = mk_uop(sop, FU_MUL);
              u[n].width        = op_w;
              u[n].rs1          = REG_T0;
              u[n].rs2          = {1'b0, reg_f};
              u[n].rd           = REG_T1;
              u[n].reads_flags  = 1'b1;
              u[n].reads_cf     = 1'b1;
              u[n].writes_flags = 1'b1;
              u[n].writes_cf    = 1'b1; n++;
              u[n]              = mk_st(REG_T1, 1'b0, op_w, need_lea, REG_T2, 32'd0); n++;
              u_cnt             = n;
            end
          end

          8'hAF: if (!SIMPLE_ONLY) begin // IMUL r, r/m
            if (!is_mem) begin
              u[0]              = mk_uop(UOP_IMUL, FU_MUL);
              u[0].width        = op_w;
              u[0].rs1          = {1'b0, reg_f};
              u[0].rs2          = {1'b0, rm};
              u[0].rd           = {1'b0, reg_f};
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u[0].reads_flags  = 1'b1;
              u_cnt             = 3'd1;
            end else begin
              u[0]              = mk_ld(REG_T0, op_w, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]              = mk_uop(UOP_IMUL, FU_MUL);
              u[1].width        = op_w;
              u[1].rs1          = {1'b0, reg_f};
              u[1].rs2          = REG_T0;
              u[1].rd           = {1'b0, reg_f};
              u[1].writes_flags = 1'b1;
              u[1].writes_cf    = 1'b1;
              u[1].reads_flags  = 1'b1;
              u_cnt             = 3'd2;
            end
          end

          8'hB0, 8'hB1: if (!SIMPLE_ONLY) begin // CMPXCHG r/m, r (branchless predicated!)
            cw = op[0] ? op_w : W8;
            if (!is_mem) begin
              u[0]              = mk_uop(UOP_CMP, FU_ALU);
              u[0].width        = cw;
              u[0].rs1          = REG_EAX;
              u[0].rs2          = map_reg(rm, cw);
              u[0].rs2_hi8      = map_hi8(rm, cw);
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u[1]              = mk_uop(UOP_MOV, FU_ALU);
              u[1].width        = cw;
              u[1].rs2          = map_reg(rm, cw);
              u[1].rs2_hi8      = map_hi8(rm, cw);
              u[1].rd           = REG_T0;
              u[2]              = mk_uop(UOP_MOV, FU_ALU);
              u[2].width        = cw;
              u[2].rs1          = map_reg(rm, cw);
              u[2].rs1_hi8      = map_hi8(rm, cw);
              u[2].rs2          = map_reg(reg_f, cw);
              u[2].rs2_hi8      = map_hi8(reg_f, cw);
              u[2].rd           = map_reg(rm, cw);
              u[2].rd_hi8       = map_hi8(rm, cw);
              u[2].is_pred      = 1'b1;
              u[2].cc           = 4'd4; // JE (ZF==1)
              u[2].reads_flags  = 1'b1;
              u[3]              = mk_uop(UOP_MOV, FU_ALU);
              u[3].width        = cw;
              u[3].rs1          = REG_EAX;
              u[3].rs2          = REG_T0;
              u[3].rd           = REG_EAX;
              u[3].is_pred      = 1'b1;
              u[3].cc           = 4'd5; // JNE (ZF==0)
              u[3].reads_flags  = 1'b1;
              u_cnt             = 3'd4;
            end else begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_ld(REG_T0, cw, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n]              = mk_uop(UOP_CMP, FU_ALU);
              u[n].width        = cw;
              u[n].rs1          = REG_EAX;
              u[n].rs2          = REG_T0;
              u[n].writes_flags = 1'b1;
              u[n].writes_cf    = 1'b1; n++;
              u[n]              = mk_uop(UOP_MOV, FU_ALU);
              u[n].width        = cw;
              u[n].rs1          = REG_T0;
              u[n].rs2          = map_reg(reg_f, cw);
              u[n].rs2_hi8      = map_hi8(reg_f, cw);
              u[n].rd           = REG_T1;
              u[n].is_pred      = 1'b1;
              u[n].cc           = 4'd4; // JE
              u[n].reads_flags  = 1'b1; n++;
              u[n]              = mk_st(REG_T1, 1'b0, cw, need_lea, REG_T2, 32'd0); n++;
              u[n]              = mk_uop(UOP_MOV, FU_ALU);
              u[n].width        = cw;
              u[n].rs1          = REG_EAX;
              u[n].rs2          = REG_T0;
              u[n].rd           = REG_EAX;
              u[n].is_pred      = 1'b1;
              u[n].cc           = 4'd5; // JNE
              u[n].reads_flags  = 1'b1; n++;
              u_cnt             = n;
            end
          end

          8'hB2, 8'hB4, 8'hB5: if (!SIMPLE_ONLY) begin // LSS / LFS / LGS r, m16:16/32
            if (!is_mem) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
            end else begin
              lseg = (op == 8'hB2) ? SEG_SS : (op == 8'hB4) ? SEG_FS : SEG_GS;
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_ld(REG_T0, op_w, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n] = mk_ld(REG_T1, W16,  1'b0, need_lea, REG_T2, (op_w == W16) ? 32'd2 : 32'd4);
              if (!need_lea) u[n].imm = ea_disp + ((op_w == W16) ? 32'd2 : 32'd4);
              n++;
              u[n] = mk_seg(SYS_LOAD_FAR, reg_f, lseg);
              u[n].rs1 = REG_T0; u[n].rs2 = REG_T1; n++;
              u[n]       = mk_uop((op_w == W16) ? UOP_MERGE_WORD : UOP_MOV, FU_ALU);
              u[n].width = op_w; u[n].rs1 = (op_w == W16) ? {1'b0, reg_f} : REG_NONE; u[n].rs2 = REG_T0; u[n].rd = {1'b0, reg_f}; n++;
              u_cnt = n;
            end
          end

          8'hB6, 8'hB7, 8'hBE, 8'hBF: begin // MOVZX / MOVSX r32/r16, r/m8 or r/m16
            sw   = op[0] ? W16 : W8;
            sext = op[3]; // BE/BF = sign-extend
            if (!is_mem) begin
              u[0]         = mk_uop(sext ? UOP_MOVSX : UOP_MOVZX, FU_ALU);
              u[0].width   = sw;
              u[0].cc      = {3'd0, (op_w == W16)};
              u[0].rs1     = (op_w == W16) ? {1'b0, reg_f} : REG_NONE;
              u[0].rs2     = map_reg(rm, sw);
              u[0].rs2_hi8 = map_hi8(rm, sw);
              u[0].rd      = {1'b0, reg_f};
              u_cnt        = 3'd1;
            end else if (op_w == W16) begin
              u[0]         = mk_ld(REG_T0, sw, sext, 1'b0, REG_NONE, 32'd0);
              u[1]         = mk_uop(UOP_MERGE_WORD, FU_ALU);
              u[1].width   = W16;
              u[1].rs1     = {1'b0, reg_f};
              u[1].rs2     = REG_T0;
              u[1].rd      = {1'b0, reg_f};
              u_cnt        = 3'd2;
            end else begin
              // Single 1-uop Load directly into 32-bit dest!
              u[0]  = mk_ld({1'b0, reg_f}, sw, sext, 1'b0, REG_NONE, 32'd0);
              u_cnt = 3'd1;
            end
          end

          8'hBA: if (!SIMPLE_ONLY) begin // Group 8: /4 BT, /5 BTS, /6 BTR, /7 BTC r/m, imm8 (/0..3 -> #UD!)
            if (!reg_f[2]) begin
              if (!SIMPLE_ONLY) begin
                u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
              end
            end else begin
              bcc  = {2'b01, reg_f[1:0]}; // 4=BT, 5=BTS, 6=BTR, 7=BTC
              bmod = (reg_f[1:0] != 2'd0);
              if (!is_mem) begin
                u[0]           = mk_uop(UOP_CDQ, FU_ALU);
                u[0].width     = op_w;
                u[0].cc        = bcc;
                u[0].rs1       = {1'b0, rm};
                u[0].use_imm   = 1'b1;
                u[0].imm       = imm;
                u[0].rd        = bmod ? {1'b0, rm} : REG_NONE;
                u[0].writes_cf = 1'b1;
                u_cnt          = 3'd1;
              end else if (!SIMPLE_ONLY) begin
                n = 3'd0;
                if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                u[n]           = mk_ld(REG_T0, op_w, 1'b0, need_lea, REG_T2, 32'd0); n++;
                u[n]           = mk_uop(UOP_CDQ, FU_ALU);
                u[n].width     = op_w; u[n].cc = bcc;
                u[n].rs1       = REG_T0; u[n].use_imm = 1'b1; u[n].imm = imm;
                u[n].rd        = bmod ? REG_T0 : REG_NONE;
                u[n].writes_cf = 1'b1; n++;
                if (bmod) begin
                  u[n] = mk_st(REG_T0, 1'b0, op_w, need_lea, REG_T2, 32'd0); n++;
                end
                u_cnt = n;
              end
            end
          end

          8'hBC, 8'hBD: if (!SIMPLE_ONLY) begin // BSF / BSR r, r/m
            bcc = (op == 8'hBC) ? 4'd1 : 4'd2;
            if (!is_mem) begin
              u[0]              = mk_uop(UOP_CDQ, FU_ALU);
              u[0].width        = op_w;
              u[0].cc           = bcc;
              u[0].rs1          = {1'b0, reg_f};
              u[0].rs2          = {1'b0, rm};
              u[0].rd           = {1'b0, reg_f};
              u[0].reads_flags  = 1'b1;
              u[0].writes_flags = 1'b1;
              u_cnt             = 3'd1;
            end else begin
              u[0]              = mk_ld(REG_T0, op_w, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]              = mk_uop(UOP_CDQ, FU_ALU);
              u[1].width        = op_w;
              u[1].cc           = bcc;
              u[1].rs1          = {1'b0, reg_f};
              u[1].rs2          = REG_T0;
              u[1].rd           = {1'b0, reg_f};
              u[1].reads_flags  = 1'b1;
              u[1].writes_flags = 1'b1;
              u_cnt             = 3'd2;
            end
          end

          8'hC0, 8'hC1: if (!SIMPLE_ONLY) begin // XADD r/m, r (dst written LAST so xadd r,r = 2*r!)
            xw = op[0] ? op_w : W8;
            if (!is_mem) begin
              u[0]              = mk_uop(UOP_ADD, FU_ALU);
              u[0].width        = xw;
              u[0].rs1          = map_reg(rm, xw);
              u[0].rs1_hi8      = map_hi8(rm, xw);
              u[0].rs2          = map_reg(reg_f, xw);
              u[0].rs2_hi8      = map_hi8(reg_f, xw);
              u[0].rd           = REG_T0;
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u[1]              = mk_uop(UOP_MOV, FU_ALU);
              u[1].width        = xw;
              u[1].rs1          = map_reg(reg_f, xw);
              u[1].rs1_hi8      = map_hi8(reg_f, xw);
              u[1].rs2          = map_reg(rm, xw);
              u[1].rs2_hi8      = map_hi8(rm, xw);
              u[1].rd           = map_reg(reg_f, xw);
              u[1].rd_hi8       = map_hi8(reg_f, xw);
              u[2]              = mk_uop(UOP_MOV, FU_ALU);
              u[2].width        = xw;
              u[2].rs1          = map_reg(rm, xw);
              u[2].rs1_hi8      = map_hi8(rm, xw);
              u[2].rs2          = REG_T0;
              u[2].rd           = map_reg(rm, xw);
              u[2].rd_hi8       = map_hi8(rm, xw);
              u_cnt             = 3'd3;
            end else begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_ld(REG_T0, xw, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n]              = mk_uop(UOP_ADD, FU_ALU);
              u[n].width        = xw;
              u[n].rs1          = REG_T0;
              u[n].rs2          = map_reg(reg_f, xw);
              u[n].rs2_hi8      = map_hi8(reg_f, xw);
              u[n].rd           = REG_T1;
              u[n].writes_flags = 1'b1;
              u[n].writes_cf    = 1'b1; n++;
              u[n]              = mk_st(REG_T1, 1'b0, xw, need_lea, REG_T2, 32'd0); n++;
              u[n]              = mk_uop(UOP_MOV, FU_ALU);
              u[n].width        = xw;
              u[n].rs1          = map_reg(reg_f, xw);
              u[n].rs1_hi8      = map_hi8(reg_f, xw);
              u[n].rs2          = REG_T0;
              u[n].rd           = map_reg(reg_f, xw);
              u[n].rd_hi8       = map_hi8(reg_f, xw); n++;
              u_cnt             = n;
            end
          end

          8'hC7: if (!SIMPLE_ONLY) begin // 0F C7 /1 CMPXCHG8B m64
            if (is_mem && (reg_f == 3'd1)) begin
              u[0]        = mk_lea(REG_T2);
              u[1]        = mk_sys(SYS_CMPXCHG8B, 3'd0, 3'd0, 1'b1, 16'd0);
              u[1].rs1    = REG_T2;
              u[1].seg_id = eff_mrm_seg;
              u[1].addr16 = addr16;
              u_cnt       = 3'd2;
            end else begin
              u[0]     = mk_uop(UOP_FAULT, FU_SYS);
              u[0].imm = {27'd0, EXC_UD};
              u_cnt    = 3'd1;
            end
          end

          8'b1100_1???: if (!SIMPLE_ONLY) begin // 0F C8..CF BSWAP r32
            u[0]       = mk_uop(UOP_CDQ, FU_ALU);
            u[0].width = W32;
            u[0].cc    = 4'd3;
            u[0].rs1   = {1'b0, op[2:0]};
            u[0].rd    = {1'b0, op[2:0]};
            u_cnt      = 3'd1;
          end

          default: if (!SIMPLE_ONLY) begin
            // MMX: registers are the significands of x87 R0..R7 (absolute numbers); fp_pop = 3 makes rename set TOP := 0
            mx       = mmx_tab(op);
            mx_imm   = !is_mem && ((op == 8'h71) || (op == 8'h72) || (op == 8'h73)) &&
                       ((reg_f == 3'd2) || ((reg_f == 3'd4) && (op != 8'h73)) || (reg_f == 3'd6));
            mx_known = mx[9] || mx_imm || (op inside {8'h6E, 8'h6F, 8'h77, 8'h7E, 8'h7F});
            if (!mx_known) begin
              u[0]     = mk_uop(UOP_FAULT, FU_SYS);
              u[0].imm = {27'd0, EXC_UD};
              u_cnt    = 3'd1;
            end else if (fpu_trap_nm) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_NM}; u_cnt = 3'd1;
            end else if (op == 8'h77) begin // EMMS (this design keeps no x87 tag word)
              u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
            end else if (mx_imm) begin // PSRLx / PSRAx / PSLLx mm, imm8
              u[0]            = mk_uop(mx_pipe1 ? UOP_MMX_M : UOP_MMX_A, FU_FP);
              u[0].scale      = 2'd1;
              u[0].cc         = (reg_f == 3'd2) ? MXM_SRL : (reg_f == 3'd4) ? MXM_SRA : MXM_SLL;
              u[0].width      = (op == 8'h71) ? W16 : (op == 8'h72) ? W32 : W64;
              u[0].use_imm    = 1'b1; u[0].imm = {24'd0, imm[7:0]};
              u[0].fp_src1_en = 1'b1; u[0].fp_src1_st = rm;
              u[0].fp_dst_en  = 1'b1; u[0].fp_dst_st  = rm; u[0].fp_pop = 2'd3;
              u_cnt           = 3'd1;
            end else if (mx[9]) begin // two-operand form
              n = 3'd0;
              if (is_mem) begin
                u[n]            = mk_ld(REG_NONE, W32, 1'b0, 1'b0, REG_NONE, 32'd0);
                u[n].op         = UOP_LD_FP; u[n].cc = mx[7] ? 4'd6 : 4'd5; // raw 32 / raw 64 bits -> FP_T
                u[n].fp_dst_en  = 1'b1; u[n].fp_dst_tmp = 1'b1; n++;
              end
              u[n]              = mk_uop((mx_pipe1 || (mx[8] && (mx[5:2] <= MXM_MADD))) ? UOP_MMX_M : UOP_MMX_A, FU_FP);
              u[n].scale        = {1'b0, mx[8]};
              u[n].cc           = mx[5:2];
              u[n].width        = width_t'(mx[1:0]);
              u[n].fp_src1_en   = 1'b1; u[n].fp_src2_en = 1'b1;
              if (mx[6]) begin  // PCMPGT computes src - dst
                u[n].fp_src1_tmp = is_mem; u[n].fp_src1_st = is_mem ? 3'd0 : rm; u[n].fp_src2_st = reg_f;
              end else begin
                u[n].fp_src2_tmp = is_mem; u[n].fp_src2_st = is_mem ? 3'd0 : rm; u[n].fp_src1_st = reg_f;
              end
              if (!is_mem && (reg_f == rm) && !mx[8] && (mx[5:2] inside {MXA_XOR, MXA_ANDN, MXA_SUB, MXA_SUBS, MXA_SUBUS, MXA_CMPGT, MXA_CMPEQ})) begin
                // result does not depend on the register: 0 (all ones for PCMPEQ), no source operand to wait for
                u[n].cc         = (mx[5:2] == MXA_CMPEQ) ? MXA_ONES : MXA_ZERO;
                u[n].fp_src1_en = 1'b0; u[n].fp_src2_en = 1'b0;
              end
              u[n].fp_dst_en    = 1'b1; u[n].fp_dst_st = reg_f; u[n].fp_pop = 2'd3; n++;
              u_cnt             = n;
            end else if ((op == 8'h6E) || (op == 8'h6F)) begin // MOVD mm, r/m32 / MOVQ mm, mm/m64
              if (is_mem) begin
                u[0]            = mk_ld(REG_NONE, W32, 1'b0, 1'b0, REG_NONE, 32'd0);
                u[0].op         = UOP_LD_FP; u[0].cc = op[0] ? 4'd5 : 4'd6;
              end else begin
                u[0]            = mk_uop((op[0] && mx_pipe1) ? UOP_MMX_M : UOP_MMX_A, FU_FP);
                u[0].cc         = op[0] ? MXA_MOV : MXA_MOVD;
                u[0].fp_src2_en = op[0]; u[0].fp_src2_st = rm;
                if (!op[0]) u[0].rs1 = {1'b0, rm};
              end
              u[0].fp_dst_en    = 1'b1; u[0].fp_dst_st = reg_f; u[0].fp_pop = 2'd3;
              u_cnt             = 3'd1;
            end else if ((op == 8'h7F) && !is_mem) begin // MOVQ mm, mm (store form)
              u[0]              = mk_uop(mx_pipe1 ? UOP_MMX_M : UOP_MMX_A, FU_FP);
              u[0].cc           = MXA_MOV;
              u[0].fp_src2_en   = 1'b1; u[0].fp_src2_st = reg_f;
              u[0].fp_dst_en    = 1'b1; u[0].fp_dst_st  = rm; u[0].fp_pop = 2'd3;
              u_cnt             = 3'd1;
            end else begin // MOVD r/m32, mm / MOVQ m64, mm: raw significand -> integer register(s) -> store(s)
              n = 3'd0;
              if (is_mem && need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_uop(UOP_FP_PACK, FU_FP);
              u[n].cc           = op[0] ? 4'd5 : 4'd13; // low 64 bits -> T0 + T1 / low 32 bits -> rd (cc[3] = no second destination)
              u[n].fp_src1_en   = 1'b1; u[n].fp_src1_st = reg_f; u[n].fp_pop = 2'd3;
              u[n].rd           = is_mem ? REG_T0 : {1'b0, rm}; n++;
              if (is_mem) begin
                u[n]            = mk_st(REG_T0, 1'b0, W32, need_lea, REG_T2, 32'd0); n++;
                if (op[0]) begin
                  u[n]          = mk_st(REG_T1, 1'b0, W32, need_lea, REG_T2, 32'd4);
                  if (!need_lea) u[n].imm = ea_disp + 32'd4;
                  n++;
                end
              end
              u_cnt             = n;
            end
          end
        endcase
      end else begin
        // ====================================================================
        // 1-Byte Primary Opcodes
        // ====================================================================
        casez (op)
          // ------------------------------------------------------------------
          // Standard ALU: 00..05 ADD, 08..0D OR, 10..15 ADC, 18..1D SBB,
          //               20..25 AND, 28..2D SUB, 30..35 XOR, 38..3D CMP
          // ------------------------------------------------------------------
          8'b00??_?0??: begin
            w        = !op[0] ? W8 : op_w;
            aop      = grp_alu_op(op[5:3]);
            is_cmp   = (aop == UOP_CMP);
            is_carry = (aop == UOP_ADC) || (aop == UOP_SBB);
            if (!is_mem) begin
              d3 = op[1] ? reg_f : rm;
              s3 = op[1] ? rm    : reg_f;
              u[0]              = mk_uop(aop, FU_ALU);
              u[0].width        = w;
              if ((w == W32) && (d3 == s3) && ((aop == UOP_XOR) || (aop == UOP_SUB))) begin
                // Zeroing idiom (XOR r32,r32 / SUB r32,r32): break false dependency on old r32!
                u[0].rs1        = REG_NONE;
                u[0].rs2        = REG_NONE;
                u[0].has_base   = 1'b1;
              end else begin
                u[0].rs1        = map_reg(d3, w);
                u[0].rs1_hi8    = map_hi8(d3, w);
                u[0].rs2        = map_reg(s3, w);
                u[0].rs2_hi8    = map_hi8(s3, w);
              end
              u[0].rd           = is_cmp ? REG_NONE : map_reg(d3, w);
              u[0].rd_hi8       = map_hi8(d3, w);
              u[0].reads_cf     = is_carry;
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u_cnt             = 3'd1;
            end else if (op[1]) begin
              // reg <- reg OP [mem] (2 uops: LD T0 + ALU)
              u[0]              = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]              = mk_uop(aop, FU_ALU);
              u[1].width        = w;
              u[1].rs1          = map_reg(reg_f, w);
              u[1].rs1_hi8      = map_hi8(reg_f, w);
              u[1].rs2          = REG_T0;
              u[1].rd           = is_cmp ? REG_NONE : map_reg(reg_f, w);
              u[1].rd_hi8       = map_hi8(reg_f, w);
              u[1].reads_cf     = is_carry;
              u[1].writes_flags = 1'b1;
              u[1].writes_cf    = 1'b1;
              u_cnt             = 3'd2;
            end else if (is_cmp) begin
              // CMP [mem], reg (2 uops: LD T0 + CMP T0, reg)
              u[0]              = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]              = mk_uop(UOP_CMP, FU_ALU);
              u[1].width        = w;
              u[1].rs1          = REG_T0;
              u[1].rs2          = map_reg(reg_f, w);
              u[1].rs2_hi8      = map_hi8(reg_f, w);
              u[1].writes_flags = 1'b1;
              u[1].writes_cf    = 1'b1;
              u_cnt             = 3'd2;
            end else if (!SIMPLE_ONLY) begin
              // RMW: [mem] <- [mem] OP reg (3 uops, or 4 if base+idx SIB)
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_ld(REG_T0, w, 1'b0, need_lea, REG_T2, 32'd0);
              n++;
              u[n]              = mk_uop(aop, FU_ALU);
              u[n].width        = w;
              u[n].rs1          = REG_T0;
              u[n].rs2          = map_reg(reg_f, w);
              u[n].rs2_hi8      = map_hi8(reg_f, w);
              u[n].rd           = REG_T1;
              u[n].reads_cf     = is_carry;
              u[n].writes_flags = 1'b1;
              u[n].writes_cf    = 1'b1;
              n++;
              u[n]              = mk_st(REG_T1, 1'b0, w, need_lea, REG_T2, 32'd0);
              n++;
              u_cnt             = n;
            end
          end

          8'b00??_?10?: begin // ALU AL/AX/EAX, imm
            w                 = !op[0] ? W8 : op_w;
            aop               = grp_alu_op(op[5:3]);
            u[0]              = mk_uop(aop, FU_ALU);
            u[0].width        = w;
            u[0].rs1          = REG_EAX;
            u[0].rd           = (aop == UOP_CMP) ? REG_NONE : REG_EAX;
            u[0].use_imm      = 1'b1;
            u[0].imm          = imm;
            u[0].reads_cf     = (aop == UOP_ADC) || (aop == UOP_SBB);
            u[0].writes_flags = 1'b1;
            u[0].writes_cf    = 1'b1;
            u_cnt             = 3'd1;
          end

          8'hD6: if (!SIMPLE_ONLY) begin // SALC (undocumented, on every Intel processor): AL = CF ? FF : 00, flags unchanged
            u[0]          = mk_uop(UOP_SBB, FU_ALU);
            u[0].width    = W8;
            u[0].rs1      = REG_EAX; u[0].rs2 = REG_EAX; u[0].rd = REG_EAX;
            u[0].reads_cf = 1'b1;
            u_cnt         = 3'd1;
          end

          // PUSH / POP Segment Registers (06/07 ES, 0E CS, 16/17 SS, 1E/1F DS)
          // v6.4: PUSH Sreg runs 100% in-pipeline (OoO ALU2 RD_SREG + ST + SUB ESP -> 0 flush, UC-cacheable!)
          8'h06, 8'h0E, 8'h16, 8'h1E: if (!SIMPLE_ONLY) begin
            u[0]         = mk_uop(UOP_FP_FNSTCW, FU_ALU);
            u[0].cc      = 4'd1; u[0].width = W32; u[0].seg_id = {1'b0, op[4:3]}; u[0].rd = REG_T0;
            u[1]         = mk_st(REG_T0, 1'b0, op_w, 1'b1, REG_ESP, (op_w == W16) ? -32'd2 : -32'd4);
            u[2]         = mk_uop(UOP_SUB, FU_ALU);
            u[2].width   = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP;
            u[2].use_imm = 1'b1; u[2].imm = (op_w == W16) ? 32'd2 : 32'd4;
            u_cnt        = 3'd3;
          end
          8'h07, 8'h17, 8'h1F: if (!SIMPLE_ONLY) begin
            // The increment of ESP comes last: a segment fault (or a descriptor-cache miss) restarts or replaces the whole instruction
            u[0]         = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);
            u[1]         = mk_seg(SYS_POP_SEG, 3'd0, {1'b0, op[4:3]});
            u[1].rs1     = REG_T0;
            u[2]         = mk_uop(UOP_ADD, FU_ALU);
            u[2].width   = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP;
            u[2].use_imm = 1'b1; u[2].imm = (op_w == W16) ? 32'd2 : 32'd4;
            u_cnt        = 3'd3;
          end

          // DAA (27), DAS (2F), AAA (37), AAS (3F) — ALU2 extended BCD ops
          8'h27, 8'h2F, 8'h37, 8'h3F: if (!SIMPLE_ONLY) begin
            u[0]              = mk_uop(UOP_BCD, FU_ALU);
            u[0].cc           = (op == 8'h27) ? 4'd0 : (op == 8'h2F) ? 4'd1 :
                                (op == 8'h37) ? 4'd2 : 4'd3;
            u[0].rs1          = REG_EAX;
            u[0].rd           = REG_EAX;
            u[0].reads_flags  = 1'b1;
            u[0].reads_cf     = 1'b1;
            u[0].writes_flags = 1'b1;
            u[0].writes_cf    = 1'b1;
            u_cnt             = 3'd1;
          end

          // INC / DEC r32/16 (40..4F) — writes SPAZO only, preserves CF via split CF rename!
          8'b0100_????: begin
            u[0]              = mk_uop(op[3] ? UOP_DEC : UOP_INC, FU_ALU);
            u[0].width        = op_w;
            u[0].rs1          = {1'b0, op[2:0]};
            u[0].rd           = {1'b0, op[2:0]};
            u[0].writes_flags = 1'b1;
            u_cnt             = 3'd1;
          end

          // PUSH r32/r16 (50..57)
          8'b0101_0???: begin
            u[0]         = mk_st({1'b0, op[2:0]}, 1'b0, op_w, 1'b1, REG_ESP, (op_w == W16) ? -32'd2 : -32'd4);
            u[1]         = mk_uop(UOP_SUB, FU_ALU);
            u[1].width   = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP;
            u[1].use_imm = 1'b1; u[1].imm = (op_w == W16) ? 32'd2 : 32'd4;
            u_cnt        = 3'd2;
          end

          // POP r32/r16 (58..5F)
          8'b0101_1???: begin
            if (op_w == W16) begin
              if (!SIMPLE_ONLY) begin
                if (op[2:0] == 3'd4) begin
                  u[0]       = mk_ld(REG_T0, W16, 1'b0, 1'b1, REG_ESP, 32'd0);
                  u[1]       = mk_uop(UOP_MERGE_WORD, FU_ALU);
                  u[1].width = W16; u[1].rs1 = REG_ESP; u[1].rs2 = REG_T0; u[1].rd = REG_ESP;
                  u_cnt      = 3'd2;
                end else begin
                  u[0]         = mk_ld(REG_T0, W16, 1'b0, 1'b1, REG_ESP, 32'd0);
                  u[1]         = mk_uop(UOP_MERGE_WORD, FU_ALU);
                  u[1].width   = W16; u[1].rs1 = {1'b0, op[2:0]}; u[1].rs2 = REG_T0; u[1].rd = {1'b0, op[2:0]};
                  u[2]         = mk_uop(UOP_ADD, FU_ALU);
                  u[2].width   = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP;
                  u[2].use_imm = 1'b1; u[2].imm = 32'd2;
                  u_cnt        = 3'd3;
                end
              end
            end else if (op[2:0] == 3'd4) begin
              // POP ESP: loaded value replaces ESP directly!
              u[0]  = mk_ld(REG_ESP, W32, 1'b0, 1'b1, REG_ESP, 32'd0);
              u_cnt = 3'd1;
            end else begin
              u[0]         = mk_ld({1'b0, op[2:0]}, W32, 1'b0, 1'b1, REG_ESP, 32'd0);
              u[1]         = mk_uop(UOP_ADD, FU_ALU);
              u[1].width   = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP;
              u[1].use_imm = 1'b1; u[1].imm = 32'd4;
              u_cnt        = 3'd2;
            end
          end

          // BOUND r, m16&16/m32&32 (62)
          8'h62: if (!SIMPLE_ONLY) begin
            if (!is_mem) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
            end else begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_ld(REG_T0, op_w, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n] = mk_ld(REG_T1, op_w, 1'b0, need_lea, REG_T2, (op_w == W16) ? 32'd2 : 32'd4);
              if (!need_lea) u[n].imm = ea_disp + ((op_w == W16) ? 32'd2 : 32'd4);
              n++;
              u[n] = mk_sys(SYS_BOUND_CHK, reg_f, 3'd0, 1'b0, 16'd0);
              u[n].rs1 = REG_T0; u[n].rs2 = REG_T1; n++;
              u_cnt = n;
            end
          end

          // ARPL r/m16, r16 (63)
          8'h63: if (!SIMPLE_ONLY) begin
            if (is_mem) begin
              u[0] = mk_lea(REG_T0);
              u[1] = mk_sys(SYS_ARPL, 3'd0, 3'd0, 1'b1, 16'd0);
              u[1].rs1 = REG_T0; u[1].rs2 = {1'b0, reg_f}; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
              u_cnt = 3'd2;
            end else begin
              u[0] = mk_sys(SYS_ARPL, rm, 3'd0, 1'b0, 16'd0);
              u[0].rs1 = {1'b0, rm}; u[0].rs2 = {1'b0, reg_f};
              u_cnt = 3'd1;
            end
          end

          // PUSH imm32 / imm16 / imm8 (68, 6A) — v6.4: 2 uops via direct push-immediate UOP_ST!
          8'h68, 8'h6A: if (!SIMPLE_ONLY) begin
            u[0]         = mk_st(REG_NONE, 1'b0, op_w, 1'b1, REG_ESP, imm);
            u[0].use_imm = 1'b1;
            u[1]         = mk_uop(UOP_SUB, FU_ALU);
            u[1].width   = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP;
            u[1].use_imm = 1'b1; u[1].imm = (op_w == W16) ? 32'd2 : 32'd4;
            u_cnt        = 3'd2;
          end

          // IMUL r, r/m, imm (69, 6B)
          8'h69, 8'h6B: if (!SIMPLE_ONLY) begin
            if (op_w == W16) begin
              if (!SIMPLE_ONLY) begin
                n = 3'd0;
                if (is_mem) begin
                  u[n] = mk_ld(REG_T0, W16, 1'b0, 1'b0, REG_NONE, 32'd0); n++;
                end
                u[n]              = mk_uop(UOP_IMUL, FU_MUL);
                u[n].width        = W16;
                u[n].rs1          = is_mem ? REG_T0 : {1'b0, rm};
                u[n].rd           = REG_T1;
                u[n].use_imm      = 1'b1;
                u[n].imm          = imm;
                u[n].reads_flags  = 1'b1;
                u[n].writes_flags = 1'b1;
                u[n].writes_cf    = 1'b1;
                n++;
                u[n]              = mk_uop(UOP_MERGE_WORD, FU_ALU);
                u[n].width        = W16;
                u[n].rs1          = {1'b0, reg_f};
                u[n].rs2          = REG_T1;
                u[n].rd           = {1'b0, reg_f};
                n++;
                u_cnt             = n;
              end
            end else if (!is_mem) begin
              u[0]              = mk_uop(UOP_IMUL, FU_MUL);
              u[0].width        = W32;
              u[0].rs1          = {1'b0, rm};
              u[0].rd           = {1'b0, reg_f};
              u[0].use_imm      = 1'b1;
              u[0].imm          = imm;
              u[0].reads_flags  = 1'b1;
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u_cnt             = 3'd1;
            end else begin
              u[0]              = mk_ld(REG_T0, W32, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]              = mk_uop(UOP_IMUL, FU_MUL);
              u[1].width        = W32;
              u[1].rs1          = REG_T0;
              u[1].rd           = {1'b0, reg_f};
              u[1].use_imm      = 1'b1;
              u[1].imm          = imm;
              u[1].reads_flags  = 1'b1;
              u[1].writes_flags = 1'b1;
              u[1].writes_cf    = 1'b1;
              u_cnt             = 3'd2;
            end
          end

          // Jcc rel8 (70..7F)
          8'b0111_????: if (!SIMPLE_ONLY) begin
            u[0]             = mk_uop(UOP_JCC, FU_BR);
            u[0].reads_flags = (op[3:1] != 3'd1);
            u[0].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
            u[0].cc          = op[3:0];
            u[0].imm         = br_tgt_rel;
            u[0].is_branch   = 1'b1;
            u_cnt            = 3'd1;
          end

          // Group 1 Immediate ALU (80..83)
          8'h80, 8'h81, 8'h82, 8'h83: begin
            w        = (op == 8'h80 || op == 8'h82) ? W8 : op_w;
            aop      = grp_alu_op(reg_f);
            is_cmp   = (aop == UOP_CMP);
            is_carry = (aop == UOP_ADC) || (aop == UOP_SBB);
            if (!is_mem) begin
              u[0]              = mk_uop(aop, FU_ALU);
              u[0].width        = w;
              u[0].rs1          = map_reg(rm, w);
              u[0].rs1_hi8      = map_hi8(rm, w);
              u[0].rd           = is_cmp ? REG_NONE : map_reg(rm, w);
              u[0].rd_hi8       = map_hi8(rm, w);
              u[0].use_imm      = 1'b1;
              u[0].imm          = imm;
              u[0].reads_cf     = is_carry;
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u_cnt             = 3'd1;
            end else if (is_cmp) begin
              u[0]              = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]              = mk_uop(UOP_CMP, FU_ALU);
              u[1].width        = w;
              u[1].rs1          = REG_T0;
              u[1].use_imm      = 1'b1;
              u[1].imm          = imm;
              u[1].writes_flags = 1'b1;
              u[1].writes_cf    = 1'b1;
              u_cnt             = 3'd2;
            end else if (!SIMPLE_ONLY) begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_ld(REG_T0, w, 1'b0, need_lea, REG_T2, 32'd0);
              n++;
              u[n]              = mk_uop(aop, FU_ALU);
              u[n].width        = w;
              u[n].rs1          = REG_T0;
              u[n].rd           = REG_T1;
              u[n].use_imm      = 1'b1;
              u[n].imm          = imm;
              u[n].reads_cf     = is_carry;
              u[n].writes_flags = 1'b1;
              u[n].writes_cf    = 1'b1;
              n++;
              u[n]              = mk_st(REG_T1, 1'b0, w, need_lea, REG_T2, 32'd0);
              n++;
              u_cnt             = n;
            end
          end

          // TEST r/m, r (84, 85)
          8'h84, 8'h85: begin
            w = !op[0] ? W8 : op_w;
            if (!is_mem) begin
              u[0]              = mk_uop(UOP_TEST, FU_ALU);
              u[0].width        = w;
              u[0].rs1          = map_reg(rm, w);
              u[0].rs1_hi8      = map_hi8(rm, w);
              u[0].rs2          = map_reg(reg_f, w);
              u[0].rs2_hi8      = map_hi8(reg_f, w);
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u_cnt             = 3'd1;
            end else begin
              u[0]              = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]              = mk_uop(UOP_TEST, FU_ALU);
              u[1].width        = w;
              u[1].rs1          = REG_T0;
              u[1].rs2          = map_reg(reg_f, w);
              u[1].rs2_hi8      = map_hi8(reg_f, w);
              u[1].writes_flags = 1'b1;
              u[1].writes_cf    = 1'b1;
              u_cnt             = 3'd2;
            end
          end

          // XCHG r/m, r (86, 87)
          8'h86, 8'h87: if (!SIMPLE_ONLY) begin
            w = !op[0] ? W8 : op_w;
            if (op == 8'h86 && !is_mem && (reg_f[1:0] == rm[1:0]) && (reg_f[2] != rm[2])) begin
              // xchg ah, al (or ch/cl, dh/dl, bh/bl) -> 1 uop!
              u[0]     = mk_uop(UOP_XCHG_HL, FU_ALU);
              u[0].rs1 = {2'b00, rm[1:0]};
              u[0].rd  = {2'b00, rm[1:0]};
              u_cnt    = 3'd1;
            end else if (!SIMPLE_ONLY && !is_mem) begin
              u[0] = mk_uop(UOP_MOV, FU_ALU); u[0].width = w; u[0].rs2 = map_reg(rm, w); u[0].rs2_hi8 = map_hi8(rm, w); u[0].rd = REG_T0;
              u[1] = mk_uop(UOP_MOV, FU_ALU); u[1].width = w; u[1].rs1 = (w!=W32)?map_reg(rm,w):REG_NONE; u[1].rs2 = map_reg(reg_f,w); u[1].rs2_hi8 = map_hi8(reg_f,w); u[1].rd = map_reg(rm,w); u[1].rd_hi8 = map_hi8(rm,w);
              u[2] = mk_uop(UOP_MOV, FU_ALU); u[2].width = w; u[2].rs1 = (w!=W32)?map_reg(reg_f,w):REG_NONE; u[2].rs2 = REG_T0; u[2].rd = map_reg(reg_f,w); u[2].rd_hi8 = map_hi8(reg_f,w);
              u_cnt = 3'd3;
            end else if (!SIMPLE_ONLY) begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_ld(REG_T0, w, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n] = mk_st(map_reg(reg_f,w), map_hi8(reg_f,w), w, need_lea, REG_T2, 32'd0); n++;
              u[n] = mk_uop(UOP_MOV, FU_ALU); u[n].width = w; u[n].rs1 = (w!=W32)?map_reg(reg_f,w):REG_NONE; u[n].rs2 = REG_T0; u[n].rd = map_reg(reg_f,w); u[n].rd_hi8 = map_hi8(reg_f,w); n++;
              u_cnt = n;
            end
          end

          // MOV r/m, r and r, r/m (88..8B)
          8'h88, 8'h89, 8'h8A, 8'h8B: begin
            w = !op[0] ? W8 : op_w;
            if (!is_mem) begin
              d3 = op[1] ? reg_f : rm;
              s3 = op[1] ? rm    : reg_f;
              u[0]         = mk_uop(UOP_MOV, FU_ALU);
              u[0].width   = w;
              u[0].rs1     = (w != W32) ? map_reg(d3, w) : REG_NONE;
              u[0].rs2     = map_reg(s3, w);
              u[0].rs2_hi8 = map_hi8(s3, w);
              u[0].rd      = map_reg(d3, w);
              u[0].rd_hi8  = map_hi8(d3, w);
              u_cnt        = 3'd1;
            end else if (op[1]) begin
              // MOV r, [mem]
              if (w == W32) begin
                u[0]  = mk_ld({1'b0, reg_f}, W32, 1'b0, 1'b0, REG_NONE, 32'd0);
                u_cnt = 3'd1;
              end else begin
                u[0]        = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0);
                u[1]        = mk_uop((w == W8) ? UOP_MERGE_BYTE : UOP_MERGE_WORD, FU_ALU);
                u[1].width  = w;
                u[1].rs1    = map_reg(reg_f, w);
                u[1].rs2    = REG_T0;
                u[1].rd     = map_reg(reg_f, w);
                u[1].rd_hi8 = map_hi8(reg_f, w);
                u_cnt       = 3'd2;
              end
            end else begin
              // MOV [mem], r (1 uop for [base+disp] AND [idx*scale+disp]; 2 uops only for [base+idx*scale+disp]!)
              if (ea_has_base && ea_has_idx) begin
                u[0]  = mk_lea(REG_T2);
                u[1]  = mk_st(map_reg(reg_f, w), map_hi8(reg_f, w), w, 1'b1, REG_T2, 32'd0);
                u_cnt = 3'd2;
              end else begin
                u[0]  = mk_st(map_reg(reg_f, w), map_hi8(reg_f, w), w, 1'b0, REG_NONE, 32'd0);
                u_cnt = 3'd1;
              end
            end
          end

          // MOV r/m16, Sreg (8C) — v6.4: 100% in-pipeline on ALU2 (0 flush, UC-cacheable!)
          8'h8C: if (!SIMPLE_ONLY) begin
            if (reg_f >= 3'd6) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
            end else if (is_mem) begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_uop(UOP_FP_FNSTCW, FU_ALU);
              u[n].cc = 4'd1; u[n].width = W32; u[n].seg_id = reg_f; u[n].rd = REG_T0; n++;
              u[n] = mk_st(REG_T0, 1'b0, W16, need_lea, REG_T2, 32'd0); n++;
              u_cnt = n;
            end else begin
              u[0]        = mk_uop(UOP_FP_FNSTCW, FU_ALU);
              u[0].cc     = 4'd1;
              u[0].width  = op_w;
              u[0].seg_id = reg_f;
              u[0].rs1    = (op_w == W16) ? {1'b0, rm} : REG_NONE;
              u[0].rd     = {1'b0, rm};
              u_cnt       = 3'd1;
            end
          end

          // LEA r32/r16, [mem] (8D)
          8'h8D: begin
            if (!is_mem) begin
              if (!SIMPLE_ONLY) begin
                u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
              end
            end else if (op_w == W16) begin
              u[0]       = mk_lea(REG_T0);
              u[1]       = mk_uop(UOP_MERGE_WORD, FU_ALU);
              u[1].width = W16; u[1].rs1 = {1'b0, reg_f}; u[1].rs2 = REG_T0; u[1].rd = {1'b0, reg_f};
              u_cnt      = 3'd2;
            end else begin
              u[0]  = mk_lea({1'b0, reg_f});
              u_cnt = 3'd1;
            end
          end

          // MOV Sreg, r/m16 (8E)
          8'h8E: if (!SIMPLE_ONLY) begin
            if ((reg_f == SEG_CS) || (reg_f >= 3'd6)) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
            end else if (is_mem) begin
              u[0] = mk_ld(REG_T0, W16, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1] = mk_seg(SYS_MOV_TO_SEG, 3'd0, reg_f);
              u[1].rs1 = REG_T0;
              u_cnt = 3'd2;
            end else begin
              u[0] = mk_seg(SYS_MOV_TO_SEG, 3'd0, reg_f);
              u[0].rs1 = {1'b0, rm};
              u_cnt = 3'd1;
            end
          end

          // POP r/m (8F /0) — Intel SDM: increments ESP BEFORE computing memory EA!
          8'h8F: if (!SIMPLE_ONLY) begin
            if (reg_f != 3'd0) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
            end else if (!is_mem) begin
              if (op_w == W16) begin
                if (rm == 3'd4) begin
                  u[0]       = mk_ld(REG_T0, W16, 1'b0, 1'b1, REG_ESP, 32'd0);
                  u[1]       = mk_uop(UOP_MERGE_WORD, FU_ALU);
                  u[1].width = W16; u[1].rs1 = REG_ESP; u[1].rs2 = REG_T0; u[1].rd = REG_ESP;
                  u_cnt      = 3'd2;
                end else begin
                  u[0]         = mk_ld(REG_T0, W16, 1'b0, 1'b1, REG_ESP, 32'd0);
                  u[1]         = mk_uop(UOP_MERGE_WORD, FU_ALU);
                  u[1].width   = W16; u[1].rs1 = {1'b0, rm}; u[1].rs2 = REG_T0; u[1].rd = {1'b0, rm};
                  u[2]         = mk_uop(UOP_ADD, FU_ALU);
                  u[2].width   = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP; u[2].use_imm = 1'b1; u[2].imm = 32'd2;
                  u_cnt        = 3'd3;
                end
              end else if (rm == 3'd4) begin
                u[0]  = mk_ld(REG_ESP, W32, 1'b0, 1'b1, REG_ESP, 32'd0);
                u_cnt = 3'd1;
              end else begin
                u[0]         = mk_ld({1'b0, rm}, W32, 1'b0, 1'b1, REG_ESP, 32'd0);
                u[1]         = mk_uop(UOP_ADD, FU_ALU);
                u[1].width   = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP; u[1].use_imm = 1'b1; u[1].imm = 32'd4;
                u_cnt        = 3'd2;
              end
            end else begin
              n = 3'd0;
              u[n]         = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_ESP, 32'd0); n++;
              u[n]         = mk_uop(UOP_ADD, FU_ALU);
              u[n].width   = sp_w; u[n].rs1 = REG_ESP; u[n].rd = REG_ESP;
              u[n].use_imm = 1'b1; u[n].imm = (op_w == W16) ? 32'd2 : 32'd4; n++;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]         = mk_st(REG_T0, 1'b0, op_w, need_lea, REG_T2, 32'd0); n++;
              u_cnt        = n;
            end
          end

          // NOP (90)
          8'h90: begin
            u[0]  = mk_uop(UOP_NOP, FU_ALU);
            u_cnt = 3'd1;
          end

          // XCHG EAX, r32 (91..97)
          8'h91, 8'h92, 8'h93, 8'h94, 8'h95, 8'h96, 8'h97: if (!SIMPLE_ONLY) begin
            r3 = {1'b0, op[2:0]};
            u[0] = mk_uop(UOP_MOV, FU_ALU); u[0].width = op_w; u[0].rs2 = REG_EAX; u[0].rd = REG_T0;
            u[1] = mk_uop(UOP_MOV, FU_ALU); u[1].width = op_w; u[1].rs1 = (op_w!=W32)?REG_EAX:REG_NONE; u[1].rs2 = r3; u[1].rd = REG_EAX;
            u[2] = mk_uop(UOP_MOV, FU_ALU); u[2].width = op_w; u[2].rs1 = (op_w!=W32)?r3:REG_NONE; u[2].rs2 = REG_T0; u[2].rd = r3;
            u_cnt = 3'd3;
          end

          // CBW/CWDE (98) / CWD/CDQ (99) / SAHF (9E) / LAHF (9F)
          8'h98: begin
            u[0]       = mk_uop(UOP_MOVSX, FU_ALU);
            u[0].width = (op_w == W16) ? W8 : W16;
            u[0].cc    = {3'd0, (op_w == W16)};
            u[0].rs1   = (op_w == W16) ? REG_EAX : REG_NONE;
            u[0].rs2   = REG_EAX;
            u[0].rd    = REG_EAX;
            u_cnt      = 3'd1;
          end
          8'h99: begin
            u[0]       = mk_uop(UOP_CDQ, FU_ALU);
            u[0].width = op_w;
            u[0].rs1   = REG_EAX;
            u[0].rs2   = (op_w == W16) ? REG_EDX : REG_NONE;
            u[0].rd    = REG_EDX;
            u_cnt      = 3'd1;
          end
          // CALL ptr16:16/32 (9A), FWAIT (9B), PUSHF/D (9C), POPF/D (9D)
          8'h9A: if (!SIMPLE_ONLY) begin
            u[0] = mk_uop(UOP_MOV, FU_ALU); u[0].rd = REG_T0; u[0].use_imm = 1'b1; u[0].imm = imm;
            u[1] = mk_uop(UOP_MOV, FU_ALU); u[1].rd = REG_T1; u[1].use_imm = 1'b1; u[1].imm = disp;
            u[2] = mk_sys(SYS_FAR_CALL, 3'd0, 3'd0, 1'b0, 16'd0); u[2].rs1 = REG_T0; u[2].rs2 = REG_T1;
            u_cnt = 3'd3;
          end
          8'h9B: if (!SIMPLE_ONLY) begin
            if (fpu_trap_fwait) begin
              if (!SIMPLE_ONLY) begin
                u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_NM}; u_cnt = 3'd1;
              end
            end else begin
              u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
            end
          end
          8'h9C: if (!SIMPLE_ONLY) begin
            if (vm_mode) begin
              u[0] = mk_sys(SYS_PUSHF, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
            end else begin
              // v6.4: In-pipeline PUSHF/PUSHFD (0 flush, UC-cacheable! IQ_ALU2 enforces CLI/STI/POPF ordering!)
              u[0]             = mk_uop(UOP_FP_FNSTCW, FU_ALU);
              u[0].cc          = 4'd2; u[0].width = W32; u[0].rd = REG_T0;
              u[0].reads_flags = 1'b1; u[0].reads_cf = 1'b1;
              u[1]             = mk_st(REG_T0, 1'b0, op_w, 1'b1, REG_ESP, (op_w == W16) ? -32'd2 : -32'd4);
              u[2]             = mk_uop(UOP_SUB, FU_ALU);
              u[2].width       = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP;
              u[2].use_imm     = 1'b1; u[2].imm = (op_w == W16) ? 32'd2 : 32'd4;
              u_cnt            = 3'd3;
            end
          end
          8'h9D: if (!SIMPLE_ONLY) begin
            if (vm_mode) begin
              u[0] = mk_sys(SYS_POPF, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1;
            end else begin
              // v6.4: Zero-flush POPF/POPFD (!vm_mode -> stack #SS/#PF atomic via LD+ADD+SYS_POPF!)
              u[0]              = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);
              u[1]              = mk_uop(UOP_ADD, FU_ALU);
              u[1].width        = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP;
              u[1].use_imm      = 1'b1; u[1].imm = (op_w == W16) ? 32'd2 : 32'd4;
              u[2]              = mk_sys(SYS_POPF, 3'd0, 3'd0, 1'b1, 16'd0);
              u[2].rs1          = REG_T0;
              u[2].writes_flags = 1'b1;
              u[2].writes_cf    = 1'b1;
              u_cnt             = 3'd3;
            end
          end
          8'h9E: begin // SAHF: load SF/ZF/AF/PF/CF from AH (preserves OF in SPAZO)
            u[0] = mk_uop(UOP_SAHF, FU_ALU); u[0].rs1 = REG_EAX;
            u[0].reads_flags = 1'b1; u[0].writes_flags = 1'b1; u[0].writes_cf = 1'b1; u_cnt = 3'd1;
          end
          8'h9F: begin // LAHF: load AH from SF/ZF/0/AF/0/PF/1/CF
            u[0] = mk_uop(UOP_LAHF, FU_ALU); u[0].rs1 = REG_EAX; u[0].rd = REG_EAX;
            u[0].reads_flags = 1'b1; u[0].reads_cf = 1'b1; u_cnt = 3'd1;
          end

          // MOV AL/EAX, moffs (A0..A3)
          8'hA0, 8'hA1: begin
            w = !op[0] ? W8 : op_w;
            if (w == W32) begin
              u[0]        = mk_uop(UOP_LD, FU_LD);
              u[0].width  = W32; u[0].rd = REG_EAX; u[0].imm = imm;
              u[0].seg_id = eff_ds_seg; u[0].addr16 = addr16;
              u_cnt       = 3'd1;
            end else begin
              u[0]        = mk_uop(UOP_LD, FU_LD);
              u[0].width  = w; u[0].rd = REG_T0; u[0].imm = imm;
              u[0].seg_id = eff_ds_seg; u[0].addr16 = addr16;
              u[1]        = mk_uop((w==W8)?UOP_MERGE_BYTE:UOP_MERGE_WORD, FU_ALU);
              u[1].width  = w; u[1].rs1 = REG_EAX; u[1].rs2 = REG_T0; u[1].rd = REG_EAX;
              u_cnt       = 3'd2;
            end
          end
          8'hA2, 8'hA3: begin
            w = !op[0] ? W8 : op_w;
            u[0]        = mk_uop(UOP_ST, FU_ST);
            u[0].width  = w; u[0].rs2 = REG_EAX; u[0].imm = imm;
            u[0].seg_id = eff_ds_seg; u[0].addr16 = addr16;
            u_cnt       = 3'd1;
          end

          // REP MOVSB/MOVSW/MOVSD/STOSB/STOSW/STOSD (A4, A5, AA, AB)
          8'hA4, 8'hA5, 8'hAA, 8'hAB: if (!SIMPLE_ONLY) begin
            w       = !op[0] ? W8 : op_w;
            step_b  = (w == W8) ? (df_flag ? -32'd1 : 32'd1) :
                      (w == W16)? (df_flag ? -32'd2 : 32'd2) :
                                  (df_flag ? -32'd4 : 32'd4);
            is_copy = (op == 8'hA4 || op == 8'hA5);
            if (!pfx_rep) begin
              if (is_copy) begin
                u[0] = mk_ld(REG_T0, w, 1'b0, 1'b1, REG_ESI, 32'd0);
                u[1] = mk_st(REG_T0, 1'b0, w, 1'b1, REG_EDI, 32'd0);
                u[2] = mk_uop(UOP_ADD, FU_ALU); u[2].width = addr_w; u[2].rs1 = REG_ESI; u[2].rd = REG_ESI; u[2].use_imm = 1'b1; u[2].imm = step_b;
                u[3] = mk_uop(UOP_ADD, FU_ALU); u[3].width = addr_w; u[3].rs1 = REG_EDI; u[3].rd = REG_EDI; u[3].use_imm = 1'b1; u[3].imm = step_b;
                u_cnt = 3'd4;
              end else begin
                u[0] = mk_st(REG_EAX, 1'b0, w, 1'b1, REG_EDI, 32'd0);
                u[1] = mk_uop(UOP_ADD, FU_ALU); u[1].width = addr_w; u[1].rs1 = REG_EDI; u[1].rd = REG_EDI; u[1].use_imm = 1'b1; u[1].imm = step_b;
                u_cnt = 3'd2;
              end
            end else if (is_copy) begin
              // REP MOVSB / MOVSW / MOVSD: zero-flag-touching OoO streaming loop!
              u[0]             = mk_uop(UOP_JCC, FU_BR);
              u[0].width       = addr_w; u[0].has_base = 1'b1; u[0].rs1 = REG_ECX; u[0].cc = 4'd0;
              u[0].imm         = next_pc;
              u[0].is_branch   = 1'b1;
              u[0].pred_taken  = 1'b0;
              u[0].pred_target = next_pc;
              u[1]             = mk_ld(REG_T0, w, 1'b0, 1'b1, REG_ESI, 32'd0);
              u[2]             = mk_st(REG_T0, 1'b0, w, 1'b1, REG_EDI, 32'd0);
              u[3]             = mk_uop(UOP_ADD, FU_ALU); u[3].width = addr_w; u[3].rs1 = REG_ESI; u[3].rd = REG_ESI; u[3].use_imm = 1'b1; u[3].imm = step_b;
              u[4]             = mk_uop(UOP_ADD, FU_ALU); u[4].width = addr_w; u[4].rs1 = REG_EDI; u[4].rd = REG_EDI; u[4].use_imm = 1'b1; u[4].imm = step_b;
              u[5]             = mk_uop(UOP_SUB, FU_ALU); u[5].width = addr_w; u[5].rs1 = REG_ECX; u[5].rd = REG_ECX; u[5].use_imm = 1'b1; u[5].imm = 32'd1;
              u[6]             = mk_uop(UOP_JCC, FU_BR);
              u[6].width       = addr_w; u[6].has_base = 1'b1; u[6].rs1 = REG_ECX; u[6].cc = 4'd1;
              u[6].imm         = pc;
              u[6].is_branch   = 1'b1;
              u[6].pred_taken  = pred_taken;
              u[6].pred_target = pred_target;
              u_cnt            = 3'd7;
            end else begin
              u[0]             = mk_uop(UOP_JCC, FU_BR);
              u[0].width       = addr_w; u[0].has_base = 1'b1; u[0].rs1 = REG_ECX; u[0].cc = 4'd0;
              u[0].imm         = next_pc;
              u[0].is_branch   = 1'b1;
              u[0].pred_taken  = 1'b0;
              u[0].pred_target = next_pc;
              u[1]             = mk_st(REG_EAX, 1'b0, w, 1'b1, REG_EDI, 32'd0);
              u[2]             = mk_uop(UOP_ADD, FU_ALU); u[2].width = addr_w; u[2].rs1 = REG_EDI; u[2].rd = REG_EDI; u[2].use_imm = 1'b1; u[2].imm = step_b;
              u[3]             = mk_uop(UOP_SUB, FU_ALU); u[3].width = addr_w; u[3].rs1 = REG_ECX; u[3].rd = REG_ECX; u[3].use_imm = 1'b1; u[3].imm = 32'd1;
              u[4]             = mk_uop(UOP_JCC, FU_BR);
              u[4].width       = addr_w; u[4].has_base = 1'b1; u[4].rs1 = REG_ECX; u[4].cc = 4'd1;
              u[4].imm         = pc;
              u[4].is_branch   = 1'b1;
              u[4].pred_taken  = pred_taken;
              u[4].pred_target = pred_target;
              u_cnt            = 3'd5;
            end
          end

          // TEST AL/EAX, imm (A8, A9)
          8'hA8, 8'hA9: begin
            u[0]              = mk_uop(UOP_TEST, FU_ALU);
            u[0].width        = !op[0] ? W8 : op_w;
            u[0].rs1          = REG_EAX;
            u[0].use_imm      = 1'b1;
            u[0].imm          = imm;
            u[0].writes_flags = 1'b1;
            u[0].writes_cf    = 1'b1;
            u_cnt             = 3'd1;
          end

          // MOV r8, imm8 (B0..B7)
          8'b1011_0???: begin
            u[0]         = mk_uop(UOP_MOV, FU_ALU);
            u[0].width   = W8;
            u[0].rs1     = map_reg(op[2:0], W8);
            u[0].rd      = map_reg(op[2:0], W8);
            u[0].rd_hi8  = map_hi8(op[2:0], W8);
            u[0].use_imm = 1'b1;
            u[0].imm     = imm;
            u_cnt        = 3'd1;
          end

          // MOV r32/16, imm32/16 (B8..BF)
          8'b1011_1???: begin
            u[0]         = mk_uop(UOP_MOV, FU_ALU);
            u[0].width   = op_w;
            u[0].rs1     = (op_w != W32) ? {1'b0, op[2:0]} : REG_NONE;
            u[0].rd      = {1'b0, op[2:0]};
            u[0].use_imm = 1'b1;
            u[0].imm     = imm;
            u_cnt        = 3'd1;
          end

          // Shifts (C0, C1, D0, D1, D2, D3)
          8'hC0, 8'hC1, 8'hD0, 8'hD1, 8'hD2, 8'hD3: begin
            w        = !op[0] ? W8 : op_w;
            sop      = grp_sh_op(reg_f);
            by_cl    = (op == 8'hD2 || op == 8'hD3);
            by_1     = (op == 8'hD0 || op == 8'hD1);
            is_rc    = (sop == UOP_RCL) || (sop == UOP_RCR);
            is_rot   = (sop == UOP_ROL) || (sop == UOP_ROR) || is_rc;
            imm_nz   = by_1 || (imm[4:0] != 5'd0);
            // Non-zero immediate SHL/SHR/SAR never reads old flags (huge ILP win!);
            // imm==0 touches no flags at all; RCL/RCR always need CF & preserve SPAZO.
            sh_r_flg = by_cl ? 1'b1 : (imm_nz ? is_rot : 1'b0);
            sh_r_cf  = by_cl || (imm_nz && is_rc);
            sh_w_flg = by_cl || imm_nz;
            if (!is_mem) begin
              u[0]              = mk_uop(sop, FU_ALU);
              u[0].width        = w;
              u[0].rs1          = map_reg(rm, w);
              u[0].rs1_hi8      = map_hi8(rm, w);
              u[0].rd           = map_reg(rm, w);
              u[0].rd_hi8       = map_hi8(rm, w);
              u[0].rs2          = by_cl ? REG_ECX : REG_NONE;
              u[0].use_imm      = !by_cl;
              u[0].imm          = by_1 ? 32'd1 : imm;
              u[0].reads_flags  = sh_r_flg;
              u[0].reads_cf     = sh_r_cf;
              u[0].writes_flags = sh_w_flg;
              u[0].writes_cf    = sh_w_flg;
              u_cnt             = 3'd1;
            end else if (!SIMPLE_ONLY) begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]              = mk_ld(REG_T0, w, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n]              = mk_uop(sop, FU_ALU);
              u[n].width        = w;
              u[n].rs1          = REG_T0; u[n].rd = REG_T1;
              u[n].rs2          = by_cl ? REG_ECX : REG_NONE;
              u[n].use_imm      = !by_cl;
              u[n].imm          = by_1 ? 32'd1 : imm;
              u[n].reads_flags  = sh_r_flg;
              u[n].reads_cf     = sh_r_cf;
              u[n].writes_flags = sh_w_flg;
              u[n].writes_cf    = sh_w_flg;
              n++;
              u[n]              = mk_st(REG_T1, 1'b0, w, need_lea, REG_T2, 32'd0); n++;
              u_cnt             = n;
            end
          end

          // RET / RET imm16 (C2, C3)
          8'hC2, 8'hC3: if (!SIMPLE_ONLY) begin
            u[0]           = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);
            u[1]           = mk_uop(UOP_ADD, FU_ALU);
            u[1].width     = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP;
            u[1].use_imm   = 1'b1; u[1].imm = ((op_w == W16) ? 32'd2 : 32'd4) + ((op == 8'hC2) ? imm : 32'd0);
            u[2]           = mk_uop(UOP_JMP_IND, FU_BR);
            u[2].rs1       = REG_T0;
            u[2].is_branch = 1'b1;
            u[2].is_ret    = 1'b1;
            u_cnt          = 3'd3;
          end

          // LES / LDS r, m16:16/32 (C4, C5)
          8'hC4, 8'hC5: if (!SIMPLE_ONLY) begin
            if (!is_mem) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
            end else begin
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_ld(REG_T0, op_w, 1'b0, need_lea, REG_T2, 32'd0); n++;
              u[n] = mk_ld(REG_T1, W16,  1'b0, need_lea, REG_T2, (op_w == W16) ? 32'd2 : 32'd4);
              if (!need_lea) u[n].imm = ea_disp + ((op_w == W16) ? 32'd2 : 32'd4);
              n++;
              u[n] = mk_seg(SYS_LOAD_FAR, reg_f, (op == 8'hC4) ? SEG_ES : SEG_DS);
              u[n].rs1 = REG_T0; u[n].rs2 = REG_T1; n++;
              u[n]       = mk_uop((op_w == W16) ? UOP_MERGE_WORD : UOP_MOV, FU_ALU);
              u[n].width = op_w; u[n].rs1 = (op_w == W16) ? {1'b0, reg_f} : REG_NONE; u[n].rs2 = REG_T0; u[n].rd = {1'b0, reg_f}; n++;
              u_cnt = n;
            end
          end

          // MOV r/m, imm (C6, C7; /1..7 -> #UD!)
          8'hC6, 8'hC7: begin
            if (reg_f != 3'd0) begin
              if (!SIMPLE_ONLY) begin
                u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
              end
            end else begin
              w = !op[0] ? W8 : op_w;
              if (!is_mem) begin
                u[0]         = mk_uop(UOP_MOV, FU_ALU);
                u[0].width   = w;
                u[0].rs1     = (w != W32) ? map_reg(rm, w) : REG_NONE;
                u[0].rd      = map_reg(rm, w);
                u[0].rd_hi8  = map_hi8(rm, w);
                u[0].use_imm = 1'b1;
                u[0].imm     = imm;
                u_cnt        = 3'd1;
              end else begin
                n = 3'd0;
                if (!SIMPLE_ONLY && need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                u[n] = mk_uop(UOP_MOV, FU_ALU); u[n].rd = REG_T0; u[n].use_imm = 1'b1; u[n].imm = imm; n++;
                u[n] = mk_st(REG_T0, 1'b0, w, (!SIMPLE_ONLY && need_lea), REG_T2, 32'd0); n++;
                u_cnt = n;
              end
            end
          end

          // LEAVE (C9): SP/ESP = BP/EBP; POP BP/EBP
          8'hC9: if (!SIMPLE_ONLY) begin
            if (eff_op32 && ss_b_mode) begin
              u[0]         = mk_uop(UOP_ADD, FU_ALU);
              u[0].rs1     = REG_EBP; u[0].rd = REG_ESP; u[0].use_imm = 1'b1; u[0].imm = 32'd4;
              u[1]         = mk_ld(REG_EBP, W32, 1'b0, 1'b1, REG_EBP, 32'd0);
              u_cnt        = 3'd2;
            end else begin
              u[0]         = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_EBP, 32'd0);
              u[1]         = mk_uop(UOP_ADD, FU_ALU);
              u[1].rs1     = REG_EBP; u[1].rd = REG_T1;
              u[1].use_imm = 1'b1; u[1].imm = (op_w == W16) ? 32'd2 : 32'd4;
              if (!ss_b_mode) begin
                u[2] = mk_uop(UOP_MERGE_WORD, FU_ALU);
                u[2].width = W16; u[2].rs1 = REG_ESP; u[2].rs2 = REG_T1; u[2].rd = REG_ESP;
              end else begin
                u[2] = mk_uop(UOP_MOV, FU_ALU); u[2].rs2 = REG_T1; u[2].rd = REG_ESP;
              end
              if (op_w == W16) begin
                u[3] = mk_uop(UOP_MERGE_WORD, FU_ALU);
                u[3].width = W16; u[3].rs1 = REG_EBP; u[3].rs2 = REG_T0; u[3].rd = REG_EBP;
              end else begin
                u[3] = mk_uop(UOP_MOV, FU_ALU); u[3].rs2 = REG_T0; u[3].rd = REG_EBP;
              end
              u_cnt = 3'd4;
            end
          end

          // RETF imm16 (CA), RETF (CB), INT3 (CC), INT imm8 (CD), INTO (CE), IRET/D (CF)
          8'hCA, 8'hCB: if (!SIMPLE_ONLY) begin
            u[0]     = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);                                   // EIP
            u[1]     = mk_ld(REG_T1, W16,  1'b0, 1'b1, REG_ESP, (op_w == W16) ? 32'd2 : 32'd4);           // CS
            u[2]     = mk_sys(SYS_FAR_RET, 3'd0, 3'd0, 1'b1, (op == 8'hCA) ? imm[15:0] : 16'd0);
            u[2].rs1 = REG_T0; u[2].rs2 = REG_T1;
            u_cnt    = 3'd3;
          end
          8'hCC: if (!SIMPLE_ONLY) begin
            u[0]         = mk_sys(SYS_INT_SW, 3'd0, 3'd0, 1'b0, 16'd3);
            u[0].imm[15] = 1'b1; // INT3 skips V86 IOPL check
            u_cnt        = 3'd1;
          end
          8'hCD: if (!SIMPLE_ONLY) begin
            u[0]  = mk_sys(SYS_INT_SW, 3'd0, 3'd0, 1'b0, {8'd0, imm[7:0]});
            u_cnt = 3'd1;
          end
          8'hCE: if (!SIMPLE_ONLY) begin
            u[0]  = mk_sys(SYS_INTO_CHK, 3'd0, 3'd0, 1'b0, 16'd4);
            u_cnt = 3'd1;
          end
          8'hCF: if (!SIMPLE_ONLY) begin
            if (vm_mode) begin        // #GP (IOPL < 3) comes before any stack access
              u[0]  = mk_sys(SYS_IRET, 3'd0, 3'd0, 1'b0, 16'd0);
              u_cnt = 3'd1;
            end else begin
              u[0]     = mk_ld(REG_T0, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);
              u[1]     = mk_ld(REG_T1, W16,  1'b0, 1'b1, REG_ESP, (op_w == W16) ? 32'd2 : 32'd4);
              u[2]     = mk_sys(SYS_IRET, 3'd0, 3'd0, 1'b1, 16'd0);
              u[2].rs1 = REG_T0; u[2].rs2 = REG_T1;
              u_cnt    = 3'd3;
            end
          end

          // AAM imm8 (D4 -> sequential SYS_AAM in sys_unit) / AAD imm8 (D5 -> ALU2 UOP_BCD)
          8'hD4, 8'hD5: if (!SIMPLE_ONLY) begin
            if ((op == 8'hD4) && (imm[7:0] == 8'd0)) begin
              u[0]     = mk_uop(UOP_FAULT, FU_SYS);
              u[0].imm = {27'd0, EXC_DE};
              u_cnt    = 3'd1;
            end else if (op == 8'hD4) begin
              u[0]     = mk_sys(SYS_AAM, 3'd0, 3'd0, 1'b0, {8'd0, imm[7:0]});
              u_cnt    = 3'd1;
            end else begin
              u[0]              = mk_uop(UOP_BCD, FU_ALU);
              u[0].cc           = 4'd5;
              u[0].rs1          = REG_EAX;
              u[0].rd           = REG_EAX;
              u[0].use_imm      = 1'b1;
              u[0].imm          = imm;
              u[0].writes_flags = 1'b1;
              u[0].writes_cf    = 1'b1;
              u_cnt             = 3'd1;
            end
          end

          // XLAT / XLATB (D7): AL = [seg:EBX/BX + zero_ext(AL)]
          8'hD7: if (!SIMPLE_ONLY) begin
            u[0]          = mk_uop(UOP_MOVZX, FU_ALU);
            u[0].width    = W8; u[0].rs2 = REG_EAX; u[0].rd = REG_T0;
            u[1]          = mk_uop(UOP_LD, FU_LD);
            u[1].width    = W8; u[1].rd = REG_T1;
            u[1].has_base = 1'b1; u[1].rs1 = REG_EBX;
            u[1].has_idx  = 1'b1; u[1].rs2 = REG_T0; u[1].scale = 2'd0;
            u[1].seg_id   = eff_ds_seg; u[1].addr16 = addr16;
            u[2]          = mk_uop(UOP_MERGE_BYTE, FU_ALU);
            u[2].width    = W8; u[2].rs1 = REG_EAX; u[2].rs2 = REG_T1; u[2].rd = REG_EAX;
            u_cnt         = 3'd3;
          end

          // ==================================================================
          // x87 FPU Opcodes (D8 .. DF)
          // ==================================================================
          8'hD8, 8'hDA, 8'hDC, 8'hDE: if (!SIMPLE_ONLY) begin
            if (fpu_trap_nm) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_NM}; u_cnt = 3'd1;
            end else if (is_mem) begin
              // Memory-operand x87 arithmetic/compare:
              // D8=fp32 (fmt=0), DC=fp64 (fmt=1), DA=int32 (fmt=2), DE=int16 (fmt=3)
              fmt = (op == 8'hD8) ? 2'd0 : (op == 8'hDC) ? 2'd1 : (op == 8'hDA) ? 2'd2 : 2'd3;
              // Uop 0: Load & expand directly into FP_T
              u[0]            = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc         = {2'b00, fmt};
              u[0].has_base   = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx    = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm        = ea_disp;
              u[0].seg_id     = eff_mrm_seg; u[0].addr16 = addr16;
              u[0].fp_dst_en  = 1'b1;
              u[0].fp_dst_tmp = 1'b1;
              // Uop 1: FP operation on ST(0) and FP_T
              case (reg_f)
                3'd0: begin // FADD / FIADD
                  u[1] = mk_uop(UOP_FP_ADD, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_st = 0;
                  u[1].fp_src2_en = 1; u[1].fp_src2_tmp = 1;
                  u[1].fp_dst_en  = 1; u[1].fp_dst_st  = 0;
                end
                3'd1: begin // FMUL / FIMUL
                  u[1] = mk_uop(UOP_FP_MUL, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_st = 0;
                  u[1].fp_src2_en = 1; u[1].fp_src2_tmp = 1;
                  u[1].fp_dst_en  = 1; u[1].fp_dst_st  = 0;
                end
                3'd2, 3'd3: begin // FCOM / FCOMP
                  u[1] = mk_uop(UOP_FP_CMP, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_st = 0;
                  u[1].fp_src2_en = 1; u[1].fp_src2_tmp = 1;
                  u[1].fp_writes_cc = 1'b1;
                  u[1].fp_pop       = reg_f[0] ? 2'd1 : 2'd0;
                end
                3'd4: begin // FSUB / FISUB: ST(0) - mem
                  u[1] = mk_uop(UOP_FP_SUB, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_st = 0;
                  u[1].fp_src2_en = 1; u[1].fp_src2_tmp = 1;
                  u[1].fp_dst_en  = 1; u[1].fp_dst_st  = 0;
                end
                3'd5: begin // FSUBR / FISUBR: mem - ST(0)
                  u[1] = mk_uop(UOP_FP_SUB, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_tmp = 1;
                  u[1].fp_src2_en = 1; u[1].fp_src2_st  = 0;
                  u[1].fp_dst_en  = 1; u[1].fp_dst_st   = 0;
                end
                3'd6: begin // FDIV / FIDIV: ST(0) / mem
                  u[1] = mk_uop(UOP_FP_DIV, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_st = 0;
                  u[1].fp_src2_en = 1; u[1].fp_src2_tmp = 1;
                  u[1].fp_dst_en  = 1; u[1].fp_dst_st  = 0;
                end
                default: begin // FDIVR / FIDIVR: mem / ST(0)
                  u[1] = mk_uop(UOP_FP_DIV, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_tmp = 1;
                  u[1].fp_src2_en = 1; u[1].fp_src2_st  = 0;
                  u[1].fp_dst_en  = 1; u[1].fp_dst_st   = 0;
                end
              endcase
              u_cnt = 3'd2;
            end else begin
              // Register-Register x87 (D8, DA, DC, DE)
              if (op == 8'hDA && modrm == 8'hE9) begin // FUCOMPP
                u[0] = mk_uop(UOP_FP_CMP, FU_FP);
                u[0].fp_src1_en = 1; u[0].fp_src1_st = 3'd0;
                u[0].fp_src2_en = 1; u[0].fp_src2_st = 3'd1;
                u[0].fp_writes_cc = 1'b1;
                u[0].fp_pop       = 2'd2;
                u_cnt = 3'd1;
              end else if (op == 8'hDA) begin
                if (!SIMPLE_ONLY && !modrm[5]) begin // i686 FCMOVB/E/BE/U ST(0), ST(i) (DA C0..DF)
                  u[0]             = mk_uop(UOP_SETCC, FU_ALU);
                  u[0].width       = W32;
                  u[0].cc          = (reg_f[1:0] == 2'd0) ? 4'd2 :
                                     (reg_f[1:0] == 2'd1) ? 4'd4 :
                                     (reg_f[1:0] == 2'd2) ? 4'd6 : 4'd10;
                  u[0].reads_flags = (reg_f[1:0] != 2'd0);
                  u[0].reads_cf    = (reg_f[1:0] == 2'd0) || (reg_f[1:0] == 2'd2);
                  u[0].rd          = REG_T0;
                  u[1]             = mk_uop(UOP_FP_MOV, FU_FP);
                  u[1].cc          = 4'd1; // conditional move using req0_int_old[0]
                  u[1].rs1         = REG_T0;
                  u[1].fp_src1_en  = 1'b1; u[1].fp_src1_st = rm;   // taken -> ST(i)
                  u[1].fp_src2_en  = 1'b1; u[1].fp_src2_st = 3'd0; // not-taken -> ST(0)
                  u[1].fp_dst_en   = 1'b1; u[1].fp_dst_st  = 3'd0;
                  u_cnt            = 3'd2;
                end else begin
                  u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
                end
              end else if (op == 8'hDE && modrm == 8'hD9) begin // FCOMPP
                u[0] = mk_uop(UOP_FP_CMP, FU_FP);
                u[0].fp_src1_en = 1; u[0].fp_src1_st = 3'd0;
                u[0].fp_src2_en = 1; u[0].fp_src2_st = 3'd1;
                u[0].fp_writes_cc = 1'b1;
                u[0].fp_pop       = 2'd2;
                u_cnt = 3'd1;
              end else if ((reg_f == 3'd2) && (op != 8'hD8) || (reg_f == 3'd3) && (op == 8'hDC)) begin
                // Undocumented aliases: DC D0..D7 = FCOM ST(i), DC D8..DF and DE D0..D7 = FCOMP ST(i)
                u[0]              = mk_uop(UOP_FP_CMP, FU_FP);
                u[0].fp_src1_en   = 1'b1; u[0].fp_src1_st = 3'd0;
                u[0].fp_src2_en   = 1'b1; u[0].fp_src2_st = rm;
                u[0].fp_writes_cc = 1'b1;
                u[0].fp_pop       = (reg_f[0] || (op == 8'hDE)) ? 2'd1 : 2'd0;
                u_cnt             = 3'd1;
              end else if (op == 8'hD8) begin
                // D8 reg: dst = ST(0), src1 = ST(0), src2 = ST(rm) (reversed for SUBR/DIVR)
                case (reg_f)
                  3'd0: u[0] = mk_uop(UOP_FP_ADD, FU_FP);
                  3'd1: u[0] = mk_uop(UOP_FP_MUL, FU_FP);
                  3'd2, 3'd3: u[0] = mk_uop(UOP_FP_CMP, FU_FP);
                  3'd4, 3'd5: u[0] = mk_uop(UOP_FP_SUB, FU_FP);
                  default:    u[0] = mk_uop(UOP_FP_DIV, FU_FP);
                endcase
                u[0].fp_src1_en = 1'b1;
                u[0].fp_src2_en = 1'b1;
                if (reg_f == 3'd5 || reg_f == 3'd7) begin
                  u[0].fp_src1_st = rm;   // ST(i) - ST(0) or ST(i) / ST(0)
                  u[0].fp_src2_st = 3'd0;
                  u[0].cc         = 4'd1; // pref_b=1 -> ST(0) wins equal-NaN tie
                end else begin
                  u[0].fp_src1_st = 3'd0;
                  u[0].fp_src2_st = rm;
                end
                if (reg_f == 3'd2 || reg_f == 3'd3) begin
                  u[0].fp_writes_cc = 1'b1;
                  u[0].fp_pop       = reg_f[0] ? 2'd1 : 2'd0;
                end else begin
                  u[0].fp_dst_en = 1'b1;
                  u[0].fp_dst_st = 3'd0;
                end
                u_cnt = 3'd1;
              end else begin
                // DC / DE reg: dst = ST(rm), pop=1 if DE!
                // Note Intel encoding: /4 = SUBR (ST0 - STi), /5 = SUB (STi - ST0),
                //                      /6 = DIVR (ST0 / STi), /7 = DIV (STi / ST0)!
                case (reg_f)
                  3'd0: u[0] = mk_uop(UOP_FP_ADD, FU_FP);
                  3'd1: u[0] = mk_uop(UOP_FP_MUL, FU_FP);
                  3'd4, 3'd5: u[0] = mk_uop(UOP_FP_SUB, FU_FP);
                  default:    u[0] = mk_uop(UOP_FP_DIV, FU_FP);
                endcase
                u[0].fp_src1_en = 1'b1;
                u[0].fp_src2_en = 1'b1;
                if (reg_f == 3'd4 || reg_f == 3'd6) begin
                  u[0].fp_src1_st = 3'd0; // SUBR/DIVR: ST(0) op ST(i)
                  u[0].fp_src2_st = rm;
                end else begin
                  u[0].fp_src1_st = rm;   // ADD/MUL/SUB/DIV: ST(i) op ST(0)
                  u[0].fp_src2_st = 3'd0;
                  u[0].cc         = 4'd1; // pref_b=1 -> ST(0) wins equal-NaN tie
                end
                u[0].fp_dst_en = 1'b1;
                u[0].fp_dst_st = rm;
                u[0].fp_pop    = (op == 8'hDE) ? 2'd1 : 2'd0;
                u_cnt = 3'd1;
              end
            end
          end

          8'hD9: if (!SIMPLE_ONLY) begin
            if (fpu_trap_nm) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_NM}; u_cnt = 3'd1;
            end else if (is_mem) begin
              case (reg_f)
                3'd0: begin // FLD m32fp (1 uop!)
                  u[0]           = mk_uop(UOP_LD_FP, FU_LD);
                  u[0].cc        = 4'd0; // fp32
                  u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
                  u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
                  u[0].imm       = ea_disp;
                  u[0].seg_id    = eff_mrm_seg; u[0].addr16 = addr16;
                  u[0].fp_push   = 1'b1;
                  u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
                  u_cnt          = 3'd1;
                end
                3'd2, 3'd3: begin // FST / FSTP m32fp
                  n = 3'd0;
                  if (!SIMPLE_ONLY && need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n]            = mk_uop(UOP_FP_PACK, FU_FP);
                  u[n].cc         = 4'd0; // fp32
                  u[n].fp_src1_en = 1'b1; u[n].fp_src1_st = 3'd0;
                  u[n].fp_pop     = reg_f[0] ? 2'd1 : 2'd0;
                  u[n].rd         = REG_T0;
                  n++;
                  u[n]            = mk_st(REG_T0, 1'b0, W32, (!SIMPLE_ONLY && need_lea), REG_T2, 32'd0);
                  n++;
                  u_cnt           = n;
                end
                3'd4: if (!SIMPLE_ONLY) begin // FLDENV m14/28byte
                  u[0] = mk_lea(REG_T0);
                  u[1] = mk_sys(SYS_FLDENV, 3'd0, 3'd0, 1'b1, 16'd0);
                  u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
                  u_cnt = 3'd2;
                end
                3'd5: if (!SIMPLE_ONLY) begin // FLDCW m16 (OoO renamed FPCW on ALU2, UC-cacheable!)
                  u[0]     = mk_ld(REG_T0, W16, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1]     = mk_uop(UOP_FP_FLDCW, FU_ALU);
                  u[1].rs1 = REG_T0;
                  u_cnt    = 3'd2;
                end
                3'd6: if (!SIMPLE_ONLY) begin // FNSTENV m14/28byte
                  u[0] = mk_lea(REG_T0);
                  u[1] = mk_sys(SYS_FSTENV, 3'd0, 3'd0, 1'b1, 16'd0);
                  u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
                  u_cnt = 3'd2;
                end
                3'd7: if (!SIMPLE_ONLY) begin // FNSTCW m16 (OoO renamed FPCW on ALU2, UC-cacheable!)
                  n = 3'd0;
                  if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n]    = mk_uop(UOP_FP_FNSTCW, FU_ALU); u[n].rd = REG_T0; n++;
                  u[n]    = mk_st(REG_T0, 1'b0, W16, need_lea, REG_T2, 32'd0); n++;
                  u_cnt   = n;
                end
                default: begin u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1; end
              endcase
            end else begin
              if (modrm[5:3] == 3'd0) begin // D9 C0..C7: FLD ST(i)
                u[0]            = mk_uop(UOP_FP_MOV, FU_FP);
                u[0].fp_src1_en = 1'b1; u[0].fp_src1_st = rm;
                u[0].fp_push    = 1'b1;
                u[0].fp_dst_en  = 1'b1; u[0].fp_dst_st  = 3'd0;
                u_cnt           = 3'd1;
              end else if (modrm[5:3] == 3'd1) begin // D9 C8..CF: FXCH ST(i) -> 0-cyc rename!
                u[0]            = mk_uop(UOP_NOP, FU_ALU);
                u[0].fp_xchg    = 1'b1;
                u[0].fp_src2_st = rm;
                u_cnt           = 3'd1;
              end else if (modrm[5:3] == 3'd3) begin // D9 D8..DF: undocumented alias of FSTP ST(i)
                if (rm == 3'd0) begin
                  u[0]        = mk_uop(UOP_NOP, FU_ALU);
                  u[0].fp_pop = 2'd1;
                end else begin
                  u[0]            = mk_uop(UOP_FP_MOV, FU_FP);
                  u[0].fp_src1_en = 1'b1; u[0].fp_src1_st = 3'd0;
                  u[0].fp_dst_en  = 1'b1; u[0].fp_dst_st  = rm;
                  u[0].fp_pop     = 2'd1;
                end
                u_cnt             = 3'd1;
              end else case (modrm)
                8'hD0: begin // FNOP
                  u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
                end
                8'hE0: begin // FCHS
                  u[0] = mk_uop(UOP_FP_CHS, FU_FP);
                  u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hE1: begin // FABS
                  u[0] = mk_uop(UOP_FP_ABS, FU_FP);
                  u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hE4: begin // FTST
                  u[0] = mk_uop(UOP_FP_CMP, FU_FP);
                  u[0].cc = 4'd1; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_writes_cc = 1;
                  u_cnt = 3'd1;
                end
                8'hE5: begin // FXAM
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd4; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_writes_cc = 1;
                  u_cnt = 3'd1;
                end
                8'hE8: begin // FLD1
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd1; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hE9: begin // FLDL2T
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd2; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hEA: begin // FLDL2E
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd3; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hEB: begin // FLDPI
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd4; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hEC: begin // FLDLG2
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd5; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hED: begin // FLDLN2
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd6; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hEE: begin // FLDZ
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd0; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hF0: if (!SIMPLE_ONLY) begin // F2XM1: ST(0) = 2^ST(0) - 1
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd13; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hF1: if (!SIMPLE_ONLY) begin // FYL2X: ST(1) = ST(1) * log2(ST(0)); pop
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd14; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_tmp = 1;
                  u[1] = mk_uop(UOP_FP_MUL, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_st = 1; u[1].fp_src2_en = 1; u[1].fp_src2_tmp = 1;
                  u[1].fp_dst_en = 1; u[1].fp_dst_st = 1; u[1].fp_pop = 2'd1;
                  u_cnt = 3'd2;
                end
                8'hF2: if (!SIMPLE_ONLY) begin // FPTAN: ST(0) = tan(ST(0)); push +1.0
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd10; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_tmp = 1;
                  u[1] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[1].cc = 4'd11; u[1].fp_src1_en = 1; u[1].fp_src1_st = 0; u[1].fp_dst_en = 1; u[1].fp_dst_st = 0;
                  u[1].fp_writes_cc = 1'b1;
                  u[2] = mk_uop(UOP_FP_DIV, FU_FP);
                  u[2].fp_src1_en = 1; u[2].fp_src1_tmp = 1; u[2].fp_src2_en = 1; u[2].fp_src2_st = 0;
                  u[2].fp_dst_en = 1; u[2].fp_dst_st = 0;
                  u[3] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[3].cc = 4'd1; u[3].fp_push = 1; u[3].fp_dst_en = 1; u[3].fp_dst_st = 0;
                  u_cnt = 3'd4;
                end
                8'hF3: if (!SIMPLE_ONLY) begin // FPATAN: ST(1) = atan2(ST(1), ST(0)); pop
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd12; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0;
                  u[0].fp_src2_en = 1; u[0].fp_src2_st = 1;
                  u[0].fp_dst_en = 1; u[0].fp_dst_st = 1; u[0].fp_pop = 2'd1;
                  u_cnt = 3'd1;
                end
                8'hF4: if (!SIMPLE_ONLY) begin // FXTRACT: ST(0)=sig, ST(1)=exp
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd2; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_tmp = 1;
                  u[1] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[1].cc = 4'd1; u[1].fp_src1_en = 1; u[1].fp_src1_st = 0; u[1].fp_dst_en = 1; u[1].fp_dst_st = 0;
                  u[2] = mk_uop(UOP_FP_MOV, FU_FP);
                  u[2].fp_src1_en = 1; u[2].fp_src1_tmp = 1; u[2].fp_push = 1; u[2].fp_dst_en = 1; u[2].fp_dst_st = 0;
                  u_cnt = 3'd3;
                end
                8'hF5: if (!SIMPLE_ONLY) begin // FPREM1: ST(0) = IEEE_rem(ST(0), ST(1))
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd9; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0;
                  u[0].fp_src2_en = 1; u[0].fp_src2_st = 1;
                  u[0].fp_dst_en = 1; u[0].fp_dst_st = 0; u[0].fp_writes_cc = 1'b1;
                  u_cnt = 3'd1;
                end
                8'hF6: begin // FDECSTP
                  u[0] = mk_uop(UOP_NOP, FU_ALU); u[0].fp_push = 1'b1; u_cnt = 3'd1;
                end
                8'hF7: begin // FINCSTP
                  u[0] = mk_uop(UOP_NOP, FU_ALU); u[0].fp_pop = 2'd1; u_cnt = 3'd1;
                end
                8'hF8: if (!SIMPLE_ONLY) begin // FPREM: ST(0) = trunc_rem(ST(0), ST(1))
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd8; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0;
                  u[0].fp_src2_en = 1; u[0].fp_src2_st = 1;
                  u[0].fp_dst_en = 1; u[0].fp_dst_st = 0; u[0].fp_writes_cc = 1'b1;
                  u_cnt = 3'd1;
                end
                8'hF9: if (!SIMPLE_ONLY) begin // FYL2XP1: ST(1) = ST(1) * log2(ST(0) + 1); pop
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd15; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_tmp = 1;
                  u[1] = mk_uop(UOP_FP_MUL, FU_FP);
                  u[1].fp_src1_en = 1; u[1].fp_src1_st = 1; u[1].fp_src2_en = 1; u[1].fp_src2_tmp = 1;
                  u[1].fp_dst_en = 1; u[1].fp_dst_st = 1; u[1].fp_pop = 2'd1;
                  u_cnt = 3'd2;
                end
                8'hFA: begin // FSQRT
                  u[0] = mk_uop(UOP_FP_SQRT, FU_FP);
                  u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hFB: if (!SIMPLE_ONLY) begin // FSINCOS: ST(0)=cos, ST(1)=sin
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd11; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_tmp = 1;
                  u[1] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[1].cc = 4'd10; u[1].fp_src1_en = 1; u[1].fp_src1_st = 0; u[1].fp_dst_en = 1; u[1].fp_dst_st = 0;
                  u[1].fp_writes_cc = 1'b1;
                  u[2] = mk_uop(UOP_FP_MOV, FU_FP);
                  u[2].fp_src1_en = 1; u[2].fp_src1_tmp = 1; u[2].fp_push = 1; u[2].fp_dst_en = 1; u[2].fp_dst_st = 0;
                  u_cnt = 3'd3;
                end
                8'hFC: begin // FRNDINT
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd0; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hFD: begin // FSCALE
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd3; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0;
                  u[0].fp_src2_en = 1; u[0].fp_src2_st = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hFE: if (!SIMPLE_ONLY) begin // FSIN
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd10; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0;
                  u[0].fp_dst_en = 1; u[0].fp_dst_st = 0; u[0].fp_writes_cc = 1'b1;
                  u_cnt = 3'd1;
                end
                8'hFF: if (!SIMPLE_ONLY) begin // FCOS
                  u[0] = mk_uop(UOP_FP_MISC, FU_FP);
                  u[0].cc = 4'd11; u[0].fp_src1_en = 1; u[0].fp_src1_st = 0;
                  u[0].fp_dst_en = 1; u[0].fp_dst_st = 0; u[0].fp_writes_cc = 1'b1;
                  u_cnt = 3'd1;
                end
                default: begin u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1; end
              endcase
            end
          end

          8'hDB: if (!SIMPLE_ONLY) begin
            if (fpu_trap_nm) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_NM}; u_cnt = 3'd1;
            end else if (is_mem && reg_f == 3'd0) begin // FILD m32int
              u[0]           = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc        = 4'd2; // int32
              u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm       = ea_disp;
              u[0].seg_id    = eff_mrm_seg; u[0].addr16 = addr16;
              u[0].fp_push   = 1'b1;
              u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
              u_cnt          = 3'd1;
            end else if (is_mem && (reg_f == 3'd2 || reg_f == 3'd3)) begin // FIST/FISTP m32int
              n = 3'd0;
              if (!SIMPLE_ONLY && need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_uop(UOP_FP_PACK, FU_FP); u[n].cc = 4'd3;
              u[n].fp_src1_en = 1; u[n].fp_src1_st = 0; u[n].fp_pop = reg_f[0] ? 2'd1 : 2'd0; u[n].rd = REG_T0; n++;
              u[n] = mk_st(REG_T0, 1'b0, W32, (!SIMPLE_ONLY && need_lea), REG_T2, 32'd0); n++;
              u_cnt = n;
            end else if (!SIMPLE_ONLY && is_mem && reg_f == 3'd5) begin // FLD m80fp (3 LDs + 3 chained FP_MISC!)
              u[0]            = mk_ld(REG_T0, W32, 1'b0, 1'b0, REG_NONE, 32'd0);
              u[1]            = mk_ld(REG_T1, W32, 1'b0, 1'b0, REG_NONE, 32'd0); u[1].imm = ea_disp + 32'd4;
              u[2]            = mk_ld(REG_T3, W16, 1'b0, 1'b0, REG_NONE, 32'd0); u[2].imm = ea_disp + 32'd8;
              u[3]            = mk_uop(UOP_FP_MISC, FU_FP); u[3].cc = 4'd5; u[3].rs1 = REG_T0;
              u[3].fp_dst_en  = 1'b1; u[3].fp_dst_tmp = 1'b1;
              u[4]            = mk_uop(UOP_FP_MISC, FU_FP); u[4].cc = 4'd6; u[4].rs1 = REG_T1;
              u[4].fp_src1_en = 1'b1; u[4].fp_src1_tmp = 1'b1; u[4].fp_dst_en = 1'b1; u[4].fp_dst_tmp = 1'b1;
              u[5]            = mk_uop(UOP_FP_MISC, FU_FP); u[5].cc = 4'd7; u[5].rs1 = REG_T3;
              u[5].fp_src1_en = 1'b1; u[5].fp_src1_tmp = 1'b1; u[5].fp_push = 1'b1;
              u[5].fp_dst_en  = 1'b1; u[5].fp_dst_st = 3'd0;
              u_cnt           = 3'd6;
            end else if (!SIMPLE_ONLY && is_mem && reg_f == 3'd7) begin // FSTP m80fp
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]            = mk_uop(UOP_FP_PACK, FU_FP);
              u[n].cc         = 4'd5; // fp80_lo64 -> T0 (lo32) + T1 (hi32 via is_prd2)
              u[n].fp_src1_en = 1'b1; u[n].fp_src1_st = 3'd0; u[n].rd = REG_T0; n++;
              u[n]            = mk_uop(UOP_FP_PACK, FU_FP);
              u[n].cc         = 4'd6; // fp80_hi16 -> T3 + pop ST(0)
              u[n].fp_src1_en = 1'b1; u[n].fp_src1_st = 3'd0; u[n].fp_pop = 2'd1; u[n].rd = REG_T3; n++;
              u[n]            = mk_st(REG_T0, 1'b0, W32, need_lea, REG_T2, 32'd0); n++;
              u[n]            = mk_st(REG_T1, 1'b0, W32, need_lea, REG_T2, 32'd4);
              if (!need_lea) u[n].imm = ea_disp + 32'd4; n++;
              u[n]            = mk_st(REG_T3, 1'b0, W16, need_lea, REG_T2, 32'd8);
              if (!need_lea) u[n].imm = ea_disp + 32'd8; n++;
              u_cnt           = n;
            end else if (!SIMPLE_ONLY && !is_mem && modrm == 8'hE2) begin // FNCLEX
              u[0]  = mk_sys(SYS_FNCLEX, 3'd0, 3'd0, 1'b0, 16'd0);
              u_cnt = 3'd1;
            end else if (!SIMPLE_ONLY && !is_mem && modrm == 8'hE3) begin // FNINIT (reset FPCW/TOP/CC via sys_unit)
              u[0]  = mk_sys(SYS_FNINIT, 3'd0, 3'd0, 1'b0, 16'd0);
              u_cnt = 3'd1;
            end else if (!SIMPLE_ONLY && !is_mem && !modrm[5]) begin // i686 FCMOVNB/NE/NBE/NU ST(0), ST(i) (DB C0..DF)
              u[0]             = mk_uop(UOP_SETCC, FU_ALU);
              u[0].width       = W32;
              u[0].cc          = (reg_f[1:0] == 2'd0) ? 4'd3 :
                                 (reg_f[1:0] == 2'd1) ? 4'd5 :
                                 (reg_f[1:0] == 2'd2) ? 4'd7 : 4'd11;
              u[0].reads_flags = (reg_f[1:0] != 2'd0);
              u[0].reads_cf    = (reg_f[1:0] == 2'd0) || (reg_f[1:0] == 2'd2);
              u[0].rd          = REG_T0;
              u[1]             = mk_uop(UOP_FP_MOV, FU_FP);
              u[1].cc          = 4'd1; // conditional move using req0_int_old[0]
              u[1].rs1         = REG_T0;
              u[1].fp_src1_en  = 1'b1; u[1].fp_src1_st = rm;   // taken -> ST(i)
              u[1].fp_src2_en  = 1'b1; u[1].fp_src2_st = 3'd0; // not-taken -> ST(0)
              u[1].fp_dst_en   = 1'b1; u[1].fp_dst_st  = 3'd0;
              u_cnt            = 3'd2;
            end else if (!SIMPLE_ONLY && !is_mem && (reg_f == 3'd5 || reg_f == 3'd6)) begin // i686 FUCOMI / FCOMI ST(0), ST(i) (DB E8..F7)
              u[0]             = mk_uop(UOP_FP_CMP, FU_FP);
              u[0].cc          = 4'd2; // FCOMI mode: pack {ZF,PF,CF} into REG_T0, do not modify x87 FPCC
              u[0].fp_src1_en  = 1'b1; u[0].fp_src1_st = 3'd0;
              u[0].fp_src2_en  = 1'b1; u[0].fp_src2_st = rm;
              u[0].rd          = REG_T0;
              u[1]             = mk_uop(UOP_SAHF, FU_ALU);
              u[1].cc          = 4'd1; // FCOMI SAHF: clear OF=0, SF=0, AF=0; load ZF/PF/CF from REG_T0
              u[1].rs1         = REG_T0;
              u[1].writes_flags = 1'b1;
              u[1].writes_cf   = 1'b1;
              u_cnt            = 3'd2;
            end else begin
              u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
            end
          end

          8'hDD: if (!SIMPLE_ONLY) begin
            if (fpu_trap_nm) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_NM}; u_cnt = 3'd1;
            end else if (is_mem) begin
              case (reg_f)
                3'd0: begin // FLD m64fp (1 uop!)
                  u[0]           = mk_uop(UOP_LD_FP, FU_LD);
                  u[0].cc        = 4'd1; // fp64
                  u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
                  u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
                  u[0].imm       = ea_disp;
                  u[0].seg_id    = eff_mrm_seg; u[0].addr16 = addr16;
                  u[0].fp_push   = 1'b1;
                  u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
                  u_cnt          = 3'd1;
                end
                3'd2, 3'd3: if (!SIMPLE_ONLY) begin // FST / FSTP m64fp (writes T0=lo, T1=hi!)
                  n = 3'd0;
                  if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n]            = mk_uop(UOP_FP_PACK, FU_FP);
                  u[n].cc         = 4'd1; // fp64 -> writes T0 (rd) and T1 (implicit prd2)
                  u[n].fp_src1_en = 1'b1; u[n].fp_src1_st = 3'd0;
                  u[n].fp_pop     = reg_f[0] ? 2'd1 : 2'd0;
                  u[n].rd         = REG_T0;
                  n++;
                  u[n]            = mk_st(REG_T0, 1'b0, W32, need_lea, REG_T2, 32'd0); n++;
                  u[n]            = mk_st(REG_T1, 1'b0, W32, need_lea, REG_T2, 32'd4);
                  if (!need_lea) u[n].imm = ea_disp + 32'd4;
                  n++;
                  u_cnt           = n;
                end
                3'd4: if (!SIMPLE_ONLY) begin // FRSTOR m94/108byte
                  u[0] = mk_lea(REG_T0);
                  u[1] = mk_sys(SYS_FRSTOR, 3'd0, 3'd0, 1'b1, 16'd0);
                  u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
                  u_cnt = 3'd2;
                end
                3'd6: if (!SIMPLE_ONLY) begin // FNSAVE m94/108byte
                  u[0] = mk_lea(REG_T0);
                  u[1] = mk_sys(SYS_FSAVE, 3'd0, 3'd0, 1'b1, 16'd0);
                  u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
                  u_cnt = 3'd2;
                end
                3'd7: if (!SIMPLE_ONLY) begin // FNSTSW m16
                  n = 3'd0;
                  if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n] = mk_uop(UOP_FP_FNSTSW, FU_FP); u[n].width = W16; u[n].rd = REG_T0; u[n].fp_reads_cc = 1'b1; n++;
                  u[n] = mk_st(REG_T0, 1'b0, W16, need_lea, REG_T2, 32'd0); n++;
                  u_cnt = n;
                end
                default: begin u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1; end
              endcase
            end else begin
              case (reg_f)
                3'd1: begin // DD C8..CF: undocumented alias of FXCH ST(i)
                  u[0]            = mk_uop(UOP_NOP, FU_ALU);
                  u[0].fp_xchg    = 1'b1;
                  u[0].fp_src2_st = rm;
                  u_cnt           = 3'd1;
                end
                3'd2, 3'd3: begin // FST / FSTP ST(i)
                  if (reg_f == 3'd3 && rm == 3'd0) begin
                    // FSTP ST(0) (DD D8): 0-cycle rename-only stack pop! (6,895 ops in ray96!)
                    u[0]        = mk_uop(UOP_NOP, FU_ALU);
                    u[0].fp_pop = 2'd1;
                    u_cnt       = 3'd1;
                  end else begin
                    u[0]            = mk_uop(UOP_FP_MOV, FU_FP);
                    u[0].fp_src1_en = 1'b1; u[0].fp_src1_st = 3'd0;
                    u[0].fp_dst_en  = 1'b1; u[0].fp_dst_st  = rm;
                    u[0].fp_pop     = reg_f[0] ? 2'd1 : 2'd0;
                    u_cnt           = 3'd1;
                  end
                end
                3'd4, 3'd5: begin // FUCOM / FUCOMP ST(i)
                  u[0]              = mk_uop(UOP_FP_CMP, FU_FP);
                  u[0].fp_src1_en   = 1'b1; u[0].fp_src1_st = 3'd0;
                  u[0].fp_src2_en   = 1'b1; u[0].fp_src2_st = rm;
                  u[0].fp_writes_cc = 1'b1;
                  u[0].fp_pop       = reg_f[0] ? 2'd1 : 2'd0;
                  u_cnt             = 3'd1;
                end
                default: begin u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1; end
              endcase
            end
          end

          8'hDF: if (!SIMPLE_ONLY) begin
            if (fpu_trap_nm) begin
              u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_NM}; u_cnt = 3'd1;
            end else if (is_mem && reg_f == 3'd0) begin // FILD m16int
              u[0]           = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc        = 4'd3; // int16
              u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm       = ea_disp;
              u[0].seg_id    = eff_mrm_seg; u[0].addr16 = addr16;
              u[0].fp_push   = 1'b1;
              u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
              u_cnt          = 3'd1;
            end else if (is_mem && (reg_f == 3'd2 || reg_f == 3'd3)) begin // FIST/FISTP m16int
              n = 3'd0;
              if (!SIMPLE_ONLY && need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_uop(UOP_FP_PACK, FU_FP); u[n].cc = 4'd4;
              u[n].fp_src1_en = 1; u[n].fp_src1_st = 0; u[n].fp_pop = reg_f[0] ? 2'd1 : 2'd0; u[n].rd = REG_T0; n++;
              u[n] = mk_st(REG_T0, 1'b0, W16, (!SIMPLE_ONLY && need_lea), REG_T2, 32'd0); n++;
              u_cnt = n;
            end else if (is_mem && reg_f == 3'd5) begin // FILD m64int
              u[0]           = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc        = 4'd4; // int64
              u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm       = ea_disp;
              u[0].seg_id    = eff_mrm_seg; u[0].addr16 = addr16;
              u[0].fp_push   = 1'b1;
              u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
              u_cnt          = 3'd1;
            end else if (!SIMPLE_ONLY && is_mem && reg_f == 3'd7) begin // FISTP m64int
              n = 3'd0;
              if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n]            = mk_uop(UOP_FP_PACK, FU_FP);
              u[n].cc         = 4'd2; // int64 -> writes T0 (lo) and T1 (hi)
              u[n].fp_src1_en = 1'b1; u[n].fp_src1_st = 3'd0;
              u[n].fp_pop     = 2'd1;
              u[n].rd         = REG_T0;
              n++;
              u[n]            = mk_st(REG_T0, 1'b0, W32, need_lea, REG_T2, 32'd0); n++;
              u[n]            = mk_st(REG_T1, 1'b0, W32, need_lea, REG_T2, 32'd4);
              if (!need_lea) u[n].imm = ea_disp + 32'd4;
              n++;
              u_cnt           = n;
            end else if (!SIMPLE_ONLY && is_mem && (reg_f == 3'd4 || reg_f == 3'd6)) begin // FBLD / FBSTP m80bcd
              u[0]  = mk_lea(REG_T0);
              u[1]  = mk_sys(reg_f[1] ? SYS_FBSTP : SYS_FBLD, 3'd0, 3'd0, 1'b1, 16'd0);
              u[1].rs1 = REG_T0; u[1].seg_id = eff_mrm_seg; u[1].addr16 = addr16;
              u_cnt = 3'd2;
            end else if (!is_mem && reg_f == 3'd0) begin // DF C0..C7: FFREEP ST(i) (tags are not kept: only the pop is left)
              u[0]        = mk_uop(UOP_NOP, FU_ALU);
              u[0].fp_pop = 2'd1;
              u_cnt       = 3'd1;
            end else if (!is_mem && reg_f == 3'd1) begin // DF C8..CF: undocumented alias of FXCH ST(i)
              u[0]            = mk_uop(UOP_NOP, FU_ALU);
              u[0].fp_xchg    = 1'b1;
              u[0].fp_src2_st = rm;
              u_cnt           = 3'd1;
            end else if (!is_mem && (reg_f == 3'd2 || reg_f == 3'd3)) begin // DF D0..DF: undocumented aliases of FSTP ST(i)
              if (rm == 3'd0) begin
                u[0]        = mk_uop(UOP_NOP, FU_ALU);
                u[0].fp_pop = 2'd1;
              end else begin
                u[0]            = mk_uop(UOP_FP_MOV, FU_FP);
                u[0].fp_src1_en = 1'b1; u[0].fp_src1_st = 3'd0;
                u[0].fp_dst_en  = 1'b1; u[0].fp_dst_st  = rm;
                u[0].fp_pop     = 2'd1;
              end
              u_cnt             = 3'd1;
            end else if (!is_mem && modrm == 8'hE0) begin // FNSTSW AX
              u[0]             = mk_uop(UOP_FP_FNSTSW, FU_FP);
              u[0].width       = W16;
              u[0].rs1         = REG_EAX;
              u[0].rd          = REG_EAX;
              u[0].fp_reads_cc = 1'b1;
              u_cnt            = 3'd1;
            end else if (!SIMPLE_ONLY && !is_mem && (reg_f == 3'd5 || reg_f == 3'd6)) begin // i686 FUCOMIP / FCOMIP ST(0), ST(i) (DF E8..F7)
              u[0]             = mk_uop(UOP_FP_CMP, FU_FP);
              u[0].cc          = 4'd2; // FCOMIP mode: pack {ZF,PF,CF} into REG_T0 + pop ST(0), preserve x87 FPCC
              u[0].fp_src1_en  = 1'b1; u[0].fp_src1_st = 3'd0;
              u[0].fp_src2_en  = 1'b1; u[0].fp_src2_st = rm;
              u[0].fp_pop      = 2'd1;
              u[0].rd          = REG_T0;
              u[1]             = mk_uop(UOP_SAHF, FU_ALU);
              u[1].cc          = 4'd1; // clear OF=0, SF=0, AF=0; load ZF/PF/CF from REG_T0
              u[1].rs1         = REG_T0;
              u[1].writes_flags = 1'b1;
              u[1].writes_cf   = 1'b1;
              u_cnt            = 3'd2;
            end else begin
              u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
            end
          end

          // LOOPNE (E0), LOOPE (E1), LOOP (E2), JCXZ/JECXZ (E3)
          8'hE0, 8'hE1, 8'hE2: if (!SIMPLE_ONLY) begin
            u[0]             = mk_uop(UOP_SUB, FU_ALU);
            u[0].width       = addr_w; u[0].rs1 = REG_ECX; u[0].rd = REG_ECX; u[0].use_imm = 1'b1; u[0].imm = 32'd1;
            u[1]             = mk_uop(UOP_JCC, FU_BR);
            u[1].width       = addr_w; u[1].has_base = 1'b1; u[1].rs1 = REG_ECX;
            u[1].cc          = (op == 8'hE2) ? 4'd9 : (op == 8'hE1) ? 4'd10 : 4'd11;
            u[1].reads_flags = (op != 8'hE2);
            u[1].imm         = br_tgt_rel;
            u[1].is_branch   = 1'b1;
            u_cnt            = 3'd2;
          end
          8'hE3: if (!SIMPLE_ONLY) begin
            u[0]             = mk_uop(UOP_JCC, FU_BR);
            u[0].width       = addr_w; u[0].has_base = 1'b1; u[0].rs1 = REG_ECX;
            u[0].cc          = 4'd8;
            u[0].imm         = br_tgt_rel;
            u[0].is_branch   = 1'b1;
            u_cnt            = 3'd1;
          end

          // IN / OUT (E4..E7, EC..EF)
          8'hE4, 8'hE5, 8'hEC, 8'hED: if (!SIMPLE_ONLY) begin
            u[0]         = mk_uop(UOP_IN, FU_SYS);
            u[0].width   = !op[0] ? W8 : op_w;
            u[0].rs1     = REG_EAX;
            u[0].rs2     = op[3] ? REG_EDX : REG_NONE;
            u[0].rd      = REG_EAX;
            u[0].use_imm = !op[3];
            u[0].imm     = imm;
            u_cnt        = 3'd1;
          end
          8'hE6, 8'hE7, 8'hEE, 8'hEF: if (!SIMPLE_ONLY) begin
            u[0]         = mk_uop(UOP_OUT, FU_SYS);
            u[0].width   = !op[0] ? W8 : op_w;
            u[0].rs1     = REG_EAX;
            u[0].rs2     = op[3] ? REG_EDX : REG_NONE;
            u[0].use_imm = !op[3];
            u[0].imm     = imm;
            u_cnt        = 3'd1;
          end

          // CALL rel32 / rel16 (E8) — v6.4: 3 uops via direct push-immediate UOP_ST!
          8'hE8: if (!SIMPLE_ONLY) begin
            u[0]           = mk_st(REG_NONE, 1'b0, op_w, 1'b1, REG_ESP, call_ret_ip);
            u[0].use_imm   = 1'b1;
            u[1]           = mk_uop(UOP_SUB, FU_ALU);
            u[1].width     = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP;
            u[1].use_imm   = 1'b1; u[1].imm = (op_w == W16) ? 32'd2 : 32'd4;
            u[2]           = mk_uop(UOP_JMP_REL, FU_BR);
            u[2].imm       = br_tgt_rel;
            u[2].is_branch = 1'b1;
            u[2].is_call   = 1'b1;
            u_cnt          = 3'd3;
          end

          // JMP rel32/16 (E9) / JMP rel8 (EB) / JMP ptr16:16/32 (EA)
          8'hE9, 8'hEB: if (!SIMPLE_ONLY) begin
            u[0]           = mk_uop(UOP_JMP_REL, FU_BR);
            u[0].imm       = br_tgt_rel;
            u[0].is_branch = 1'b1;
            u_cnt          = 3'd1;
          end
          8'hEA: if (!SIMPLE_ONLY) begin
            u[0] = mk_uop(UOP_MOV, FU_ALU); u[0].rd = REG_T0; u[0].use_imm = 1'b1; u[0].imm = imm;
            u[1] = mk_uop(UOP_MOV, FU_ALU); u[1].rd = REG_T1; u[1].use_imm = 1'b1; u[1].imm = disp;
            u[2] = mk_sys(SYS_FAR_JMP, 3'd0, 3'd0, 1'b0, 16'd0); u[2].rs1 = REG_T0; u[2].rs2 = REG_T1;
            u_cnt = 3'd3;
          end

          // HLT (F4), CMC (F5), CLC (F8), STC (F9), CLI (FA), STI (FB), CLD (FC), STD (FD)
          8'hF4: if (!SIMPLE_ONLY) begin u[0] = mk_uop(UOP_HLT, FU_SYS); u_cnt = 3'd1; end
          8'hF5: begin u[0] = mk_uop(UOP_CMC, FU_ALU); u[0].reads_cf = 1'b1; u[0].writes_cf = 1'b1; u_cnt = 3'd1; end
          8'hF8: begin u[0] = mk_uop(UOP_CLC, FU_ALU); u[0].writes_cf = 1'b1; u_cnt = 3'd1; end
          8'hF9: begin u[0] = mk_uop(UOP_STC, FU_ALU); u[0].writes_cf = 1'b1; u_cnt = 3'd1; end
          8'hFA: if (!SIMPLE_ONLY) begin u[0] = mk_sys(SYS_CLI, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1; end
          8'hFB: if (!SIMPLE_ONLY) begin u[0] = mk_sys(SYS_STI, 3'd0, 3'd0, 1'b0, 16'd0); u_cnt = 3'd1; end
          8'hFC: if (!SIMPLE_ONLY) begin u[0] = mk_uop(UOP_CLD, FU_SYS); u_cnt = 3'd1; end
          8'hFD: if (!SIMPLE_ONLY) begin u[0] = mk_uop(UOP_STD, FU_SYS); u_cnt = 3'd1; end

          // Group 3 (F6, F7): TEST imm, NOT, NEG, MUL, IMUL, DIV, IDIV
          8'hF6, 8'hF7: if (!SIMPLE_ONLY) begin
            w = !op[0] ? W8 : op_w;
            case (reg_f)
              3'd0, 3'd1: begin // TEST r/m, imm
                if (!is_mem) begin
                  u[0]              = mk_uop(UOP_TEST, FU_ALU);
                  u[0].width        = w;
                  u[0].rs1          = map_reg(rm, w);
                  u[0].rs1_hi8      = map_hi8(rm, w);
                  u[0].use_imm      = 1'b1;
                  u[0].imm          = imm;
                  u[0].writes_flags = 1'b1;
                  u[0].writes_cf    = 1'b1;
                  u_cnt             = 3'd1;
                end else begin
                  u[0]              = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1]              = mk_uop(UOP_TEST, FU_ALU);
                  u[1].width        = w; u[1].rs1 = REG_T0; u[1].use_imm = 1'b1; u[1].imm = imm;
                  u[1].writes_flags = 1'b1;
                  u[1].writes_cf    = 1'b1;
                  u_cnt             = 3'd2;
                end
              end
              3'd2, 3'd3: begin // NOT (/2) / NEG (/3)
                uop_un = (reg_f == 3'd2) ? UOP_NOT : UOP_NEG;
                if (!is_mem) begin
                  u[0]              = mk_uop(uop_un, FU_ALU);
                  u[0].width        = w;
                  u[0].rs1          = map_reg(rm, w);
                  u[0].rs1_hi8      = map_hi8(rm, w);
                  u[0].rd           = map_reg(rm, w);
                  u[0].rd_hi8       = map_hi8(rm, w);
                  u[0].writes_flags = (reg_f == 3'd3);
                  u[0].writes_cf    = (reg_f == 3'd3);
                  u_cnt             = 3'd1;
                end else if (!SIMPLE_ONLY) begin
                  n = 3'd0;
                  if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n]              = mk_ld(REG_T0, w, 1'b0, need_lea, REG_T2, 32'd0); n++;
                  u[n]              = mk_uop(uop_un, FU_ALU);
                  u[n].width        = w; u[n].rs1 = REG_T0; u[n].rd = REG_T1;
                  u[n].writes_flags = (reg_f == 3'd3);
                  u[n].writes_cf    = (reg_f == 3'd3);
                  n++;
                  u[n]              = mk_st(REG_T1, 1'b0, w, need_lea, REG_T2, 32'd0); n++;
                  u_cnt             = n;
                end
              end
              3'd4, 3'd5: if (!SIMPLE_ONLY) begin // MUL (/4) / IMUL (/5) 1-operand: AX=AL*r/m8 or EDX:EAX=EAX*r/m
                n = 3'd0;
                if (w == W8) begin
                  if (is_mem) begin
                    u[n] = mk_ld(REG_T0, W8, 1'b0, 1'b0, REG_NONE, 32'd0); n++;
                  end else begin
                    u[n] = mk_uop(UOP_MOV, FU_ALU);
                    u[n].width = W8; u[n].rs2 = map_reg(rm, W8); u[n].rs2_hi8 = map_hi8(rm, W8);
                    u[n].rd = REG_T0; n++;
                  end
                  u[n] = mk_uop(reg_f[0] ? UOP_IMUL : UOP_MUL_LO, FU_MUL);
                  u[n].width = W8; u[n].rs1 = REG_EAX; u[n].rs2 = REG_T0; u[n].rd = REG_EAX;
                  u[n].reads_flags = 1'b1; u[n].writes_flags = 1'b1; u[n].writes_cf = 1'b1; n++;
                  u_cnt = n;
                end else begin
                  if (is_mem) begin
                    u[n] = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0); n++;
                    msrc = REG_T0;
                  end else begin
                    // Use saved T1 when rm == EAX so MUL_HI still reads original EAX!
                    msrc = (rm == 3'd0) ? REG_T1 : {1'b0, rm};
                  end
                  u[n] = mk_uop(UOP_MOV, FU_ALU); u[n].rs2 = REG_EAX; u[n].rd = REG_T1; n++;
                  u[n] = mk_uop(reg_f[0] ? UOP_IMUL : UOP_MUL_LO, FU_MUL);
                  u[n].width = w; u[n].rs1 = REG_T1; u[n].rs2 = msrc; u[n].rd = REG_EAX;
                  u[n].reads_flags = 1'b1; u[n].writes_flags = 1'b1; u[n].writes_cf = 1'b1; n++;
                  if (w == W16) begin
                    u[n] = mk_uop(reg_f[0] ? UOP_IMUL_HI : UOP_MUL_HI, FU_MUL);
                    u[n].width = W16; u[n].rs1 = REG_T1; u[n].rs2 = msrc; u[n].rd = REG_T0; n++;
                    u[n] = mk_uop(UOP_MERGE_WORD, FU_ALU);
                    u[n].width = W16; u[n].rs1 = REG_EDX; u[n].rs2 = REG_T0; u[n].rd = REG_EDX; n++;
                  end else begin
                    u[n] = mk_uop(reg_f[0] ? UOP_IMUL_HI : UOP_MUL_HI, FU_MUL);
                    u[n].width = W32; u[n].rs1 = REG_T1; u[n].rs2 = msrc; u[n].rd = REG_EDX; n++;
                  end
                  u_cnt = n;
                end
              end
              default: if (!SIMPLE_ONLY) begin // DIV (/6) / IDIV (/7): AL=Q,AH=R (W8) or EAX=Q,EDX=R (W16/32)
                n = 3'd0;
                if (w == W8) begin
                  if (is_mem) begin
                    u[n] = mk_ld(REG_T0, W8, 1'b0, 1'b0, REG_NONE, 32'd0); n++;
                  end else begin
                    u[n] = mk_uop(UOP_MOV, FU_ALU);
                    u[n].width = W8; u[n].rs2 = map_reg(rm, W8); u[n].rs2_hi8 = map_hi8(rm, W8);
                    u[n].rd = REG_T0; n++;
                  end
                  u[n] = mk_uop(reg_f[0] ? UOP_IDIV_Q : UOP_DIV_Q, FU_MUL);
                  u[n].width = W8; u[n].rs1 = REG_EAX; u[n].rs2 = REG_T0; u[n].rd = REG_EAX; n++;
                  u_cnt = n;
                end else begin
                  if (is_mem) begin
                    u[n] = mk_ld(REG_T0, w, 1'b0, 1'b0, REG_NONE, 32'd0); n++;
                    dsrc = REG_T0;
                  end else begin
                    dsrc = {1'b0, rm};
                  end
                  // Save divisor to T0 if divisor is EAX or EDX
                  if (!is_mem && (rm == 3'd0 || rm == 3'd2)) begin
                    u[n] = mk_uop(UOP_MOV, FU_ALU); u[n].rs2 = {1'b0, rm}; u[n].rd = REG_T0; n++;
                    dsrc = REG_T0;
                  end
                  u[n] = mk_uop(UOP_DIV_PREP, FU_MUL); u[n].rs1 = REG_EDX; n++;
                  u[n] = mk_uop(reg_f[0] ? UOP_IDIV_Q : UOP_DIV_Q, FU_MUL);
                  u[n].width = w; u[n].rs1 = REG_EAX; u[n].rs2 = dsrc; u[n].rd = REG_EAX; n++;
                  u[n] = mk_uop(reg_f[0] ? UOP_IDIV_R : UOP_DIV_R, FU_MUL);
                  u[n].width = w;                       // the divide unit returns the remainder right after DIV_Q
                  if (w == W16) u[n].rs1 = REG_EDX;     // upper half is preserved
                  u[n].rd = REG_EDX; n++;
                  u_cnt = n;
                end
              end
            endcase
          end

          // Group 4/5 (FE, FF)
          8'hFE, 8'hFF: if (!SIMPLE_ONLY) begin
            w = !op[0] ? W8 : op_w;
            case (reg_f)
              3'd0, 3'd1: begin // INC / DEC r/m
                uop_id = reg_f[0] ? UOP_DEC : UOP_INC;
                if (!is_mem) begin
                  u[0]              = mk_uop(uop_id, FU_ALU);
                  u[0].width        = w;
                  u[0].rs1          = map_reg(rm, w);
                  u[0].rs1_hi8      = map_hi8(rm, w);
                  u[0].rd           = map_reg(rm, w);
                  u[0].rd_hi8       = map_hi8(rm, w);
                  u[0].writes_flags = 1'b1;
                  u_cnt             = 3'd1;
                end else if (!SIMPLE_ONLY) begin
                  n = 3'd0;
                  if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n]              = mk_ld(REG_T0, w, 1'b0, need_lea, REG_T2, 32'd0); n++;
                  u[n]              = mk_uop(uop_id, FU_ALU);
                  u[n].width        = w; u[n].rs1 = REG_T0; u[n].rd = REG_T1;
                  u[n].writes_flags = 1'b1; n++;
                  u[n]              = mk_st(REG_T1, 1'b0, w, need_lea, REG_T2, 32'd0); n++;
                  u_cnt             = n;
                end
              end
              3'd2: if (!SIMPLE_ONLY) begin // CALL r/m32 or r/m16 (FF only!)
                if (op == 8'hFE) begin
                  u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
                end else begin
                  n = 3'd0;
                  if (is_mem) begin
                    u[n] = mk_ld(REG_T1, op_w, 1'b0, 1'b0, REG_NONE, 32'd0); n++; tgt = REG_T1;
                  end else if (op_w == W16) begin
                    u[n] = mk_uop(UOP_MOVZX, FU_ALU); u[n].width = W16; u[n].rs2 = {1'b0, rm}; u[n].rd = REG_T1; n++; tgt = REG_T1;
                  end else if (rm == 3'd4) begin
                    u[n] = mk_uop(UOP_MOV, FU_ALU); u[n].rs2 = REG_ESP; u[n].rd = REG_T1; n++; tgt = REG_T1;
                  end else begin
                    tgt = {1'b0, rm};
                  end
                  // v6.4: Direct push-immediate UOP_ST -> CALL [mem] 5->4 uops (uop_cache-cacheable!) & CALL r32 4->3!
                  u[n] = mk_st(REG_NONE, 1'b0, op_w, 1'b1, REG_ESP, call_ret_ip); u[n].use_imm = 1'b1; n++;
                  u[n] = mk_uop(UOP_SUB, FU_ALU); u[n].width = sp_w; u[n].rs1 = REG_ESP; u[n].rd = REG_ESP;
                  u[n].use_imm = 1'b1; u[n].imm = (op_w == W16) ? 32'd2 : 32'd4; n++;
                  u[n] = mk_uop(UOP_JMP_IND, FU_BR); u[n].rs1 = tgt; u[n].is_branch = 1'b1; u[n].is_call = 1'b1; n++;
                  u_cnt = n;
                end
              end
              3'd3, 3'd5: if (!SIMPLE_ONLY) begin // CALL/JMP m16:16/32 (FF /3, FF /5)
                if ((op == 8'hFE) || !is_mem) begin
                  u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
                end else begin
                  n = 3'd0;
                  if (need_lea) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n] = mk_ld(REG_T0, op_w, 1'b0, need_lea, REG_T2, 32'd0); n++;
                  u[n] = mk_ld(REG_T1, W16,  1'b0, need_lea, REG_T2, (op_w == W16) ? 32'd2 : 32'd4);
                  if (!need_lea) u[n].imm = ea_disp + ((op_w == W16) ? 32'd2 : 32'd4);
                  n++;
                  u[n] = mk_sys((reg_f == 3'd3) ? SYS_FAR_CALL : SYS_FAR_JMP, 3'd0, 3'd0, 1'b0, 16'd0);
                  u[n].rs1 = REG_T0; u[n].rs2 = REG_T1; n++;
                  u_cnt = n;
                end
              end
              3'd4: begin // JMP r/m32 or r/m16 (FF only!)
                if (op == 8'hFE) begin
                  if (!SIMPLE_ONLY) begin
                    u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
                  end
                end else if (is_mem) begin
                  u[0]           = mk_ld(REG_T0, op_w, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1]           = mk_uop(UOP_JMP_IND, FU_BR);
                  u[1].rs1       = REG_T0;
                  u[1].is_branch = 1'b1;
                  u_cnt          = 3'd2;
                end else if (op_w == W16) begin
                  u[0]           = mk_uop(UOP_MOVZX, FU_ALU);
                  u[0].width     = W16; u[0].rs2 = {1'b0, rm}; u[0].rd = REG_T0;
                  u[1]           = mk_uop(UOP_JMP_IND, FU_BR);
                  u[1].rs1       = REG_T0;
                  u[1].is_branch = 1'b1;
                  u_cnt          = 3'd2;
                end else begin
                  u[0]           = mk_uop(UOP_JMP_IND, FU_BR);
                  u[0].rs1       = {1'b0, rm};
                  u[0].is_branch = 1'b1;
                  u_cnt          = 3'd1;
                end
              end
              3'd6: if (!SIMPLE_ONLY) begin // PUSH r/m32 or r/m16 (FF only!)
                if (op == 8'hFE) begin
                  u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
                end else if (is_mem) begin
                  u[0]         = mk_ld(REG_T0, op_w, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1]         = mk_st(REG_T0, 1'b0, op_w, 1'b1, REG_ESP, (op_w == W16) ? -32'd2 : -32'd4);
                  u[2]         = mk_uop(UOP_SUB, FU_ALU);
                  u[2].width   = sp_w; u[2].rs1 = REG_ESP; u[2].rd = REG_ESP;
                  u[2].use_imm = 1'b1; u[2].imm = (op_w == W16) ? 32'd2 : 32'd4;
                  u_cnt        = 3'd3;
                end else begin
                  u[0]         = mk_st({1'b0, rm}, 1'b0, op_w, 1'b1, REG_ESP, (op_w == W16) ? -32'd2 : -32'd4);
                  u[1]         = mk_uop(UOP_SUB, FU_ALU);
                  u[1].width   = sp_w; u[1].rs1 = REG_ESP; u[1].rd = REG_ESP;
                  u[1].use_imm = 1'b1; u[1].imm = (op_w == W16) ? 32'd2 : 32'd4;
                  u_cnt        = 3'd2;
                end
              end
              default: if (!SIMPLE_ONLY) begin
                u[0] = mk_uop(UOP_FAULT, FU_SYS); u[0].imm = {27'd0, EXC_UD}; u_cnt = 3'd1;
              end
            endcase
          end

          default: begin
            u[0]  = mk_uop(UOP_NOP, FU_ALU);
            u_cnt = 3'd1;
          end
        endcase
      end

      // Mark final uop of this x86 instruction (used for retired x86 instruction count)
      if (u_cnt != 3'd0) u[u_cnt - 3'd1].is_last_uop = 1'b1;
      if (SIMPLE_ONLY) begin
        for (int i = 2; i < 7; i++) u[i] = '0;
      end
    end
  end

endmodule
