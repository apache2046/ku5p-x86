// tb_measure.cpp — the FPGA (ku5p_pc_top) with models instead of the PC and of the primitives (sim/test_measure.py makes them and gives the orders, a line each): the counters, the pictures and the
// JTAG port, as the cable sees it. The clock of the PC, the test clock and what the inputs do have nothing to do with each other. The reference: every event and every dot is counted here, too, and pictures
// are compared dot by dot; the state of all counters after each of the last 2^18 clocks is kept, so that one sample can be looked up by its number of clocks.
#include "Vku5p_pc_top.h"
#include "Vku5p_pc_top___024root.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <vector>
#define TOP(x) d->rootp->ku5p_pc_top__DOT__##x
#define PC(x) d->rootp->ku5p_pc_top__DOT__u_pc_soc__DOT__##x
#define TAP(x) d->rootp->ku5p_pc_top__DOT__u_bscan4__DOT__##x
typedef uint32_t u32; typedef uint64_t u64;
extern "C" void ddr_edge(const svBit, const svBit, const svBitVecVal*, const svBitVecVal*, const svBit, const svBitVecVal*, const svBitVecVal*, svBit* rv, svBitVecVal*, svBit* rdy, svBit* wrdy) { *rv = 0; *rdy = 0; *wrdy = 0; }
static u64 S = 88172645463325252ull; static u32 rnd() { S ^= S << 13; S ^= S >> 7; S ^= S << 17; return u32(S >> 16); }

static Vku5p_pc_top* d;
static u64 now = 0, t_soc = 3000, soc_half = 3000, tck_half = 83333, clocks = 0; static bool soc = false, run = true, ui = true;      // (ps)

// ---- a picture: w x h dots in ht x vt, a background, one block; rep: every row so many times; interlaced: two fields
struct Pic { int w = 0, h = 0, ht = 8, vt = 4, back = 0, rep = 1, ilace = 0, ce = 0; u32 seed = 0; int x = 0, y = 0, bw = 0, bh = 0; u32 col = 0; int kind = 0; };
static u32 dot(const Pic& p, int x, int y) {
  y /= p.rep; if (x >= p.x && x < p.x + p.bw && y >= p.y && y < p.y + p.bh) return p.kind ? (((x - p.x) * 7 + (y - p.y) * 13) % 5 < 2 ? p.col : p.col ^ 0x3C1E70) : p.col;
  if (p.back == 0) return p.seed; if (p.back == 1) return ((x / 32) * 0x101028u + (y / 32) * 0x503004u) & 0xFCFCFC;
  u32 z = (x + 4096 * y + p.seed) * 2654435761u; z ^= z >> 15; z *= 2246822519u; z ^= z >> 13; if (p.back == 2) return z & 0xFFFFFF;
  return ((z >> 9) & 7) < 2 ? 0xA8A8A8 : 0;                                                      // (3: like text)
}
static std::deque<Pic> Q; static Pic cur; static bool on = false; static int cx, cy, cf, acc; static int au_every = 0, au_n = 0; static Pic au;
static u64 drawn = 0;
static void next_pic() {
  on = false; if (!Q.empty()) { cur = Q.front(); Q.pop_front(); on = true; }
  else if (au_every) { cur = au; cur.y = (au_n / au_every) % (au.h - au.bh); au_n++; on = true; }
  cx = cy = cf = 0;
}
static void inputs() {                                                                           // after an edge: what the PC's outputs are until the next one
  bool ce = true, de = false, vs = false, il = false, fi = false; u32 c = 0; if (!on) next_pic();
  if (on) {
    if (cur.ce == 1) { acc += 100; if (acc >= 662) acc -= 662; else ce = false; } else if (cur.ce == 2) ce = rnd() % 3 == 0;
    int rows = cur.ilace ? cur.h / 2 : cur.h; il = cur.ilace; fi = cf;
    if (ce) {
      de = cx < cur.w && cy < rows; if (de) c = dot(cur, cx, cur.ilace ? 2 * cy + cf : cy); vs = cy >= rows + 1 && cy < rows + 3;
      if (++cx >= cur.ht) { cx = 0; if (++cy >= cur.vt) { cy = 0; if (cur.ilace && !cf) cf = 1; else { on = false; drawn++; } } }
    } else { de = rnd() & 1; vs = rnd() & 1; c = rnd() & 0xFFFFFF; }                             // (nobody may look at these)
  }
  PC(b_ce) = ce; PC(b_de) = de; PC(b_vs) = vs; PC(b_rgb) = c; PC(b_il) = il; PC(b_fi) = fi;
}
// ---- events: a chance of 65536 for each of the inputs, the three of the retired events and the 13 others
static u32 chance[16]; static u32 ev;
static void events() { ev = 0; for (int i = 0; i < 16; i++) if ((rnd() & 0xFFFF) < chance[i]) ev |= 1u << i; PC(b_ret) = ev & 7; PC(b_ev) = ev >> 3; }

// ---- reference
struct Ref { u32 cyc, n[14], vs, uniq; };
static const int K = 1 << 18; static std::vector<Ref> H(K); static u64 hn = 0; static Ref r; static std::vector<u32> pa, pb; static bool have = false, vp = false;
static struct { bool ce, de, vs, il, fi; u32 c; } q1;                                            // (the register between the graphics chips and the counter of the pictures)
static void ref_edge(bool rst) {
  if (rst) { memset(&r, 0, sizeof r); pa.clear(); pb.clear(); have = false; vp = false; }
  else {
    r.cyc++; r.n[0] += (ev & 1) + (ev >> 1 & 1) + (ev >> 2 & 1); for (int i = 1; i < 14; i++) r.n[i] += ev >> (i + 2) & 1;
    if (q1.ce) {
      if (q1.vs && !vp) { r.vs++; if (!q1.il || q1.fi) { if (!have || pa != pb) r.uniq++; have = true; pb.swap(pa); pa.clear(); } }
      else if (q1.de) pa.push_back(q1.c);
      vp = q1.vs;
    }
  }
  q1 = { bool(PC(b_ce)), bool(PC(b_de)), bool(PC(b_vs)), bool(PC(b_il)), bool(PC(b_fi)), PC(b_rgb) };
  H[hn++ % K] = r;
}
static u32 last_held[17]; static u64 t_held = 0, quiet = ~0ull; static int captures = 0;
static void soc_edge() {
  soc = !soc; bool rst = TOP(soc_rst);
  d->sys_clk_n = soc; if (ui) d->sys_clk_p = soc; d->eval();
  if (soc) { clocks++; ref_edge(rst); if (memcmp(last_held, &TOP(held), sizeof last_held)) { memcpy(last_held, &TOP(held), sizeof last_held); t_held = now; } events(); inputs(); d->eval(); }
}
static void until(u64 t) { while (run && t_soc <= t) { now = t_soc; soc_edge(); t_soc += soc_half; } now = t; if (!run) t_soc = now + soc_half; }
static bool tck_pulse(bool tms, bool tdi) {                                                      // -> what the cable reads at the rising edge
  TAP(b_tms) = tms; TAP(b_tdi) = tdi; until(now + tck_half - tck_half / 50 * (rnd() % 10)); bool o = TOP(bscan_sr_q)[0] & 1;
  int bank = TOP(jtag_ctrl_q) >> 4 & 7; if (TOP(bscan_cap) && TOP(bscan_sel) && !TOP(snap_busy) && (bank == 0 || (bank >= 4 && bank < 7))) { captures++; if (now - t_held < quiet) quiet = now - t_held; }      // how long the sample has stood still
  TAP(b_tck) = 1; d->eval(); until(now + tck_half); TAP(b_tck) = 0; d->eval(); return o;
}
static std::string mpsse(const std::vector<uint8_t>& b) {                                        // the commands of the FTDI chip that tools/ku5_jtag_probe.py uses
  std::string o; char t[4]; static bool tms = false;
  auto put = [&](int v) { snprintf(t, 4, "%02x", v & 255); o += t; };
  for (size_t i = 0; i < b.size();) {
    int c = b[i++];
    if (c == 0x87) continue;
    if (c == 0x39) { int n = (b[i] | b[i + 1] << 8) + 1; i += 2; while (n--) { int v = b[i++], g = 0; for (int k = 0; k < 8; k++) g |= tck_pulse(tms, v >> k & 1) << k; put(g); } }
    else if (c == 0x3B || c == 0x4B || c == 0x6B) {
      int n = b[i++] + 1, v = b[i++], g = 0;
      for (int k = 0; k < n; k++) { bool x; if (c == 0x3B) x = tck_pulse(tms, v >> k & 1); else { tms = v >> k & 1; x = tck_pulse(tms, v >> 7); } g = g >> 1 | x << 7; }
      if (c != 0x4B) put(g);
    } else { printf("? a command of the cable that the bench does not know: %02x\n", c); exit(3); }
  }
  return o;
}

int main(int argc, char** argv) {
  VerilatedContext* cx_ = new VerilatedContext; cx_->commandArgs(argc, argv); d = new Vku5p_pc_top(cx_); setvbuf(stdout, 0, _IOLBF, 1 << 16);
  d->sys_rst_n = 1; d->key = 3; d->sd_cd_n = 1; inputs(); d->eval(); u64 t0 = 0; while (TOP(soc_rst) && t0++ < 20000) until(now + 6000);
  if (TOP(soc_rst)) { printf("? the PC of the bench does not leave its reset\n"); return 3; }
  ui = false; printf("ready %llu\n", (unsigned long long)clocks);
  static char l[1 << 16];
  while (fgets(l, sizeof l, stdin)) {
    char c = l[0]; const char* a = l + 1; long long v[20] = {0}; int n = 0;
    if (c != 'J') { const char* p = a; char* e; while (n < 20) { long long x = strtoll(p, &e, 0); if (e == p) break; v[n++] = x; p = e; } }
    if (c == 'J') { std::vector<uint8_t> b; int x; for (const char* p = a; sscanf(p, " %2x", &x) == 1; ) { while (*p == ' ') p++; p += 2; b.push_back(x); } printf("%s\n", mpsse(b).c_str()); }
    else if (c == 'R') { until(now + u64(v[0]) * 2 * soc_half); printf("%llu\n", (unsigned long long)clocks); }                              // so many clocks of the PC
    else if (c == 'C') { tck_half = v[0]; printf("ok\n"); }
    else if (c == 'E') { for (int i = 0; i < 16; i++) chance[i] = u32(v[i]); if (n > 16) S = v[16] * 0x9E3779B97F4A7C15ull | 1; events(); d->eval(); printf("ok\n"); }
    else if (c == 'X') { run = v[0]; printf("ok\n"); }                                              // the clock of the PC stands still / runs
    else if (c == 'P') { Pic p; p.w = v[0]; p.h = v[1]; p.ht = v[2]; p.vt = v[3]; p.back = v[4]; p.seed = u32(v[5]); p.rep = v[6]; p.ilace = v[7]; p.ce = v[8]; p.x = v[9]; p.y = v[10]; p.bw = v[11]; p.bh = v[12]; p.col = u32(v[13]); p.kind = v[14]; Q.push_back(p); }
    else if (c == 'A') { au.w = v[0]; au.h = v[1]; au.ht = v[2]; au.vt = v[3]; au.bw = au.bh = 4; au.x = 8; au.col = 0xFFFFFF; au_every = int(v[4]); au_n = 0; printf("ok\n"); }          // pictures without end, a block that goes down every so many
    else if (c == 'W') {                                                                         // until all pictures are drawn; -> counters of the circuit and of the reference, how many dots were not black
      while (!Q.empty() || on) until(now + 200 * soc_half); until(now + 40 * soc_half);
      printf("%u %u %u %u\n", TOP(vid_vs_total_q), TOP(vid_uniq_total_q), r.vs, r.uniq);
    } else if (c == 'H') {                                                                       // the state after v[0] clocks (the last time that there was one): events, others, pictures 8 clocks before and then
      u64 i = hn; const Ref* f = nullptr; for (int k = 0; k < K - 8 && i > 8; k++) if (H[--i % K].cyc == u32(v[0])) { f = &H[i % K]; break; }
      if (!f) { printf("none\n"); continue; }
      const Ref& g = H[(i - 8) % K]; bool same = g.cyc + 8 == f->cyc; for (int k = 0; k < 14; k++) printf("%u ", f->n[k]); printf("%u %u %u %u %llu\n", same ? g.vs : 0, f->vs, same ? g.uniq : 0, f->uniq, (unsigned long long)(hn - i));
    } else if (c == 'V') { printf("%llu %d %llu\n", (unsigned long long)quiet, captures, (unsigned long long)tck_half); quiet = ~0ull; captures = 0; }
    else break;
  }
  d->final(); return 0;
}
