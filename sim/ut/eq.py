#!/usr/bin/env python3
"""
A changed module against its last verified version (git revision REF): both side by side with random inputs, every output compared. For changes that must
not alter the function (area, timing). A module that is equal to REF is skipped.

  python3 sim/ut/eq.py [int_alu|uop_dec|x87_expand|x87_rem|all] [--ref REV] [--million N] [--force] [--mutate]

After an intended change of the function set REF (below) to the commit that was verified with the full regression.
"""
import argparse, concurrent.futures as cf, os, re, shutil, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
REF = {'int_alu': '5b61700', 'uop_dec': '1c25a9c', 'x87_expand': '5b61700', 'x87_rem': '5b61700'}
# Repairs that change the function on purpose: (text in REF, text now, how often). They are made in the reference before the comparison, so that everything else is
# still compared; empty the list when REF moves on.
REPAIRS = {'int_alu': [
    # the overlap check of the fast REP MOVSD: two linear pages can be one page in memory
    ('''4'd3: br_taken = (src1_full[31:4] == 28'd0);      // |EDI-ESI| < 16 (4x MOVSD overlap, internal)''', '''4'd3: br_taken = (src1_full[11:4] == 8'd0) && (src1_full[3:0] != 4'd0);   // 4x MOVSD overlap (internal): 1 .. 15 bytes ahead, or 1 .. 15 in another page, which can be the same one in memory''', 1)], 'uop_dec': [
    # MOVQ mm, mm is done by the renaming (UOP_FP_CPY)
    ('''            end else if ((op == 8'h6E) || (op == 8'h6F)) begin // MOVD mm, r/m32 / MOVQ mm, mm/m64
''', '''            end else if (((op == 8'h6F) || (op == 8'h7F)) && !is_mem) begin // MOVQ mm, mm (load and store form)
              u[0]              = mk_sys(SYS_MMX_CPY, op[4] ? rm : reg_f, op[4] ? reg_f : rm, 1'b0, 16'd0);
              u[0].op           = UOP_FP_CPY; u[0].fu = FU_FP;
              u[0].fp_src2_en   = 1'b1; u[0].fp_src2_st = op[4] ? reg_f : rm;
              u[0].fp_dst_en    = 1'b1; u[0].fp_dst_st  = op[4] ? rm : reg_f; u[0].fp_pop = 2'd3;
              u_cnt             = 3'd1;
            end else if ((op == 8'h6E) || (op == 8'h6F)) begin // MOVD mm, r/m32 / MOVQ mm, m64
''', 1),
    # the load of an instruction that writes the same place says so
    ('''      if (!SIMPLE_ONLY && pre_v) begin
        for (int i = 6; i > 0; i--) u[i] = u[i-1];
''', '''      // The same place is written behind the load: when the page is not in the TLB, the walk is that of a write (error code, right to write, D bit)
      if (is_0f ? ((op inside {8'hA4, 8'hA5, 8'hAB, 8'hAC, 8'hAD, 8'hB0, 8'hB1, 8'hB3, 8'hBB, 8'hC0, 8'hC1}) || ((op == 8'hBA) && (reg_f >= 3'd5)))
                : (((op < 8'h38) && (op[2:1] == 2'b00)) || ((op[7:2] == 6'b100000) && (reg_f != 3'd7)) || (op[7:1] == 7'h43) || (op[7:1] == 7'h60) || (op[7:2] == 6'b110100) ||
                   ((op[7:1] == 7'h7B) && (reg_f[2:1] == 2'b01)) || ((op[7:1] == 7'h7F) && (reg_f[2:1] == 2'b00))))
        for (int i = 0; i < (SIMPLE_ONLY ? 2 : 7); i++) if (u[i].op == UOP_LD) u[i].cc[3] = 1'b1;
      if (!SIMPLE_ONLY && pre_v) begin
        for (int i = 6; i > 0; i--) u[i] = u[i-1];
''', 1)]}
FILE = {'int_alu': 'rtl/int_alu.sv', 'uop_dec': 'rtl/x86_uop_dec.sv', 'x87_expand': 'rtl/x87_expand.sv', 'x87_rem': 'rtl/x87_fpu.sv'}
CPP = '''#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstdint>
static uint64_t s = 88172645463325252ull; static inline uint64_t R64() { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s * 0x2545F4914F6CDD1Dull; } static inline uint32_t R() { return uint32_t(R64() >> 32); }
'''


def show(rev, path):
    r = subprocess.run(['git', '-C', ROOT, 'show', f'{rev}:{path}'], capture_output=True, text=True)
    if r.returncode: raise SystemExit(f'no reference version {rev}:{path} (needs the git history): {r.stderr.strip()[:200]}')
    return r.stdout


def int_alu(old, new):
    pk = open(ROOT + '/rtl/x86_k62_pkg.sv').read(); e = pk.index('} uop_op_t;'); b0 = pk.rindex('typedef enum logic [', 0, e); ob = int(re.match(r'typedef enum logic \[(\d+):0\]', pk[b0:])[1]) + 1
    ops = re.findall(r"^\s*(UOP_\w+)\s*=\s*\d+'d(\d+)", pk[b0:e], re.M); vals = [int(v) for _, v in ops]; sh = [int(v) for n, v in ops if re.fullmatch(r'UOP_(SHL|SHR|SAR|ROL|ROR|RCL|RCR)', n)]
    P = [p.split() for p in 'src1_full 32|src2_full 32|imm 32|use_imm 1|is_fused 1|is_pred 1|fuse_imm 16|rs1_hi8 1|rs2_hi8 1|rd_hi8 1|cc 4|scale 2|has_base 1|has_idx 1|old_flags 6'.split('|')]
    con = '.op(uop_op_t\'(op)), .width(width_t\'(width)), ' + ', '.join(f'.{n}({n})' for n, _ in P)
    top = f'module top import x86_k62_pkg::*; (\n  input logic [{ob - 1}:0] op, input logic [$bits(width_t)-1:0] width,\n' + ',\n'.join(f'  input logic [{int(w) - 1}:0] {n}' for n, w in P) + ''',
  output logic [2:0] bad, output logic is_sh, output logic is_ext, output logic [31:0] ra, output logic [31:0] rb, output logic [5:0] fa, output logic [5:0] fb);
  logic [31:0] r [0:2], q [0:2], tr [0:2], tq [0:2]; logic [5:0] f [0:2], g [0:2]; logic b [0:2], c [0:2];
''' + ''.join(f"  int_alu_ref #(.FAST_BR(1'b{int(i == 0)}), .EXT_ALU(1'b{int(i == 2)})) o{i} ({con}, .result(r[{i}]), .new_flags(f[{i}]), .br_taken(b[{i}]), .br_target(tr[{i}]));\n  int_alu     #(.FAST_BR(1'b{int(i == 0)}), .EXT_ALU(1'b{int(i == 2)})) n{i} ({con}, .result(q[{i}]), .new_flags(g[{i}]), .br_taken(c[{i}]), .br_target(tq[{i}]));\n" for i in range(3)) + '''
  always_comb begin
    is_sh  = (uop_op_t'(op) inside {UOP_SHL, UOP_SHR, UOP_SAR, UOP_ROL, UOP_ROR, UOP_RCL, UOP_RCR});
    is_ext = (uop_op_t'(op) inside {UOP_ROL, UOP_ROR, UOP_RCL, UOP_RCR});
    for (int i = 0; i < 3; i++) bad[i] = (r[i] != q[i]) || (f[i] != g[i]) || (b[i] != c[i]) || (tr[i] != tq[i]);
    ra = bad[2] ? r[2] : bad[1] ? r[1] : r[0]; rb = bad[2] ? q[2] : bad[1] ? q[1] : q[0]; fa = bad[2] ? f[2] : bad[1] ? f[1] : f[0]; fb = bad[2] ? g[2] : bad[1] ? g[1] : g[0];
  end
endmodule
'''
    rnd = ' '.join(f'd->{n} = {"V()" if int(w) == 32 else f"R() & {(1 << int(w)) - 1}"};' for n, w in P)
    cpp = CPP + '''static uint32_t V() { switch (R() & 7) { case 0: return R() & 31; case 1: return 0; case 2: return ~0u; case 3: return 1u << (R() & 31); case 4: return ~(1u << (R() & 31)); default: return R(); } }
int main(int argc, char** argv) { uint64_t n = std::strtoull(argv[1], 0, 0); s ^= std::strtoull(argv[2], 0, 0) * 0x9E3779B97F4A7C15ull; auto* d = new Vtop; uint64_t bad = 0;
  static const int ops[] = {''' + ', '.join(map(str, vals)) + '''}, shop[] = {''' + ', '.join(map(str, sh)) + '''};
  for (uint64_t i = 0; i < n; i++) {
    ''' + rnd + '''
    d->op = (R() & 3) ? shop[R() % 7] : ops[R() % (sizeof ops / sizeof *ops)]; d->width = R() % 3; if (R() & 1) d->is_fused = d->is_pred = 0; if (R() & 1) d->use_imm = 0;
    d->eval(); bool x = d->is_sh, e = d->is_ext; int w = d->width;
    // the decoder never makes: rotates on ALU0/1, double shifts there and of bytes, rotates with "has_base"
    int mask = 7; if (e) mask &= 4; if (x && d->has_base) { mask &= 4; if (e || w == 0) continue; }
    if (d->bad & mask) { if (bad++ < 6) std::printf("DIFF alu mask %d op %d width %d a %08x b %08x imm %08x use_imm %d flags %02x: %08x/%02x and %08x/%02x\\n", d->bad, d->op, w, d->src1_full, d->src2_full, d->imm, d->use_imm, d->old_flags, d->ra, d->fa, d->rb, d->fb); }
  }
  std::printf("%llu vectors, %llu differ\\n", (unsigned long long)n, (unsigned long long)bad); return bad != 0; }
'''
    return [old.replace('module int_alu #(', 'module int_alu_ref #(', 1), new, top], cpp, 60


def uop_dec(old, new):
    P = [p.split() for p in '''valid_in 1|pc 32|next_pc 32|cs_d_mode 1|ss_b_mode 1|pfx_66 1|pfx_67 1|pfx_rep 1|pfx_f2 1|seg_ovr 3|is_0f 1|op 8|has_modrm 1|modrm 8|has_sib 1|sib 8|disp 32|imm 32|pred_taken 1|pred_target 32|df_flag 1|fpu_trap_nm 1|fpu_trap_fwait 1|vm_mode 1|tsc_trap 1|mx_pipe1 1'''.split('|')]
    con = ', '.join(f'.{n}({n})' for n, _ in P) + ', .pred_br_tag(br_tag)'
    top = 'module top import x86_k62_pkg::*; (\n' + ',\n'.join(f'  input logic [{int(w) - 1}:0] {n}' for n, w in P) + ''',
  input logic [15:0] tag_in, output logic bad0, output logic bad1, output logic [2:0] c0a, output logic [2:0] c0b, output logic [2:0] c1a, output logic [2:0] c1b, output logic [6:0] badv);
  wire [BR_TAG_BITS-1:0] br_tag = BR_TAG_BITS'(tag_in);
  dec_uop_t a0 [0:6], b0 [0:6], a1 [0:6], b1 [0:6];
''' + f'''  x86_uop_dec_ref #(.SIMPLE_ONLY(1'b0)) r0 ({con}, .u(a0), .u_cnt(c0a));
  x86_uop_dec     #(.SIMPLE_ONLY(1'b0)) n0 ({con}, .u(b0), .u_cnt(c0b));
  x86_uop_dec_ref #(.SIMPLE_ONLY(1'b1)) r1 ({con}, .u(a1), .u_cnt(c1a));
  x86_uop_dec     #(.SIMPLE_ONLY(1'b1)) n1 ({con}, .u(b1), .u_cnt(c1b));
  always_comb begin
    bad0 = (c0a != c0b); bad1 = (c1a != c1b); badv = '0;
    for (int i = 0; i < 7; i++) begin
      if (3'(i) < c0a && a0[i] != b0[i]) begin bad0 = 1'b1; badv[i] = 1'b1; end
      if (3'(i) < c1a && a1[i] != b1[i]) begin bad1 = 1'b1; badv[i] = 1'b1; end
    end
  end
endmodule
'''
    rnd = '\n'.join(f'      d->{n} = {"R()" if int(w) == 32 else f"R() & {(1 << int(w)) - 1}"};' for n, w in P)
    cpp = CPP + '''int main(int argc, char** argv) { uint64_t n = std::strtoull(argv[1], 0, 0); s ^= std::strtoull(argv[2], 0, 0) * 0x9E3779B97F4A7C15ull; auto* d = new Vtop; uint64_t bad = 0;
  for (uint64_t i = 0; i < n; i++) {
''' + rnd + '''
      d->pred_taken = 0; d->pred_target = d->next_pc; d->tag_in = R(); d->valid_in = (R() & 63) != 0; d->has_modrm = (R() & 7) != 0; d->seg_ovr = (R() & 1) ? 7 : R() % 6; if (R() & 1) { d->cs_d_mode = 1; d->pfx_66 = 0; d->pfx_67 = 0; d->fpu_trap_nm = 0; }
      if (R() & 1) d->pfx_rep = d->pfx_f2 = 0; if ((R() & 3) == 0) d->imm = int32_t(R()) >> (R() & 31); d->op = i & 255; d->is_0f = (i >> 8) & 1;
      if (!d->is_0f && (d->op == 0xa4 || d->op == 0xa5 || d->op == 0xaa || d->op == 0xab)) d->pfx_rep = d->pfx_f2 = 0;      // (done by fetch_decode)
      d->eval();
      if (d->bad0 || d->bad1) { if (bad++ < 6) std::printf("DIFF slot%d %sop %02x modrm %02x (has %d) sib %d/%02x 66=%d 67=%d d=%d b=%d rep=%d f2=%d seg=%d imm=%08x: count %d/%d and %d/%d, uops %02x\\n", d->bad0 ? 0 : 1, d->is_0f ? "0F " : "", d->op, d->modrm, d->has_modrm, d->has_sib, d->sib, d->pfx_66, d->pfx_67, d->cs_d_mode, d->ss_b_mode, d->pfx_rep, d->pfx_f2, d->seg_ovr, d->imm, d->c0a, d->c0b, d->c1a, d->c1b, d->badv); }
  }
  std::printf("%llu vectors, %llu differ\\n", (unsigned long long)n, (unsigned long long)bad); return bad != 0; }
'''
    return [old.replace('module x86_uop_dec #(', 'module x86_uop_dec_ref #(', 1), new, top], cpp, 40


def x87_expand(old, new):
    top = '''module top (input logic clk, input logic rst, input logic flush, input logic all, input logic v, input logic al, input logic [2:0] f, input logic [63:0] fd, input logic [63:0] d, input logic [5:0] rob, input logic [5:0] ff, input logic [5:0] fl, input logic [7:0] prd,
            output logic bad, output logic busy, output logic ov, output logic [79:0] ea, output logic [79:0] eb);
  import x86_k62_pkg::*;
  flush_rng_t r; always_comb begin r = '0; r.all = all; r.br = ROB_BITS'(ff); r.hd = ROB_BITS'(fl); r.wr = r.br >= r.hd; end
  logic b0, b1, v0, v1; logic [ROB_BITS-1:0] r0, r1; logic [FPRF_BITS-1:0] p0, p1;
  exp_old o (.clk, .rst, .flush, .flush_rng(r), .in_valid(v), .in_aligned0(al), .in_fmt(f), .in_fast_data(fd), .in_data(d), .in_rob(ROB_BITS'(rob)), .in_fprd(FPRF_BITS'(prd)), .busy(b0), .out_valid(v0), .out_ext80(ea), .out_rob(r0), .out_fprd(p0));
  exp_new n (.clk, .rst, .flush, .flush_rng(r), .in_valid(v), .in_aligned0(al), .in_fmt(f), .in_fast_data(fd), .in_data(d), .in_rob(ROB_BITS'(rob)), .in_fprd(FPRF_BITS'(prd)), .busy(b1), .out_valid(v1), .out_ext80(eb), .out_rob(r1), .out_fprd(p1));
  assign bad = (b0 != b1) || (v0 != v1) || (v0 && ((ea != eb) || (r0 != r1) || (p0 != p1))); assign busy = b0; assign ov = v0;
endmodule
'''
    cpp = CPP + '''static uint64_t dat(int f) { uint64_t r = R64(); switch (R() & 7) { case 0: r = 0; break; case 1: r = R64() >> (R() & 63); break; case 2: r = ~0ull << (R() & 63); break; case 3: r = 1ull << (R() & 63); break; default: break; }
  int k = R() % 6; if (f == 0) { uint64_t e = k == 0 ? 0 : k == 1 ? 255 : k == 2 ? 1 : k == 3 ? 254 : (R() & 255); r = (r & 0xFFFFFFFF807FFFFFull) | e << 23; if (!(R() & 7)) r &= 0xFFFFFFFFFF800000ull; }
  if (f == 1) { uint64_t e = k == 0 ? 0 : k == 1 ? 2047 : k == 2 ? 1 : k == 3 ? 2046 : (R() & 2047); r = (r & 0x800FFFFFFFFFFFFFull) | e << 52; if (!(R() & 7)) r &= 0xFFF0000000000000ull; } return r; }
int main(int argc, char** argv) { uint64_t n = std::strtoull(argv[1], 0, 0); s ^= std::strtoull(argv[2], 0, 0) * 0x9E3779B97F4A7C15ull; auto* d = new Vtop; uint64_t bad = 0; d->clk = 0; d->rst = 1; d->eval(); d->clk = 1; d->eval(); d->clk = 0; d->rst = 0; d->eval();
  for (uint64_t i = 0; i < n; i++) {
    int f = R() & 7; uint64_t x = dat(f); d->v = !d->busy ? (R() & 3) != 0 : (R() & 7) == 0; d->al = R() & 1; d->f = f; d->d = x; d->fd = d->al ? x : R64(); d->rob = R() & 63; d->prd = R(); d->flush = !(R() & 15); d->all = !(R() & 3); d->ff = R() & 63; d->fl = R() & 63;
    d->eval(); d->clk = 1; d->eval(); d->clk = 0; d->eval();
    if (d->bad && bad++ < 6) std::printf("DIFF at %llu: %04x %08x%08x and %04x %08x%08x\\n", (unsigned long long)i, d->ea[2], d->ea[1], d->ea[0], d->eb[2], d->eb[1], d->eb[0]);
  }
  std::printf("%llu clocks, %llu differ\\n", (unsigned long long)n, (unsigned long long)bad); return bad != 0; }
'''
    return [old.replace('module x87_expand', 'module exp_old'), new.replace('module x87_expand', 'module exp_new'), top], cpp, 30


def x87_rem(old, new):
    """the correction behind the remainder of FDIV / FSQRT inside x87_fpu"""
    def block(t):
        b = min(i for i in (t.find('  // Correction in DS_REM_ADJ'), t.find('  // Exact signed remainder correction in DS_REM_ADJ')) if i >= 0); b = t.index('  logic [64:0] rem_q_out;', b)
        return t[b:t.index('  assign divsqrt_busy = ', b)].replace('  logic [64:0] rem_q_out;\n  logic        rem_sticky_out;\n', '')
    def mod(n, body): return f'module {n} (input logic signed [68:0] ds_rem69_q, input logic [63:0] ds_b, input logic [64:0] ds_qcand, input logic ds_is_sqrt, output logic [64:0] rem_q_out, output logic rem_sticky_out);\n{body}endmodule\n'
    top = '''module top (input logic signed [68:0] r, input logic [63:0] b, input logic [64:0] q, input logic sq, output logic bad, output logic [64:0] qa, output logic [64:0] qb, output logic sa, output logic sb);
  rem_old o (.ds_rem69_q(r), .ds_b(b), .ds_qcand(q), .ds_is_sqrt(sq), .rem_q_out(qa), .rem_sticky_out(sa));
  rem_new n (.ds_rem69_q(r), .ds_b(b), .ds_qcand(q), .ds_is_sqrt(sq), .rem_q_out(qb), .rem_sticky_out(sb));
  assign bad = (qa != qb) || (sa != sb);
endmodule
'''
    cpp = CPP + '''typedef __int128 i128;
int main(int argc, char** argv) { uint64_t n = std::strtoull(argv[1], 0, 0); s ^= std::strtoull(argv[2], 0, 0) * 0x9E3779B97F4A7C15ull; auto* d = new Vtop; uint64_t bad = 0;
  for (uint64_t i = 0; i < n; i++) {
    bool sq = R() & 1; uint64_t b = R64() | 1ull << 63; if ((R() & 7) == 0) b = 1ull << 63 | (R() & 15); if ((R() & 7) == 0) b = ~uint64_t(R() & 15); i128 q = (i128(1) << 64) | R64(); if ((R() & 7) == 0) q = (i128(1) << 64) | (R() & 7); if ((R() & 7) == 0) q = (i128(1) << 65) - 1 - (R() & 7);
    int k = int(R() % 9) - 4; i128 lim = sq ? (k > 2 ? 2 : k < -2 ? -2 : k) : k, r;
    if (sq) r = 2 * lim * q + lim * lim; else r = lim * i128(b);                                        // the boundary itself ...
    switch (R() & 3) { case 0: break; case 1: r += int(R() % 9) - 4; break; default: { i128 w = sq ? q : i128(b); r += i128((unsigned __int128)(R64()) * (unsigned __int128)(w >> 32) >> 32) * ((R() & 1) ? 1 : -1); } }
    i128 mx = (i128(1) << 68) - 1; if (r > mx || r < -mx) continue;
    d->r[0] = uint32_t(r); d->r[1] = uint32_t(r >> 32); d->r[2] = uint32_t(r >> 64) & 31; d->b = b; d->q[0] = uint32_t(q); d->q[1] = uint32_t(q >> 32); d->q[2] = uint32_t(q >> 64) & 1; d->sq = sq; d->eval();
    if (d->bad && bad++ < 6) std::printf("DIFF %s r %02x%08x%08x b %016llx q %x%08x%08x: %x%08x%08x/%d and %x%08x%08x/%d\\n", sq ? "sqrt" : "div", d->r[2], d->r[1], d->r[0], (unsigned long long)b, d->q[2], d->q[1], d->q[0], d->qa[2], d->qa[1], d->qa[0], d->sa, d->qb[2], d->qb[1], d->qb[0], d->sb);
  }
  std::printf("%llu vectors, %llu differ\\n", (unsigned long long)n, (unsigned long long)bad); return bad != 0; }
'''
    return [mod('rem_old', block(old)), mod('rem_new', block(new)), top], cpp, 60


def check(name, ref, million, jobs, force=False, mutate=False):
    f = FILE[name]; old, new = show(ref, f), open(f'{ROOT}/{f}').read()
    for a, b, k in REPAIRS.get(name, ()) if ref == REF[name] else ():
        if old.count(a) != k: print(f'!!! {name}: the text of a repair is {old.count(a)} times in {ref}, not {k} times'); return False
        old = old.replace(a, b)
    if mutate:
        a, b = {'int_alu': ('EXT_ALU', 'EXT_ALU'), 'uop_dec': ("UOP_CMP", "UOP_TEST"), 'x87_expand': ("15'd16257", "15'd16256"), 'x87_rem': ("rem_sticky_out = ", "rem_sticky_out = !")}[name]
        if a == b or a not in new: print(f'{name}: no mutation defined'); return True
        new = new.replace(a, b, 1); force = True
    if old == new and not force: print(f'  PASS  {name}: equal to {ref}, nothing to compare'); return True
    sv, cpp, m = globals()[name](old, new); m = million or m
    with tempfile.TemporaryDirectory() as td:
        shutil.copy(ROOT + '/rtl/x86_k62_pkg.sv', td + '/pkg.sv'); F = [td + '/pkg.sv']
        for i, t in enumerate(sv): F.append(f'{td}/m{i}.sv'); open(F[-1], 'w').write(t)
        open(td + '/tb.cpp', 'w').write(cpp)
        o = subprocess.run(['verilator', '--cc', '--exe', '--build', '-j', str(jobs), '-O3', '-CFLAGS', '-O3', '-Wno-fatal', '-Wno-lint', '--top-module', 'top', '-Mdir', td + '/obj', '-o', td + '/tb', *F, td + '/tb.cpp'], capture_output=True, text=True, cwd=td)
        if not os.path.exists(td + '/tb'): print((o.stdout + o.stderr)[-2500:]); print(f'!!! {name}: build failed'); return False
        with cf.ThreadPoolExecutor(jobs) as ex: R = list(ex.map(lambda k: subprocess.run([td + '/tb', str(int(m * 1e6 / jobs)), str(k)], capture_output=True, text=True), range(1, jobs + 1)))
    ok = not any(r.returncode for r in R)
    if ok: print(f'  PASS  {name}: same as {ref}{" with the repairs" if REPAIRS.get(name) else ""} in {m:g} million random cases')
    else: print(''.join(r.stdout for r in R)[:2500]); print(f'!!! {name}: differs from {ref}')
    return ok


if __name__ == '__main__':
    ap = argparse.ArgumentParser(); ap.add_argument('name', nargs='?', default='all'); ap.add_argument('--ref'); ap.add_argument('--million', type=float); ap.add_argument('--jobs', type=int, default=4); ap.add_argument('--force', action='store_true', help='compare although nothing has changed'); ap.add_argument('--mutate', action='store_true', help='plant an error (must be found)')
    a = ap.parse_args(); r = [check(n, a.ref or REF[n], a.million, a.jobs, a.force, a.mutate) for n in (REF if a.name == 'all' else [a.name])]; sys.exit(0 if all(r) else 1)
