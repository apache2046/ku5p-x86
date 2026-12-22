// The S3 with 4 MB (memory port, DDR4 bridge, a model of the memory controller with refresh pauses) against the 1 MB version and an ideal engine.
//   tb_s3_big raster <modes.txt> <first> <step>   every mode of the Win98 driver and three VGA modes, random contents, the picture of the new
//                                                  card at 0, 1, 2 or 3 MB: every clock of the raster equal, with other traffic on the memory
//   tb_s3_big engine <seed> <commands>            random drawing commands and CPU accesses anywhere in the 4 MB: memory equal after each
#include "Vtop.h"
#include "verilated.h"
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <map>
#include <random>
#include <sstream>
#include <string>
#include <vector>
static Vtop* d; static std::mt19937 R; static uint32_t rr(uint32_t a, uint32_t b) { return a + R() % (b - a + 1); }
static uint8_t* dram; static const uint32_t VB = 1u << 27;                            // the video memory's place in the controller
struct Rd { uint8_t b[32]; uint64_t at; }; static std::deque<Rd> rq; static bool wd_v; static uint8_t wd_b[32]; static uint32_t wd_m; static uint64_t n_ui, nx_u = 2000, nx_s = 3125, cyc;
static bool heavy;                                                                     // guest traffic without a pause, a slow controller
static uint32_t ras0, ras1; static bool a0, a1, done, ewr, bz0, bz1, scgo, scwr, scst; static uint32_t rd; static int beats;
static void ui_edge() {
    n_ui++;
    if (!d->ui_rst) { if (d->app_wdf_wren && d->app_wdf_rdy) { if (wd_v) { std::printf("two write data\n"); std::exit(1); } wd_v = true; wd_m = d->app_wdf_mask; std::memcpy(wd_b, &d->app_wdf_data[0], 32); }
        if (d->app_en && d->app_rdy) { uint32_t a = uint32_t(d->app_addr) << 2; if (a & 31 || a >= 1u << 28) { std::printf("address %x\n", a); std::exit(1); }
            if (d->app_cmd == 0) { if (!wd_v) { std::printf("write without data\n"); std::exit(1); } for (int i = 0; i < 32; i++) if (!(wd_m >> i & 1)) dram[a + i] = wd_b[i]; wd_v = false; }
            else { Rd r; std::memcpy(r.b, &dram[a], 32); r.at = n_ui + 22 + R() % 30; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); } } }
    d->ui_clk = 1; d->eval(); d->ui_clk = 0;
    d->app_rd_data_valid = 0; if (!rq.empty() && n_ui >= rq.front().at) { d->app_rd_data_valid = 1; std::memcpy(&d->app_rd_data[0], rq.front().b, 32); rq.pop_front(); }
    bool ref = n_ui % 1950 < 110; d->app_rdy = !ref && R() % 100 < (heavy ? 60 : 85); d->app_wdf_rdy = !ref && R() % 100 < 85; d->eval(); }
static void tick() {                                                                   // one clock of the SoC; the outputs before the edge are kept
    while (nx_u <= nx_s) { ui_edge(); nx_u += 2000; }
    if (d->ram_cmd_ack) d->ram_req = 0; else if (!d->ram_req && R() % (heavy ? 2 : 40) == 0) { d->ram_req = 1; d->ram_wr = R() % 4 == 0; d->ram_line_addr = R() & 0x1ffff; }
    d->eval(); ras0 = d->ras0; ras1 = d->ras1; a0 = d->wck0; a1 = d->wck1; done = d->c_done; rd = d->c_rd; ewr = d->e_wr; bz0 = d->busy0; bz1 = d->busy1; scgo = d->sc_go; scwr = d->sc_wr; scst = d->sc_start; beats = d->sc_beats;
    d->clk = 1; d->eval(); d->clk = 0; nx_s += 6250; cyc++; }
static void out(int p, int v, int who = 3) { d->io_a = p; d->io_wdata = v; d->iow0 = who & 1; d->iow1 = who >> 1; tick(); d->iow0 = d->iow1 = 0; tick(); tick(); }
static void cfg(int a, int v) { d->cfg_a = a; d->cfg_wdata = v; d->cfg_wr = 1; tick(); d->cfg_wr = 0; tick(); }
static void reset() { d->rst = 1; d->ui_rst = 1; d->init_calib_complete = 0; d->iow0 = d->iow1 = d->cfg_wr = d->wcq0 = d->wcq1 = d->c_req = d->e_wv = d->mk = d->ram_req = 0; rq.clear(); wd_v = false; for (int i = 0; i < 40; i++) tick(); d->ui_rst = 0; for (int i = 0; i < 40; i++) tick(); d->init_calib_complete = 1; for (int i = 0; i < 40; i++) tick(); d->rst = 0; for (int i = 0; i < 20; i++) tick(); cfg(4, 3); cfg(0x13, 0xe0); }
static void posted(bool r, bool n, uint32_t row0, uint32_t row1, uint8_t be, uint64_t v) { d->wcr0 = row0; d->wcr1 = row1; d->wcb = be; d->wcd = v; d->wcq0 = r; d->wcq1 = n; while (d->wcq0 || d->wcq1) { bool q0 = d->wcq0, q1 = d->wcq1; tick(); if (q0 && a0) d->wcq0 = 0; if (q1 && a1) d->wcq1 = 0; } }
static uint32_t card(bool we, uint32_t a, uint8_t be, uint32_t v) { d->c_io = 0; d->c_we = we; d->c_a = a & ~3u; d->c_be = be; d->c_wd = v; d->c_req = 1; for (int g = 0;; g++) { tick(); if (done) break; if (g > 3000000) { std::printf("HANG: card access %08x\n", a); std::exit(1); } } d->c_req = 0; return rd; }
struct Mode { int k, w, h, b; unsigned misc; std::map<int, int> R; int sq[5], gc[9], ac[21]; };
static std::vector<Mode> modes(const char* fn) {
    std::vector<Mode> M; std::ifstream f(fn); std::string ln; static const int SQ[5] = { 3, 1, 15, 0, 14 }, GC[9] = { 0, 0, 0, 0, 0, 0x40, 5, 15, 255 };
    while (std::getline(f, ln)) { Mode m; int pit; if (sscanf(ln.c_str(), "mode %d: %d x %d x %d pitch %d lock %*x misc %x", &m.k, &m.w, &m.h, &m.b, &pit, &m.misc) != 6) continue; auto p = ln.find(" CR "); std::istringstream s(ln.substr(p + 4)); std::string t; while (s >> t) { int a, v; if (sscanf(t.c_str(), "%x:%x", &a, &v) == 2) m.R[a] = v; }
        std::memcpy(m.sq, SQ, sizeof SQ); std::memcpy(m.gc, GC, sizeof GC); for (int i = 0; i < 21; i++) m.ac[i] = i < 16 ? i : i == 16 ? 0x41 : i == 18 ? 15 : 0; M.push_back(m); }
    struct V { int k, w, h; unsigned misc; int sq[5], cr[25], gc[9], ac[21]; } static const VG[] = {
        { 0x13, 320, 200, 0x63, { 3, 1, 15, 0, 14 }, { 0x5f, 0x4f, 0x50, 0x82, 0x54, 0x80, 0xbf, 0x1f, 0, 0x41, 0, 0, 0, 0, 0, 0, 0x9c, 0x8e, 0x8f, 0x28, 0x40, 0x96, 0xb9, 0xa3, 0xff }, { 0, 0, 0, 0, 0, 0x40, 5, 15, 255 }, { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0x41, 0, 15, 0, 0 } },
        { 0x12, 640, 480, 0xe3, { 3, 1, 15, 0, 6 }, { 0x5f, 0x4f, 0x50, 0x82, 0x54, 0x80, 0x0b, 0x3e, 0, 0x40, 0, 0, 0, 0, 0, 0, 0xea, 0x8c, 0xdf, 0x28, 0, 0xe7, 4, 0xe3, 0xff }, { 0, 0, 0, 0, 0, 0, 5, 15, 255 }, { 0, 1, 2, 3, 4, 5, 0x14, 7, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f, 1, 0, 15, 0, 0 } },
        { 0x03, 720, 400, 0x67, { 3, 0, 3, 0, 2 }, { 0x5f, 0x4f, 0x50, 0x82, 0x55, 0x81, 0xbf, 0x1f, 0, 0x4f, 0x0d, 0x0e, 0, 0, 0, 0x50, 0x9c, 0x8e, 0x8f, 0x28, 0x1f, 0x96, 0xb9, 0xa3, 0xff }, { 0, 0, 0, 0, 0, 0x10, 0x0e, 0, 255 }, { 0, 1, 2, 3, 4, 5, 0x14, 7, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f, 0x0c, 0, 15, 8, 0 } } };
    for (auto& v : VG) { Mode m; m.k = 1000 + v.k; m.w = v.w; m.h = v.h; m.b = 0; m.misc = v.misc; for (int i = 0; i < 25; i++) m.R[i] = v.cr[i]; std::memcpy(m.sq, v.sq, sizeof v.sq); std::memcpy(m.gc, v.gc, sizeof v.gc); std::memcpy(m.ac, v.ac, sizeof v.ac); M.push_back(m); }
    return M; }
static void program(const Mode& m, int mb) {                                          // the start and the cursor of the new card <mb> megabytes higher
    out(0x3c2, m.misc);
    if (m.k < 1000) { // the dot clock for 75 pictures (87 fields) a second: 14.318 MHz x (M + 2) / ((N + 2) x 2^R)
        auto c = [&](int a) { auto i = m.R.find(a); return i == m.R.end() ? 0 : i->second; }; double f = 14.31818e6, best = 1e30, t = ((c(0) | (c(0x5d) & 1) << 8) + 5.0) * (m.b == 32 ? 2 : m.b == 16 ? 4 : 8) * ((c(6) | (c(7) & 1) << 8 | (c(7) >> 5 & 1) << 9 | (c(0x5e) & 1) << 10) + 2) * (c(0x42) & 0x20 ? 87 : 75); int M_ = 0, N_ = 0;
        for (int r = 0; r < 4; r++) for (int n = 1; n < 32; n++) for (int k = 1; k < 128; k++) { double g = f * (k + 2) / ((n + 2) << r); if (std::abs(g - t) < best) best = std::abs(g - t), M_ = k, N_ = n | r << 5; }
        out(0x3c4, 8); out(0x3c5, 6); out(0x3c4, 0x12); out(0x3c5, N_); out(0x3c4, 0x13); out(0x3c5, M_); }
    for (int i = 0; i < 5; i++) { out(0x3c4, i); out(0x3c5, m.sq[i]); } for (int i = 0; i < 9; i++) { out(0x3ce, i); out(0x3cf, m.gc[i]); } for (int i = 0; i < 21; i++) { out(0x3c0, i); out(0x3c0, m.ac[i]); } out(0x3c0, 0x20);
    out(0x3c6, 255); out(0x3c8, 0); for (int i = 0; i < 768; i++) out(0x3c9, R() & 63); auto g = m.R; out(0x3d4, 0x11); out(0x3d5, g[0x11] & 0x7f); out(0x3d4, 0x38); out(0x3d5, 0x48); out(0x3d4, 0x39); out(0x3d5, 0xa5);
    static const int skip[] = { 0x11, 0x38, 0x39, 0x36, 0x37, 0x30, 0x2d, 0x2e, 0x2f }; for (auto& x : g) { bool s = false; for (int k : skip) s |= x.first == k; if (!s) { out(0x3d4, x.first); out(0x3d5, x.second); } } out(0x3d4, 0x11); out(0x3d5, g[0x11]);
    if (m.k < 1000) { out(0x3d4, 0x58, 2); out(0x3d5, 0x13, 2); out(0x3d4, 0x69, 2); out(0x3d5, (g[0x69] & 3) | mb << 2, 2); out(0x3d4, 0x4c, 2); out(0x3d5, (g[0x4c] & 3) | mb << 2, 2); } }
static int raster(const char* fn, int first, int step) {
    auto M = modes(fn); int bad = 0;
    for (size_t i = first; i < M.size(); i += step) for (int pass = 0; pass < 2; pass++) {
        const Mode& m = M[i]; R.seed(1000 * pass + i); heavy = pass; reset(); int mb = m.k >= 1000 ? 0 : (int(i) + 2 * pass + 1) & 3; program(m, mb); auto t0 = cyc;
        for (uint32_t r = 0; r < 131072; r++) posted(true, true, r, r + (mb << 17), 255, uint64_t(R()) << 32 | R());
        int vs = 0; bool pv = false; long eq = 0, diff = 0, act = 0; long first_bad = -1; long tgo = 0, tlast = 0, worst = 0, least = 1 << 30; bool want = false; long limit = cyc + 14000000;
        while (vs < 4 && long(cyc) < limit) { // from the second vertical sync on every clock must be equal; meanwhile other writes elsewhere
            if (!d->wcq1 && R() % (heavy ? 3 : 200) == 0 && m.k < 1000) { d->wcq1 = 1; d->wcr1 = (((mb + 2) & 3) << 17) | (R() & 0x1ffff); d->wcb = R(); d->wcd = uint64_t(R()) << 32 | R(); }
            bool q = d->wcq1; tick(); if (q && a1) d->wcq1 = 0;
            bool v = ras0 >> 26 & 1; if (v && !pv) vs++; pv = v;
            if (scgo) { tgo = cyc; want = beats != 0; } if (scwr) tlast = cyc; if (scst && want && vs >= 2) { worst = std::max(worst, tlast - tgo); least = std::min(least, long(cyc) - tlast); want = false; }
            if (vs >= 2) { uint32_t mask = (ras0 >> 24 & 1) ? 0x1fffffff : 0x1f000000; act += ras0 >> 24 & 1 & ras0 >> 28; if ((ras0 ^ ras1) & mask) { if (!diff++) first_bad = cyc; } else eq++; } }
        bool ok = diff == 0 && act > 100000 && vs == 4; bad += !ok;
        std::printf("mode %4d %4dx%-4dx%-2d at %d MB%s: %ld clocks equal, %ld differ, %ld dots%s", m.k, m.w, m.h, m.b, mb, heavy ? ", heavy traffic" : "", eq, diff, act, ok ? "" : "  <== WRONG"); if (worst) std::printf("; display line %ld clocks after its request, %ld before it is needed", worst, least); if (diff) std::printf("; first at clock %ld", first_bad - long(t0)); std::printf("\n"); std::fflush(stdout); }
    return bad != 0; }
// ---- drawing engine: memory of the reference
static const uint32_t MS = 1u << 22; static std::vector<uint8_t> M0(MS); static int lat; static bool act;
static void mem0() { static uint8_t k = 0; static uint64_t rdv = 0; uint8_t q = d->mq, w = d->mw, be = d->mb; uint32_t a = d->ma & ~7u; uint64_t wd = d->md; // (values before the edge; applied after it)
    if (k) { k = 0; act = false; } else if (!q) act = false; else { if (!act) { act = true; lat = w ? 0 : 3; } if (!lat--) { if (w) { for (int b = 0; b < 8; b++) if (be >> b & 1) M0[a + b] = wd >> (8 * b); } else std::memcpy(&rdv, &M0[a], 8); k = 1; } }
    d->mk = k; d->mr = rdv; }
static void etick() { d->eval(); uint8_t q = d->mq, w = d->mw, be = d->mb; uint32_t a = d->ma; uint64_t wd = d->md; (void)q; (void)w; (void)be; (void)a; (void)wd; uint8_t k0 = d->mk; uint64_t r0 = d->mr; mem0(); uint8_t k1 = d->mk; uint64_t r1 = d->mr; d->mk = k0; d->mr = r0; tick(); d->mk = k1; d->mr = r1; }
static void wreg(bool pix, uint16_t p, uint8_t be, uint32_t v) { // to both engines
    d->e_pix = pix; d->e_port = p & ~3; d->e_be = be; d->e_wd = v; d->e_wv = 1; d->c_io = 0; d->c_we = 1; d->c_a = 0xe1000000u + (p & ~3); d->c_be = be; d->c_wd = v; d->c_req = 1;
    for (int g = 0; d->e_wv || d->c_req; g++) { bool e = d->e_wv, c = d->c_req; etick(); if (e && ewr) d->e_wv = 0; if (c && done) d->c_req = 0; if (g > 3000000) { std::printf("HANG in a register write %04x (%d %d)\n", p, d->e_wv, d->c_req); std::exit(1); } } }
static void w16(uint16_t p, uint16_t v) { int s = p & 2; wreg(false, p, s ? 0xc : 3, s ? uint32_t(v) << 16 : v); }
static void idle() { int q = 0; for (int g = 0; q < 4; g++) { etick(); q = bz0 || bz1 ? 0 : q + 1; if (g > 30000000) { std::printf("HANG: engines %d %d\n", bz0, bz1); std::exit(1); } } }
static bool cmp(const char* what) { for (int i = 0; i < 400; i++) etick(); if (std::memcmp(M0.data(), dram + VB, MS)) { int n = 0; uint32_t f = 0; for (uint32_t i = 0; i < MS; i++) if (M0[i] != dram[VB + i]) { if (!n++) f = i; } std::printf("MEMORY differs in %d bytes, first %06x: ideal %02x card %02x after %s\n", n, f, M0[f], dram[VB + f], what); return false; } return true; }
static int engine(int seed, int n, const char* fn) {
    R.seed(seed); reset(); auto M = modes(fn); static const uint8_t C50[] = { 0x10, 0x50, 0x90, 0x11, 0xd0, 0x00, 0x40, 0x80, 0x01, 0xc0 }; static const int WD[] = { 1024, 640, 800, 1152, 1280, 1024, 640, 800, 1152, 1280 };
    program(M[11], seed & 3); for (uint32_t r = 0; r < MS / 8; r++) { uint64_t v = uint64_t(R()) << 32 | R(); posted(false, true, 0, r, 255, v); std::memcpy(&M0[r * 8], &v, 8); }
    if (!cmp("the first fill")) return 1; int wd = 1024, bpp = 0; char what[300]; long reads = 0, writes = 0;
    for (int i = 0; i < n; i++) {
        if (i % 40 == 0) { int k = rr(0, 9); out(0x3d4, 0x50, 2); out(0x3d5, C50[k], 2); wd = WD[k]; bpp = (C50[k] >> 4 & 3) == 1; heavy = R() & 1; for (int j = 0; j < 8; j++) etick(); }
        int top = std::min(4095u, MS / (wd << bpp)) - 420; int y0 = rr(0, 2) ? rr(0, top) : 0, y1 = rr(0, 2) ? rr(0, top) : y0;
        int op = (const int[]){ 2, 2, 6, 6, 6, 7, 7, 1 }[rr(0, 7)]; int w = rr(0, 9) < 7 ? rr(1, 40) : rr(1, 200), h = rr(1, 10); int bx = rr(0, 60) + (rr(0, 19) == 0 ? wd - 60 : 0), by = rr(0, 40);
        int dirx = R() & 1, diry = R() & 1; int dx = bx + rr(0, 20), dy = by + rr(0, 6); if (!dirx) { bx += w - 1; dx += w - 1; } if (!diry) { by += h - 1; dy += h - 1; } if (op == 7) { by = rr(0, 80) + 200; bx = rr(0, 1) ? rr(0, 7) * 8 : rr(0, 60); }
        by += y0; dy += y1; w16(0xbee8, 0x1000); w16(0xbee8, 0x2000); w16(0xbee8, 0x3fff); w16(0xbee8, 0x4fff); int pix = rr(0, op == 7 ? 2 : 15) == 0 ? 0xc0 : rr(0, 9) == 0 ? 0x80 : 0; w16(0xbee8, 0xa000 | pix); w16(0xbee8, 0xe200);
        int fm = rr(0, 15) | (rr(0, 1) && op != 2 ? 3 : rr(0, 1)) << 5, bm = rr(0, 15) | rr(0, 1) << 5; w16(0xbae8, fm); w16(0xb6e8, bm); w16(0xa2e8, R()); w16(0xa6e8, R()); w16(0xaae8, rr(0, 9) ? 0xffff : R()); w16(0xaee8, 0xffff);
        bool cpu = op == 2 && rr(0, 2) == 0; w16(0x86e8, op == 2 || op == 1 ? dx : bx); w16(0x82e8, op == 2 || op == 1 ? dy : by); w16(0x8ee8, op == 1 ? rr(0, 60) - 30 : dx); w16(0x8ae8, op == 1 ? rr(0, 60) - 30 : dy); if (op == 1) w16(0x92e8, rr(0, 60) - 30); w16(0x96e8, w - 1); w16(0xbee8, h - 1);
        int cmd = op << 13 | 0x11 | dirx << 5 | (op == 1 ? (R() & 0x4c) : 0) | diry << 7; if (cpu) cmd |= 0x100 | 0x400 | (R() & 0x1000);
        std::snprintf(what, sizeof what, "#%d op %d cmd %04x mix %02x/%02x %d bpp width %d rect %dx%d src/pos %d,%d dst %d,%d pix %x%s", i, op, cmd, fm, bm, bpp ? 16 : 8, wd, w, h, bx, by, dx, dy, pix, heavy ? " heavy" : "");
        w16(0x9ae8, cmd); if (cpu) { int bytes = pix == 0x80 ? (w + 31) / 32 * 4 : ((w << bpp) + 3) / 4 * 4; for (int j = 0; j < bytes / 4 * h; j++) wreg(true, 0x0000, 0xf, R()); }
        int acc = rr(0, 1) ? rr(0, 12) : 0; if (acc) { idle(); for (int j = 0; j < 40; j++) etick(); }   // (as a driver does: the CPU touches the memory when the engine is idle)
        uint32_t c = R() % MS; for (int j = 0; j < acc; j++) { c = rr(0, 2) ? (c + 4) % MS : R() % MS; c &= ~3u; int t = rr(0, 2); uint32_t v = R(); uint8_t be = rr(0, 2) ? 15 : R() & 15;
            if (t == 0) { uint32_t g = card(false, 0xe0000000u + c, 15, 0), x; std::memcpy(&x, &M0[c], 4); reads++; if (g != x) { std::printf("READ %06x: %08x, expected %08x after %s\n", c, g, x, what); return 1; } }
            else if (t == 1) { card(true, 0xe0000000u + c, be, v); for (int b = 0; b < 4; b++) if (be >> b & 1) M0[c + b] = v >> (8 * b); writes++; }
            else { uint64_t v8 = uint64_t(v) << 32 | R(); uint8_t b8 = R(); posted(false, true, 0, c >> 3, b8, v8); for (int b = 0; b < 8; b++) if (b8 >> b & 1) M0[(c & ~7u) + b] = v8 >> (8 * b); writes++; } }
        idle(); if (!cmp(what)) return 1; }
    std::printf("%d commands, %ld CPU reads, %ld writes: memory equal\n", n, reads, writes); return 0; }
int main(int argc, char** argv) { Verilated::commandArgs(argc, argv); dram = (uint8_t*)std::calloc(1u << 28, 1); d = new Vtop; std::string c = argc > 1 ? argv[1] : "";
    if (c == "raster") return raster(argv[2], argc > 3 ? std::atoi(argv[3]) : 0, argc > 4 ? std::atoi(argv[4]) : 1);
    if (c == "engine") return engine(std::atoi(argv[3]), std::atoi(argv[4]), argv[2]); std::printf("usage: raster <modes.txt> [first step] | engine <modes.txt> <seed> <commands>\n"); return 2; }
