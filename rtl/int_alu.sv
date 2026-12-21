// ============================================================================
// int_alu.sv — Single-Cycle Full x86-32 Integer ALU + Barrel Shifter + Branch
// Clean combinational datapath (<= 8 LUT levels on XCKU5P -> 250+ MHz)
// ============================================================================
module int_alu #(
  parameter bit FAST_BR = 1'b0,
  parameter bit EXT_ALU = 1'b0  // 1 on ALU2 only: RCL/RCR, BCD, CLC/STC/CMC (0 gates added to u_alu0!)
) (
  input  x86_k62_pkg::uop_op_t op,
  input  x86_k62_pkg::width_t  width,
  input  logic [31:0]          src1_full,
  input  logic [31:0]          src2_full,
  input  logic [31:0]          imm,
  input  logic                 use_imm,
  input  logic                 is_fused,
  input  logic                 is_pred,
  input  logic [15:0]          fuse_imm,
  input  logic                 rs1_hi8,
  input  logic                 rs2_hi8,
  input  logic                 rd_hi8,
  input  logic [3:0]           cc,
  input  logic [1:0]           scale,
  input  logic                 has_base,
  input  logic                 has_idx,
  input  logic [5:0]           old_flags,
  output logic [31:0]          result,
  output logic [5:0]           new_flags,
  output logic                 br_taken,
  output logic [31:0]          br_target
);
  import x86_k62_pkg::*;

  // Extract operand lanes
  logic [31:0] b_raw, a_lane, b_lane;
  always_comb begin
    b_raw = use_imm ? (is_fused ? {{16{fuse_imm[15]}}, fuse_imm} : imm) : src2_full;
    case (width)
      W8: begin
        a_lane = {24'd0, rs1_hi8 ? src1_full[15:8] : src1_full[7:0]};
        b_lane = {24'd0, (!use_imm && rs2_hi8) ? src2_full[15:8] : b_raw[7:0]};
      end
      W16: begin
        a_lane = {16'd0, src1_full[15:0]};
        b_lane = {16'd0, b_raw[15:0]};
      end
      default: begin
        if (has_base && ((op == UOP_XOR) || (op == UOP_SUB))) begin
          a_lane = 32'd0;
          b_lane = 32'd0;
        end else begin
          a_lane = src1_full;
          b_lane = b_raw;
        end
      end
    endcase
  end

  // Arithmetic core (shared 33-bit adder/subtractor)
  logic        is_sub, is_incdec, is_neg, cin;
  logic [31:0] add_a, add_b;
  logic [32:0] add_res;
  always_comb begin
    is_neg    = (op == UOP_NEG);
    is_incdec = (op == UOP_INC) || (op == UOP_DEC);
    is_sub    = (op == UOP_SUB) || (op == UOP_SBB) || (op == UOP_CMP) ||
                (op == UOP_DEC) || (op == UOP_NEG);
    add_a     = is_neg ? 32'd0 : a_lane;
    add_b     = is_incdec ? 32'd1 : is_neg ? a_lane : b_lane;
    cin       = ((op == UOP_ADC) || (op == UOP_SBB)) ? old_flags[0] : 1'b0;
    if (is_sub)
      add_res = {1'b0, add_a} - {1'b0, add_b} - {32'd0, cin};
    else
      add_res = {1'b0, add_a} + {1'b0, add_b} + {32'd0, cin};
  end

  // Dedicated low-depth parallel adder for fused ALU+JCC on ALU0 (0 NEG/ADC/SBB/zero-idiom before CARRY8!)
  logic [31:0] fa_lane, fb_eff;
  logic [32:0] f_add_res;
  logic        f_is_sub, f_is_incdec, f_a_sgn, f_b_sgn;
  always_comb begin
    logic [31:0] fb_lane;
    case (width)
      W8: begin
        fa_lane = {24'd0, rs1_hi8 ? src1_full[15:8] : src1_full[7:0]};
        fb_lane = {24'd0, (!use_imm && rs2_hi8) ? src2_full[15:8] : b_raw[7:0]};
      end
      W16: begin
        fa_lane = {16'd0, src1_full[15:0]};
        fb_lane = {16'd0, b_raw[15:0]};
      end
      default: begin
        fa_lane = src1_full;
        fb_lane = b_raw;
      end
    endcase
    f_is_incdec = (op == UOP_INC) || (op == UOP_DEC);
    f_is_sub    = (op == UOP_SUB) || (op == UOP_CMP) || (op == UOP_DEC);
    fb_eff      = f_is_incdec ? 32'd1 : fb_lane;
    f_add_res   = FAST_BR ? (f_is_sub ? ({1'b0, fa_lane} - {1'b0, fb_eff})
                                      : ({1'b0, fa_lane} + {1'b0, fb_eff}))
                          : add_res;
    f_a_sgn     = (width == W8) ? fa_lane[7] : (width == W16) ? fa_lane[15] : fa_lane[31];
    f_b_sgn     = (width == W8) ? fb_eff[7]  : (width == W16) ? fb_eff[15]  : fb_eff[31];
  end

  // Bitwise logic
  logic [31:0] logic_res;
  always_comb begin
    case (op)
      UOP_AND, UOP_TEST: logic_res = a_lane & b_lane;
      UOP_OR:            logic_res = a_lane | b_lane;
      UOP_XOR:           logic_res = a_lane ^ b_lane;
      UOP_NOT:           logic_res = ~a_lane;
      default:           logic_res = b_lane;
    endcase
  end

  // 1-cycle Barrel Shifter (8 / 16 / 32-bit exact x86 semantics + EXT_ALU-only SHLD/SHRD/ROL/ROR/RCL/RCR!)
  logic [4:0]  sh_cnt;
  logic [31:0] sh_res;
  logic        sh_cf, sh_of;
  always_comb begin
    sh_cnt = (EXT_ALU && has_base) ? imm[4:0] : b_raw[4:0];
    sh_res = a_lane;
    sh_cf  = old_flags[0];
    sh_of  = old_flags[5];
    if (sh_cnt != 5'd0) begin
      case (op)
        UOP_SHL: begin
          if (EXT_ALU && has_base) begin
            // SHLD dst(a_lane), src(b_lane), imm[4:0]
            if (width == W16) begin
              if (sh_cnt <= 5'd16) begin
                sh_res = {16'd0, (a_lane[15:0] << sh_cnt) |
                          ((sh_cnt == 5'd16) ? b_lane[15:0] : (b_lane[15:0] >> (5'd16 - sh_cnt)))};
                sh_cf  = a_lane[5'd16 - sh_cnt];
                sh_of  = sh_res[15] ^ a_lane[15];
              end else begin
                logic [4:0] c2;
                c2     = sh_cnt - 5'd16;
                sh_res = {16'd0, (b_lane[15:0] << c2) | (a_lane[15:0] >> (5'd16 - c2))};
                sh_cf  = b_lane[5'd16 - c2];
                sh_of  = sh_res[15] ^ a_lane[15];
              end
            end else begin
              sh_res = (a_lane << sh_cnt) | (b_lane >> (6'd32 - {1'b0, sh_cnt}));
              sh_cf  = a_lane[5'(6'd32 - {1'b0, sh_cnt})];
              sh_of  = sh_res[31] ^ a_lane[31];
            end
          end else begin
            sh_res = a_lane << sh_cnt;
            case (width)
              W8: begin
                sh_cf = (sh_cnt <= 5'd8) ? a_lane[5'd8 - sh_cnt] : 1'b0;
                sh_of = sh_res[7] ^ sh_cf;
              end
              W16: begin
                sh_cf = (sh_cnt <= 5'd16) ? a_lane[5'd16 - sh_cnt] : 1'b0;
                sh_of = sh_res[15] ^ sh_cf;
              end
              default: begin
                sh_cf = a_lane[5'(6'd32 - {1'b0, sh_cnt})];
                sh_of = sh_res[31] ^ sh_cf;
              end
            endcase
          end
        end
        UOP_SHR: begin
          if (EXT_ALU && has_base) begin
            // SHRD dst(a_lane), src(b_lane), imm[4:0]
            if (width == W16) begin
              if (sh_cnt <= 5'd16) begin
                sh_res = {16'd0, (a_lane[15:0] >> sh_cnt) |
                          ((sh_cnt == 5'd16) ? b_lane[15:0] : (b_lane[15:0] << (5'd16 - sh_cnt)))};
                sh_cf  = a_lane[sh_cnt - 5'd1];
                sh_of  = sh_res[15] ^ a_lane[15];
              end else begin
                logic [4:0] c2;
                c2     = sh_cnt - 5'd16;
                sh_res = {16'd0, (b_lane[15:0] >> c2) | (a_lane[15:0] << (5'd16 - c2))};
                sh_cf  = b_lane[c2 - 5'd1];
                sh_of  = sh_res[15] ^ a_lane[15];
              end
            end else begin
              sh_res = (a_lane >> sh_cnt) | (b_lane << (6'd32 - {1'b0, sh_cnt}));
              sh_cf  = a_lane[sh_cnt - 5'd1];
              sh_of  = sh_res[31] ^ a_lane[31];
            end
          end else begin
            sh_res = a_lane >> sh_cnt;
            case (width)
              W8: begin
                sh_cf = (sh_cnt <= 5'd8) ? a_lane[sh_cnt - 5'd1] : 1'b0;
                sh_of = a_lane[7];
              end
              W16: begin
                sh_cf = (sh_cnt <= 5'd16) ? a_lane[sh_cnt - 5'd1] : 1'b0;
                sh_of = a_lane[15];
              end
              default: begin
                sh_cf = a_lane[sh_cnt - 5'd1];
                sh_of = a_lane[31];
              end
            endcase
          end
        end
        UOP_SAR: begin
          case (width)
            W8: begin
              logic signed [7:0] s8;
              s8     = $signed(a_lane[7:0]);
              sh_res = {24'd0, (sh_cnt >= 5'd8) ? {8{s8[7]}} : 8'(s8 >>> sh_cnt)};
              sh_cf  = (sh_cnt <= 5'd8) ? a_lane[sh_cnt - 5'd1] : a_lane[7];
              sh_of  = 1'b0;
            end
            W16: begin
              logic signed [15:0] s16;
              s16    = $signed(a_lane[15:0]);
              sh_res = {16'd0, (sh_cnt >= 5'd16) ? {16{s16[15]}} : 16'(s16 >>> sh_cnt)};
              sh_cf  = (sh_cnt <= 5'd16) ? a_lane[sh_cnt - 5'd1] : a_lane[15];
              sh_of  = 1'b0;
            end
            default: begin
              sh_res = $unsigned($signed(a_lane) >>> sh_cnt);
              sh_cf  = a_lane[sh_cnt - 5'd1];
              sh_of  = 1'b0;
            end
          endcase
        end
        UOP_ROL: begin
          if (EXT_ALU) begin
            case (width)
              W8: begin
                logic [2:0] r8;
                r8     = sh_cnt[2:0];
                sh_res = {24'd0, (r8 == 0) ? a_lane[7:0] : ((a_lane[7:0] << r8) | (a_lane[7:0] >> (4'd8 - {1'b0, r8})))};
                sh_cf  = sh_res[0];
                sh_of  = sh_res[7] ^ sh_cf;
              end
              W16: begin
                logic [3:0] r16;
                r16    = sh_cnt[3:0];
                sh_res = {16'd0, (r16 == 0) ? a_lane[15:0] : ((a_lane[15:0] << r16) | (a_lane[15:0] >> (5'd16 - {1'b0, r16})))};
                sh_cf  = sh_res[0];
                sh_of  = sh_res[15] ^ sh_cf;
              end
              default: begin
                sh_res = (a_lane << sh_cnt) | (a_lane >> (6'd32 - {1'b0, sh_cnt}));
                sh_cf  = sh_res[0];
                sh_of  = sh_res[31] ^ sh_cf;
              end
            endcase
          end
        end
        UOP_ROR: begin
          if (EXT_ALU) begin
            case (width)
              W8: begin
                logic [2:0] r8;
                r8     = sh_cnt[2:0];
                sh_res = {24'd0, (r8 == 0) ? a_lane[7:0] : ((a_lane[7:0] >> r8) | (a_lane[7:0] << (4'd8 - {1'b0, r8})))};
                sh_cf  = sh_res[7];
                sh_of  = sh_res[7] ^ sh_res[6];
              end
              W16: begin
                logic [3:0] r16;
                r16    = sh_cnt[3:0];
                sh_res = {16'd0, (r16 == 0) ? a_lane[15:0] : ((a_lane[15:0] >> r16) | (a_lane[15:0] << (5'd16 - {1'b0, r16})))};
                sh_cf  = sh_res[15];
                sh_of  = sh_res[15] ^ sh_res[14];
              end
              default: begin
                sh_res = (a_lane >> sh_cnt) | (a_lane << (6'd32 - {1'b0, sh_cnt}));
                sh_cf  = sh_res[31];
                sh_of  = sh_res[31] ^ sh_res[30];
              end
            endcase
          end
        end
        UOP_RCL: begin
          if (EXT_ALU) begin
            case (width)
              W8: begin
                logic [3:0] r9;
                logic [8:0] w9, rot9;
                r9     = (sh_cnt >= 5'd27) ? 4'(sh_cnt - 5'd27) :
                         (sh_cnt >= 5'd18) ? 4'(sh_cnt - 5'd18) :
                         (sh_cnt >= 5'd9)  ? 4'(sh_cnt - 5'd9)  : sh_cnt[3:0];
                w9     = {old_flags[0], a_lane[7:0]};
                rot9   = (r9 == 4'd0) ? w9 : ((w9 << r9) | (w9 >> (4'd9 - r9)));
                sh_res = {24'd0, rot9[7:0]};
                sh_cf  = rot9[8];
                sh_of  = rot9[7] ^ rot9[8];
              end
              W16: begin
                logic [4:0]  r17;
                logic [16:0] w17, rot17;
                r17    = (sh_cnt >= 5'd17) ? (sh_cnt - 5'd17) : sh_cnt;
                w17    = {old_flags[0], a_lane[15:0]};
                rot17  = (r17 == 5'd0) ? w17 : ((w17 << r17) | (w17 >> (5'd17 - r17)));
                sh_res = {16'd0, rot17[15:0]};
                sh_cf  = rot17[16];
                sh_of  = rot17[15] ^ rot17[16];
              end
              default: begin
                logic [32:0] w33, rot33;
                w33    = {old_flags[0], a_lane};
                rot33  = (w33 << sh_cnt) | (w33 >> (6'd33 - {1'b0, sh_cnt}));
                sh_res = rot33[31:0];
                sh_cf  = rot33[32];
                sh_of  = rot33[31] ^ rot33[32];
              end
            endcase
          end
        end
        UOP_RCR: begin
          if (EXT_ALU) begin
            case (width)
              W8: begin
                logic [3:0] r9;
                logic [8:0] w9, rot9;
                r9     = (sh_cnt >= 5'd27) ? 4'(sh_cnt - 5'd27) :
                         (sh_cnt >= 5'd18) ? 4'(sh_cnt - 5'd18) :
                         (sh_cnt >= 5'd9)  ? 4'(sh_cnt - 5'd9)  : sh_cnt[3:0];
                w9     = {old_flags[0], a_lane[7:0]};
                rot9   = (r9 == 4'd0) ? w9 : ((w9 >> r9) | (w9 << (4'd9 - r9)));
                sh_res = {24'd0, rot9[7:0]};
                sh_cf  = rot9[8];
                sh_of  = rot9[7] ^ rot9[6];
              end
              W16: begin
                logic [4:0]  r17;
                logic [16:0] w17, rot17;
                r17    = (sh_cnt >= 5'd17) ? (sh_cnt - 5'd17) : sh_cnt;
                w17    = {old_flags[0], a_lane[15:0]};
                rot17  = (r17 == 5'd0) ? w17 : ((w17 >> r17) | (w17 << (5'd17 - r17)));
                sh_res = {16'd0, rot17[15:0]};
                sh_cf  = rot17[16];
                sh_of  = rot17[15] ^ rot17[14];
              end
              default: begin
                logic [32:0] w33, rot33;
                w33    = {old_flags[0], a_lane};
                rot33  = (w33 >> sh_cnt) | (w33 << (6'd33 - {1'b0, sh_cnt}));
                sh_res = rot33[31:0];
                sh_cf  = rot33[32];
                sh_of  = rot33[31] ^ rot33[30];
              end
            endcase
          end
        end
        default: ;
      endcase
    end
  end

  // Extended ALU2-only BCD unit (DAA/DAS/AAA/AAS/AAM/AAD; gated out on ALU0/ALU1 via EXT_ALU=0!)
  logic [31:0] bcd_res;
  logic [5:0]  bcd_flg;
  always_comb begin
    logic [7:0]  al0, ah0, al1, ah1, base8;
    logic [15:0] ax1, prod16;
    logic [8:0]  sum9;
    logic        cf0, af0, cf1, af1;
    bcd_res = src1_full;
    bcd_flg = old_flags;
    al0     = src1_full[7:0];
    ah0     = src1_full[15:8];
    cf0     = old_flags[0];
    af0     = old_flags[2];
    base8   = b_raw[7:0];
    al1     = al0;
    ah1     = ah0;
    ax1     = src1_full[15:0];
    sum9    = 9'd0;
    cf1     = cf0;
    af1     = af0;
    prod16  = 16'd0;
    if (EXT_ALU && (op == UOP_BCD)) begin
      case (cc[2:0])
        3'd0: begin // DAA
          cf1 = 1'b0; af1 = 1'b0;
          if ((al0[3:0] > 4'd9) || af0) begin
            sum9 = {1'b0, al0} + 9'd6;
            al1  = sum9[7:0];
            cf1  = cf0 | sum9[8];
            af1  = 1'b1;
          end
          if ((al0 > 8'h99) || cf0) begin
            al1 = al1 + 8'h60;
            cf1 = 1'b1;
          end
          bcd_res = {src1_full[31:8], al1};
          bcd_flg = {old_flags[5], al1[7], (al1 == 8'd0), af1, ~^al1, cf1};
        end
        3'd1: begin // DAS
          cf1 = 1'b0; af1 = 1'b0;
          if ((al0[3:0] > 4'd9) || af0) begin
            sum9 = {1'b0, al0} - 9'd6;
            al1  = sum9[7:0];
            cf1  = cf0 | sum9[8];
            af1  = 1'b1;
          end
          if ((al0 > 8'h99) || cf0) begin
            al1 = al1 - 8'h60;
            cf1 = 1'b1;
          end
          bcd_res = {src1_full[31:8], al1};
          bcd_flg = {old_flags[5], al1[7], (al1 == 8'd0), af1, ~^al1, cf1};
        end
        3'd2: begin // AAA
          if ((al0[3:0] > 4'd9) || af0) begin
            ax1 = {ah0, al0} + 16'h0106;
            al1 = {4'd0, ax1[3:0]};
            ah1 = ax1[15:8];
            cf1 = 1'b1; af1 = 1'b1;
          end else begin
            al1 = {4'd0, al0[3:0]};
            ah1 = ah0;
            cf1 = 1'b0; af1 = 1'b0;
          end
          bcd_res = {src1_full[31:16], ah1, al1};
          bcd_flg = {old_flags[5:3], af1, old_flags[1], cf1};
        end
        3'd3: begin // AAS
          if ((al0[3:0] > 4'd9) || af0) begin
            ax1 = {ah0, al0} - 16'h0006;
            al1 = {4'd0, ax1[3:0]};
            ah1 = ax1[15:8] - 8'd1;
            cf1 = 1'b1; af1 = 1'b1;
          end else begin
            al1 = {4'd0, al0[3:0]};
            ah1 = ah0;
            cf1 = 1'b0; af1 = 1'b0;
          end
          bcd_res = {src1_full[31:16], ah1, al1};
          bcd_flg = {old_flags[5:3], af1, old_flags[1], cf1};
        end
        default: begin // AAD imm8 (AAM runs sequentially in sys_unit to keep ALU2 <=8 LUT levels!)
          prod16  = {8'd0, ah0} * {8'd0, base8};
          al1     = al0 + prod16[7:0];
          bcd_res = {src1_full[31:16], 8'd0, al1};
          bcd_flg = {1'b0, al1[7], (al1 == 8'd0), 1'b0, ~^al1, 1'b0};
        end
      endcase
    end
  end

  // LEA address calculation (cc[0]=1 -> 16-bit address-size wrap zero-extended to 32b)
  logic [31:0] lea_res;
  always_comb begin
    logic [31:0] lea_raw;
    lea_raw = imm + (has_base ? src1_full : 32'd0) + (has_idx ? (src2_full << scale) : 32'd0);
    lea_res = cc[0] ? {16'd0, lea_raw[15:0]} : lea_raw;
  end

  // Bit-Scan (BSF/BSR) & Bit-Test (BT/BTS/BTR/BTC) helper for UOP_CDQ subops (EXT_ALU2-only!)
  logic [4:0]  bsf_idx, bsr_idx, bt_idx;
  logic        bt_cf;
  logic [31:0] bt_mask;
  always_comb begin
    bsf_idx = 5'd0;
    bsr_idx = 5'd0;
    bt_idx  = 5'd0;
    bt_cf   = 1'b0;
    bt_mask = 32'd0;
    if (EXT_ALU) begin
      for (int i = 31; i >= 0; i--) begin
        if (b_lane[i]) bsf_idx = 5'(i);
      end
      for (int i = 0; i < 32; i++) begin
        if (b_lane[i]) bsr_idx = 5'(i);
      end
      bt_idx  = (width == W16) ? {1'b0, b_raw[3:0]} : b_raw[4:0];
      bt_cf   = a_lane[bt_idx];
      bt_mask = 32'd1 << bt_idx;
    end
  end

  // Select raw lane result and compute exact x86 flags
  logic [31:0] lane_res;
  logic        cc_hit;
  logic        f_of, f_sf, f_zf, f_af, f_pf, f_cf;
  logic        a_sgn, b_sgn, r_sgn;

  always_comb begin
    cc_hit = eval_cc(cc, old_flags);
    case (op)
      UOP_ADD, UOP_ADC, UOP_SUB, UOP_SBB, UOP_CMP, UOP_INC, UOP_DEC, UOP_NEG:
        lane_res = add_res[31:0];
      UOP_AND, UOP_OR, UOP_XOR, UOP_TEST, UOP_NOT:
        lane_res = logic_res;
      UOP_SHL, UOP_SHR, UOP_SAR, UOP_ROL, UOP_ROR, UOP_RCL, UOP_RCR:
        lane_res = sh_res;
      UOP_BCD:
        lane_res = EXT_ALU ? bcd_res : b_raw;
      UOP_LEA:
        lane_res = lea_res;
      UOP_MOV:
        lane_res = b_lane;
      UOP_MOVZX:
        lane_res = (width == W8) ? {24'd0, b_lane[7:0]} : {16'd0, b_lane[15:0]};
      UOP_MOVSX:
        lane_res = (width == W8) ? {{24{b_lane[7]}}, b_lane[7:0]} : {{16{b_lane[15]}}, b_lane[15:0]};
      UOP_CDQ: begin
        if (EXT_ALU) begin
          case (cc[2:0])
            3'd0: lane_res = (width == W16) ? {src2_full[31:16], {16{src1_full[15]}}}
                                            : {32{src1_full[31]}};                                  // CWD / CDQ
            3'd1: lane_res = (b_lane == 32'd0) ? a_lane : {27'd0, bsf_idx};                         // BSF
            3'd2: lane_res = (b_lane == 32'd0) ? a_lane : {27'd0, bsr_idx};                         // BSR
            3'd3: lane_res = {src1_full[7:0], src1_full[15:8], src1_full[23:16], src1_full[31:24]}; // BSWAP
            3'd4: lane_res = a_lane;                                                                // BT
            3'd5: lane_res = a_lane | bt_mask;                                                      // BTS
            3'd6: lane_res = a_lane & ~bt_mask;                                                     // BTR
            default: lane_res = a_lane ^ bt_mask;                                                   // BTC
          endcase
        end else begin
          lane_res = (width == W16) ? {src2_full[31:16], {16{src1_full[15]}}}
                                    : {32{src1_full[31]}};                                          // CWD / CDQ only!
        end
      end
      UOP_SETCC:
        lane_res = {31'd0, cc_hit};
      UOP_XCHG_HL:
        lane_res = EXT_ALU ? {src1_full[31:16], src1_full[7:0], src1_full[15:8]} : b_raw;
      UOP_LAHF:
        lane_res = EXT_ALU ? {src1_full[31:16], old_flags[4], old_flags[3], 1'b0, old_flags[2], 1'b0, old_flags[1], 1'b1, old_flags[0], src1_full[7:0]} : b_raw;
      UOP_MERGE_BYTE:
        lane_res = {24'd0, src2_full[7:0]};
      UOP_MERGE_WORD:
        lane_res = {16'd0, src2_full[15:0]};
      default:
        lane_res = b_raw;
    endcase

    // Flag calculation per width
    case (width)
      W8: begin
        a_sgn = add_a[7]; b_sgn = add_b[7]; r_sgn = lane_res[7];
        f_zf  = (lane_res[7:0] == 8'd0);
        f_cf  = add_res[8];
      end
      W16: begin
        a_sgn = add_a[15]; b_sgn = add_b[15]; r_sgn = lane_res[15];
        f_zf  = (lane_res[15:0] == 16'd0);
        f_cf  = add_res[16];
      end
      default: begin
        a_sgn = add_a[31]; b_sgn = add_b[31]; r_sgn = lane_res[31];
        f_zf  = (lane_res == 32'd0);
        f_cf  = add_res[32];
      end
    endcase

    f_sf = r_sgn;
    f_pf = ~^lane_res[7:0];
    f_af = add_a[4] ^ add_b[4] ^ lane_res[4];
    f_of = is_sub ? ((a_sgn ^ b_sgn) & (a_sgn ^ r_sgn))
                  : (~(a_sgn ^ b_sgn) & (a_sgn ^ r_sgn));

    // Final packed flags: [5]=OF, [4]=SF, [3]=ZF, [2]=AF, [1]=PF, [0]=CF
    case (op)
      UOP_ADD, UOP_ADC, UOP_SUB, UOP_SBB, UOP_CMP:
        new_flags = {f_of, f_sf, f_zf, f_af, f_pf, f_cf};
      UOP_NEG:
        new_flags = {f_of, f_sf, f_zf, f_af, f_pf, (a_lane != 32'd0)};
      UOP_INC, UOP_DEC:
        new_flags = {f_of, f_sf, f_zf, f_af, f_pf, old_flags[0]};
      UOP_AND, UOP_OR, UOP_XOR, UOP_TEST:
        new_flags = {1'b0, f_sf, f_zf, 1'b0, f_pf, 1'b0};
      UOP_SHL, UOP_SHR, UOP_SAR:
        new_flags = (sh_cnt == 5'd0) ? old_flags : {sh_of, f_sf, f_zf, 1'b0, f_pf, sh_cf};
      UOP_ROL, UOP_ROR, UOP_RCL, UOP_RCR:
        new_flags = (!EXT_ALU || (sh_cnt == 5'd0)) ? old_flags : {sh_of, old_flags[4:1], sh_cf};
      UOP_CLC:
        new_flags = EXT_ALU ? {old_flags[5:1], 1'b0} : old_flags;
      UOP_STC:
        new_flags = EXT_ALU ? {old_flags[5:1], 1'b1} : old_flags;
      UOP_CMC:
        new_flags = EXT_ALU ? {old_flags[5:1], ~old_flags[0]} : old_flags;
      UOP_BCD:
        new_flags = EXT_ALU ? bcd_flg : old_flags;
      UOP_SAHF:
        new_flags = EXT_ALU ? {cc[0] ? 1'b0 : old_flags[5], src1_full[15], src1_full[14], src1_full[12], src1_full[10], src1_full[8]} : old_flags;
      UOP_CDQ: begin
        if (EXT_ALU) begin
          if (cc[2])
            new_flags = {old_flags[5:1], bt_cf};
          else if ((cc[1:0] == 2'd1) || (cc[1:0] == 2'd2))
            new_flags = {old_flags[5:4], (b_lane == 32'd0), old_flags[2:0]};
          else
            new_flags = old_flags;
        end else begin
          new_flags = old_flags;
        end
      end
      default:
        new_flags = old_flags;
    endcase

    // Merge into full 32-bit physical register destination
    // NOTE: Must gate cc[0] with !is_pred — dynamic hammock Jcc+MOVZX/MOVSX uses cc[3:0]
    // for the branch predicate (setting cc[0]=1 on all 8 even Jcc opcodes) and only permits
    // 32-bit dest MOVZX/MOVSX!
    if (!is_pred && (op inside {UOP_MOVZX, UOP_MOVSX}) && cc[0]) begin
      result = {src1_full[31:16], lane_res[15:0]}; // 16-bit dst MOVZX/MOVSX/CBW preserves high 16b!
    end else if ((op inside {UOP_MOVZX, UOP_MOVSX, UOP_LEA, UOP_XCHG_HL, UOP_LAHF, UOP_BCD}) ||
        ((op == UOP_CDQ) && ((cc[2:0] == 3'd0) || (cc[2:0] == 3'd3)))) begin
      result = lane_res;
    end else begin
      case (width)
        W8:  result = rd_hi8 ? {src1_full[31:16], lane_res[7:0], src1_full[7:0]}
                             : {src1_full[31:8],  lane_res[7:0]};
        W16: result = {src1_full[31:16], lane_res[15:0]};
        default: result = lane_res;
      endcase
    end

    // Dynamic 1-instruction hammock predication: preserve old dst & old flags when !cc_hit!
    if (is_pred && !cc_hit) begin
      result    = src1_full;
      new_flags = old_flags;
    end

    // Branch resolution: dedicated fast fused-flag path with carry-free zero-detect & direct SF^OF!
    if (is_fused) begin
      logic        add_sf_f, add_zf_f, add_cf_f, add_pf_f, add_of_f, add_lt_f;
      logic        log_sf_f, log_zf_f, log_pf_f, is_flog, ovf_poss, br_v;
      logic [31:0] z_add_v;
      // Carry-free zero-detect for cin==0: (a+b==0 mod 2^W) iff ((a^b) ^ {(a|b)[W-2:0], 0}) == 0
      z_add_v = (fa_lane ^ fb_eff) ^ {(fa_lane[30:0] | fb_eff[30:0]), 1'b0};
      case (width)
        W8: begin
          add_sf_f = f_add_res[7];
          add_zf_f = f_is_sub ? (fa_lane[7:0] == fb_eff[7:0]) : (z_add_v[7:0] == 8'd0);
          add_cf_f = f_is_incdec ? old_flags[0] : f_add_res[8];
          log_sf_f = logic_res[7];
          log_zf_f = (logic_res[7:0] == 8'd0);
        end
        W16: begin
          add_sf_f = f_add_res[15];
          add_zf_f = f_is_sub ? (fa_lane[15:0] == fb_eff[15:0]) : (z_add_v[15:0] == 16'd0);
          add_cf_f = f_is_incdec ? old_flags[0] : f_add_res[16];
          log_sf_f = logic_res[15];
          log_zf_f = (logic_res[15:0] == 16'd0);
        end
        default: begin
          add_sf_f = f_add_res[31];
          add_zf_f = f_is_sub ? (fa_lane == fb_eff) : (z_add_v == 32'd0);
          add_cf_f = f_is_incdec ? old_flags[0] : f_add_res[32];
          log_sf_f = logic_res[31];
          log_zf_f = (logic_res == 32'd0);
        end
      endcase
      add_pf_f = ~^f_add_res[7:0];
      log_pf_f = ~^logic_res[7:0];
      ovf_poss = f_is_sub ? (f_a_sgn ^ f_b_sgn) : ~(f_a_sgn ^ f_b_sgn);
      add_of_f = ovf_poss & (f_a_sgn ^ add_sf_f);
      // Direct SF ^ OF without waiting for add_of_f: when ovf_poss, (add_sf ^ (a_sgn ^ add_sf)) == a_sgn!
      add_lt_f = ovf_poss ? f_a_sgn : add_sf_f;
      is_flog  = (op == UOP_AND) || (op == UOP_OR) || (op == UOP_XOR) || (op == UOP_TEST);
      case (cc[3:1])
        3'd0: br_v = is_flog ? 1'b0                   : add_of_f;
        3'd1: br_v = is_flog ? 1'b0                   : add_cf_f;
        3'd2: br_v = is_flog ? log_zf_f               : add_zf_f;
        3'd3: br_v = is_flog ? log_zf_f               : (add_cf_f | add_zf_f);
        3'd4: br_v = is_flog ? log_sf_f               : add_sf_f;
        3'd5: br_v = is_flog ? log_pf_f               : add_pf_f;
        3'd6: br_v = is_flog ? log_sf_f               : add_lt_f;
        default: br_v = is_flog ? (log_zf_f | log_sf_f) : (add_zf_f | add_lt_f);
      endcase
      br_taken  = br_v ^ cc[0];
      br_target = imm;
    end else begin
      case (op)
        UOP_JCC: begin
          if (has_base) begin
            logic ecx_zero;
            ecx_zero = (width == W16) ? (src1_full[15:0] == 16'd0) : (src1_full == 32'd0);
            case (cc)
              4'd0: br_taken = ecx_zero;                        // REP zero guard (internal)
              4'd1: br_taken = !ecx_zero;                       // REP NZ loop back (internal)
              4'd2: br_taken = (src1_full[31:2] == 30'd0);      // ECX < 4 (4x REP guard, internal)
              4'd3: br_taken = (src1_full[31:4] == 28'd0);      // |EDI-ESI| < 16 (4x MOVSD overlap, internal)
              4'd4: br_taken =  old_flags[3];                   // REPNE CMPS/SCAS ZF==1 exit (internal)
              4'd5: br_taken = !old_flags[3];                   // REPE  CMPS/SCAS ZF==0 exit (internal)
              4'd8: br_taken = ecx_zero;                        // JCXZ / JECXZ (E3, architectural)
              4'd9: br_taken = !ecx_zero;                       // LOOP (E2, architectural)
              4'd10: br_taken = !ecx_zero &&  old_flags[3];     // LOOPE / LOOPZ (E1, architectural)
              4'd11: br_taken = !ecx_zero && !old_flags[3];     // LOOPNE / LOOPNZ (E0, architectural)
              default: br_taken = !ecx_zero;
            endcase
          end else begin
            br_taken = cc_hit;
          end
          br_target = imm;
        end
        UOP_JMP_REL: begin br_taken = 1'b1;   br_target = imm; end
        UOP_JMP_IND: begin br_taken = 1'b1;   br_target = src1_full; end
        default:     begin br_taken = 1'b0;   br_target = 32'd0; end
      endcase
    end
  end

endmodule
