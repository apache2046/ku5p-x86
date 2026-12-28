// ============================================================================
// tb_voodoo_bench.cpp — how fast is the Voodoo, and what does it wait for? The card with its three clocks (bus 164.4 MHz, chip 125 MHz, memory controller
// 250 MHz) and a model of the DDR4: a read command every 2 clocks of ui_clk, a write every 3, data after 30 .. 36 clocks in order, refresh.
//   tb_voodoo_bench quad <w> <h> <n> [flags]     n cells of w x h dots, 2 triangles each; flags: t textured, m mip-mapped, z depth, b a second pass that multiplies (light map), s small state change per cell
//   tb_voodoo_bench fill                         one fast fill of 640 x 480, colour and depth
//   tb_voodoo_bench order                        a triangle and something directly behind it that must not overtake it
//   tb_voodoo_bench mesh [n]                      n nets of triangles that cover a rectangle, drawn with addition: every pixel in it exactly once, none outside
//   tb_voodoo_bench evict [n]                     n runs of small triangles in turns at places that push each other out of the read caches, blended and with depth: drawn without a pause the picture has to be
//                                                the one of the same triangles drawn one by one
//   tb_voodoo_bench clear [n]                     n fast fills (edges anywhere, nothing in them, from below, colour, depth or both, either buffer), each with a triangle directly behind it: all of the memory and the
//                                                count of pixels, as the specification of the SST-1 has it (5.21, 5.23: left and low belong to it, right and high do not)
//   tb_voodoo_bench random <seed> <n>             n random operations: states, triangles of all kinds, fills, writes of the frame buffer and of textures; only checksums (two versions must agree)
//   tb_voodoo_bench trace <file.vdt> <textures> <out | -> [think] [frames]   a recorded command stream of a game (.build/lab/voodoo/trace): each frame <out>_<n>.ppm and .raw, checksums;
//                                                think 0: the chip alone, idle between the frames; think > 0: the CPU needs that many clocks of the bus between two writes, the frames follow each other as in the game
// VDHASH=1 (environment): also a checksum of what is on the pins of the card and of what its engine does in every single clock: equal = the same, clock by clock (from the first idle clock on).
// VDMHZ=<n>: clock of the chip (125 if not given).
// VDCHECKS=1: also how many reads of pixels were compared with a copy of the frame buffer (sim/voodoo_bench.sv).
// VDRAND=<n>: registers and memories without a reset start with random contents (built with --x-initial unique).
// Printed: clocks of the chip by what its engine did. The checksum of the frame buffer has to stay the same when only the speed changes.
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <vector>
#include "Vvoodoo_bench.h"
#include "verilated.h"
#include "vdt.h"
static const uint64_t HG = 500000 / (getenv("VDMHZ") ? atoi(getenv("VDMHZ")) : 125); static const double MS = HG * 2e-9;       // half a clock of the chip in ps, a clock in ms
typedef Vvoodoo_bench D; static D* d; static const uint32_t BASE = 0x08400000, SIZE = 12u << 20, FB = 0, TX = 4u << 20;
static std::vector<uint8_t> mem(SIZE); static uint64_t t = 0, n_ui = 0, n_g = 0, n_c = 0, rs = 88172645463325252ull;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static uint32_t jit() { static uint32_t x = 2463534242u; x ^= x << 13; x ^= x >> 17; x ^= x << 5; return x >> 8; }                 // (the memory has its own: the operations must not depend on the timing)
struct W { uint32_t a, v; uint8_t be; }; static std::deque<W> q;
static void wr(uint32_t a, uint32_t v, uint8_t be = 15) { q.push_back({a, v, be}); }
static uint64_t hv = 0xcbf29ce484222325ull; static const bool hon = getenv("VDHASH") != nullptr;
static inline void mix(uint64_t v) { hv = (hv ^ v) * 0x100000001b3ull; hv ^= hv >> 29; }
// ---- what the engine does ----
static const char* SN[] = {"idle", "lfb_write", "lfb_read_req", "lfb_read_wait", "lfb_read_rsp", "lfb_pipe", "fill", "tri_setup", "test", "prefetch", "evaluate", "pipe_wait", "write_color", "write_aux", "finish", "stream", "drain", "write_drain"};
struct Stat { uint64_t st[32] = {}, held = 0, pix = 0, out = 0, tri = 0, retire = 0, pass = 0, full = 0, s_tex = 0, s_col = 0, s_aux = 0, s_pipe = 0, w_tex = 0, w_col = 0, w_aux = 0, idle_cmd = 0, idle_empty = 0, idle_tex = 0, idle_swap = 0, clocks = 0, rd = 0, wrn = 0; } S;
static FILE* texlog = nullptr;                                                     // VDTEX=<file>: every texture sample, 8 words of 16 bits: base (2), x0, x1, y0, y1, width, format
static void probe() {
  if (hon) mix((uint64_t)d->p_state | (uint64_t)d->p_issue << 5 | (uint64_t)d->p_disp << 6 | (uint64_t)d->p_retire << 7 | (uint64_t)d->p_pass << 8 | (uint64_t)d->p_tex_r << 9 | (uint64_t)d->p_col_r << 10 | (uint64_t)d->p_aux_r << 11 | (uint64_t)d->p_busy << 12 | (uint64_t)d->p_tcmd << 13 | (uint64_t)d->p_trow << 14 | (uint64_t)d->p_cmd << 15 | (uint64_t)d->p_pend << 16 | (uint64_t)d->p_join << 24);
  if (texlog && d->p_tx) { uint16_t w[8] = {(uint16_t)d->p_tx_base, (uint16_t)(d->p_tx_base >> 16), d->p_tx_x0, d->p_tx_x1, d->p_tx_y0, d->p_tx_y1, d->p_tx_w, d->p_tx_f}; fwrite(w, 2, 8, texlog); }
  S.clocks++; int s = d->p_state; S.st[s]++; S.tri += d->p_tri; S.retire += d->p_retire; S.pass += d->p_pass;
  if (s == 0) { if (d->p_swap) S.idle_swap++; else if (d->p_cmd) S.idle_cmd++; else if (d->p_tcmd) S.idle_tex++; else if (d->p_fifo_e) S.idle_empty++; }
  if (s == 15) {
    if (d->p_norow) S.out++; else if (d->p_step) S.pix++;
    else if (d->p_issue_v && !d->p_disp && d->p_held) S.held++;
    else if (d->p_issue_v && !d->p_disp && (d->p_tex_v || d->p_col_n || d->p_aux_n)) { if (d->p_tex_v && !d->p_tex_r) S.s_tex++; else if (d->p_col_n && !d->p_col_r) S.s_col++; else if (d->p_aux_n && !d->p_aux_r) S.s_aux++; else S.s_pipe++; }
    else S.full++;
  }
  if ((s == 16 || (s == 15 && !d->p_step)) && d->p_join) { if (d->p_tex_wait) S.w_tex++; else if (d->p_col_wait) S.w_col++; else if (d->p_aux_wait) S.w_aux++; }
}
static void report(const char* n) {
  uint64_t c = S.clocks ? S.clocks : 1; printf("%s: %llu clocks = %.3f ms, %llu triangles, %llu pixels (%llu passed), %.3f pixels a clock, %.1f clocks a triangle beyond its pixels\n", n, (unsigned long long)c, c * MS, (unsigned long long)S.tri, (unsigned long long)S.pix, (unsigned long long)S.pass, (double)S.pix / c, S.tri ? (double)(c - S.pix) / S.tri : 0.0);
  auto P = [&](const char* k, uint64_t v) { if (v * 1000 > c) printf("   %-34s %9llu  %5.1f %%\n", k, (unsigned long long)v, 100.0 * v / c); };
  P("pixel issued", S.pix); P("no pixel: outside, or no row yet", S.out); P("stream: texture unit not ready", S.s_tex); P("stream: colour cache not ready", S.s_col); P("stream: depth cache not ready", S.s_aux); P("stream: pixel pipeline not ready", S.s_pipe); P("stream: 64 pixels under way", S.full); P("stream: place of a triangle before", S.held);
  for (int i = 1; i < 18; i++) if (i != 15) P(SN[i], S.st[i]); P("idle, a triangle waits", S.idle_cmd); P("idle, texture writes", S.idle_tex); P("idle, a swap waits", S.idle_swap); P("idle, nothing to do", S.idle_empty); P("idle, registers", S.st[0] - S.idle_cmd - S.idle_tex - S.idle_swap - S.idle_empty);
  P("(oldest pixel waits for its texture)", S.w_tex); P("(.. for the colour behind it)", S.w_col); P("(.. for the depth behind it)", S.w_aux); printf("   lines read %llu, written %llu\n", (unsigned long long)S.rd, (unsigned long long)S.wrn);
}
// ---- memory ----
struct R { uint8_t b[32]; uint64_t at; }; static std::deque<R> rq; static int busy = 0;
static void ui_edge() {
  bool take = d->g_valid && d->g_ready; uint32_t a = (uint32_t)d->g_addr * 32 - BASE; bool w = d->g_wr; uint8_t b[32]; uint32_t be = d->g_be; memcpy(b, &d->g_data[0], 32); if (take && a >= SIZE) { printf("address outside of the card: %x\n", a); exit(1); }
  if (hon) { mix((uint64_t)d->g_valid | (uint64_t)d->g_ready << 1); if (d->g_valid) { mix((uint64_t)a << 8 | w); if (w) { mix(be); for (int i = 0; i < 32; i++) if (be >> i & 1) mix((uint64_t)i << 8 | b[i]); } } }
  d->ui_clk = 1; d->eval(); n_ui++;
  if (take) { if (w) { for (int i = 0; i < 32; i++) if (be >> i & 1) mem[a + i] = b[i]; busy = 2; S.wrn++; } else { R r; memcpy(r.b, &mem[a], 32); r.at = n_ui + 29 + jit() % 7; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); busy = 1; S.rd++; } }
  else if (busy) busy--;
  uint64_t ref = n_ui % 1950; if (ref < 90) { for (auto& r : rq) if (ref == 0) r.at += 90; }                 // refresh: nothing for 0.36 us every 7.8 us
  d->eval(); d->g_ready = d->g_valid && !busy && ref >= 90; d->gd_valid = 0; if (!rq.empty() && n_ui >= rq.front().at) { d->gd_valid = 1; memcpy(&d->gd_data[0], rq.front().b, 32); rq.pop_front(); } d->eval();
}
// (drain: the last write may stand in front of the memory for a whole refresh, longer than forty clocks: g_valid)
// ---- bus: writes of the queue one after the other; a read when asked ----
static bool can_post = false; static bool rd_on = false, rd_done = false; static uint32_t rd_a, rd_v; static uint64_t n_bus = 0; static int gap = 0, think = 0;
static bool pv = false; static int pgap = 0;                                                                  // (the CPU's store queue: a write a clock while there is room)
static void clk_edge() {
  if (hon) { mix((uint64_t)d->done | (uint64_t)d->post_rdy << 1 | (uint64_t)d->video_active << 2 | (uint64_t)d->ce << 3); if (d->done && d->req && !d->we) mix(d->rdata); static int lines = 0; static bool was = false; if (d->ce) { if (d->hs && !was) lines++; was = d->hs; }   // (the first line of all has not been read from memory)
    if (d->ce) mix((uint64_t)(lines > 1 && !d->blank ? d->rgb : 0) | (uint64_t)d->hs << 24 | (uint64_t)d->vs << 25 | (uint64_t)d->blank << 26); }
  if (can_post) { bool rdy = d->post_rdy; d->clk = 1; d->eval(); n_c++; d->post_v = 0; bool dn = d->done && d->req; if (dn) { d->req = 0; rd_done = true; rd_v = d->rdata; }
    if (pgap) pgap--; else if (!q.empty()) { if (rdy) { d->post_v = 1; d->post_addr = (q.front().a & 0xFFFFFC) >> 2; d->post_wdata = q.front().v; d->post_be = q.front().be; q.pop_front(); n_bus++; pgap = think; } }
    else if (rd_on && !rd_done && !d->req) { d->req = 1; d->we = 0; d->be = 15; d->mem_addr = 0xE4000000u + rd_a; }
    d->eval(); return; }
  bool dn = d->done && d->req; uint32_t v = d->rdata; d->clk = 1; d->eval(); n_c++;
  if (dn) { d->req = 0; if (d->we) { q.pop_front(); n_bus++; } else { rd_done = true; rd_v = v; } gap = 1 + think; }
  else if (!d->req) { if (gap) gap--; else if (rd_on && !rd_done && q.empty()) { d->req = 1; d->we = 0; d->be = 15; d->mem_addr = 0xE4000000u + rd_a; } else if (!q.empty()) { d->req = 1; d->we = 1; d->mem_addr = 0xE4000000u + (q.front().a & 0xFFFFFC); d->wdata = q.front().v; d->be = q.front().be; } }
  d->eval();
}
static uint64_t nc = 3042, ng = HG, nu = 2000;                                                             // (picoseconds; half periods)
static void step() {
  uint64_t m = nc < ng ? nc : ng; if (nu < m) m = nu; t = m;
  if (nu == m) { nu += 2000; if (!d->ui_clk) ui_edge(); else { d->ui_clk = 0; d->eval(); } }
  if (nc == m) { nc += 3042; if (!d->clk) clk_edge(); else { d->clk = 0; d->eval(); } }
  if (ng == m) { ng += HG; if (!d->gclk) { probe(); d->gclk = 1; d->eval(); n_g++; } else { d->gclk = 0; d->eval(); } }
}
static void run_c(int n) { uint64_t e = n_c + n; while (n_c < e) step(); }
static void drain(uint64_t most = 20000000) { uint64_t e = n_g + most, quiet = 0, g = n_g; while (n_g < e && quiet < 40) { step(); if (n_g != g) { g = n_g; quiet = (q.empty() && !d->req && d->p_fifo_e && !d->p_busy && !d->g_valid) ? quiet + 1 : 0; } } if (n_g >= e) { printf("NOT READY after %llu clocks, state %d\n", (unsigned long long)most, d->p_state); exit(1); } }
static uint32_t rd(uint32_t a) { rd_a = a; rd_done = false; rd_on = true; while (!rd_done) step(); rd_on = false; return rd_v; }
static uint32_t crc(uint32_t a, uint32_t n) { uint32_t c = 0x811C9DC5; for (uint32_t i = 0; i < n; i++) c = (c ^ mem[a + i]) * 16777619u; return c; }
static void ppm(const std::string& f, uint32_t base, int w, int h, int stride) { FILE* o = fopen(f.c_str(), "wb"); fprintf(o, "P6\n%d %d\n255\n", w, h); for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) { uint16_t p; memcpy(&p, &mem[base + y * stride + x * 2], 2); fputc((p >> 11) * 255 / 31, o); fputc((p >> 5 & 63) * 255 / 63, o); fputc((p & 31) * 255 / 31, o); } fclose(o); }
static void cfg(int a, int v) { while (d->clk) step(); d->cfg_a = a; d->cfg_wdata = v; d->cfg_wr = 1; run_c(1); while (d->clk) step(); d->cfg_wr = 0; run_c(1); }
static void begin() {
  d = new D; for (auto& b : mem) b = 0; d->clk = d->gclk = d->ui_clk = 0; d->cfg_wr = 0; d->cfg_a = d->cfg_wdata = 0; d->req = d->we = 0; d->be = 0; d->mem_addr = d->wdata = 0; d->post_v = 0; d->post_addr = d->post_wdata = 0; d->post_be = 0; d->g_ready = d->gd_valid = 0; memset(&d->gd_data[0], 0, 32);
  d->rst = 1; d->ui_rst = 1; d->eval(); run_c(60); d->ui_rst = 0; run_c(40); d->rst = 0; run_c(400); cfg(0x13, 0xE4); cfg(0x04, 2); cfg(0x40, 1); run_c(100); can_post = d->post_rdy && !getenv("VDNOPOST");
  wr(0x20c, (480u << 16) | 639); wr(0x214, 0x0a0); wr(0x218, 150u << 11); wr(0x118, 640); wr(0x11c, 480); drain(); hv = 0xcbf29ce484222325ull;
}
// ---- scenes ----
static void par(float ax, float ay, float bx, float by, float cx, float cy, int32_t s0, int32_t t0, int32_t dsdx, int32_t dtdy) {
  auto V = [](float v) { return (uint32_t)(int32_t)(v * 16) & 0xFFFF; }; wr(0x08, V(ax)); wr(0x0c, V(ay)); wr(0x10, V(bx)); wr(0x14, V(by)); wr(0x18, V(cx)); wr(0x1c, V(cy));
  wr(0x20, 200 << 12); wr(0x24, 180 << 12); wr(0x28, 160 << 12); wr(0x2c, 0x4000 << 12); wr(0x30, 255 << 12); wr(0x34, s0); wr(0x38, t0); wr(0x3c, 1u << 30); wr(0x40, 1 << 8); wr(0x44, 1 << 8); wr(0x48, 0); wr(0x4c, 16 << 4); wr(0x50, 0); wr(0x54, dsdx); wr(0x58, 0); wr(0x5c, 0);
  wr(0x60, 0); wr(0x64, 1 << 8); wr(0x68, 1 << 8); wr(0x6c, 0); wr(0x70, 0); wr(0x74, 0); wr(0x78, dtdy); wr(0x7c, 0); wr(0x80, ((bx - ax) * (cy - ay) - (cx - ax) * (by - ay)) < 0 ? 0x80000000u : 0);
}
static void scene(int w, int h, int n, const std::string& F) {
  bool T = F.find('t') != F.npos, M = F.find('m') != F.npos, Z = F.find('z') != F.npos, B = F.find('b') != F.npos; for (uint32_t i = TX; i < SIZE; i++) mem[i] = rnd();
  if (Z) { wr(0x110, 0x600 | 0x4000); wr(0x130, 0xFFFF); wr(0x148, 0); wr(0x124, 0); } drain(); S = Stat(); int cols = 640 / w, rows = 480 / h;
  uint32_t tm = 0x1 | 6 | (10 << 8) | (1 << 12) | (1 << 18) | (1 << 21) | (1 << 27), z = Z ? 0x10 | (3 << 5) | 0x400 : 0;
  for (int pass = 0; pass < 1; pass++) for (int i = 0; i < n; i++) {
    float x = (i % cols) * w, y = (i / cols % rows) * h;
    for (int p = 0; p < (B ? 2 : 1); p++) {
      if (i == 0 || B) { wr(0x104, T ? 0x08000005 : 0); wr(0x10c, p ? 0x00000010 | (2 << 8) | (0 << 12) : 0); wr(0x110, 0x4000 | 0x200 | (p ? (Z ? 0x10 | (2 << 5) : 0) : z)); if (T) { wr(0x300, tm); wr(0x304, M ? 32 << 6 : 0); wr(0x30c, p ? 0x8000 : 0); } }
      int32_t st = M ? 3 << 17 : p ? 1 << 14 : 1 << 18; par(x, y, x + w, y, x + w, y + h, (i * 37 % 200) << 18, (i * 11 % 200) << 18, st, st); par(x, y, x + w, y + h, x, y + h, (i * 37 % 200) << 18, (i * 11 % 200) << 18, st, st);
    }
  }
}
static int32_t rr(int32_t a, int32_t b) { return a + (int32_t)(rnd() % (uint32_t)(b - a + 1)); }
static bool step_by_step = false; static int stop_at = -1; static const char* argdump = "";               // to find the first difference: random <seed> <n> step [<operation> <file for the memory>]
static void random_ops(uint64_t seed, int n) {
  rs = seed * 0x9E3779B97F4A7C15ull + 1; for (int i = 0; i < 20; i++) rnd(); for (auto& b : mem) b = (uint8_t)rnd(); wr(0x140, rnd()); wr(0x12c, rnd()); wr(0x130, rnd()); wr(0x134, rnd()); wr(0x144, rnd()); wr(0x148, rnd()); for (int i = 0; i < 32; i++) wr(0x160 + 4 * i, rnd()); for (int i = 0; i < 24; i++) wr(0x324 + 4 * i, rnd() & (i % 12 >= 4 ? 0x7FFFFFF : ~0u));
  static const int fm[] = {0, 1, 2, 3, 4, 5, 8, 9, 10, 11, 12, 13, 14}; uint32_t last_sign = 0, tl = 0; bool clip = false; uint32_t cl = 0, cr = 640, ct = 0, cb = 480;
  auto state = [&]() {
    uint32_t z = rnd(), m = z & 0x1FFFF7; if (rnd() % 4) m |= 0x200; if (rnd() % 3) m &= ~2u; if (rnd() % 3) m &= ~4u; if (rnd() % 2) m &= ~0x2000u; m = (m & ~0xC000u) | (rnd() % 2 ? 0x4000 : 0); clip = m & 1; wr(0x110, m);
    cl = rnd() % 600; cr = cl + 1 + rnd() % (640 - cl); ct = rnd() % 440; cb = ct + 1 + rnd() % (480 - ct); wr(0x118, cl << 16 | cr); wr(0x11c, ct << 16 | cb);
    uint32_t a = rnd(); if (rnd() % 2) a &= ~1u; if (rnd() % 2) a &= ~0x10u; wr(0x10c, a); wr(0x108, rnd() % 3 ? 0 : rnd() & 0x3F); wr(0x104, rnd() % 4 ? 0x08000000 | (rnd() & 0x7FFFFFF) : rnd() & 0x7FFFFFF);
    wr(0x300, (rnd() & 0x3FFFF0DF) | (uint32_t)fm[rnd() % 13] << 8); uint32_t lo = rnd() % 33, hi = lo + rnd() % (33 - lo); tl = lo; wr(0x304, lo | hi << 6 | (rnd() % 64) << 12 | (rnd() % 4 ? 0 : (rnd() & 7) << 20)); wr(0x308, rnd() & 0x3FFFF); wr(0x30c, rnd() & 0x3FFFF);
  };
  // a large texture in large steps, nothing but the texture is drawn: its lines push each other out of the cache; texels are changed between two triangles
  auto storm = [&]() {
    uint32_t L = rnd() % 3 ? 0 : rnd() % 4, dim = 256 >> L; wr(0x110, 0x200 | (rnd() % 2 ? 0x4000 : 0)); wr(0x10c, 0); wr(0x108, 0); wr(0x104, 0x08000001);
    wr(0x300, (rnd() % 3 ? 10u : 0u) << 8 | (rnd() & 6) | 1u << 12 | 1u << 18 | 1u << 21 | 1u << 27); bool mip = rnd() % 2; int X1 = 8 + rnd() % 580, Y1 = 8 + rnd() % 430; if (mip && rnd() % 4) wr(0x10c, 0x4110 | (rnd() % 2 ? 0x400 : 0)); wr(0x304, L * 4 | (mip ? 32 : L * 4) << 6); wr(0x30c, rnd() & 0x3FFF);            // (mip: the gradients choose the size)
    for (int t = 0, m = mip ? 4 + rnd() % 12 : 2 + rnd() % 5; t < m; t++) {
      if (t == 0 || mip || rnd() % 2) { int g = 1 << rnd() % 6; wr(0x34, rnd() & 0x3FFFFFF); wr(0x38, rnd() & 0x3FFFFFF); for (int a : {0x54, 0x58, 0x74, 0x78}) wr(a, rr(-g, g) * 262144 + rr(-100000, 100000)); }
      if (mip) { int X = X1 + rr(-4, 4), Y = Y1 + rr(-4, 4);                                        // (over each other and blended: the last pixel of one waits while the next one begins)
        wr(0x08, X * 16); wr(0x0c, Y * 16); wr(0x10, (X + 2 + rnd() % 12) * 16); wr(0x14, (Y + rnd() % 3) * 16); wr(0x18, (X + rnd() % 3) * 16); wr(0x1c, (Y + 2 + rnd() % 20) * 16); }
      else if (t == 0 || rnd() % 2) { int X = rnd() % 400, Y = rnd() % 300; wr(0x08, X * 16); wr(0x0c, Y * 16); wr(0x10, (X + 40 + rnd() % 190) * 16); wr(0x14, (Y + rnd() % 20) * 16); wr(0x18, (X + rnd() % 40) * 16); wr(0x1c, (Y + 30 + rnd() % 140) * 16); }
      wr(0x80, 0);
      if (rnd() % (mip ? 12 : 2) == 0) { uint32_t t0 = rnd() % dim, words = dim / 4; for (int j = 0; j < 96; j++) wr(0x800000 | L << 17 | ((t0 + j / 8) % dim) << 9 | (rnd() % words) << 2, rnd()); wr(0x80, 0); }
    }
  };
  for (int i = 0; i < n; i++) {
    if (i && rnd() % 16 == 0) { storm(); state(); continue; }
    uint32_t k = rnd() % 100; if (i == 0 || k < 30) state();
    if (k < 90) {
      int X0 = clip ? -200 : 0, X1 = clip ? 900 : 639, Y0 = clip ? -200 : 0, Y1 = clip ? 700 : 479, s = rnd() % 5, w = s == 0 ? 600 : s == 1 ? 6 : s == 2 ? 40 : s == 3 ? 150 : 20; int32_t x[3], y[3];
      const int run = rnd() % 2 ? 1 : 2 + rnd() % 20, how = "01124567"[rnd() % 8] - 48, often = rnd() % 2 ? 12 : 3; if (run > 1) w = rnd() % 2 ? 2 + rnd() % 30 : 1 + rnd() % 3; int32_t x0[3], y0[3];                 // several in a row with one state, over each other: a strip, the same one again, one a little beside,
                                                                                                                       // or here and 32 k rows away in turns (they push each other out of the read caches)
      for (int t = 0; t < run; t++) {
      if (t && rnd() % 6 == 0) { static const int one[] = {0x12c, 0x130, 0x134, 0x144, 0x148, 0x108, 0x10c, 0x300, 0x304, 0x308, 0x30c, 0x104, 0x160, 0x334}; int o = one[rnd() % 14]; uint32_t v = rnd(); if (o == 0x300) v = (v & 0x3FFFF0DF) | (uint32_t)fm[rnd() % 13] << 8; if (o == 0x304) { v = tl = 32 << 6 | rnd() % 24; } if (o == 0x30c) v &= 0x3FFFF; if (o == 0x104) v = 0x08000000 | (v & 0x7FFFFFF); wr(o, v); }   // one register of the state between two triangles
      if (t && how == 0) { int j = t % 3; x[j] = x[(j + 1) % 3] + rr(-w * 16, w * 16); y[j] = y[(j + 2) % 3] + rr(-w * 16, w * 16); }
      else if (t && how == 1) { }
      else if (t && how == 4) { int f = (t & 1 ? 1 : -1) * 512 * (1 + rnd() % 3), e = rnd() % 3 ? 0 : rr(-100, 100); for (int j = 0; j < 3; j++) { x[j] += e; y[j] += f; } }
      else if (t && how >= 6) { int e = (rnd() % 4 ? 128 : 16 * rr(0, 20)) * (t & 1 ? 1 : -1), f = rnd() % 3 ? 0 : 16 * rr(-4, 4); for (int j = 0; j < 3; j++) { x[j] += e; y[j] += f; } int h = 16 * (rnd() % 2 ? 1 + rnd() % 3 : 5 + rnd() % 14); y[1] = y[0] + h / 2; y[2] = y[0] + h; }                 // narrow ones, high and low, beside each other in one line of the read cache: a high one pushes its own first line out again
      else if (t && how == 5) { int e = t & 1 ? rr(-3000, 3000) : 0, f = t & 1 ? rr(-3000, 3000) : 0; for (int j = 0; j < 3; j++) { x[j] = x0[j] + e; y[j] = y0[j] + f; } }                                          // the same place again and again, new ones in between
      else if (t && how == 2) { int e = rr(-40, 40), f = rr(-40, 40); for (int j = 0; j < 3; j++) { x[j] += e; y[j] += f; } }
      else {
      x[0] = rr(X0 * 16, X1 * 16); y[0] = rr(Y0 * 16, Y1 * 16); for (int j = 1; j < 3; j++) { x[j] = x[0] + rr(-w * 16, w * 16); y[j] = y[0] + rr(-w * 16, w * 16); }
      if (rnd() % 12 == 0) { x[1] = x[0]; y[1] = y[0]; } if (rnd() % 12 == 0) { x[2] = x[1] + (x[1] - x[0]); y[2] = y[1] + (y[1] - y[0]); } if (rnd() % 8 == 0) y[1] = y[0]; if (rnd() % 8 == 0) x[2] = x[0]; for (int j = 0; j < 3; j++) { x0[j] = x[j]; y0[j] = y[j]; } }
      if (!t && run > 1 && how >= 6) { int h = 16 * (3 + rnd() % 16); y[0] = rr(Y0 * 16, Y1 * 16 - h); x[1] = x[0] + 16 + rnd() % 64; x[2] = x[0] + rnd() % 16; y[1] = y[0] + h / 2; y[2] = y[0] + h; }
      for (int j = 0; j < 3; j++) { x[j] = x[j] < X0 * 16 ? X0 * 16 : x[j] > X1 * 16 ? X1 * 16 : x[j]; y[j] = y[j] < Y0 * 16 ? Y0 * 16 : y[j] > Y1 * 16 ? Y1 * 16 : y[j]; wr(0x08 + 8 * j, x[j] & 0xFFFF); wr(0x0c + 8 * j, y[j] & 0xFFFF); }
      for (int j = 0; j < 24; j++) if (i == 0 || (t == 0 ? rnd() % 3 : rnd() % often == 0)) { int g = j >= 8; uint32_t v; switch (j % 8) { case 0: case 1: case 2: case 4: v = g ? rr(-3000, 3000) : rnd() & 0xFFFFF; break; case 3: v = g ? rr(-60000, 60000) : rnd() & 0xFFFFFFF; break; case 7: v = g ? rr(-400000, 400000) : 0x1000000 + rnd() % 0x3F000000; break; default: v = g ? rr(-600000, 600000) : rr(-60000000, 60000000); } wr(0x20 + 4 * j, v); }
      int64_t ar = (int64_t)(x[1] - x[0]) * (y[2] - y[0]) - (int64_t)(x[2] - x[0]) * (y[1] - y[0]); uint32_t sg = ar < 0 ? 0x80000000u : 0; if (rnd() % 16 == 0) sg ^= 0x80000000u; wr(0x80, sg); last_sign = sg; }
    } else if (k < 92) { if (rnd() % 2) { wr(0x118, 0u << 16 | 640); wr(0x11c, 480); } wr(0x124, 0); if (rnd() % 4) { wr(0x118, cl << 16 | cr); wr(0x11c, ct << 16 | cb); wr(0x80, last_sign); } }           // (the last triangle again on what was filled)
    else if (k < 95) { static const int lf[] = {0, 1, 2, 4, 5, 12, 13, 14, 15}; uint32_t lm = lf[rnd() % 9] | (rnd() & 0x3FF0 & ~0x20u); if (rnd() % 3 == 0) wr(0x114, lm); for (int j = 0; j < 12; j++) wr(0x400000 | (rnd() % 480) << 11 | (rnd() % 320) << 2, rnd(), rnd() % 4 ? 15 : rnd() % 2 ? 3 : 12); }
    else if (k < 98 && rnd() % 2) { uint32_t L = std::min((tl & 63u) >> 2, 7u), dim = 256 >> L, t0 = rnd() % dim; for (int j = 0; j < 64; j++) wr(0x800000 | L << 17 | ((t0 + j / 4) % dim) << 9 | (rnd() % std::max(1u, dim / 4)) << 2, rnd()); wr(0x80, last_sign); }                          // into the texture that has just been used, and the last triangle again
    else if (k < 98) { uint32_t b = rnd() % 2 ? rnd() & 0x1FF000 : rnd() & 0x1FFFFC; for (int j = 0; j < 40; j++) wr(0x800000 | b | (uint32_t)j << 2, rnd()); }
    else if (k < 99) wr(0x128, 0); else wr(0x120, 0);
    if (step_by_step) { std::string o; for (auto& w : q) { char b[40]; snprintf(b, 40, " %x=%x", w.a, w.v); o += b; } drain(); printf("op %d kind %u %08x %08x %08x %08x", i, k, crc(0, 0x96000), crc(0x96000, 0x96000), crc(0x12C000, 0x96000), crc(0x1C2000, SIZE - 0x1C2000)); printf("%s\n", o.c_str()); if (i == stop_at) { FILE* o = fopen(argdump, "wb"); fwrite(&mem[0], 1, SIZE, o); fclose(o); exit(0); } }
    if (q.size() > 3000) while (q.size() > 200) step();
    if (rnd() % 60 == 0) { drain(); wr(0x114, rnd() & 0x1C0F0); drain(); for (int j = 0; j < 4; j++) printf("%08x ", rd(0x400000 | (rnd() % 480) << 11 | (rnd() % 320) << 2)); }
  }
  drain(); printf("\ncounters"); for (int a = 0x14c; a <= 0x15c; a += 4) printf(" %08x", rd(a)); printf("\nall memory %08x, %llu triangles, %llu pixels\n", crc(0, SIZE), (unsigned long long)S.tri, (unsigned long long)S.pix);
}
static void trace(const char* file, const char* tex, const std::string& out, int cpu, int most) {
  vdt_t v; if (!vdt_open(&v, file)) { printf("cannot read %s\n", file); exit(1); } uint32_t i = 0;
  for (; i < v.init; i++) {                                                                                       // start-up, as Glide does it: idle before the init registers
    uint32_t a = vdt_addr(&v, i), x = vdt_data(&v, i); if (vdt_kind(&v, i) == VDT_CFG) { drain(); for (int b = 0; b < 4; b++) if (vdt_be(&v, i) >> b & 1 && a >= 0x40) cfg(a + b, x >> (8 * b) & 255); continue; }
    if (vdt_kind(&v, i) != VDT_MEM) continue; if (a >= 0x200 && a < 0x230) drain(); wr(a, x, vdt_be(&v, i)); if (a >= 0x200 && a < 0x230) drain();
  }
  FILE* h = fopen(tex, "rb"); bool have = h && fread(&mem[TX], 1, 4 << 20, h) == 4 << 20; if (h) fclose(h);
  for (; i < v.init + v.state; i++) if (vdt_kind(&v, i) == VDT_MEM && !(have && vdt_addr(&v, i) >= 0x800000)) { wr(vdt_addr(&v, i), vdt_data(&v, i), vdt_be(&v, i)); if (q.size() > 4000) while (q.size() > 100) step(); }
  drain(); printf("textures %s: %08x\n", have ? "loaded" : "written", crc(TX, 4 << 20)); S = Stat(); think = cpu; if (getenv("VDTEX")) texlog = fopen(getenv("VDTEX"), "wb"); uint64_t t0 = n_g, first = n_g; uint32_t n = 0;
  auto shot = [&](uint32_t k) { uint32_t b = k & 1 ? 0 : 0x96000; printf("frame %u: colour %08x, depth %08x, ", k, crc(b, 0x96000), crc(0x12C000, 0x96000)); if (out != "-") { std::string o = out + "_" + std::to_string(k); ppm(o + ".ppm", b, 640, 480, 1280); FILE* w = fopen((o + ".raw").c_str(), "wb"); fwrite(&mem[b], 1, 0x96000, w); fwrite(&mem[0x12C000], 1, 0x96000, w); fclose(w); } };
  for (; i < v.n && (int)n < most; i++) {
    if (vdt_kind(&v, i) != VDT_MEM) continue; bool sw = vdt_is_swap(&v, i);
    if (sw && !cpu) { drain(); shot(n); char m[40]; snprintf(m, 40, "%s %u", v.w ? (const char*)(v.w + VDT_H_NAME) : "", n); report(m); S = Stat(); wr(vdt_addr(&v, i), vdt_data(&v, i), vdt_be(&v, i)); drain(); n++; continue; }
    wr(vdt_addr(&v, i), vdt_data(&v, i), vdt_be(&v, i)); while (q.size() > 60) step(); if (sw) { printf("   the CPU is done with frame %u after %.2f ms\n", n, (n_g - t0) * MS); t0 = n_g; n++; }
  }
  if (texlog) { fclose(texlog); texlog = nullptr; }
  if (cpu) { uint32_t w = v.n - v.init - v.state; double alone = w * (double)(cpu + 12) * 3.042e-6 * most / v.nframes / n; drain(); printf("%u frames, %.2f ms a frame (the CPU alone: about %.2f ms)\n", n, (n_g - first) * MS / n, alone); report("all frames"); }
}
// a triangle and, directly behind it, something else that must not overtake it: a write of the frame buffer by the host, a texel, a palette entry, a register
static int order() {
  int bad = 0; auto px = [&](int x, int y) { uint16_t p; memcpy(&p, &mem[0x96000 + y * 1280 + x * 2], 2); return p; };
  for (int k = 0; k < 40; k++) {
    int kind = k % 5, y = 8 + k * 11, gap = k / 5 % 4; const char* N[] = {"write of the frame buffer", "texel", "palette entry", "colour register", "fast fill below"}; const uint32_t tb = (uint32_t)(k + 1) * 0x10000; for (int i = 0; i < 65536; i += 2) { uint16_t t = kind == 2 ? 0x0505 : 0x07E0; memcpy(&mem[TX + tb + i], &t, 2); }
    wr(0x11c, 480); wr(0x110, 0x4200); wr(0x10c, 0); wr(0x300, (kind == 2 ? 5u : 10u) << 8 | 1 << 12 | 1 << 18 | 1 << 21 | 1 << 27); wr(0x304, 0); wr(0x30c, tb >> 3); wr(0x104, kind >= 3 ? 2 : 0x08000005); wr(0x148, 0x00FF00); wr(0x114, 0x10);
    if (kind == 2) for (int i = 0; i < 256; i++) wr(0x334 + 4 * (i & 1), 0x80000000u | (uint32_t)(i >> 1) << 24 | 0x00FF00);
    drain(); par(100, y, 180, y, 100, y + 8, 0, 0, 0, 0);
    for (int g = 0; g < gap; g++) wr(0x134, g);
    switch (kind) { case 0: wr(0x400000 | (uint32_t)y << 11 | 300 << 1, 0xF800F800); break; case 1: wr(0x800000, 0xF800F800); break; case 2: wr(0x334 + 4 * (5 & 1), 0x80000000u | (uint32_t)(5 >> 1) << 24 | 0xFF0000); break; case 3: wr(0x148, 0xFF0000); break; default: wr(0x11c, (uint32_t)(y + 9) << 16 | (y + 10)); wr(0x148, 0xFF0000); wr(0x124, 0); }
    drain(); int n = 0, wrong = 0; for (int j = 0; j < 8; j++) for (int x = 100; x < 180; x++) { uint16_t p = px(x, y + j); if (p == 0x07E0) n++; else if (p) wrong++; }
    if (n < 280 || wrong) { bad++; printf("a triangle, %d registers, then a %s: %d pixels right, %d wrong (%04x)\n", gap, N[kind], n, wrong, px(102, y + 2)); }
  }
  printf("%s: %d of 40 cases in the wrong order\n", bad ? "FAIL" : "PASS", bad); return bad != 0;
}
// nets of triangles with common edges (corners often exactly on the centres of pixels, both directions, either diagonal), blended by addition: each pixel of the rectangle once
static int mesh(int nets) {
  int bad = 0; long doubles = 0, holes = 0, outside = 0; auto px = [&](int x, int y) { uint16_t p; memcpy(&p, &mem[0x96000 + y * 1280 + x * 2], 2); return p & 31; };
  auto tri = [&](const int* a, const int* b, const int* c) { const int* v[3] = {a, b, c}; int o = rnd() % 6, i = o % 3, j = (i + (o < 3 ? 1 : 2)) % 3, k = 3 - i - j; const int s[3] = {i, j, k}; for (int m = 0; m < 3; m++) { wr(0x08 + 8 * m, v[s[m]][0] & 0xFFFF); wr(0x0c + 8 * m, v[s[m]][1] & 0xFFFF); }
    int64_t ar = (int64_t)(v[j][0] - v[i][0]) * (v[k][1] - v[i][1]) - (int64_t)(v[k][0] - v[i][0]) * (v[j][1] - v[i][1]); wr(0x80, ar < 0 ? 0x80000000u : 0); };
  for (int n = 0; n < nets; n++) {
    wr(0x110, 0x4200); wr(0x118, 640); wr(0x11c, 480); wr(0x10c, 0); wr(0x148, 0); wr(0x124, 0); drain(); wr(0x104, 2); wr(0x148, 0x080808); wr(0x10c, 0x10 | 4 << 8 | 4 << 12);                        // colour 1/31, source and destination times one
    int half = n == 0 ? 8 : 0, C = n < 2 ? 1 : 1 + rnd() % 8, R = n < 2 ? 1 : 1 + rnd() % 6, cw = n < 2 ? 10 : 3 + rnd() % 40, ch = n < 2 ? 10 : 3 + rnd() % 30, x0 = 20 + rnd() % 200, y0 = 20 + rnd() % 150, grid = "\x01\x04\x08\x10"[rnd() % 4]; static int p[8][10][2];
    for (int r = 0; r <= R; r++) for (int c = 0; c <= C; c++) { int jx = cw * 4 - 1, jy = ch * 4 - 1; p[r][c][0] = (x0 + c * cw) * 16 + half + (c && c < C ? rr(-jx, jx) / grid * grid + (rnd() % 2 ? 8 : 0) : 0); p[r][c][1] = (y0 + r * ch) * 16 + half + (r && r < R ? rr(-jy, jy) / grid * grid + (rnd() % 2 ? 8 : 0) : 0); }
    for (int r = 0; r < R; r++) for (int c = 0; c < C; c++) { int *a = p[r][c], *b = p[r][c + 1], *e = p[r + 1][c + 1], *f = p[r + 1][c]; if (rnd() % 2) { tri(a, b, e); tri(a, e, f); } else { tri(a, b, f); tri(b, e, f); } }
    drain(); long was = doubles + holes + outside; for (int y = 0; y < 480; y++) for (int x = 0; x < 640; x++) { bool in = x >= x0 && x < x0 + C * cw && y >= y0 && y < y0 + R * ch; int v = px(x, y); if (in && !v) holes++; else if (in && v > 1) doubles++; else if (!in && v) outside++; }
    if (doubles + holes + outside != was) bad++;
  }
  printf("%s: %d of %d nets of triangles wrong; pixels drawn more than once %ld, left out %ld, outside %ld\n", bad ? "FAIL" : "PASS", bad, nets, doubles, holes, outside); return bad != 0;
}
// The read caches have 256 lines of 32 bytes: 32 rows, or 6 rows and 256 pixels, from a place there is another one for the same line. A line that is written while the cache fetches its other half
// again (its first pixel still waits for a texel) is the case that needs all of this; the random operations never get there
static int evict(int runs) {
  int bad = 0; for (uint32_t i = TX; i < SIZE; i++) mem[i] = rnd(); struct T { int v[3][2]; uint32_t p[14]; }; static const int reg[14] = {0x20, 0x24, 0x28, 0x2c, 0x34, 0x38, 0x4c, 0x6c, 0x54, 0x58, 0x74, 0x78, 0x3c, 0x40}; std::vector<uint8_t> want(SIZE);
  for (int n = 0; n < runs; n++) {
    std::vector<T> L; int m = 8 + rnd() % 40, X = 16 + 16 * (rnd() % 17), Y = 8 + rnd() % 380, kind = rnd() % 6, far = 1 << (3 + rnd() % 4), other = rnd() % 2; bool z = rnd() % 2, slow = rnd() % 4 != 0;
    for (int k = 0; k < m; k++) {
      T t; int h = kind == 0 ? 33 + rnd() % 30 : 1 + rnd() % 5, w = 1 + rnd() % (kind == 0 ? 2 : 6), x = X + 8 * (rnd() % 2) + rnd() % 3, y = Y; if (kind == 1 && k % 2) { x += 256; y += 6; } if (kind == 2) y += 32 * (rnd() % 3);
      // from 3 on: twenty and more pixels that all miss their texel, so that what follows stays in the pipeline for long; then a place, one that takes its line in the cache, the other half of the line, the place again
      int part = kind >= 3 ? k % 5 : -1; if (kind >= 3) { x = X + (part == 3 ? 8 : 0) + rnd() % 3; y = Y; w = 1 + rnd() % 4; h = 1 + rnd() % 2; if (part == 0) { x = X + 160 + rnd() % 60; h = 18 + rnd() % 24; w = 1; } if (part == 2) { if (other) { x += 256; y += 6; } else y += 32; } }
      int a[3][2] = {{x * 16, y * 16}, {(x + w) * 16, y * 16}, {x * 16 + (int)(rnd() % 8), (y + h) * 16}}; memcpy(t.v, a, sizeof a); for (int i = 0; i < 14; i++) t.p[i] = 0;
      t.p[0] = 40 << 12; t.p[1] = 24 << 12; t.p[2] = 8 << 12; t.p[3] = rnd() & 0xFFFFFFF; t.p[4] = rnd() & 0x3FFFFFF; t.p[5] = rnd() & 0x3FFFFFF; t.p[6] = rr(-60000, 60000); t.p[7] = rr(-60000, 60000); for (int i = 8; i < 12; i++) t.p[i] = part > 0 ? 0 : part == 0 ? (20 + rnd() % 100) << 18 : slow ? rr(-far, far) << 18 : 0; t.p[12] = 1u << 30; L.push_back(t);
    }
    for (int pass = 0; pass < 2; pass++) {
      wr(0x118, 640); wr(0x11c, 480); wr(0x110, 0x4600); wr(0x10c, 0); wr(0x148, 0); wr(0x130, 0x8000); wr(0x124, 0); wr(0x104, 0x08000000); wr(0x10c, 0x10 | 4 << 8 | 4 << 12); wr(0x110, 0x4200 | (z ? 0x410 | 6 << 5 : 0)); wr(0x300, 10 << 8 | 1 << 12 | 1 << 18 | 1 << 21 | 1 << 27); wr(0x304, 0); wr(0x30c, 0); drain();
      for (auto& t : L) { for (int j = 0; j < 3; j++) { wr(0x08 + 8 * j, t.v[j][0]); wr(0x0c + 8 * j, t.v[j][1]); } for (int i = 0; i < 14; i++) wr(reg[i], t.p[i]); wr(0x80, 0); if (pass == 0) drain(); }
      drain(); if (pass == 0) want = mem;
    }
    if (memcmp(&want[0], &mem[0], TX)) { int c = 0; for (uint32_t i = 0; i < TX; i += 2) if (memcmp(&want[i], &mem[i], 2) && c++ < 4) printf("run %d, kind %d, depth %d: plane %d x %d y %d: %02x%02x instead of %02x%02x\n", n, kind, z, i / 0x96000, i % 0x96000 % 1280 / 2, i % 0x96000 / 1280, mem[i + 1], mem[i], want[i + 1], want[i]); bad++; }
  }
  printf("%s: %d of %d runs of triangles that push each other out of the read caches wrong\n", bad ? "FAIL" : "PASS", bad, runs); return bad != 0;
}
static int clear(int n) {
  int bad = 0, none = 0; uint64_t want_px = 0; for (uint32_t i = 0; i < SIZE; i++) mem[i] = rnd(); wr(0x120, 1); drain(); std::vector<uint8_t> m = mem; auto put = [&](uint32_t a, uint32_t v) { m[a] = v; m[a + 1] = v >> 8; };
  for (int k = 0; k < n; k++) {
    int e = k % 4 ? rnd() % 6 : 6 + k / 4 % 8, l = rnd() % 640, r = l + 1 + rnd() % (640 - l), a = rnd() % 480, b = a + 1 + rnd() % (rnd() % 3 ? 4 : 480 - a); if (b > 480) b = 480; if (rnd() % 3 == 0) { l &= ~7; r = (r + 7) & ~7; } if (rnd() % 5 == 0) l = 0, r = 640;
    switch (e) { case 6: b = a; break; case 7: b = rnd() % (a + 1); break; case 8: a = b = 480; break; case 9: r = l; break; case 10: r = rnd() % (l + 1); break; case 11: a = b = 0; break; case 12: a = 481 + rnd() % 60; b = 480 - rnd() % 3; break; case 13: a = 482 + rnd() % 60; b = 481 + rnd() % (a - 481); break; }               // Glide makes 480,480 of a window that is below the picture (grClipWindow)
    uint32_t f = (rnd() % 4 ? rnd() % 3 + 1 : 3) << 9 | (rnd() % 2 ? 0x4000 : 0) | (rnd() % 3 ? 0 : 0x20000), c = rnd(), z = rnd() & 0xFFFF, fb = f & 0x4000 ? 0x96000 : 0; none += r <= l || b <= a; c &= 0xF8FCF8;
    wr(0x110, f); wr(0x118, l << 16 | r); wr(0x11c, a << 16 | b); wr(0x130, z); wr(0x148, c); wr(0x124, 0);
    for (int y = a; y < b; y++) for (int x = l; x < r; x++) { uint32_t o = ((f & 0x20000 ? 479 - y : y) * 640 + x) * 2; if (f & 0x200) put(fb + o, (c >> 19 & 31) << 11 | (c >> 10 & 63) << 5 | (c >> 3 & 31)); if (f & 0x400) put(0x12C000 + o, z); want_px++; }
    // a small triangle over it, without a pause: what it writes comes later
    int X = rnd() % 600, Y = rnd() % 460; wr(0x118, 640); wr(0x11c, 480); wr(0x110, 0x4200); wr(0x10c, 0); wr(0x104, 2); wr(0x148, 0x00FF00); wr(0x08, X * 16); wr(0x0c, Y * 16); wr(0x10, (X + 4) * 16); wr(0x14, Y * 16); wr(0x18, X * 16); wr(0x1c, (Y + 4) * 16); wr(0x80, 0);
    for (int y = 0; y < 4; y++) for (int x = 0; x + y < 4; x++) if (2 * x + 2 * y + 2 < 8) { put(0x96000 + ((Y + y) * 640 + X + x) * 2, 0x07E0); want_px++; }
    if (k % 8 && k + 1 < n) continue;                                               // (several without a pause)
    drain(); if (m == mem) continue;
    if (bad++ < 5) { uint32_t i = 0; while (m[i] == mem[i]) i++; uint32_t w = 0; for (uint32_t j = 0; j < SIZE; j++) w += m[j] != mem[j]; printf("fills to number %d (x %d..%d y %d..%d mode %05x): %u bytes wrong, the first in plane %u at x %u y %u\n", k, l, r, a, b, f, w, i / 0x96000, i % 0x96000 % 1280 / 2, i % 0x96000 / 1280); } m = mem;
  }
  uint32_t px = rd(0x15c); if (px != (want_px & 0xFFFFFF)) { bad++; printf("fbiPixelsOut %u, not %llu\n", px, (unsigned long long)(want_px & 0xFFFFFF)); }
  printf("%s: %d fast fills, %d of them of nothing, %d groups wrong\n", bad ? "FAIL" : "PASS", n, none, bad); return bad != 0;
}
int main(int argc, char** argv) {
  struct End { ~End() { if (d) d->final(); if (hon) printf("every clock: %016llx (%llu clocks of the chip)\n", (unsigned long long)hv, (unsigned long long)n_g); } } end; if (getenv("VDRAND")) { Verilated::randReset(2); Verilated::randSeed(atoi(getenv("VDRAND"))); }
  static const char* va[] = {"tb", "+checks"}; Verilated::commandArgs(getenv("VDCHECKS") ? 2 : 1, va);
  std::string m = argc > 1 ? argv[1] : "", F = argc > 5 ? argv[5] : "tz"; if (m == "") { printf("see the head of tb_voodoo_bench.cpp\n"); return 2; } begin();
  if (m == "order") return order(); if (m == "clear") return clear(argc > 2 ? atoi(argv[2]) : 600); if (m == "mesh") return mesh(argc > 2 ? atoi(argv[2]) : 40); if (m == "evict") return evict(argc > 2 ? atoi(argv[2]) : 200);
  if (m == "fill") { wr(0x110, 0x600 | 0x4000); wr(0x130, 0x1234); wr(0x148, 0x00FF00); S = Stat(); wr(0x124, 0); drain(); report("fast fill"); }
  else if (m == "quad") { scene(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), F); drain(); char n[80]; snprintf(n, 80, "quads %sx%s, %s of them, %s", argv[2], argv[3], argv[4], F.c_str()); report(n); if (argc > 6) ppm(argv[6], 0x96000, 640, 480, 1280); }
  else if (m == "trace") { trace(argv[2], argv[3], argv[4], argc > 5 ? atoi(argv[5]) : 0, argc > 6 ? atoi(argv[6]) : 99); return 0; }
  else if (m == "random") step_by_step = argc > 4, stop_at = argc > 6 ? atoi(argv[5]) : -1, argdump = argc > 6 ? argv[6] : "", random_ops(strtoull(argv[2], 0, 0), atoi(argv[3]));
  else return 2;
  printf("frame buffer %08x %08x, depth %08x\n", crc(0, 0x96000), crc(0x96000, 0x96000), crc(0x12C000, 0x96000)); return 0;
}
