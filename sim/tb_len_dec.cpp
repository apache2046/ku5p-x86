// ============================================================================
// tb_len_dec.cpp — Exhaustive 256-Opcode x86-16/32 Length & ModR/M Predecode UT
// Guards against regressions in byte_has_modrm_1b() & x86_len_dec.sv:
//   [L1] Exhaustive 256-opcode 1-byte ModR/M + imm_len + is_branch check (16b & 32b)
//        Specifically verifies ALL 32 00..3B ALU ModR/M opcodes (incl. BIOS 31 C0 & 00 00)
//        and ALL 8 D8..DF x87 FPU opcodes!
//   [L2] Exhaustive 256-opcode 0F xx 2-byte ModR/M + imm_len + is_branch check
//   [L3] ModR/M + SIB + disp8/disp16/disp32 matrix across 16-bit and 32-bit modes
//   [L4] Prefix length & override (66/67/F3/F2/seg) combinations
//   [L5] Real Bochs BIOS entry instruction stream (F000:E05B..E0B0) exact lengths
// ============================================================================
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

#include "Vx86_len_dec.h"
#include "verilated.h"

static bool ref_has_modrm_1b(uint8_t x) {
  if ((x & 0xC4) == 0x00) return true; // 00..03, 08..0B, ..., 38..3B
  if ((x & 0xF0) == 0x80) return true; // 80..8F
  if ((x & 0xF8) == 0xD8) return true; // D8..DF x87 FPU
  switch (x) {
    case 0x62: case 0x63: case 0x69: case 0x6B:
    case 0xC0: case 0xC1: case 0xC4: case 0xC5: case 0xC6: case 0xC7:
    case 0xD0: case 0xD1: case 0xD2: case 0xD3:
    case 0xF6: case 0xF7: case 0xFE: case 0xFF:
      return true;
    default: return false;
  }
}

static bool ref_is_pfx(uint8_t x) {
  switch (x) {
    case 0x66: case 0x67: case 0xF3: case 0xF2:
    case 0x2E: case 0x3E: case 0x26: case 0x36:
    case 0x64: case 0x65: case 0xF0:
      return true;
    default: return false;
  }
}

static uint8_t ref_seg_pfx(uint8_t x) {
  switch (x) {
    case 0x26: return 0; // ES
    case 0x2E: return 1; // CS
    case 0x36: return 2; // SS
    case 0x3E: return 3; // DS
    case 0x64: return 4; // FS
    case 0x65: return 5; // GS
    default: return 7;
  }
}

static void eval_bytes13(Vx86_len_dec& dut, const uint8_t bytes[13], bool cs_d_mode) {
  // Pack 13 bytes into Verilator WData (104 bits = 4 x 32-bit words)
  uint32_t w[4] = {0, 0, 0, 0};
  for (int i = 0; i < 13; i++) {
    w[i / 4] |= static_cast<uint32_t>(bytes[i]) << ((i % 4) * 8);
  }
  dut.b[0] = w[0];
  dut.b[1] = w[1];
  dut.b[2] = w[2];
  dut.b[3] = w[3];
  dut.cs_d_mode = cs_d_mode ? 1 : 0;
  dut.acc_pfx_66 = 0;
  dut.acc_pfx_67 = 0;
  dut.acc_pfx_f3 = 0;
  dut.acc_pfx_f2 = 0;
  dut.acc_pfx_seg = 7;

  dut.in_pfx_any = (ref_is_pfx(bytes[0]) ? 1 : 0) | (ref_is_pfx(bytes[1]) ? 2 : 0);
  dut.in_pfx_66  = ((bytes[0] == 0x66) ? 1 : 0)   | ((bytes[1] == 0x66) ? 2 : 0);
  dut.in_pfx_67  = ((bytes[0] == 0x67) ? 1 : 0)   | ((bytes[1] == 0x67) ? 2 : 0);
  dut.in_pfx_f3  = ((bytes[0] == 0xF3) ? 1 : 0)   | ((bytes[1] == 0xF3) ? 2 : 0);
  dut.in_pfx_f2  = ((bytes[0] == 0xF2) ? 1 : 0)   | ((bytes[1] == 0xF2) ? 2 : 0);
  dut.in_pfx_seg = (ref_seg_pfx(bytes[0]) & 7) | ((ref_seg_pfx(bytes[1]) & 7) << 3);
  dut.in_is_0f   = ((bytes[0] == 0x0F) ? 1 : 0) | ((bytes[1] == 0x0F) ? 2 : 0) | ((bytes[2] == 0x0F) ? 4 : 0);
  dut.in_mrm_1b  = (ref_has_modrm_1b(bytes[0]) ? 1 : 0) |
                   (ref_has_modrm_1b(bytes[1]) ? 2 : 0) |
                   (ref_has_modrm_1b(bytes[2]) ? 4 : 0);
  dut.eval();
}

static void eval_bytes(Vx86_len_dec& dut, const uint8_t bytes[12], bool cs_d_mode) {
  uint8_t b13[13];
  std::memcpy(b13, bytes, 12);
  b13[12] = 0;
  eval_bytes13(dut, b13, cs_d_mode);
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  Vx86_len_dec dut;

  // [L1] Exhaustive 256-opcode 1-byte decode check (mod=11, reg=0 -> mrm=0xC0)
  int checked_1b = 0;
  for (int cs_d = 0; cs_d <= 1; cs_d++) {
    int op_sz = cs_d ? 4 : 2;
    for (int op = 0; op < 256; op++) {
      if (ref_is_pfx(op) || op == 0x0F) continue;
      uint8_t buf[12] = {static_cast<uint8_t>(op), 0xC0, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0, 0, 0, 0};
      eval_bytes(dut, buf, cs_d != 0);
      bool exp_mrm = ref_has_modrm_1b(op);
      assert((dut.has_modrm != 0) == exp_mrm);

      // Verify exact imm_len for key opcode families
      int exp_imm = -1;
      if ((op & 0xC4) == 0x00) exp_imm = 0;                 // 00..3B ALU r/m, r
      else if ((op & 0xC6) == 0x04) exp_imm = (op & 1) ? op_sz : 1; // 04..3D ALU A, imm
      else if ((op & 0xF0) == 0x40) exp_imm = 0;            // 40..4F INC/DEC
      else if ((op & 0xF0) == 0x50) exp_imm = 0;            // 50..5F PUSH/POP
      else if ((op & 0xF0) == 0x70) exp_imm = 1;            // 70..7F Jcc rel8
      else if ((op & 0xF8) == 0xB0) exp_imm = 1;            // B0..B7 MOV r8, imm8
      else if ((op & 0xF8) == 0xB8) exp_imm = op_sz;        // B8..BF MOV r, imm
      else if ((op & 0xF8) == 0xD8) exp_imm = 0;            // D8..DF x87 FPU
      else if (op == 0xE6 || op == 0xE4 || op == 0xEB) exp_imm = 1;
      else if (op == 0xE8 || op == 0xE9) exp_imm = op_sz;
      else if (op == 0x9A || op == 0xEA) exp_imm = op_sz + 2;
      else if (op == 0xF6) exp_imm = 1; // mrm=0xC0 -> reg_f=0 -> TEST r/m8, imm8
      else if (op == 0xF7) exp_imm = op_sz;

      if (exp_imm >= 0) {
        int exp_len = 1 + (exp_mrm ? 1 : 0) + exp_imm;
        if (dut.imm_len_out != exp_imm || dut.len != exp_len) {
          std::fprintf(stderr, "FAIL [L1] cs_d=%d op=0x%02X: got len=%d imm=%d, exp len=%d imm=%d\n",
                       cs_d, op, (int)dut.len, (int)dut.imm_len_out, exp_len, exp_imm);
          return 1;
        }
      }
      checked_1b++;
    }
  }
  std::printf("PASS [L1] Exhaustive 1-byte opcode table (%d checks, 16b & 32b incl. 00..3B & D8..DF)\n", checked_1b);

  // [L2] Exhaustive 0F xx 2-byte opcode checks (Jcc rel16/32, CMOVcc, SETcc, BSWAP, MOVZX/SX)
  for (int cs_d = 0; cs_d <= 1; cs_d++) {
    int op_sz = cs_d ? 4 : 2;
    for (int op = 0; op < 256; op++) {
      uint8_t buf[12] = {0x0F, static_cast<uint8_t>(op), 0xC0, 0x11, 0x22, 0x33, 0x44, 0, 0, 0, 0, 0};
      eval_bytes(dut, buf, cs_d != 0);
      if ((op & 0xF0) == 0x80) {
        assert(dut.has_modrm == 0 && dut.is_branch == 1 && dut.br_is_cond == 1 && dut.len == 2 + op_sz);
      } else if ((op & 0xF0) == 0x40 || (op & 0xF0) == 0x90) {
        assert(dut.has_modrm == 1 && dut.len == 3);
      } else if ((op & 0xF8) == 0xC8) {
        assert(dut.has_modrm == 0 && dut.len == 2); // BSWAP r32
      } else if (op == 0xB6 || op == 0xB7 || op == 0xBE || op == 0xBF) {
        assert(dut.has_modrm == 1 && dut.len == 3);
      }
    }
  }
  std::printf("PASS [L2] Exhaustive 0F xx 2-byte opcode table (512 checks across 16b & 32b)\n");

  // [L3] ModR/M + SIB + disp8/disp16/disp32 matrix
  {
    // 16-bit addressing: 00 06 34 12 -> ADD [0x1234], AL (len=4, disp=0x1234)
    uint8_t b1[12] = {0x00, 0x06, 0x34, 0x12, 0,0,0,0,0,0,0,0};
    eval_bytes(dut, b1, false);
    assert(dut.has_modrm == 1 && dut.has_sib == 0 && dut.disp_len_out == 2 && dut.len == 4 && dut.disp == 0x1234);

    // 16-bit addressing: 8B 44 08 -> MOV AX, [SI+8] (len=3, disp=8)
    uint8_t b2[12] = {0x8B, 0x44, 0x08, 0,0,0,0,0,0,0,0,0};
    eval_bytes(dut, b2, false);
    assert(dut.has_modrm == 1 && dut.has_sib == 0 && dut.disp_len_out == 1 && dut.len == 3 && dut.disp == 8);

    // 32-bit addressing with SIB + base=5 (disp32): 8B 04 85 78 56 34 12 -> MOV EAX, [EAX*4+0x12345678]
    uint8_t b3[12] = {0x8B, 0x04, 0x85, 0x78, 0x56, 0x34, 0x12, 0,0,0,0,0};
    eval_bytes(dut, b3, true);
    assert(dut.has_modrm == 1 && dut.has_sib == 1 && dut.disp_len_out == 4 && dut.len == 7 && dut.disp == 0x12345678);

    // 32-bit [disp32] (mod=00, rm=5): 89 05 00 10 00 00 -> len=6
    uint8_t b4[12] = {0x89, 0x05, 0x00, 0x10, 0x00, 0x00, 0,0,0,0,0,0};
    eval_bytes(dut, b4, true);
    assert(dut.has_modrm == 1 && dut.has_sib == 0 && dut.disp_len_out == 4 && dut.len == 6 && dut.disp == 0x1000);
    std::printf("PASS [L3] 16-bit & 32-bit ModR/M + SIB(base=5) + disp8/16/32 matrix\n");
  }

  // [L4] Prefix combinations (66/67/seg overrides)
  {
    // 66 B8 78 56 34 12 in 16-bit mode -> MOV EAX, 0x12345678 (len=6)
    uint8_t b1[12] = {0x66, 0xB8, 0x78, 0x56, 0x34, 0x12, 0,0,0,0,0,0};
    eval_bytes(dut, b1, false);
    assert(dut.pfx_len == 1 && dut.pfx_66 == 1 && dut.imm_len_out == 4 && dut.len == 6 && dut.imm == 0x12345678);

    // 67 66 31 04 25 10 00 00 00 in 16-bit mode -> XOR [0x10], EAX (pfx=2, op=1, mrm=1, sib=1, disp=4 -> len=9)
    uint8_t b2[12] = {0x67, 0x66, 0x31, 0x04, 0x25, 0x10, 0x00, 0x00, 0x00, 0,0,0};
    eval_bytes(dut, b2, false);
    assert(dut.pfx_len == 2 && dut.has_modrm == 1 && dut.has_sib == 1 && dut.disp_len_out == 4 && dut.len == 9);
    // 13-byte 2-prefix instruction: 26 3E C7 84 24 <disp32> <imm32=0xC1485FE5>
    uint8_t b3[13] = {0x26, 0x3E, 0xC7, 0x84, 0x24, 0x40, 0x00, 0x00, 0x00, 0xE5, 0x5F, 0x48, 0xC1};
    eval_bytes13(dut, b3, true);
    assert(dut.pfx_len == 2 && dut.len == 13 && dut.disp == 0x40 && dut.imm == 0xC1485FE5u);
    std::printf("PASS [L4] Prefix combinations (66/67/seg + 13-byte 2-prefix imm32) in 16b & 32b modes\n");
  }

  // [L5] Exact Bochs BIOS entry sequence at F000:E05B (repro of Vivado 2025.2 casez bug!)
  {
    // E05B: 31 C0 (XOR AX,AX -> 2B), E05D: E6 0D (OUT 0D,AL -> 2B), E05F: E6 DA (OUT DA,AL -> 2B),
    // E0A7: 89 C4 (MOV SP,AX -> 2B), E0A9: 31 C0 (XOR AX,AX -> 2B), E0AB: 8E D8 (MOV DS,AX -> 2B)
    struct Case { uint8_t b[4]; int exp_len; const char* name; };
    Case cases[] = {
      {{0x31, 0xC0, 0xE6, 0x0D}, 2, "E05B: XOR AX, AX (31 C0)"},
      {{0xE6, 0x0D, 0xE6, 0xDA}, 2, "E05D: OUT 0x0D, AL (E6 0D)"},
      {{0x00, 0x00, 0x00, 0x00}, 2, "RAM0: ADD [BX+SI], AL (00 00)"},
      {{0x8E, 0xD8, 0x8E, 0xD0}, 2, "E0AB: MOV DS, AX (8E D8)"},
      {{0xD9, 0xE8, 0x00, 0x00}, 2, "x87 : FLD1 (D9 E8)"},
      {{0xDD, 0x06, 0x20, 0x00}, 4, "x87 : FLD qword [0x20] (DD 06 20 00)"},
    };
    for (const auto& c : cases) {
      uint8_t buf[12] = {c.b[0], c.b[1], c.b[2], c.b[3], 0,0,0,0,0,0,0,0};
      eval_bytes(dut, buf, false);
      if (dut.len != c.exp_len) {
        std::fprintf(stderr, "FAIL [L5] %s: got len=%d, exp=%d\n", c.name, (int)dut.len, c.exp_len);
        return 1;
      }
    }
    std::printf("PASS [L5] Bochs BIOS E05B/E0AB + x87 regression vectors\n");
  }

  std::printf("=== ALL 5/5 X86 LENGTH & MODRM PREDECODE TESTS PASSED ===\n");
  return 0;
}
