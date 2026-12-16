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
  input  logic                          pfx_66,
  input  logic                          pfx_rep,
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

  // Addressing mode decode helper
  logic        is_mem;
  logic        ea_has_base, ea_has_idx;
  logic [3:0]  ea_base, ea_idx;
  logic [1:0]  ea_scale;
  logic [31:0] ea_disp;

  always_comb begin
    is_mem      = has_modrm && (mod != 2'b11);
    ea_has_base = 1'b0;
    ea_has_idx  = 1'b0;
    ea_base     = REG_NONE;
    ea_idx      = REG_NONE;
    ea_scale    = 2'd0;
    ea_disp     = disp;
    if (is_mem) begin
      if (has_sib) begin
        if (!(mod == 2'b00 && bas_f == 3'd5)) begin
          ea_has_base = 1'b1;
          ea_base     = {1'b0, bas_f};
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
        end
      end
    end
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
      3'd4: return UOP_SHL;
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
    return x;
  endfunction

  // Build a Load uop into `dst` (integer or FP)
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
    end else begin
      x.has_base = ea_has_base;
      x.rs1      = ea_base;
      x.has_idx  = ea_has_idx;
      x.rs2      = ea_idx;
      x.scale    = ea_scale;
      x.imm      = ea_disp;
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
    end else if (!ea_has_base && ea_has_idx) begin
      // 1-uop scaled-index store [idx*scale + disp] (sort8111, bits3, huff5000, emu3000!)
      x.has_base = 1'b0;
      x.has_idx  = 1'b1;
      x.rs1      = ea_idx;
      x.scale    = ea_scale;
      x.imm      = ea_disp;
    end else begin
      x.has_base = ea_has_base;
      x.rs1      = ea_base;
      x.imm      = ea_disp;
    end
    return x;
  endfunction

  // Build LEA into temp reg
  function automatic dec_uop_t mk_lea(input logic [3:0] dst);
    dec_uop_t x;
    x          = mk_uop(UOP_LEA, FU_ALU);
    x.rd       = dst;
    x.has_base = ea_has_base;
    x.rs1      = ea_base;
    x.has_idx  = ea_has_idx;
    x.rs2      = ea_idx;
    x.scale    = ea_scale;
    x.imm      = ea_disp;
    return x;
  endfunction

  width_t op_w;
  wire    need_lea = ea_has_base && ea_has_idx;
  always_comb begin
    for (int i = 0; i < 7; i++) u[i] = '0;
    u_cnt = 3'd0;
    op_w  = pfx_66 ? W16 : W32;

    if (valid_in) begin
      if (is_0f) begin
        // ====================================================================
        // 0F xx Two-Byte Opcodes
        // ====================================================================
        casez (op)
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

          8'b1000_????: begin // 0F 80..8F Jcc rel32
            u[0]             = mk_uop(UOP_JCC, FU_BR);
            u[0].reads_flags = (op[3:1] != 3'd1);
            u[0].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
            u[0].cc          = op[3:0];
            u[0].imm         = next_pc + imm;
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
              logic [2:0] n;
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

          8'hA3, 8'hAB, 8'hB3, 8'hBB: begin // BT / BTS / BTR / BTC r/m, r
            logic [3:0] bcc;
            logic       bmod;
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
              logic [2:0] n;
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

          8'hA4, 8'hAC: begin // SHLD / SHRD r/m, r, imm8
            uop_op_t sop;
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
              logic [2:0] n;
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

          8'hAF: begin // IMUL r, r/m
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
            width_t cw;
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
              logic [2:0] n;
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

          8'hB6, 8'hB7, 8'hBE, 8'hBF: begin // MOVZX / MOVSX r32, r/m8 or r/m16
            width_t sw;
            logic   sext;
            sw   = op[0] ? W16 : W8;
            sext = op[3]; // BE/BF = sign-extend
            if (!is_mem) begin
              u[0]         = mk_uop(sext ? UOP_MOVSX : UOP_MOVZX, FU_ALU);
              u[0].width   = sw;
              u[0].rs2     = map_reg(rm, sw);
              u[0].rs2_hi8 = map_hi8(rm, sw);
              u[0].rd      = {1'b0, reg_f};
              u_cnt        = 3'd1;
            end else begin
              // Single 1-uop Load directly into 32-bit dest!
              u[0]  = mk_ld({1'b0, reg_f}, sw, sext, 1'b0, REG_NONE, 32'd0);
              u_cnt = 3'd1;
            end
          end

          8'hBA: begin // Group 8: /4 BT, /5 BTS, /6 BTR, /7 BTC r/m, imm8
            logic [3:0] bcc;
            logic       bmod;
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
              logic [2:0] n;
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

          8'hBC, 8'hBD: begin // BSF / BSR r, r/m
            logic [3:0] bcc;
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
            width_t xw;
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
              logic [2:0] n;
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

          8'b1100_1???: begin // 0F C8..CF BSWAP r32
            u[0]       = mk_uop(UOP_CDQ, FU_ALU);
            u[0].width = W32;
            u[0].cc    = 4'd3;
            u[0].rs1   = {1'b0, op[2:0]};
            u[0].rd    = {1'b0, op[2:0]};
            u_cnt      = 3'd1;
          end

          default: begin
            u[0]  = mk_uop(UOP_NOP, FU_ALU);
            u_cnt = 3'd1;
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
            width_t  w;
            uop_op_t aop;
            logic    is_cmp, is_carry;
            w        = !op[0] ? W8 : op_w;
            aop      = grp_alu_op(op[5:3]);
            is_cmp   = (aop == UOP_CMP);
            is_carry = (aop == UOP_ADC) || (aop == UOP_SBB);
            if (!is_mem) begin
              logic [2:0] d3, s3;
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
              logic [2:0] n;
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
            width_t  w;
            uop_op_t aop;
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

          // INC / DEC r32/16 (40..4F) — writes SPAZO only, preserves CF via split CF rename!
          8'b0100_????: begin
            u[0]              = mk_uop(op[3] ? UOP_DEC : UOP_INC, FU_ALU);
            u[0].width        = op_w;
            u[0].rs1          = {1'b0, op[2:0]};
            u[0].rd           = {1'b0, op[2:0]};
            u[0].writes_flags = 1'b1;
            u_cnt             = 3'd1;
          end

          // PUSH r32 (50..57)
          8'b0101_0???: begin
            u[0]       = mk_st({1'b0, op[2:0]}, 1'b0, op_w, 1'b1, REG_ESP, pfx_66 ? -32'd2 : -32'd4);
            u[1]       = mk_uop(UOP_SUB, FU_ALU);
            u[1].rs1   = REG_ESP; u[1].rd = REG_ESP;
            u[1].use_imm = 1'b1; u[1].imm = pfx_66 ? 32'd2 : 32'd4;
            u_cnt      = 3'd2;
          end

          // POP r32 (58..5F)
          8'b0101_1???: begin
            if (op[2:0] == 3'd4) begin
              // POP ESP: loaded value replaces ESP directly!
              u[0]  = mk_ld(REG_ESP, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);
              u_cnt = 3'd1;
            end else begin
              u[0]         = mk_ld({1'b0, op[2:0]}, op_w, 1'b0, 1'b1, REG_ESP, 32'd0);
              u[1]         = mk_uop(UOP_ADD, FU_ALU);
              u[1].rs1     = REG_ESP; u[1].rd = REG_ESP;
              u[1].use_imm = 1'b1; u[1].imm = pfx_66 ? 32'd2 : 32'd4;
              u_cnt        = 3'd2;
            end
          end

          // PUSH imm32 / imm8 (68, 6A)
          8'h68, 8'h6A: if (!SIMPLE_ONLY) begin
            u[0]         = mk_uop(UOP_MOV, FU_ALU);
            u[0].rd      = REG_T0; u[0].use_imm = 1'b1; u[0].imm = imm;
            u[1]         = mk_st(REG_T0, 1'b0, op_w, 1'b1, REG_ESP, pfx_66 ? -32'd2 : -32'd4);
            u[2]         = mk_uop(UOP_SUB, FU_ALU);
            u[2].rs1     = REG_ESP; u[2].rd = REG_ESP;
            u[2].use_imm = 1'b1; u[2].imm = pfx_66 ? 32'd2 : 32'd4;
            u_cnt        = 3'd3;
          end

          // IMUL r, r/m, imm (69, 6B)
          8'h69, 8'h6B: begin
            if (op_w == W16) begin
              if (!SIMPLE_ONLY) begin
                logic [2:0] n;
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
          8'b0111_????: begin
            u[0]             = mk_uop(UOP_JCC, FU_BR);
            u[0].reads_flags = (op[3:1] != 3'd1);
            u[0].reads_cf    = (op[3:1] == 3'd1) || (op[3:1] == 3'd3);
            u[0].cc          = op[3:0];
            u[0].imm         = next_pc + imm;
            u[0].is_branch   = 1'b1;
            u_cnt            = 3'd1;
          end

          // Group 1 Immediate ALU (80..83)
          8'h80, 8'h81, 8'h82, 8'h83: begin
            width_t  w;
            uop_op_t aop;
            logic    is_cmp, is_carry;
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
              logic [2:0] n;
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
            width_t w;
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
          8'h86, 8'h87: begin
            width_t w;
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
              logic [2:0] n;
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
            width_t w;
            w = !op[0] ? W8 : op_w;
            if (!is_mem) begin
              logic [2:0] d3, s3;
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

          // LEA r32, [mem] (8D)
          8'h8D: begin
            u[0]  = mk_lea({1'b0, reg_f});
            u_cnt = 3'd1;
          end

          // NOP (90)
          8'h90: begin
            u[0]  = mk_uop(UOP_NOP, FU_ALU);
            u_cnt = 3'd1;
          end

          // XCHG EAX, r32 (91..97)
          8'h91, 8'h92, 8'h93, 8'h94, 8'h95, 8'h96, 8'h97: if (!SIMPLE_ONLY) begin
            logic [3:0] r3;
            r3 = {1'b0, op[2:0]};
            u[0] = mk_uop(UOP_MOV, FU_ALU); u[0].width = op_w; u[0].rs2 = REG_EAX; u[0].rd = REG_T0;
            u[1] = mk_uop(UOP_MOV, FU_ALU); u[1].width = op_w; u[1].rs1 = (op_w!=W32)?REG_EAX:REG_NONE; u[1].rs2 = r3; u[1].rd = REG_EAX;
            u[2] = mk_uop(UOP_MOV, FU_ALU); u[2].width = op_w; u[2].rs1 = (op_w!=W32)?r3:REG_NONE; u[2].rs2 = REG_T0; u[2].rd = r3;
            u_cnt = 3'd3;
          end

          // CWDE (98) / CDQ (99) / SAHF (9E) / LAHF (9F)
          8'h98: begin
            u[0] = mk_uop(UOP_MOVSX, FU_ALU); u[0].width = W16; u[0].rs2 = REG_EAX; u[0].rd = REG_EAX; u_cnt = 3'd1;
          end
          8'h99: begin
            u[0] = mk_uop(UOP_CDQ, FU_ALU); u[0].rs1 = REG_EAX; u[0].rd = REG_EDX; u_cnt = 3'd1;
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
            width_t w;
            w = !op[0] ? W8 : op_w;
            if (w == W32) begin
              u[0]          = mk_uop(UOP_LD, FU_LD);
              u[0].width    = W32; u[0].rd = REG_EAX; u[0].imm = imm;
              u_cnt         = 3'd1;
            end else begin
              u[0]          = mk_uop(UOP_LD, FU_LD);
              u[0].width    = w; u[0].rd = REG_T0; u[0].imm = imm;
              u[1]          = mk_uop((w==W8)?UOP_MERGE_BYTE:UOP_MERGE_WORD, FU_ALU);
              u[1].width    = w; u[1].rs1 = REG_EAX; u[1].rs2 = REG_T0; u[1].rd = REG_EAX;
              u_cnt         = 3'd2;
            end
          end
          8'hA2, 8'hA3: begin
            width_t w;
            w = !op[0] ? W8 : op_w;
            u[0]       = mk_uop(UOP_ST, FU_ST);
            u[0].width = w; u[0].rs2 = REG_EAX; u[0].imm = imm;
            u_cnt      = 3'd1;
          end

          // REP MOVSB/MOVSD/STOSB/STOSD (A4, A5, AA, AB)
          8'hA4, 8'hA5, 8'hAA, 8'hAB: if (!SIMPLE_ONLY) begin
            width_t w;
            logic [31:0] step_b;
            logic is_copy;
            w       = !op[0] ? W8 : op_w;
            step_b  = (w == W8) ? (df_flag ? -32'd1 : 32'd1) :
                      (w == W16)? (df_flag ? -32'd2 : 32'd2) :
                                  (df_flag ? -32'd4 : 32'd4);
            is_copy = (op == 8'hA4 || op == 8'hA5);
            if (!pfx_rep) begin
              if (is_copy) begin
                u[0] = mk_ld(REG_T0, w, 1'b0, 1'b1, REG_ESI, 32'd0);
                u[1] = mk_st(REG_T0, 1'b0, w, 1'b1, REG_EDI, 32'd0);
                u[2] = mk_uop(UOP_ADD, FU_ALU); u[2].rs1 = REG_ESI; u[2].rd = REG_ESI; u[2].use_imm = 1'b1; u[2].imm = step_b;
                u[3] = mk_uop(UOP_ADD, FU_ALU); u[3].rs1 = REG_EDI; u[3].rd = REG_EDI; u[3].use_imm = 1'b1; u[3].imm = step_b;
                u_cnt = 3'd4;
              end else begin
                u[0] = mk_st(REG_EAX, 1'b0, w, 1'b1, REG_EDI, 32'd0);
                u[1] = mk_uop(UOP_ADD, FU_ALU); u[1].rs1 = REG_EDI; u[1].rd = REG_EDI; u[1].use_imm = 1'b1; u[1].imm = step_b;
                u_cnt = 3'd2;
              end
            end else if (is_copy) begin
              // REP MOVSB / MOVSD: zero-flag-touching OoO streaming loop!
              // 0: JZ_REG ECX -> next_pc (predicted NOT taken)
              u[0]             = mk_uop(UOP_JCC, FU_BR);
              u[0].has_base    = 1'b1; u[0].rs1 = REG_ECX; u[0].cc = 4'd0;
              u[0].imm         = next_pc;
              u[0].is_branch   = 1'b1;
              u[0].pred_taken  = 1'b0;
              u[0].pred_target = next_pc;
              // 1: LD T0, [ESI]
              u[1]             = mk_ld(REG_T0, w, 1'b0, 1'b1, REG_ESI, 32'd0);
              // 2: ST [EDI], T0
              u[2]             = mk_st(REG_T0, 1'b0, w, 1'b1, REG_EDI, 32'd0);
              // 3: ADD ESI, step
              u[3]             = mk_uop(UOP_ADD, FU_ALU); u[3].rs1 = REG_ESI; u[3].rd = REG_ESI; u[3].use_imm = 1'b1; u[3].imm = step_b;
              // 4: ADD EDI, step
              u[4]             = mk_uop(UOP_ADD, FU_ALU); u[4].rs1 = REG_EDI; u[4].rd = REG_EDI; u[4].use_imm = 1'b1; u[4].imm = step_b;
              // 5: SUB ECX, 1
              u[5]             = mk_uop(UOP_SUB, FU_ALU); u[5].rs1 = REG_ECX; u[5].rd = REG_ECX; u[5].use_imm = 1'b1; u[5].imm = 32'd1;
              // 6: JNZ_REG ECX -> pc (loop back!)
              u[6]             = mk_uop(UOP_JCC, FU_BR);
              u[6].has_base    = 1'b1; u[6].rs1 = REG_ECX; u[6].cc = 4'd1;
              u[6].imm         = pc;
              u[6].is_branch   = 1'b1;
              u[6].pred_taken  = pred_taken;
              u[6].pred_target = pred_target;
              u_cnt            = 3'd7;
            end else begin
              // REP STOSB / STOSD
              u[0]             = mk_uop(UOP_JCC, FU_BR);
              u[0].has_base    = 1'b1; u[0].rs1 = REG_ECX; u[0].cc = 4'd0;
              u[0].imm         = next_pc;
              u[0].is_branch   = 1'b1;
              u[0].pred_taken  = 1'b0;
              u[0].pred_target = next_pc;
              u[1]             = mk_st(REG_EAX, 1'b0, w, 1'b1, REG_EDI, 32'd0);
              u[2]             = mk_uop(UOP_ADD, FU_ALU); u[2].rs1 = REG_EDI; u[2].rd = REG_EDI; u[2].use_imm = 1'b1; u[2].imm = step_b;
              u[3]             = mk_uop(UOP_SUB, FU_ALU); u[3].rs1 = REG_ECX; u[3].rd = REG_ECX; u[3].use_imm = 1'b1; u[3].imm = 32'd1;
              u[4]             = mk_uop(UOP_JCC, FU_BR);
              u[4].has_base    = 1'b1; u[4].rs1 = REG_ECX; u[4].cc = 4'd1;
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
            width_t  w;
            uop_op_t sop;
            logic    by_cl, by_1, is_rot, imm_nz;
            logic    sh_r_flg, sh_r_cf, sh_w_flg;
            w        = !op[0] ? W8 : op_w;
            sop      = grp_sh_op(reg_f);
            by_cl    = (op == 8'hD2 || op == 8'hD3);
            by_1     = (op == 8'hD0 || op == 8'hD1);
            is_rot   = (sop == UOP_ROL) || (sop == UOP_ROR);
            imm_nz   = by_1 || (imm[4:0] != 5'd0);
            // Non-zero immediate SHL/SHR/SAR never reads old flags (huge ILP win!);
            // imm==0 touches no flags at all; CL shift may be 0 so reads both.
            sh_r_flg = by_cl ? 1'b1 : (imm_nz ? is_rot : 1'b0);
            sh_r_cf  = by_cl;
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
              logic [2:0] n;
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
            u[0]           = mk_ld(REG_T0, W32, 1'b0, 1'b1, REG_ESP, 32'd0);
            u[1]           = mk_uop(UOP_ADD, FU_ALU);
            u[1].rs1       = REG_ESP; u[1].rd = REG_ESP;
            u[1].use_imm   = 1'b1; u[1].imm = 32'd4 + ((op == 8'hC2) ? imm : 32'd0);
            u[2]           = mk_uop(UOP_JMP_IND, FU_BR);
            u[2].rs1       = REG_T0;
            u[2].is_branch = 1'b1;
            u[2].is_ret    = 1'b1;
            u_cnt          = 3'd3;
          end

          // MOV r/m, imm (C6, C7)
          8'hC6, 8'hC7: begin
            width_t w;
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
              logic [2:0] n;
              n = 3'd0;
              if (!SIMPLE_ONLY && ea_has_idx) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_uop(UOP_MOV, FU_ALU); u[n].rd = REG_T0; u[n].use_imm = 1'b1; u[n].imm = imm; n++;
              u[n] = mk_st(REG_T0, 1'b0, w, (!SIMPLE_ONLY && ea_has_idx), REG_T2, 32'd0); n++;
              u_cnt = n;
            end
          end

          // LEAVE (C9): ESP = EBP; POP EBP (u[0] reads OLD EBP before u[1] overwrites EBP)
          8'hC9: if (!SIMPLE_ONLY) begin
            u[0]         = mk_uop(UOP_ADD, FU_ALU);
            u[0].rs1     = REG_EBP; u[0].rd = REG_ESP; u[0].use_imm = 1'b1; u[0].imm = 32'd4;
            u[1]         = mk_ld(REG_EBP, W32, 1'b0, 1'b1, REG_EBP, 32'd0);
            u_cnt        = 3'd2;
          end

          // ==================================================================
          // x87 FPU Opcodes (D8 .. DF)
          // ==================================================================
          8'hD8, 8'hDA, 8'hDC, 8'hDE: begin
            if (is_mem) begin
              // Memory-operand x87 arithmetic/compare:
              // D8=fp32 (fmt=0), DC=fp64 (fmt=1), DA=int32 (fmt=2), DE=int16 (fmt=3)
              logic [1:0] fmt;
              fmt = (op == 8'hD8) ? 2'd0 : (op == 8'hDC) ? 2'd1 : (op == 8'hDA) ? 2'd2 : 2'd3;
              // Uop 0: Load & expand directly into FP_T
              u[0]            = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc         = {2'b00, fmt};
              u[0].has_base   = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx    = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm        = ea_disp;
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
              end else if (op == 8'hDE && modrm == 8'hD9) begin // FCOMPP
                u[0] = mk_uop(UOP_FP_CMP, FU_FP);
                u[0].fp_src1_en = 1; u[0].fp_src1_st = 3'd0;
                u[0].fp_src2_en = 1; u[0].fp_src2_st = 3'd1;
                u[0].fp_writes_cc = 1'b1;
                u[0].fp_pop       = 2'd2;
                u_cnt = 3'd1;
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

          8'hD9: begin
            if (is_mem) begin
              case (reg_f)
                3'd0: begin // FLD m32fp (1 uop!)
                  u[0]           = mk_uop(UOP_LD_FP, FU_LD);
                  u[0].cc        = 4'd0; // fp32
                  u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
                  u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
                  u[0].imm       = ea_disp;
                  u[0].fp_push   = 1'b1;
                  u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
                  u_cnt          = 3'd1;
                end
                3'd2, 3'd3: begin // FST / FSTP m32fp
                  logic [2:0] n;
                  n = 3'd0;
                  if (!SIMPLE_ONLY && ea_has_idx) begin u[n] = mk_lea(REG_T2); n++; end
                  u[n]            = mk_uop(UOP_FP_PACK, FU_FP);
                  u[n].cc         = 4'd0; // fp32
                  u[n].fp_src1_en = 1'b1; u[n].fp_src1_st = 3'd0;
                  u[n].fp_pop     = reg_f[0] ? 2'd1 : 2'd0;
                  u[n].rd         = REG_T0;
                  n++;
                  u[n]            = mk_st(REG_T0, 1'b0, W32, (!SIMPLE_ONLY && ea_has_idx), REG_T2, 32'd0);
                  n++;
                  u_cnt           = n;
                end
                3'd5: if (!SIMPLE_ONLY) begin // FLDCW m16 (OoO renamed FPCW on ALU2, UC-cacheable!)
                  u[0]     = mk_ld(REG_T0, W16, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1]     = mk_uop(UOP_FP_FLDCW, FU_ALU);
                  u[1].rs1 = REG_T0;
                  u_cnt    = 3'd2;
                end
                3'd7: if (!SIMPLE_ONLY) begin // FNSTCW m16 (OoO renamed FPCW on ALU2, UC-cacheable!)
                  logic [2:0] n;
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
              end else case (modrm)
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
                8'hE8: begin // FLD1
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd1; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hEE: begin // FLDZ
                  u[0] = mk_uop(UOP_FP_CONST, FU_FP);
                  u[0].cc = 4'd0; u[0].fp_push = 1; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                8'hFA: begin // FSQRT
                  u[0] = mk_uop(UOP_FP_SQRT, FU_FP);
                  u[0].fp_src1_en = 1; u[0].fp_src1_st = 0; u[0].fp_dst_en = 1; u[0].fp_dst_st = 0;
                  u_cnt = 3'd1;
                end
                default: begin u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1; end
              endcase
            end
          end

          8'hDB: begin
            if (is_mem && reg_f == 3'd0) begin // FILD m32int
              u[0]           = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc        = 4'd2; // int32
              u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm       = ea_disp;
              u[0].fp_push   = 1'b1;
              u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
              u_cnt          = 3'd1;
            end else if (is_mem && (reg_f == 3'd2 || reg_f == 3'd3)) begin // FIST/FISTP m32int
              logic [2:0] n;
              n = 3'd0;
              if (!SIMPLE_ONLY && ea_has_idx) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_uop(UOP_FP_PACK, FU_FP); u[n].cc = 4'd3;
              u[n].fp_src1_en = 1; u[n].fp_src1_st = 0; u[n].fp_pop = reg_f[0] ? 2'd1 : 2'd0; u[n].rd = REG_T0; n++;
              u[n] = mk_st(REG_T0, 1'b0, W32, (!SIMPLE_ONLY && ea_has_idx), REG_T2, 32'd0); n++;
              u_cnt = n;
            end else begin
              u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
            end
          end

          8'hDD: begin
            if (is_mem) begin
              case (reg_f)
                3'd0: begin // FLD m64fp (1 uop!)
                  u[0]           = mk_uop(UOP_LD_FP, FU_LD);
                  u[0].cc        = 4'd1; // fp64
                  u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
                  u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
                  u[0].imm       = ea_disp;
                  u[0].fp_push   = 1'b1;
                  u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
                  u_cnt          = 3'd1;
                end
                3'd2, 3'd3: if (!SIMPLE_ONLY) begin // FST / FSTP m64fp (writes T0=lo, T1=hi!)
                  logic [2:0] n;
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
                default: begin u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1; end
              endcase
            end else begin
              case (reg_f)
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

          8'hDF: begin
            if (is_mem && reg_f == 3'd0) begin // FILD m16int
              u[0]           = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc        = 4'd3; // int16
              u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm       = ea_disp;
              u[0].fp_push   = 1'b1;
              u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
              u_cnt          = 3'd1;
            end else if (is_mem && (reg_f == 3'd2 || reg_f == 3'd3)) begin // FIST/FISTP m16int
              logic [2:0] n;
              n = 3'd0;
              if (!SIMPLE_ONLY && need_lea) begin u[n] = mk_lea(REG_T2); n++; end
              u[n] = mk_uop(UOP_FP_PACK, FU_FP); u[n].cc = 4'd3;
              u[n].fp_src1_en = 1; u[n].fp_src1_st = 0; u[n].fp_pop = reg_f[0] ? 2'd1 : 2'd0; u[n].rd = REG_T0; n++;
              u[n] = mk_st(REG_T0, 1'b0, W16, (!SIMPLE_ONLY && need_lea), REG_T2, 32'd0); n++;
              u_cnt = n;
            end else if (is_mem && reg_f == 3'd5) begin // FILD m64int
              u[0]           = mk_uop(UOP_LD_FP, FU_LD);
              u[0].cc        = 4'd4; // int64
              u[0].has_base  = ea_has_base; u[0].rs1 = ea_base;
              u[0].has_idx   = ea_has_idx;  u[0].rs2 = ea_idx; u[0].scale = ea_scale;
              u[0].imm       = ea_disp;
              u[0].fp_push   = 1'b1;
              u[0].fp_dst_en = 1'b1; u[0].fp_dst_st = 3'd0;
              u_cnt          = 3'd1;
            end else if (!SIMPLE_ONLY && is_mem && reg_f == 3'd7) begin // FISTP m64int
              logic [2:0] n;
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
            end else if (!is_mem && modrm == 8'hE0) begin // FNSTSW AX
              u[0]             = mk_uop(UOP_FP_FNSTSW, FU_FP);
              u[0].width       = W16;
              u[0].rs1         = REG_EAX;
              u[0].rd          = REG_EAX;
              u[0].fp_reads_cc = 1'b1;
              u_cnt            = 3'd1;
            end else begin
              u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1;
            end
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

          // CALL rel32 (E8)
          8'hE8: if (!SIMPLE_ONLY) begin
            u[0]           = mk_uop(UOP_MOV, FU_ALU);
            u[0].rd        = REG_T0; u[0].use_imm = 1'b1; u[0].imm = next_pc;
            u[1]           = mk_st(REG_T0, 1'b0, W32, 1'b1, REG_ESP, -32'd4);
            u[2]           = mk_uop(UOP_SUB, FU_ALU);
            u[2].rs1       = REG_ESP; u[2].rd = REG_ESP; u[2].use_imm = 1'b1; u[2].imm = 32'd4;
            // Verify prediction on Port 0 (or zero-cost JMP_REL)
            u[3]           = mk_uop(UOP_JMP_REL, FU_BR);
            u[3].imm       = next_pc + imm;
            u[3].is_branch = 1'b1;
            u[3].is_call   = 1'b1;
            u_cnt          = 3'd4;
          end

          // JMP rel32 (E9) / JMP rel8 (EB)
          8'hE9, 8'hEB: begin
            u[0]           = mk_uop(UOP_JMP_REL, FU_BR);
            u[0].imm       = next_pc + imm;
            u[0].is_branch = 1'b1;
            u_cnt          = 3'd1;
          end

          // HLT (F4), CLD (FC), STD (FD)
          8'hF4: if (!SIMPLE_ONLY) begin u[0] = mk_uop(UOP_HLT, FU_SYS); u_cnt = 3'd1; end
          8'hFC: if (!SIMPLE_ONLY) begin u[0] = mk_uop(UOP_CLD, FU_SYS); u_cnt = 3'd1; end
          8'hFD: if (!SIMPLE_ONLY) begin u[0] = mk_uop(UOP_STD, FU_SYS); u_cnt = 3'd1; end

          // Group 3 (F6, F7): TEST imm, NOT, NEG, MUL, IMUL, DIV, IDIV
          8'hF6, 8'hF7: begin
            width_t w;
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
                uop_op_t uop_un;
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
                  logic [2:0] n;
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
                logic [2:0] n;
                logic [3:0] msrc;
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
                logic [2:0] n;
                logic [3:0] dsrc;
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
                  u[n].width = w; u[n].rs1 = REG_EDX; u[n].rs2 = REG_EAX; // serialized after DIV_Q via EAX!
                  u[n].rd = REG_EDX; n++;
                  u_cnt = n;
                end
              end
            endcase
          end

          // Group 4/5 (FE, FF)
          8'hFE, 8'hFF: begin
            width_t w;
            w = !op[0] ? W8 : op_w;
            case (reg_f)
              3'd0, 3'd1: begin // INC / DEC r/m
                uop_op_t uop_id;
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
                  logic [2:0] n;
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
              3'd2: if (!SIMPLE_ONLY) begin // CALL r/m32
                logic [2:0] n;
                logic [3:0] tgt;
                n = 3'd0;
                if (is_mem) begin u[n] = mk_ld(REG_T1, W32, 1'b0, 1'b0, REG_NONE, 32'd0); n++; tgt = REG_T1; end
                else tgt = {1'b0, rm};
                u[n] = mk_uop(UOP_MOV, FU_ALU); u[n].rd = REG_T0; u[n].use_imm = 1'b1; u[n].imm = next_pc; n++;
                u[n] = mk_st(REG_T0, 1'b0, W32, 1'b1, REG_ESP, -32'd4); n++;
                u[n] = mk_uop(UOP_SUB, FU_ALU); u[n].rs1 = REG_ESP; u[n].rd = REG_ESP; u[n].use_imm = 1'b1; u[n].imm = 32'd4; n++;
                u[n] = mk_uop(UOP_JMP_IND, FU_BR); u[n].rs1 = tgt; u[n].is_branch = 1'b1; u[n].is_call = 1'b1; n++;
                u_cnt = n;
              end
              3'd4: begin // JMP r/m32 (switch tables!)
                if (is_mem) begin
                  u[0]           = mk_ld(REG_T0, W32, 1'b0, 1'b0, REG_NONE, 32'd0);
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
              3'd6: if (!SIMPLE_ONLY) begin // PUSH r/m32
                if (is_mem) begin
                  u[0]         = mk_ld(REG_T0, op_w, 1'b0, 1'b0, REG_NONE, 32'd0);
                  u[1]         = mk_st(REG_T0, 1'b0, op_w, 1'b1, REG_ESP, pfx_66 ? -32'd2 : -32'd4);
                  u[2]         = mk_uop(UOP_SUB, FU_ALU);
                  u[2].rs1     = REG_ESP; u[2].rd = REG_ESP;
                  u[2].use_imm = 1'b1; u[2].imm = pfx_66 ? 32'd2 : 32'd4;
                  u_cnt        = 3'd3;
                end else begin
                  u[0]         = mk_st({1'b0, rm}, 1'b0, op_w, 1'b1, REG_ESP, pfx_66 ? -32'd2 : -32'd4);
                  u[1]         = mk_uop(UOP_SUB, FU_ALU);
                  u[1].rs1     = REG_ESP; u[1].rd = REG_ESP;
                  u[1].use_imm = 1'b1; u[1].imm = pfx_66 ? 32'd2 : 32'd4;
                  u_cnt        = 3'd2;
                end
              end
              default: begin u[0] = mk_uop(UOP_NOP, FU_ALU); u_cnt = 3'd1; end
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
