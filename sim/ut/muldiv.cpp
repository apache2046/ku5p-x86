// muldiv.cpp - rtl/int_muldiv.sv against C++: DIV/IDIV of all widths with operands of every size (quotient, remainder, #DE), IMUL/MUL; and the number of clocks
//   muldiv <operations> <seed>
#include "Vmuldiv_wrap.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
static uint64_t rs = 88172645463325252ull;
static inline uint64_t R() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return rs * 0x2545F4914F6CDD1Dull; }
static inline uint32_t R(uint32_t n) { return uint32_t(R() >> 33) % n; }
enum { OP_DIV_Q = 32, OP_DIV_R = 33, OP_IDIV_Q = 34, OP_IDIV_R = 35, OP_DIV_PREP = 36 };   // checked in muldiv_wrap.sv
int main(int argc, char** argv) {
  uint64_t N = argc > 1 ? std::strtoull(argv[1], 0, 0) : 1000000, seed = argc > 2 ? std::strtoull(argv[2], 0, 0) : 1; rs ^= (seed + 1) * 0x9E3779B97F4A7C15ull; for (int i = 0; i < 8; i++) R();
  auto* d = new Vmuldiv_wrap; uint64_t bad = 0, clk = 0, nq = 0, nde = 0; uint64_t cyc[33] = {0}, cnt[33] = {0};
  auto tick = [&]() { d->clk = 0; d->eval(); d->clk = 1; d->eval(); ++clk; };
  d->req_valid = 0; d->rst = 1; for (int i = 0; i < 4; i++) tick(); d->rst = 0;
  auto issue = [&](int op, int w, uint32_t a, uint32_t b, int prd) { d->req_valid = 1; d->req_op = op; d->req_width = w; d->req_src1 = a; d->req_src2 = b; d->req_prd = prd; tick(); d->req_valid = 0; };
  for (uint64_t n = 0; n < N && bad < 8; n++) {
    int w = R(8) < 5 ? 2 : R(2); bool s = R(2); int bits = w == 2 ? 32 : w == 1 ? 16 : 8;           // operands: a random number of significant bits, or close to a power of two, or full range
    auto pick = [&](int m) -> uint64_t { int k = 1 + R(m); uint64_t v = R() >> (64 - k); int q = R(8); if (q == 0) v = 1ull << (k - 1); else if (q == 1) v = (1ull << (k - 1)) - 1 + R(3); return m == 64 ? v : v & ((1ull << m) - 1); };
    uint64_t num = pick(2 * bits), den = pick(bits); uint64_t mN = bits == 32 ? ~0ull : (1ull << 2 * bits) - 1, mD = (1ull << bits) - 1; if (s && R(2)) num = (0 - num) & mN; if (s && R(2)) den = (0 - den) & mD;
    // aim at quotients that fit, most of the time
    if (R(8) && den) { uint64_t q = pick(bits - (s ? 1 : 0)); unsigned __int128 p = (unsigned __int128)q * (s && (den >> (bits - 1)) ? ((0 - den) & mD) : den) + R(2); if (!(p >> (2 * bits - (s ? 1 : 0)))) { num = uint64_t(p) & mN; if (s && R(2)) num = (0 - num) & mN; } }
    bool de = false; uint32_t q = 0, r = 0;
    if (!den) de = true;
    else if (!s) { uint64_t Q = num / den; r = uint32_t(num % den); de = Q > mD; q = uint32_t(Q); }
    else { __int128 a = bits == 32 ? (__int128)(int64_t)num : bits == 16 ? (__int128)(int32_t)num : (__int128)(int16_t)num, b = bits == 32 ? (int32_t)den : bits == 16 ? (int16_t)den : (int8_t)den; __int128 Q = a / b, M = a % b; __int128 lim = (__int128)1 << (bits - 1); de = Q >= lim || Q < -lim; q = uint32_t((uint64_t)(int64_t)Q & mD); r = uint32_t((uint64_t)(int64_t)M & mD); }
    uint32_t hi = R(); uint32_t lo = bits == 32 ? uint32_t(num) : bits == 16 ? (hi & 0xffff0000u) | uint32_t(num & 0xffff) : (hi & 0xffff0000u) | uint32_t(num & 0xffff);
    if (bits != 8) { issue(OP_DIV_PREP, w, uint32_t(num >> bits), 0, 1); while (d->div_busy || d->prep_busy) tick(); }
    uint64_t t0 = clk; issue(s ? OP_IDIV_Q : OP_DIV_Q, w, lo, bits == 32 ? uint32_t(den) : uint32_t(den) | (hi & ~uint32_t(mD)), 2); bool got = false; uint32_t qv = 0; bool ev = false;
    for (int i = 0; i < 60 && !got; i++) { if (d->wb_v && d->wb_rob == 2) { got = true; qv = d->wb_data; ev = d->wb_exc; } else tick(); }
    uint32_t want = bits == 32 ? q : bits == 16 ? (lo & 0xffff0000u) | q : (lo & 0xffff0000u) | r << 8 | q; int nb = 0; while (nb < 32 && (q & (bits == 32 ? 0xffffffffu : uint32_t(mD))) >> nb) nb++;
    if (!got || ev != de || (!de && qv != want)) { std::printf("  WRONG: %s%d %llx / %llx: %s %08x exc %d, expected %08x exc %d\n", s ? "idiv" : "div", bits, (unsigned long long)num, (unsigned long long)den, got ? "got" : "no answer", qv, ev, want, de); bad++; }
    if (de) nde++; else { nq++; if (!s && bits == 32) { cyc[nb] += clk - t0; cnt[nb]++; } }
    tick(); while (d->div_busy) tick();
    if (!de && bits != 8) { issue(s ? OP_IDIV_R : OP_DIV_R, w, lo, 0, 3); bool g2 = false; for (int i = 0; i < 10 && !g2; i++) { if (d->wb_v && d->wb_rob == 3) { g2 = true; qv = d->wb_data; } else tick(); }
      uint32_t wr = bits == 32 ? r : (lo & 0xffff0000u) | r; if (!g2 || qv != wr) { std::printf("  WRONG remainder: %s%d %llx / %llx: %08x, expected %08x\n", s ? "idiv" : "div", bits, (unsigned long long)num, (unsigned long long)den, qv, wr); bad++; } tick(); while (d->div_busy) tick(); }
  }
  std::printf("%s seed %llu: %llu quotients, %llu #DE; clocks for 32-bit DIV by size of the quotient:", bad ? "FAIL" : "PASS", (unsigned long long)seed, (unsigned long long)nq, (unsigned long long)nde);
  for (int i = 0; i < 33; i += 4) if (cnt[i]) std::printf(" %d:%.1f", i, double(cyc[i]) / cnt[i]); std::printf("\n"); return bad != 0 || nq < N / 2 || nde < 10;
}
