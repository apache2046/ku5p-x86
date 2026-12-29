// ============================================================================
// tb_audio_cdc.cpp — the samples of the Sound Blaster and of the OPL3 are made in one clock and mixed in another (audio_cdc_wrap.sv). Every sample
// the mixer takes must be one that the sources had shown shortly before: left and right of the same one, no mixture of the bits of two.
//   tb_audio_cdc [milliseconds]
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include "Vaudio_cdc_wrap.h"
#include "verilated.h"
struct Src { uint64_t from; int16_t l, r; }; typedef std::deque<Src> Hist;
static const uint64_t LATE = 500000;                                   // a sample may be this old when the mixer takes it (ps)
static void note(Hist& h, uint64_t t, uint16_t l, uint16_t r) {
  if (h.empty() || (uint16_t)h.back().l != l || (uint16_t)h.back().r != r) h.push_back({t, (int16_t)l, (int16_t)r});
  while (h.size() > 1 && h[1].from + LATE < t) h.pop_front();          // (the first one was replaced longer ago than that)
}
static int32_t mix(int sb, int fm, int vs, int vf, int vm) { int64_t m = ((int64_t)sb * vs + (int64_t)fm * vf) * vm >> 3; return m > 8388607 ? 8388607 : m < -8388608 ? -8388608 : (int32_t)m; }
int main(int argc, char** argv) {
  uint64_t end = (argc > 1 ? strtoull(argv[1], 0, 0) : 4) * 1000000000ULL, t = 0; Vaudio_cdc_wrap* d = new Vaudio_cdc_wrap;
  uint64_t n_c = 3000, n_a = 20333, n_f = 125, clk = 0, ticks = 0, bad = 0, sbs = 0, opls = 0, both = 0; Hist sb, opl; uint32_t rs = 1; uint16_t p_sb = 0, p_opl = 0; Hist sb_q, opl_q;
  d->rst = 1; d->eval();
  while (t < end) {                                                    // 166.7 MHz, 24.59 MHz, 4 GHz for the delays
    t = n_c < n_a ? n_c : n_a; if (n_f < t) t = n_f;
    bool c = t == n_c, a = t == n_a;
    if (c) { d->clk = !d->clk; n_c += 3000; } if (a) { d->clk_audio = !d->clk_audio; n_a += 20333; } if (t == n_f) { d->fclk = !d->fclk; n_f += 125; }
    d->eval();
    note(sb, t, d->src_sb_l, d->src_sb_r); note(opl, t, d->src_opl_l, d->src_opl_r);
    if (d->src_sb_l != p_sb) { p_sb = d->src_sb_l; sbs++; } if (d->src_opl_l != p_opl) { p_opl = d->src_opl_l; opls++; }
    if (!c || !d->clk) continue;
    clk++; if (clk == 20) d->rst = 0;
    // a sample for the DSP every 1.2 us, straight to the output: command 10h, then the value
    d->wr = 0; int k = clk % 200; if (clk > 400 && (k == 0 || k == 20)) { rs = rs * 1664525 + 1013904223; d->wr = 1; d->addr = 0xC; d->wdata = k ? rs >> 24 : 0x10; } d->eval();
    if (!d->valid || clk < 1000) continue;
    ticks++; bool ok = false; both += sb.size() > 1 || opl.size() > 1; int32_t l = (int32_t)(d->mix_l << 8) >> 8, r = (int32_t)(d->mix_r << 8) >> 8;
    for (auto& s : sb) for (auto& o : opl) ok |= l == mix(s.l, o.l, d->v_sb, d->v_fm, d->v_mst) && r == mix(s.r, o.r, d->v_sb, d->v_fm, d->v_mst);
    if (!ok && ++bad <= 5) { std::printf("TORN at %.3f us: %d %d; right would be", t / 1e6, l, r); for (auto& s : sb) for (auto& o : opl) std::printf(" %d %d,", mix(s.l, o.l, d->v_sb, d->v_fm, d->v_mst), mix(s.r, o.r, d->v_sb, d->v_fm, d->v_mst)); std::printf("\n"); }
  }
  std::printf("audio_cdc: %llu samples of the DSP, %llu of the OPL3, the mixer took %llu (%llu shortly after a change), %llu torn: %s\n", (unsigned long long)sbs, (unsigned long long)opls, (unsigned long long)ticks, (unsigned long long)both, (unsigned long long)bad, bad ? "WRONG" : "PASS");
  if (sbs < 100 || opls < 100 || ticks < 1000) { std::printf("ERROR: the test has done nothing\n"); return 1; }
  return bad != 0;
}
