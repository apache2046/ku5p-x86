// The drawing engine against a model of its commands in software, one pixel after the other, with 8, 16 and 32 bits a pixel and source and
// destination bases: random commands, all of the 4 MB and the position registers compared after each.   tb_s3_model <commands> <seed> [bits]
#include "Vtop_model.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>
typedef uint32_t U; typedef uint64_t Q; static const U MS = 1u << 22; static std::vector<uint8_t> A(MS), M(MS); static Vtop_model* d; static std::mt19937 R; static Q cyc; static bool rnd_lat, act; static int lat;
static U rr(U a, U b) { return a + R() % (b - a + 1); }
static void tick() { d->clk = 0; d->eval(); uint8_t k = d->mk, q = d->mq, w = d->mw, be = d->mb; U a = d->ma & ~7u; Q wd = d->md, rd = 0xdeadbeefdeadbeefull ^ R();
    if (k) { k = 0; act = false; } else if (!q) act = false; else { if (!act) { act = true; lat = (w ? 0 : 3) + (rnd_lat ? rr(0, 3) : 0); } if (!lat--) { if (w) { for (int b = 0; b < 8; b++) if (be >> b & 1) A[a + b] = wd >> (8 * b); } else std::memcpy(&rd, &A[a], 8); k = 1; } }
    d->clk = 1; d->eval(); d->mk = k; d->mr = rd; cyc++; }
static void wr(bool pix, uint16_t p, uint8_t be, U v) { d->w_pix = pix; d->w_port = p & ~3; d->w_be = be; d->w_data = v; d->w_v = 1; for (int g = 0;; g++) { d->clk = 0; d->eval(); bool r = d->w_r; tick(); if (r) break; if (g > 3000000) { std::printf("HANG in a write\n"); std::exit(1); } } d->w_v = 0; }
static void w16(uint16_t p, uint16_t v) { bool s = p & 2; wr(false, p, s ? 0xc : 3, s ? U(v) << 16 : v); }
static void idle(const char* w) { for (int g = 0;; g++) { tick(); if (!d->busy) break; if (g > 20000000) { std::printf("HANG after %s\n", w); std::exit(1); } } }
static U rreg(uint16_t p) { d->r_port = p & ~3; d->clk = 0; d->eval(); return p & 2 ? d->r_q >> 16 : d->r_q & 0xffff; }
// ---- the model
struct E { int bpp, pitch; U cx, cy, ex, ey, maj, min, cmd, fc, bc, wm, rm, cc, fm, bm, mf[16]; int32_t dx, dy, err; } e;           // ex, ey: destination
static U pmask() { return e.bpp == 4 ? ~0u : e.bpp == 2 ? 0xffff : 0xff; }
static U get(U a) { U v = 0; for (int i = 0; i < e.bpp; i++) v |= U(M[(a + i) & (MS - 1)]) << (8 * i); return v; }
static void put(U a, U v) { for (int i = 0; i < e.bpp; i++) M[(a + i) & (MS - 1)] = v >> (8 * i); }
static U mix(int f, U s, U t) { switch (f & 15) { case 0: return ~t; case 1: return 0; case 2: return ~0u; case 3: return t; case 4: return ~s; case 5: return s ^ t; case 6: return ~(s ^ t); case 7: return s; case 8: return ~(s & t); case 9: return ~s | t; case 10: return s | ~t; case 11: return s | t; case 12: return s & t; case 13: return s & ~t; case 14: return ~s & t; default: return ~(s | t); } }
static bool clip(U x, U y) { return (x >= e.mf[2] && x <= e.mf[4] && y >= e.mf[1] && y <= e.mf[3]) != bool(e.mf[14] >> 5 & 1); }
static void pixel(U x, U y, bool fg, bool havesrc, U src, U cpu, bool force) {   // src: the display memory's pixel for two-operand commands
    U db = ((e.mf[13] & 7) ? e.mf[13] & 3 : e.mf[14] & 3) << 20, p = pmask(), a = db + y * e.pitch + x * e.bpp; if (!clip(x, y)) return; bool vm = (e.mf[10] >> 6 & 3) == 3; if (havesrc && vm) fg = (src & e.rm & p) == (e.rm & p); int m = fg ? e.fm : e.bm; U s;
    switch (m >> 5 & 3) { case 0: s = e.bc & p; break; case 1: s = e.fc & p; break; case 2: s = cpu & p; break; default: s = !havesrc ? 0 : vm ? fg : src & p; }
    if (e.mf[14] >> 8 & 1) if ((s == (e.cc & p)) != bool(e.mf[14] >> 7 & 1)) return; if (!(e.cmd & 0x10) && !force) return; U t = get(a) & p; put(a, ((mix(m, s, t) & e.wm) | (t & ~e.wm)) & p); }
struct Tr { int n; U v; };
static void run(const std::vector<Tr>& T) {
    int op = e.cmd >> 13; bool xp = e.cmd >> 5 & 1, yp = e.cmd >> 7 & 1; U sb = ((e.mf[13] >> 4 & 7) ? e.mf[13] >> 4 & 3 : e.mf[14] >> 2 & 3) << 20; bool mono = ((e.mf[10] >> 6 & 3) == 2 || e.cmd & 2) && !((e.fm >> 5 & 3) == 2 && (e.bm >> 5 & 3) == 2);
    if (op == 1) { U x = e.cx, y = e.cy; int er = e.err; for (int n = e.maj;; n--) { bool last = n == 0; if (!(e.cmd >> 3 & 1 && e.cmd >> 2 & 1 && last)) pixel(x, y, true, false, 0, 0, true); if (last) break;
            if (e.cmd >> 3 & 1) { static const int X[] = { 1, 1, 0, -1, -1, -1, 0, 1 }, Y[] = { 0, -1, -1, -1, 0, 1, 1, 1 }; int k = e.cmd >> 5 & 7; x = (x + X[k]) & 4095; y = (y + Y[k]) & 4095; }
            else { bool st = er >= 0; if (e.cmd >> 6 & 1) { y = (y + (yp ? 1 : -1)) & 4095; if (st) x = (x + (xp ? 1 : -1)) & 4095; } else { x = (x + (xp ? 1 : -1)) & 4095; if (st) y = (y + (yp ? 1 : -1)) & 4095; } er = int16_t(er + (st ? e.dx : e.dy)); } }
        e.cx = x; e.cy = y; e.err = er; return; }
    bool two = op >= 6; U x0 = two ? e.ex : e.cx, y = two ? e.ey : e.cy, sx0 = e.cx, sy = e.cy; U pat = sy * e.pitch + sx0 * e.bpp; if (op == 7) sx0 = e.ex & 7, sy = e.ey & 7;
    size_t ti = 0; int cnt = 0; std::vector<std::pair<int, U>> B; bool cpu = e.cmd >> 8 & 1; U md = ~0u, cd = 0; int bus = e.cmd >> 9 & 3; bool swp = e.cmd >> 12 & 1; int half = 0; U hv = 0;
    auto next = [&]() -> bool { while (B.empty()) { if (ti == T.size()) return false; Tr t = T[ti++]; U v = t.v; auto add = [&](int c, U w) { B.push_back({ c, w }); };
            if (mono) { if (t.n == 4) { if (bus == 2) add(32, swp ? __builtin_bswap32(v) : v); else if (bus < 2) { U w = swp ? (v >> 8 & 0xff00ff) | (v & 0xff00ff) << 8 : v; add(bus ? 16 : 8, w); add(bus ? 16 : 8, w >> 16); } else { U w = swp ? __builtin_bswap32(v) : v; for (int i = 3; i >= 0; i--) add(8, w >> (8 * i) & 255); } }
                else { U w = v & 0xffff; if (swp) w = (w >> 8 | w << 8) & 0xffff; w |= w << 16; if (bus == 3) { add(8, w >> 8 & 255); add(8, w & 255); } else add(bus == 0 ? 8 : bus == 1 ? 16 : 32, w); } }
            else if (e.bpp == 4) { if (t.n == 4) add(1, v); else if (half) { half = 0; add(1, v << 16 | hv); } else { half = 1; hv = v & 0xffff; } }
            else if (t.n == 4) { if (bus == 2) add(4 / e.bpp, v); else if (bus == 1) { add(2 / e.bpp, v); add(2 / e.bpp, v >> 16); } else if (bus == 0 && e.bpp == 1) { add(1, v); add(1, v >> 16); } }
            else { U w = v & 0xffff; w |= w << 16; if (bus == 2) add(4 / e.bpp, w); else if (bus == 1) add(2 / e.bpp, w); else if (bus == 0 && e.bpp == 1) add(1, w); } }
        cnt = B[0].first; if (mono) md = B[0].second, cd = 0; else md = ~0u, cd = B[0].second; B.erase(B.begin()); return true; };
    U top = bus == 1 ? 0x8000u : bus == 2 ? 0x80000000u : 0x80u;
    for (int r = e.min; r >= 0; r--) { U x = x0, sx = sx0; for (int c = e.maj; c >= 0; c--) { if (cpu && !cnt && !next()) return; U src = 0; if (two) src = get(sb + (op == 7 ? pat + sy * e.pitch : sy * e.pitch) + sx * e.bpp);
            pixel(x, y, md & top, two, src, cd, false); md = md << 1 | 1; cd = e.bpp == 4 ? 0 : cd >> (8 * e.bpp); if (cpu) cnt--; x = (x + (xp ? 1 : -1)) & 4095; sx = op == 7 ? (sx + (xp ? 1 : 7)) & 7 : (sx + (xp ? 1 : -1)) & 4095; }
        cnt = 0; y = (y + (yp ? 1 : -1)) & 4095; sy = op == 7 ? (sy + (yp ? 1 : 7)) & 7 : (sy + (yp ? 1 : -1)) & 4095; }
    if (two) { e.ex = x0; e.ey = y; } else e.cy = y; }
static void reset() { d->rst = 1; d->w_v = 0; d->mk = 0; act = false; for (int i = 0; i < 5; i++) tick(); d->rst = 0; for (int i = 0; i < 8; i++) tick(); }
static void col(int port, U v, U* m) {                               // a colour or mask register, 32 bits a pixel: in one of the ways a driver may use
    *m = e.bpp == 4 ? v : (v & 0xffff) | (v << 16); int k = e.bpp == 4 ? rr(0, 3) : 4; int pk = port == 0xa2e8 ? 0x8120 : port == 0xa6e8 ? 0x8124 : port == 0xaae8 ? 0x8128 : port == 0xaee8 ? 0x812c : 0x8130;
    if (k == 0) wr(false, port, 15, v); else if (k == 1) { w16(port, v); w16(port, v >> 16); } else if (k == 2) wr(false, pk, 15, v); else if (k == 3) { w16(0xbee8, 0xe000 | (e.mf[14] & 0xdef) | 0x200); wr(false, R() & 1 ? pk : port, 15, v); w16(0xbee8, 0xe000 | (e.mf[14] & 0xdef)); } else { w16(R() & 1 ? pk : port, v); *m = v & 0xffff; } }
int main(int argc, char** argv) { Verilated::commandArgs(argc, argv); int n = argc > 1 ? std::atoi(argv[1]) : 20000, only = argc > 3 ? std::atoi(argv[3]) : 0; R.seed(argc > 2 ? std::atoi(argv[2]) : 1); d = new Vtop_model; reset(); static const int WD[] = { 1024, 640, 800, 1152, 1280 }; static const uint8_t WB[] = { 0, 0x40, 0x80, 0x01, 0xc0 }; char what[400]; int cnt[5] = { 0 };
    for (int i = 0; i < n; i++) {
        if (i % 100 == 0) { int b = only ? only / 8 : 1 << rr(0, 2), k = rr(0, 4); e.bpp = b; e.pitch = WD[k] * b; d->cr50 = WB[k] | (b == 4 ? 0x30 : b == 2 ? 0x10 : 0); rnd_lat = R() & 1; for (U a = 0; a < MS; a++) A[a] = M[a] = R() >> 7; for (int j = 0; j < 8; j++) tick(); std::memset(e.mf, 0, sizeof e.mf); e.mf[3] = e.mf[4] = 0xfff; e.err = 0; }
        int wd = e.pitch / e.bpp, op = (const int[]){ 2, 2, 6, 6, 6, 7, 7, 1 }[rr(0, 7)], w = rr(0, 9) < 7 ? rr(1, 40) : rr(1, 200), h = rr(1, 10); int bx = rr(0, 60) + (rr(0, 19) == 0 ? wd - 60 : 0), by = rr(0, 40), xp = R() & 1, yp = R() & 1, dx = bx + rr(0, 20), dy = by + rr(0, 6); if (!xp) { bx += w - 1; dx += w - 1; } if (!yp) { by += h - 1; dy += h - 1; }
        if (op == 7) { by = rr(0, 3) ? rr(200, 280) : std::max(0, dy - int(rr(0, 7)) * (yp ? 1 : -1)); bx = rr(0, 1) ? rr(0, 7) * 8 : rr(0, 60); if (rr(0, 4) == 0) bx = std::max(0, (dx & ~7) + (xp ? 1 : -1) * int(rr(0, 4)) * 8); }
        bool cl = rr(0, 2) == 0; e.mf[1] = cl ? rr(0, 30) : 0; e.mf[2] = cl ? rr(0, 100) : 0; e.mf[3] = cl ? e.mf[1] + rr(0, 40) : 0xfff; e.mf[4] = cl ? e.mf[2] + rr(0, 120) : 0xfff; int ps = rr(0, op == 7 ? 2 : 15) == 0 ? 3 : rr(0, 9) == 0 ? 2 : 0; e.mf[10] = ps << 6;
        e.mf[13] = rr(0, 1) ? 0 : (rr(0, 3) | rr(0, 3) << 4); e.mf[14] = (rr(0, 15) == 0 ? 0x100 : 0) | (rr(0, 15) == 0 ? 0x20 : 0) | (R() & 0x80) | (rr(0, 3) ? 0 : R() & 15);
        for (int k : { 1, 2, 3, 4, 10, 13, 14 }) w16(0xbee8, k << 12 | e.mf[k]);
        e.fm = rr(0, 15) | (rr(0, 1) && op != 2 ? 3 : rr(0, 9) ? rr(0, 1) : rr(0, 3)) << 5; e.bm = rr(0, 15) | rr(0, 3) << 5; w16(0xbae8, e.fm); w16(0xb6e8, e.bm); col(0xa2e8, R(), &e.bc); col(0xa6e8, R(), &e.fc); col(0xb2e8, R(), &e.cc); col(0xaae8, rr(0, 9) ? ~0u : R(), &e.wm); col(0xaee8, rr(0, 3) ? ~0u : R(), &e.rm);
        bool cpu = op == 2 && rr(0, 1) == 0; e.cx = (op == 6 || op == 7 ? bx : dx) & 4095; e.cy = op == 6 || op == 7 ? by : dy; w16(0x86e8, e.cx); w16(0x82e8, e.cy); if (op == 1) { e.dx = int(rr(0, 60)) - 30; e.dy = int(rr(0, 60)) - 30; e.err = int(rr(0, 60)) - 30; w16(0x8ee8, e.dx); w16(0x8ae8, e.dy); w16(0x92e8, e.err); } else { e.ex = dx & 4095; e.ey = dy; w16(0x8ee8, e.ex); w16(0x8ae8, e.ey); }
        e.maj = w - 1; e.min = h - 1; w16(0x96e8, w - 1); w16(0xbee8, h - 1); e.cmd = op << 13 | 1 | (rr(0, 19) ? 0x10 : 0) | xp << 5 | yp << 7 | (op == 1 ? R() & 0x4c : 0) | (R() & 2); if (cpu) e.cmd |= 0x100 | rr(0, 3) << 9 | (R() & 0x1000);
        std::snprintf(what, sizeof what, "#%d %d bits, pitch %d, op %d cmd %04x mix %02x/%02x rect %dx%d src/pos %d,%d dst %d,%d clip %d..%d,%d..%d pix %x misc2 %02x misc %03x wm %08x rm %08x cc %08x fc %08x bc %08x", i, 8 * e.bpp, e.pitch, op, e.cmd, e.fm, e.bm, w, h, e.cx, e.cy, dx, dy, e.mf[2], e.mf[4], e.mf[1], e.mf[3], e.mf[10], e.mf[13], e.mf[14], e.wm, e.rm, e.cc, e.fc, e.bc);
        std::vector<Tr> T; w16(0x9ae8, e.cmd); if (cpu) { int k = rr(0, w * h + 8); for (int j = 0; j < k; j++) { Tr t = { R() & 1 ? 4 : 2, U(R()) }; T.push_back(t); wr(true, 0xe2e8, t.n == 4 ? 15 : 3, t.v); } }
        run(T); cnt[e.bpp]++;
        if (cpu) { for (int j = 0; j < 9000; j++) tick(); reset(); for (int j = 0; j < 8; j++) tick(); } else idle(what);
        if (!cpu) { U g[4] = { rreg(0x86e8), rreg(0x82e8), rreg(0x8ee8), rreg(0x8ae8) }, x[4] = { e.cx, e.cy, op >= 6 ? e.ex : g[2], op >= 6 ? e.ey : g[3] }; for (int k = 0; k < 4; k++) if ((g[k] ^ x[k]) & 0xfff) { std::printf("REGISTER %d: %04x, model %04x after %s\n", k, g[k], x[k], what); return 1; } }
        if (!cpu) { static const int RS[7] = { 1, 2, 3, 4, 10, 14, 13 }, RI[7] = { 1, 2, 3, 4, 5, 6, 10 }; for (int k = 0; k < 7; k++) { w16(0xbee8, 0xf000 | RI[k]); for (int j = 0; j < 8; j++) tick(); U g = rreg(0xbee8), x = RS[k] << 12 | e.mf[RS[k]]; if (g != x) { std::printf("REGISTER BEE8 index %d: %04x, model %04x after %s\n", RI[k], g, x, what); return 1; } } }
        if (std::memcmp(A.data(), M.data(), MS)) { int c = 0; U f = 0; for (U a = 0; a < MS; a++) if (A[a] != M[a]) { if (!c++) f = a; } std::printf("MEMORY: %d bytes differ, first %06x: engine %02x model %02x after %s\n", c, f, A[f], M[f], what); return 1; } }
    std::printf("%d commands equal to the model (%d with 8, %d with 16, %d with 32 bits a pixel), %llu clocks\n", n, cnt[1], cnt[2], cnt[4], (unsigned long long)cyc); return 0; }
