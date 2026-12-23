// Random 8514/A commands to both engines; the memories and the visible registers have to be equal after every command.
#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>
static const uint32_t MS = 1u << 22; static std::vector<uint8_t> M[2] = { std::vector<uint8_t>(MS), std::vector<uint8_t>(MS) };
static Vtop* d; static std::mt19937 R; static bool rnd_lat; static int lat[2] = { 0, 0 }; static bool act[2] = { 0, 0 }; static unsigned long long cyc = 0;
static uint32_t rr(uint32_t a, uint32_t b) { return a + R() % (b - a + 1); }
static void mem(int i, uint8_t q, uint8_t w, uint32_t a, uint8_t be, uint64_t wd, uint8_t& k, uint64_t& rd) {
    // like the card: a write is acknowledged the clock after it is taken, a read three clocks later; the engine changes its request on the clock of the acknowledge
    if (k) { k = 0; act[i] = false; rd = 0xdeadbeefdeadbeefull ^ R(); return; }
    if (!q) { act[i] = false; rd = 0xdeadbeefdeadbeefull ^ R(); return; }
    if (!act[i]) { act[i] = true; lat[i] = (w ? 0 : 3) + (rnd_lat ? rr(0, 3) : 0); }
    if (lat[i]--) { rd = 0xdeadbeefdeadbeefull ^ R(); return; }
    a &= ~7u; if (w) { for (int b = 0; b < 8; b++) if (be >> b & 1) M[i][a + b] = wd >> (8 * b); } else std::memcpy(&rd, &M[i][a], 8); k = 1; }
static void tick() { d->clk = 0; d->eval();
    uint8_t k0 = d->mk0, k1 = d->mk1; uint64_t r0 = d->mr0, r1 = d->mr1; uint8_t q0 = d->mq0, w0 = d->mw0, b0 = d->mb0, q1 = d->mq1, w1 = d->mw1, b1 = d->mb1; uint32_t a0 = d->ma0, a1 = d->ma1; uint64_t x0 = d->md0, x1 = d->md1;
    d->clk = 1; d->eval(); mem(0, q0, w0, a0, b0, x0, k0, r0); mem(1, q1, w1, a1, b1, x1, k1, r1); d->mk0 = k0; d->mk1 = k1; d->mr0 = r0; d->mr1 = r1; cyc++; }
static void wr(bool pix, uint16_t p, uint8_t be, uint32_t v) { d->w_pix = pix; d->w_port = p & ~3; d->w_be = be; d->w_data = v; bool a = false, b = false; int g = 0;
    while (!a || !b) { d->wv0 = !a; d->wv1 = !b; d->clk = 0; d->eval(); bool ra = d->wr0, rb = d->wr1; tick(); if (!a && ra) a = true; if (!b && rb) b = true; if (++g > 3000000) { std::printf("HANG in write\n"); std::exit(1); } } d->wv0 = d->wv1 = 0; }
static void w16(uint16_t p, uint16_t v) { int s = p & 2; wr(false, p, s ? 0xc : 3, s ? uint32_t(v) << 16 : v); }
static uint64_t c0 = 0, c1 = 0; static uint64_t last[2];
static void idle() { bool a = false, b = false; uint64_t s = cyc; int g = 0; while (!a || !b) { tick(); if (!a && !d->busy0) { a = true; last[0] = cyc - s; } if (!b && !d->busy1) { b = true; last[1] = cyc - s; } if (++g > 30000000) { std::printf("HANG\n"); std::exit(1); } } c0 += last[0]; c1 += last[1]; }
static const uint16_t RP[] = { 0x42e8, 0x82e8, 0x86e8, 0x8ae8, 0x8ee8, 0x92e8, 0x96e8, 0xa2e8, 0xa6e8, 0xaae8, 0xaee8, 0xb2e8, 0xb6e8, 0xbae8 };
static bool cmp(uint32_t hi, const char* what) { if (std::memcmp(M[0].data(), M[1].data(), hi)) { for (uint32_t i = 0; i < hi; i++) if (M[0][i] != M[1][i]) { std::printf("MEMORY differs at %06x: ref %02x new %02x after %s\n", i, M[0][i], M[1][i], what); return false; } }
    for (uint16_t p : RP) { d->r_port = p; d->clk = 0; d->eval(); uint32_t sh = (p & 2) ? 16 : 0; if (((d->rq0 ^ d->rq1) >> sh) & 0xffff) { std::printf("REGISTER %04x differs: ref %04x new %04x after %s\n", p, d->rq0 >> sh & 0xffff, d->rq1 >> sh & 0xffff, what); return false; } }
    for (int k = 0; k < 9; k++) { w16(0xbee8, 0xf000 | k); d->r_port = 0xbee8; for (int g = 0; g < 8; g++) tick(); if ((d->rq0 ^ d->rq1) & 0xffff) { std::printf("REGISTER BEE8 index %d differs: ref %04x new %04x after %s\n", k, d->rq0 & 0xffff, d->rq1 & 0xffff, what); return false; } } return true; }
static void reset() { d->rst = 1; for (int i = 0; i < 5; i++) tick(); d->rst = 0; d->enh = 1; tick(); }
int main(int argc, char** argv) { Verilated::commandArgs(argc, argv); int n = argc > 1 ? std::atoi(argv[1]) : 20000; R.seed(argc > 2 ? std::atoi(argv[2]) : 1); d = new Vtop; d->mk0 = d->mk1 = 0; d->wv0 = d->wv1 = 0; reset();
    static const uint8_t C50[] = { 0x10, 0x50, 0x90, 0x11, 0xd0, 0x00, 0x40, 0x80, 0x01, 0xc0 }; static const int WD[] = { 1024, 640, 800, 1152, 1280, 1024, 640, 800, 1152, 1280 };
    if (argc > 3) { // speed of large operations, 16 bpp, 800 wide, the card's latencies
        d->cr50 = 0x90; for (int i = 0; i < 10; i++) tick(); struct { const char* n; int op; int mix; int dirx; int sx, sy, dx, dy, w, h; } T[] = { { "solid fill", 2, 0x27, 1, 0, 0, 0, 0, 512, 384 }, { "PATINVERT", 2, 0x25, 1, 0, 0, 0, 0, 512, 384 }, { "pattern fill", 7, 0x67, 1, 0, 635, 0, 0, 512, 384 }, { "copy left", 6, 0x67, 1, 400, 0, 0, 0, 320, 320 }, { "copy right", 6, 0x67, 0, 319, 0, 719, 0, 320, 320 }, { "copy, odd source", 6, 0x67, 1, 401, 0, 0, 0, 320, 320 }, { "copy right, odd source", 6, 0x67, 0, 318, 0, 719, 0, 320, 320 }, { "SRCINVERT", 6, 0x65, 1, 400, 0, 0, 0, 320, 320 } };
        for (auto& t : T) { w16(0xbee8, 0x1000); w16(0xbee8, 0x2000); w16(0xbee8, 0x3fff); w16(0xbee8, 0x4fff); w16(0xbee8, 0xa000); w16(0xbee8, 0xe000); w16(0xaae8, 0xffff); w16(0xa6e8, 0x1234); w16(0xbae8, t.mix); w16(0x96e8, t.w - 1); w16(0xbee8, t.h - 1); bool two = t.op >= 6; w16(0x86e8, two ? t.sx : t.dx); w16(0x82e8, two ? t.sy : t.dy); w16(0x8ee8, t.dx); w16(0x8ae8, t.dy); idle(); w16(0x9ae8, t.op << 13 | 0x91 | t.dirx << 5); idle(); double px = double(t.w) * t.h; std::printf("%-24s ref %8.2f Mpix/s   new %8.2f Mpix/s   %.2fx  (160 MHz)\n", t.n, px / last[0] * 160, px / last[1] * 160, double(last[0]) / last[1]); }
        struct { const char* n; int op, bk, pix, w, h, reps; } U[] = { { "mono pattern", 7, 0x07, 0xc0, 512, 384, 1 }, { "mono pattern, transparent", 7, 0x03, 0xc0, 512, 384, 1 }, { "solid 16x16", 2, 7, 0, 16, 16, 64 }, { "solid 13x13", 2, 7, 0, 13, 13, 64 } };
        for (auto& t : U) { w16(0xbee8, 0xa000 | t.pix); w16(0xb6e8, t.bk); w16(0xbae8, 0x27); w16(0xa2e8, 0x4321); w16(0x96e8, t.w - 1); w16(0xbee8, t.h - 1); unsigned long long a = 0, b = 0;
            for (int k = 0; k < t.reps; k++) { int x = t.reps > 1 ? 37 * (k & 7) : 0, y = t.reps > 1 ? 20 * (k >> 3) : 0; w16(0x86e8, t.op == 7 ? 0 : x); w16(0x82e8, t.op == 7 ? 635 : y); w16(0x8ee8, x); w16(0x8ae8, y); idle(); w16(0x9ae8, t.op << 13 | 0xb1); idle(); a += last[0]; b += last[1]; }
            double px = double(t.w) * t.h * t.reps; std::printf("%-24s ref %8.2f Mpix/s   new %8.2f Mpix/s   %.2fx\n", t.n, px / a * 160, px / b * 160, double(a) / b); }
        // text: a line of 416 x 16 pixels as mono bits from the CPU (16-bit bus, doublewords), as fast as each engine takes them; opaque and transparent
        for (int tr = 0; tr < 2; tr++) { w16(0xbee8, 0xa000); w16(0xb6e8, tr ? 3 : 7); w16(0x96e8, 415); w16(0xbee8, 15); w16(0x86e8, 5); w16(0x82e8, 100); idle(); w16(0x9ae8, 0x53b3); int n[2] = { 0, 0 }; unsigned long long e[2] = { 0, 0 }, s = cyc; const int N = 416 * 16 / 32;
            d->w_pix = 1; d->w_port = 0xe2e8; d->w_be = 0xf; d->w_data = 0x183c66db; for (int g = 0; g < 400000 && (!e[0] || !e[1]); g++) { d->wv0 = n[0] < N; d->wv1 = n[1] < N; d->clk = 0; d->eval(); bool ra = d->wr0 && d->wv0, rb = d->wr1 && d->wv1; tick(); n[0] += ra; n[1] += rb; if (!e[0] && n[0] == N && !ra && !d->busy0) e[0] = cyc - s; if (!e[1] && n[1] == N && !rb && !d->busy1) e[1] = cyc - s; }
            d->wv0 = d->wv1 = 0; double px = 416 * 16; std::printf("%-24s ref %8.2f Mpix/s   new %8.2f Mpix/s   %.2fx\n", tr ? "text, transparent" : "text, opaque", px / e[0] * 160, px / e[1] * 160, double(e[0]) / e[1]); }
        for (int k = 0; k < 3; k++) { static const char* N[] = { "line, horizontal", "line, diagonal", "line, steep" }; int dx = k == 0 ? 500 : k == 1 ? 400 : 100, dy = k == 0 ? 0 : k == 1 ? 390 : 500; int mj = std::max(dx, dy), mn = std::min(dx, dy); w16(0x86e8, 0); w16(0x82e8, 0); w16(0x8ae8, 2 * mn); w16(0x8ee8, 2 * mn - 2 * mj); w16(0x92e8, 2 * mn - mj); w16(0x96e8, mj); idle(); w16(0x9ae8, 0x20b3 | (dy > dx ? 0x40 : 0)); idle();
            std::printf("%-24s ref %8.2f Mpix/s   new %8.2f Mpix/s   %.2fx\n", N[k], double(mj) / last[0] * 160, double(mj) / last[1] * 160, double(last[0]) / last[1]); }
        return cmp(MS, "speed") ? 0 : 1; }
    int fast = 0; int bpp = 0, wd = 1024; char what[300];
    for (int i = 0; i < n; i++) { if (i % 200 == 0) { int k = rr(0, 9); d->cr50 = C50[k]; wd = WD[k]; bpp = (C50[k] >> 4 & 3) == 1; rnd_lat = R() & 1; for (int j = 0; j < 8; j++) tick(); for (uint32_t a = 0; a < MS; a++) M[0][a] = M[1][a] = R() >> 7; }
        int op = (const int[]){ 2, 2, 6, 6, 6, 7, 7, 1 }[rr(0, 7)]; int w = rr(0, 9) < 7 ? rr(1, 40) : rr(1, 200), h = rr(1, 10); int bx = rr(0, 60) + (rr(0, 19) == 0 ? wd - 60 : 0), by = rr(0, 40);
        int dirx = R() & 1, diry = R() & 1; int dx = bx + rr(0, 20), dy = by + rr(0, 6); if (!dirx) { bx += w - 1; dx += w - 1; } if (!diry) { by += h - 1; dy += h - 1; }
        if (op == 7) { by = rr(0, 3) ? rr(0, 80) : rr(300, 310); bx = rr(0, 1) ? rr(0, 7) * 8 : rr(0, 60); if (rr(0, 5)) by += 200; else { bx = std::max(0, (dx & ~7) + (dirx ? 1 : -1) * int(rr(0, 4)) * 8); by = std::max(0, dy - int(rr(0, 7)) * (diry ? 1 : -1)); } }   // (the fill over its own pattern)
        if (op == 6 && rr(0, 40) == 0) bx = dirx ? 4095 - rr(0, w) : rr(0, w);        // (the source across the end of the coordinates)
        bool clip = rr(0, 2) == 0; int l = clip ? rr(0, 100) : 0, r = clip ? l + rr(0, 120) : 0xfff, t = clip ? rr(0, 30) : 0, b = clip ? t + rr(0, 40) : 0xfff;
        w16(0xbee8, 0x1000 | t); w16(0xbee8, 0x2000 | l); w16(0xbee8, 0x3000 | b); w16(0xbee8, 0x4000 | r); int pix = rr(0, op == 7 ? 2 : 15) == 0 ? 0xc0 : rr(0, 9) == 0 ? 0x80 : 0; w16(0xbee8, 0xa000 | pix); int misc = (rr(0, 15) == 0 ? 0x100 : 0) | (rr(0, 15) == 0 ? 0x20 : 0) | (R() & 0x80) | (R() & 0x200); w16(0xbee8, 0xe000 | misc);
        int fm = rr(0, 15) | (rr(0, 1) && op != 2 ? 3 : rr(0, 9) ? rr(0, 1) : rr(0, 3)) << 5, bm = rr(0, 15) | rr(0, 3) << 5; w16(0xbae8, fm); w16(0xb6e8, bm); w16(0xa2e8, R()); w16(0xa6e8, R()); w16(0xb2e8, R()); int wm = rr(0, 12) ? 0xffff : R() & 0xffff; w16(0xaae8, wm); w16(0xaee8, rr(0, 3) ? 0xffff : R());
        bool cpu = op == 2 && rr(0, 2) == 0; w16(0x86e8, op == 2 || op == 1 ? dx : bx); w16(0x82e8, op == 2 || op == 1 ? dy : by); w16(0x8ee8, op == 1 ? rr(0, 60) - 30 : dx); w16(0x8ae8, op == 1 ? rr(0, 60) - 30 : dy); if (op == 1) w16(0x92e8, rr(0, 60) - 30); w16(0x96e8, w - 1); w16(0xbee8, h - 1);
        int cmd = op << 13 | 1 | (rr(0, 19) ? 0x10 : 0) | dirx << 5 | (op == 1 ? (R() & 0x4c) : 0) | diry << 7 | (R() & 2); if (op == 1) { cmd |= 0x10; if (!(cmd & 8)) cmd &= ~4; /* (lines: the last pixel and DRAW were wrong in the older engine) */ } if (cpu) cmd |= 0x100 | rr(0, 3) << 9 | (R() & 0x1000);
        std::snprintf(what, sizeof what, "#%d op %d cmd %04x mix %02x/%02x %d bpp width %d rect %dx%d src/pos %d,%d dst %d,%d clip %d..%d,%d..%d pix %x misc %x wm %04x", i, op, cmd, fm, bm, bpp ? 16 : 8, wd, w, h, bx, by, dx, dy, l, r, t, b, pix, misc, wm);
        w16(0x9ae8, cmd); if (cpu) { int k = rr(0, w * h + 8); for (int j = 0; j < k; j++) { if (R() & 1) wr(true, 0xe2e8, 0xf, R()); else wr(true, 0xe2e8, 3, R()); } if (rr(0, 1)) w16(0x9ae8, 0); }
        if (cpu) { for (int j = 0; j < 16000; j++) tick(); reset(); d->enh = 1; } else idle();
        fast++; if (!cmp(300 * 2560 * 2, what)) return 1; if (i % 200 == 199 && !cmp(MS, what)) return 1; }
    std::printf("%d commands equal; engine cycles: ref %llu, new %llu (%.2fx)\n", fast, (unsigned long long)c0, (unsigned long long)c1, double(c0) / c1); return 0; }
