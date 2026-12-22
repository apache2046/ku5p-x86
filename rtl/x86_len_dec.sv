// ============================================================================
// x86_len_dec.sv — Fast Combinational x86-32 Instruction Length & Predecoder
// Supports prefixes (66, F3, F2, seg overrides), 1B & 0F 2B opcodes, full
// 32-bit ModR/M + SIB + disp8/32 + imm8/16/32, and all x87 D8..DF encodings.
// Logic depth: ~5 LUT levels on XCKU5P.
// ============================================================================
module x86_len_dec #(
  parameter bit LIGHT_ONLY = 1'b0, // 1 -> omit disp/imm/br_rel barrel extractors (~75% smaller!)
  parameter bit ADDR16_EN  = 1'b1  // 0 -> 32-bit-only fast Slot 1 (0 extra LUTs on gen_len1!)
) (
  input  logic [12:0][7:0] b,
  input  logic             cs_d_mode,  // 1=32-bit code segment, 0=16-bit code segment
  input  logic             acc_pfx_66, // accumulated from D1 3+-prefix peel
  input  logic             acc_pfx_67,
  input  logic             acc_pfx_f3,
  input  logic             acc_pfx_f2,
  input  logic [2:0]       acc_pfx_seg,// 0..5=ES..GS, 7=none
  input  logic [1:0]       in_pfx_any, // predecoded in F2: is_prefix(b[0..1])
  input  logic [1:0]       in_pfx_66,  // predecoded in F2: (b[0..1] == 8'h66)
  input  logic [1:0]       in_pfx_67,  // predecoded in F2: (b[0..1] == 8'h67)
  input  logic [1:0]       in_pfx_f3,  // predecoded in F2: (b[0..1] == 8'hF3)
  input  logic [1:0]       in_pfx_f2,  // predecoded in F2: (b[0..1] == 8'hF2)
  input  logic [1:0][2:0]  in_pfx_seg, // predecoded in F2: byte_seg_pfx(b[0..1]) (7=none)
  input  logic [2:0]       in_is_0f,   // predecoded in F2: (b[0..2] == 8'h0F)
  input  logic [2:0]       in_mrm_1b,  // predecoded in F2: byte_has_modrm_1b(b[0..2])
  output logic [3:0]       len,
  output logic             pfx_66,
  output logic             pfx_67,
  output logic             pfx_rep,
  output logic             pfx_f2,
  output logic [2:0]       pfx_seg,
  output logic [1:0]       pfx_len,
  output logic             is_0f,
  output logic [7:0]       op,
  output logic             has_modrm,
  output logic [7:0]       modrm,
  output logic             has_sib,
  output logic [7:0]       sib,
  output logic [3:0]       abs_disp_off,
  output logic [2:0]       disp_len_out,
  output logic [3:0]       abs_imm_off,
  output logic [2:0]       imm_len_out,
  output logic [31:0]      disp,
  output logic [31:0]      imm,
  output logic             is_branch,
  output logic             br_is_cond,
  output logic             br_is_call,
  output logic             br_is_ret,
  output logic             br_is_ind,
  output logic [31:0]      br_rel,
  output logic             is_multi_uop, // >1 uop or complex (limits pairing if slot 1)
  output logic             is_serial     // >2 uops or serializing/micro-loop (slot 0 only)
);

  function automatic logic is_prefix(input logic [7:0] x);
    return (x == 8'h66) || (x == 8'h67) || (x == 8'hF3) || (x == 8'hF2) ||
           (x == 8'h2E) || (x == 8'h3E) || (x == 8'h26) ||
           (x == 8'h36) || (x == 8'h64) || (x == 8'h65) || (x == 8'hF0);
  endfunction

  logic [7:0] b_op [0:11];
  logic [2:0] imm_len, disp_len;
  logic [3:0] disp_off, imm_off;
  logic [1:0] mod;
  logic [2:0] reg_f, rm;
  logic       eff_op32, eff_addr32, op16, addr16;

  always_comb begin
    // Pre-decoded up-to-2-byte prefix scan (1 LUT6 instead of 3 cascaded 8-bit comparators!)
    pfx_len = !in_pfx_any[0] ? 2'd0 : (in_pfx_any[1] ? 2'd2 : 2'd1);
    pfx_66  = acc_pfx_66 || (in_pfx_any[0] && in_pfx_66[0]) || (in_pfx_any[0] && in_pfx_any[1] && in_pfx_66[1]);
    pfx_67  = acc_pfx_67 || (in_pfx_any[0] && in_pfx_67[0]) || (in_pfx_any[0] && in_pfx_any[1] && in_pfx_67[1]);
    pfx_rep = acc_pfx_f3 || (in_pfx_any[0] && in_pfx_f3[0]) || (in_pfx_any[0] && in_pfx_any[1] && in_pfx_f3[1]);
    pfx_f2  = acc_pfx_f2 || (in_pfx_any[0] && in_pfx_f2[0]) || (in_pfx_any[0] && in_pfx_any[1] && in_pfx_f2[1]);
    if (in_pfx_any[0] && in_pfx_any[1] && (in_pfx_seg[1] != 3'd7))
      pfx_seg = in_pfx_seg[1];
    else if (in_pfx_any[0] && (in_pfx_seg[0] != 3'd7))
      pfx_seg = in_pfx_seg[0];
    else
      pfx_seg = acc_pfx_seg;

    eff_op32   = ADDR16_EN ? (cs_d_mode ^ pfx_66) : !pfx_66;
    eff_addr32 = ADDR16_EN ? (cs_d_mode ^ pfx_67) : 1'b1;
    op16       = !eff_op32;
    addr16     = !eff_addr32;

    for (int i = 0; i < 12; i++) begin
      if (pfx_len == 2'd0)
        b_op[i] = b[i];
      else if (pfx_len == 2'd1)
        b_op[i] = b[i+1];
      else
        b_op[i] = (i < 11) ? b[i+2] : 8'd0;
    end

    // Pre-decoded 0F & 1-byte ModR/M bits (kills 5 LUT levels before disp_len/len!)
    // C2A (v6.3): Slot-1 (LIGHT_ONLY=1) drops 0F 2-byte opcodes -> is_serial=1 (Slot-0 next cyc),
    // saving ~1,500-2,000 LUTs AND -0.80 ns on WNS Path #2 (ibuf_b -> d1_shift_amt)!
    is_0f = (pfx_len == 2'd0) ? in_is_0f[0] : (pfx_len == 2'd1) ? in_is_0f[1] : in_is_0f[2];
    if (LIGHT_ONLY) begin
      op    = b_op[0];
      modrm = b_op[1];
      sib   = b_op[2];
    end else begin
      op    = is_0f ? b_op[1] : b_op[0];
      modrm = is_0f ? b_op[2] : b_op[1];
      sib   = is_0f ? b_op[3] : b_op[2];
    end
    mod   = modrm[7:6];
    reg_f = modrm[5:3];
    rm    = modrm[2:0];

    // Fast parallel has_modrm from F2 predecode (for 0F: omit non-ModR/M opcodes incl. 0F FF UD0!)
    has_modrm    = (!LIGHT_ONLY && is_0f)
                         ? ((op[7:4] != 4'h8) && (op[7:3] != 5'b1100_1) &&
                            !(op inside {8'h06, 8'h08, 8'h09, 8'h0B, 8'h30, 8'h31, 8'h32,
                                         8'h77, 8'hA0, 8'hA1, 8'hA2, 8'hA8, 8'hA9, 8'hAA, 8'hFF}))
                         : ((pfx_len == 2'd0) ? in_mrm_1b[0] :
                            (pfx_len == 2'd1) ? in_mrm_1b[1] : in_mrm_1b[2]);
    imm_len      = 3'd0;
    is_branch    = 1'b0;
    br_is_cond   = 1'b0;
    br_is_call   = 1'b0;
    br_is_ret    = 1'b0;
    br_is_ind    = 1'b0;
    is_multi_uop = 1'b0;
    is_serial    = 1'b0;

    if (LIGHT_ONLY && is_0f) begin
      is_multi_uop = 1'b1;
      is_serial    = 1'b1;
    end else if (is_0f) begin
      casez (op)
        8'h00, 8'h01, 8'h02, 8'h03, 8'h06, 8'h08, 8'h09, 8'h0B,
        8'h20, 8'h21, 8'h22, 8'h23, 8'h30, 8'h31, 8'h32,
        8'hA0, 8'hA1, 8'hA2, 8'hA8, 8'hA9, 8'hAA,
        8'hB2, 8'hB4, 8'hB5, 8'hC7: begin // System / Segment / CPUID / RDTSC / MSR / CMPXCHG8B / UD2
          is_multi_uop = 1'b1;
          is_serial    = 1'b1;
        end
        8'b0100_????: begin // 0F 40..4F CMOVcc r, r/m
          is_multi_uop = (mod != 2'b11);
        end
        8'b1000_????: begin // 0F 80..8F Jcc rel32 / rel16
          imm_len    = op16 ? 3'd2 : 3'd4;
          is_branch  = 1'b1;
          br_is_cond = 1'b1;
        end
        8'b1001_????: begin // 0F 90..9F SETcc r/m8
          is_multi_uop = (mod != 2'b11);
          is_serial    = (mod != 2'b11);
        end
        8'hA3, 8'hAB, 8'hB3, 8'hBB: begin // BT / BTS / BTR / BTC r/m, r
          if (LIGHT_ONLY || (mod != 2'b11)) begin is_multi_uop = (mod != 2'b11); is_serial = 1'b1; end
        end
        8'hA4, 8'hAC: begin // SHLD / SHRD r/m, r, imm8
          imm_len = 3'd1;
          if (LIGHT_ONLY || (mod != 2'b11)) begin is_multi_uop = (mod != 2'b11); is_serial = 1'b1; end
        end
        8'hA5, 8'hAD: begin // SHLD / SHRD r/m, r, CL (2..5 uops via DIV_PREP + SHLD_CL/SHRD_CL)
          is_multi_uop = 1'b1;
          is_serial    = 1'b1;
        end
        8'hAF: begin // IMUL r, r/m
          is_multi_uop = (mod != 2'b11);
          if (LIGHT_ONLY) is_serial = 1'b1;
        end
        8'hB0, 8'hB1: begin // CMPXCHG r/m, r
          is_multi_uop = 1'b1;
          is_serial    = 1'b1;
        end
        8'hB6, 8'hB7, 8'hBE, 8'hBF: begin // MOVZX / MOVSX (op16 mem needs LD + MERGE_WORD)
          is_multi_uop = op16 && (mod != 2'b11);
        end
        8'hBA: begin // Group 8: BT / BTS / BTR / BTC r/m, imm8 (/0..3 -> #UD serial!)
          imm_len = 3'd1;
          if (LIGHT_ONLY || (mod != 2'b11) || !reg_f[2]) begin is_multi_uop = ((mod != 2'b11) || !reg_f[2]); is_serial = 1'b1; end
        end
        8'hBC, 8'hBD: begin // BSF / BSR r, r/m
          is_multi_uop = (mod != 2'b11);
          if (LIGHT_ONLY) is_serial = 1'b1;
        end
        8'hC0, 8'hC1: begin // XADD r/m, r
          is_multi_uop = 1'b1;
          is_serial    = 1'b1;
        end
        8'b0001_1???: begin // 0F 18..1F r/m: no operation on the P6 (PREFETCHNTA / T0..T2, multi-byte NOP)
        end
        8'b1100_1???: begin // 0F C8..CF BSWAP r32 (no ModR/M)
          if (LIGHT_ONLY) is_serial = 1'b1;
        end
        // MMX (slot 0 only: LIGHT_ONLY never gets here)
        // mm, mm/m64 (undefined codes in these rows: #UD by the uop decoder)
        8'b0110_????:        is_multi_uop = (mod != 2'b11) && (op[3:1] != 3'b111); // 0F 60..6F; MOVD / MOVQ loads are one uop
        8'h74, 8'h75, 8'h76: is_multi_uop = (mod != 2'b11);
        8'b1101_????:        is_multi_uop = (mod != 2'b11);
        8'b1110_????:        is_multi_uop = (mod != 2'b11);
        8'b1111_????:        is_multi_uop = (mod != 2'b11);
        8'h71, 8'h72, 8'h73: imm_len = 3'd1; // shift by imm8
        8'h77: begin end                     // EMMS
        8'h7E, 8'h7F: begin                  // MOVD r/m32, mm / MOVQ mm/m64, mm (store: pack + 1..2 stores, + LEA for base+index)
          is_multi_uop = (mod != 2'b11);
          is_serial    = (mod != 2'b11);
        end
        default: begin // Undefined 0F xx -> #UD (slot 0 serial only!)
          is_multi_uop = 1'b1;
          is_serial    = 1'b1;
        end
      endcase
    end else begin
      casez (op)
        // Standard ALU r/m, r and r, r/m (00..3B)
        8'b00??_?0??: begin
          if (mod != 2'b11) begin
            is_multi_uop = 1'b1;
            // RMW to memory (op[1]==0 and not CMP 38/39) takes 3-4 uops
            if (!op[1] && op[5:3] != 3'd7) is_serial = 1'b1;
          end
        end
        // Standard ALU AL/EAX, imm (04,05,0C,0D,14,15,1C,1D,24,25,2C,2D,34,35,3C,3D)
        8'b00??_?10?: begin
          imm_len = !op[0] ? 3'd1 : (op16 ? 3'd2 : 3'd4);
        end
        // PUSH/POP seg (06,07,0E,16,17,1E,1F)
        8'h06, 8'h07, 8'h0E, 8'h16, 8'h17, 8'h1E, 8'h1F: begin
          is_multi_uop = 1'b1; is_serial = 1'b1;
        end
        // BCD adjust: DAA (27), DAS (2F), AAA (37), AAS (3F)
        8'h27, 8'h2F, 8'h37, 8'h3F: begin if (LIGHT_ONLY) is_serial = 1'b1; end
        // INC/DEC r32 (40..4F)
        8'b0100_????: begin end
        // PUSH/POP r32/r16 (50..5F; POP r16 takes 3 uops -> serial)
        8'b0101_????: begin
          is_multi_uop = 1'b1;
          if (op[3] && op16) is_serial = 1'b1;
        end
        // PUSHA/POPA (60, 61), BOUND (62), ARPL (63)
        8'h60, 8'h61, 8'h62, 8'h63: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        // PUSH imm32 / imm8 (3 uops -> slot 0 only)
        8'h68: begin imm_len = op16 ? 3'd2 : 3'd4; is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'h6A: begin imm_len = 3'd1;               is_multi_uop = 1'b1; is_serial = 1'b1; end
        // IMUL r, r/m, imm32 / imm8
        8'h69: begin imm_len = op16 ? 3'd2 : 3'd4; is_multi_uop = (mod != 2'b11) || op16; is_serial = LIGHT_ONLY || op16; end
        8'h6B: begin imm_len = 3'd1;               is_multi_uop = (mod != 2'b11) || op16; is_serial = LIGHT_ONLY || op16; end
        // INS/OUTS (6C..6F)
        8'h6C, 8'h6D, 8'h6E, 8'h6F: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        // Jcc rel8 (70..7F)
        8'b0111_????: begin
          imm_len    = 3'd1;
          is_branch  = 1'b1;
          br_is_cond = 1'b1;
        end
        // Group 1 ALU r/m, imm (80..83)
        8'h80, 8'h82: begin
          imm_len = 3'd1;
          if (mod != 2'b11) begin
            is_multi_uop = 1'b1;
            if (reg_f != 3'd7) is_serial = 1'b1;
          end
        end
        8'h81: begin
          imm_len = op16 ? 3'd2 : 3'd4;
          if (mod != 2'b11) begin
            is_multi_uop = 1'b1;
            if (reg_f != 3'd7) is_serial = 1'b1;
          end
        end
        8'h83: begin
          imm_len = 3'd1;
          if (mod != 2'b11) begin
            is_multi_uop = 1'b1;
            if (reg_f != 3'd7) is_serial = 1'b1;
          end
        end
        // TEST r/m, r (84, 85)
        8'h84, 8'h85: begin
          is_multi_uop = (mod != 2'b11);
        end
        // XCHG r/m, r (86, 87)
        8'h86, 8'h87: begin
          if (LIGHT_ONLY || !(op == 8'h86 && modrm == 8'hE0)) is_serial = 1'b1;
        end
        // MOV r/m, r and r, r/m (88..8B)
        8'h88, 8'h89, 8'h8A, 8'h8B: begin
          // 88/89 with SIB or 16b base+idx needs LEA+ST (2 uops); 8A/op16 8B mem needs LD+MERGE (2 uops)
          if (mod != 2'b11) begin
            if (op == 8'h8A || (op == 8'h8B && op16) ||
                ((op == 8'h88 || op == 8'h89) && (addr16 ? (rm <= 3'd3) : (rm == 3'd4 && sib[5:3] != 3'd4))))
              is_multi_uop = 1'b1;
          end
        end
        // MOV r/m16, Sreg (8C), MOV Sreg, r/m16 (8E), POP r/m (8F)
        8'h8C, 8'h8E, 8'h8F: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        // LEA (8D): op16 needs LEA + MERGE_WORD (2 uops); mod==11 (#UD) is serial
        8'h8D: begin is_multi_uop = op16; if (mod == 2'b11) is_serial = 1'b1; end
        // NOP / XCHG EAX, r32 (90..97)
        8'h90: begin end
        8'h91, 8'h92, 8'h93, 8'h94, 8'h95, 8'h96, 8'h97: begin is_serial = 1'b1; end
        // CWDE / CDQ / SAHF / LAHF (98, 99, 9E, 9F)
        8'h98, 8'h99, 8'h9E, 8'h9F: begin end
        // CALL far ptr16:16/32 (9A), FWAIT (9B), PUSHF (9C), POPF (9D)
        8'h9A: begin imm_len = op16 ? 3'd4 : 3'd6; is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'h9B, 8'h9C, 8'h9D: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        // MOV AL/EAX, moffs (A0..A3) — moffs size depends on ADDRESS size (addr16 -> 2, addr32 -> 4)!
        8'hA0, 8'hA1, 8'hA2, 8'hA3: begin
          imm_len      = addr16 ? 3'd2 : 3'd4;
          is_multi_uop = (op == 8'hA0) || (op == 8'hA1 && op16);
        end
        // String ops (A4..A7, AA..AF)
        8'hA4, 8'hA5, 8'hA6, 8'hA7, 8'hAA, 8'hAB, 8'hAC, 8'hAD, 8'hAE, 8'hAF: begin
          is_multi_uop = 1'b1;
          is_serial    = 1'b1;
        end
        // TEST AL/EAX, imm (A8, A9)
        8'hA8: imm_len = 3'd1;
        8'hA9: imm_len = op16 ? 3'd2 : 3'd4;
        // MOV r8, imm8 (B0..B7)
        8'b1011_0???: imm_len = 3'd1;
        // MOV r32/16, imm32/16 (B8..BF)
        8'b1011_1???: imm_len = op16 ? 3'd2 : 3'd4;
        // Shift imm8 (C0, C1)
        8'hC0, 8'hC1: begin
          imm_len = 3'd1;
          if (mod != 2'b11) begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        end
        // RET imm16 / RET (C2, C3)
        8'hC2: begin
          imm_len = 3'd2; is_branch = 1'b1; br_is_ret = 1'b1; br_is_ind = 1'b1;
          is_multi_uop = 1'b1; is_serial = 1'b1;
        end
        8'hC3: begin
          is_branch = 1'b1; br_is_ret = 1'b1; br_is_ind = 1'b1;
          is_multi_uop = 1'b1; is_serial = 1'b1;
        end
        // LES / LDS (C4, C5)
        8'hC4, 8'hC5: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        // MOV r/m, imm (C6, C7; /1..7 -> #UD serial!)
        8'hC6: begin
          imm_len = 3'd1;
          if (reg_f != 3'd0) begin
            is_multi_uop = 1'b1; is_serial = 1'b1;
          end else if (mod != 2'b11) begin
            is_multi_uop = 1'b1;
            is_serial = addr16 ? (rm <= 3'd3) : (rm == 3'd4 && sib[5:3] != 3'd4);
          end
        end
        8'hC7: begin
          imm_len = op16 ? 3'd2 : 3'd4;
          if (reg_f != 3'd0) begin
            is_multi_uop = 1'b1; is_serial = 1'b1;
          end else if (mod != 2'b11) begin
            is_multi_uop = 1'b1;
            is_serial = addr16 ? (rm <= 3'd3) : (rm == 3'd4 && sib[5:3] != 3'd4);
          end
        end
        // ENTER (C8), LEAVE (C9), RETF imm16 (CA), RETF (CB)
        8'hC8: begin imm_len = 3'd3; is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'hC9: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'hCA: begin imm_len = 3'd2; is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'hCB: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        // INT3 (CC), INT imm8 (CD), INTO (CE), IRET (CF)
        8'hCC, 8'hCE, 8'hCF: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'hCD: begin imm_len = 3'd1; is_multi_uop = 1'b1; is_serial = 1'b1; end
        // Shift by 1 / CL (D0..D3)
        8'hD0, 8'hD1, 8'hD2, 8'hD3: begin
          if (mod != 2'b11) begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        end
        // AAM (D4), AAD (D5), XLAT (D7)
        8'hD4, 8'hD5: begin imm_len = 3'd1; is_serial = 1'b1; end
        8'hD7: begin is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'hD6: is_serial = 1'b1; // SALC (undocumented): decoded in slot 0 only
        // x87 FPU (D8..DF): Slot 0 only when LIGHT_ONLY=1 (trims 630 lines from u_dec1!)
        8'b1101_1???: begin
          if (LIGHT_ONLY) begin
            is_serial = 1'b1;
          end else if (mod != 2'b11) begin
            is_multi_uop = 1'b1;
            // FST/FSTP m64, FLD/FSTP m80, FISTP m64, FLDCW, FNSTCW, FNSTSW m16, env/save, SIB stores take >2 uops
            if ((op == 8'hD9 && (reg_f >= 3'd4)) ||
                (op == 8'hDB && (reg_f == 3'd5 || reg_f == 3'd7)) ||
                (op == 8'hDD && (reg_f == 3'd2 || reg_f == 3'd3 || reg_f >= 3'd4)) ||
                (op == 8'hDF && (reg_f == 3'd7 || reg_f == 3'd4 || reg_f == 3'd6)) ||
                ((op == 8'hD9 || op == 8'hDB || op == 8'hDF) && (reg_f == 3'd2 || reg_f == 3'd3) && rm == 3'd4 && sib[5:3] != 3'd4))
              is_serial = 1'b1;
          end else begin
            // Register x87 ops are mostly 1 uop; FNINIT/FNCLEX, FXTRACT/transcendentals, and i686 FCMOVcc/FCOMI* (2 uops, Lane 0 only) are serial
            if ((op == 8'hDB && (modrm == 8'hE2 || modrm == 8'hE3)) ||
                (op == 8'hD9 && (modrm[7:4] == 4'hF) && (modrm != 8'hFA) && (modrm != 8'hFC) && (modrm != 8'hFD) && (modrm != 8'hF6) && (modrm != 8'hF7))) begin
              is_serial = 1'b1;
            end else if (((op == 8'hDA || op == 8'hDB) && !modrm[5]) ||
                         ((op == 8'hDB || op == 8'hDF) && (reg_f == 3'd5 || reg_f == 3'd6))) begin
              is_multi_uop = 1'b1;
              is_serial    = 1'b1;
            end
          end
        end
        // LOOPNE (E0), LOOPE (E1), LOOP (E2), JCXZ/JECXZ (E3)
        8'hE0, 8'hE1, 8'hE2, 8'hE3: begin
          imm_len      = 3'd1;
          is_branch    = 1'b1;
          br_is_cond   = 1'b1;
          is_multi_uop = (op != 8'hE3);
        end
        // IN / OUT imm8 (E4..E7)
        8'hE4, 8'hE5, 8'hE6, 8'hE7: begin imm_len = 3'd1; is_serial = 1'b1; end
        // CALL rel32 / rel16 (E8)
        8'hE8: begin
          imm_len = op16 ? 3'd2 : 3'd4; is_branch = 1'b1; br_is_call = 1'b1;
          is_multi_uop = 1'b1; is_serial = 1'b1;
        end
        // JMP rel32/16 (E9) / JMP far ptr (EA) / JMP rel8 (EB)
        8'hE9: begin imm_len = op16 ? 3'd2 : 3'd4; is_branch = 1'b1; end
        8'hEA: begin imm_len = op16 ? 3'd4 : 3'd6; is_multi_uop = 1'b1; is_serial = 1'b1; end
        8'hEB: begin imm_len = 3'd1; is_branch = 1'b1; end
        // IN / OUT DX (EC..EF)
        8'hEC, 8'hED, 8'hEE, 8'hEF: begin is_serial = 1'b1; end
        // HLT (F4), CLI (FA), STI (FB), CLD (FC), STD (FD)
        8'hF4, 8'hFA, 8'hFB, 8'hFC, 8'hFD: begin is_serial = 1'b1; end
        // CMC (F5), CLC (F8), STC (F9) — 1 uop on ALU2!
        8'hF5, 8'hF8, 8'hF9: begin end
        // Group 3 (F6, F7): /0,/1 TEST imm; /2 NOT; /3 NEG; /4 MUL; /5 IMUL; /6 DIV; /7 IDIV
        8'hF6, 8'hF7: begin
          if (reg_f == 3'd0 || reg_f == 3'd1)
            imm_len = !op[0] ? 3'd1 : (op16 ? 3'd2 : 3'd4);
          if (LIGHT_ONLY) begin
            is_serial = 1'b1;
          end else if (reg_f >= 3'd4 || mod != 2'b11) begin
            is_multi_uop = 1'b1;
            if (reg_f >= 3'd4 || (mod != 2'b11 && (reg_f == 3'd2 || reg_f == 3'd3)))
              is_serial = 1'b1;
          end
        end
        // Group 4/5 (FE, FF): /0 INC, /1 DEC, /2 CALL r/m, /3 CALL far, /4 JMP r/m, /5 JMP far, /6 PUSH r/m
        8'hFE, 8'hFF: begin
          if (op == 8'hFF && (reg_f == 3'd4 || reg_f == 3'd2)) begin
            is_branch  = 1'b1;
            br_is_ind  = 1'b1;
            br_is_call = (reg_f == 3'd2);
          end
          if (LIGHT_ONLY) begin
            is_serial = 1'b1;
          end else if (mod != 2'b11 || reg_f == 3'd2 || reg_f == 3'd3 || reg_f == 3'd5 || reg_f == 3'd6 || reg_f == 3'd7 ||
              (op == 8'hFE && reg_f >= 3'd2)) begin
            is_multi_uop = 1'b1;
            is_serial    = 1'b1;
          end
        end
        default: begin end
      endcase
    end

    // SIB & Displacement length (32-bit vs 16-bit addressing; 0F 20..23 MOV CR/DR ignore mod!)
    if (is_0f && (op[7:2] == 6'b0010_00)) begin
      has_sib  = 1'b0;
      disp_len = 3'd0;
    end else if (ADDR16_EN && addr16) begin
      has_sib  = 1'b0;
      disp_len = 3'd0;
      if (has_modrm && mod != 2'b11) begin
        if (mod == 2'b01)
          disp_len = 3'd1;
        else if (mod == 2'b10 || (mod == 2'b00 && rm == 3'd6))
          disp_len = 3'd2;
      end
    end else begin
      has_sib  = has_modrm && (mod != 2'b11) && (rm == 3'd4);
      disp_len = 3'd0;
      if (has_modrm && mod != 2'b11) begin
        if (mod == 2'b01)
          disp_len = 3'd1;
        else if (mod == 2'b10 || (mod == 2'b00 && rm == 3'd5) ||
                 (has_sib && mod == 2'b00 && sib[2:0] == 3'd5))
          disp_len = 3'd4;
      end
    end

    disp_off     = 4'd1 + {3'b0, is_0f} + {3'b0, has_modrm} + {3'b0, has_sib};
    imm_off      = disp_off + {1'b0, disp_len};
    abs_disp_off = {2'b0, pfx_len} + disp_off;
    abs_imm_off  = {2'b0, pfx_len} + imm_off;
    disp_len_out = disp_len;
    imm_len_out  = imm_len;
    len          = ({2'b0, pfx_len} + disp_off) + ({1'b0, disp_len} + {1'b0, imm_len});

    disp   = 32'd0;
    imm    = 32'd0;
    br_rel = 32'd0;
    if (!LIGHT_ONLY) begin
      // Extract sign-extended disp8 / zero-extended disp16 / full disp32
      if (disp_len == 3'd1)
        disp = {{24{b_op[disp_off][7]}}, b_op[disp_off]};
      else if (disp_len == 3'd2)
        disp = {16'd0, b_op[disp_off+1], b_op[disp_off]};
      else if (disp_len == 3'd4)
        disp = {b_op[disp_off+3], b_op[disp_off+2], b_op[disp_off+1], b_op[disp_off]};

      // Extract immediate (sign-extended for 83, 6A, 6B, rel8, LOOP/JCXZ; zero/full otherwise)
      if (imm_len == 3'd1) begin
        if (!is_0f && (op == 8'h83 || op == 8'h6A || op == 8'h6B ||
                       op[7:4] == 4'h7 || op == 8'hEB || (op[7:2] == 6'b1110_00)))
          imm = {{24{b_op[imm_off][7]}}, b_op[imm_off]};
        else
          imm = {24'd0, b_op[imm_off]};
      end else if (imm_len == 3'd2) begin
        imm = {16'd0, b_op[imm_off+1], b_op[imm_off]};
      end else if (imm_len == 3'd3) begin
        imm = {8'd0, b_op[imm_off+2], b_op[imm_off+1], b_op[imm_off]};
      end else if (imm_len == 3'd4) begin
        if (!is_0f && (op == 8'h9A || op == 8'hEA)) begin
          // 16-bit CALL/JMP far ptr16:16 -> imm = off16, disp = sel16!
          imm  = {16'd0, b_op[imm_off+1], b_op[imm_off]};
          disp = {16'd0, b_op[imm_off+3], b_op[imm_off+2]};
        end else begin
          imm = {b_op[imm_off+3], b_op[imm_off+2], b_op[imm_off+1], b_op[imm_off]};
        end
      end else if (imm_len == 3'd6) begin
        // 32-bit CALL/JMP far ptr16:32 -> imm = off32, disp = sel16!
        imm  = {b_op[imm_off+3], b_op[imm_off+2], b_op[imm_off+1], b_op[imm_off]};
        disp = {16'd0, b_op[imm_off+5], b_op[imm_off+4]};
      end

      br_rel = (!is_0f && pfx_rep && (op inside {8'hA4, 8'hA5, 8'hAA, 8'hAB}))
               ? -32'(len) : imm;
    end
  end

endmodule
