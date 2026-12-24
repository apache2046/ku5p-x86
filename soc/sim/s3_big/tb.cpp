// The S3 with 4 MB (memory port, DDR4 bridge, a model of the memory controller with refresh pauses) against the 1 MB version and an ideal engine.
//   tb_s3_big raster <modes.txt> <first> <step>   every mode of the Win98 driver and three VGA modes, random contents, the picture of the new
//                                                  card at 0, 1, 2 or 3 MB: every clock of the raster equal, with other traffic on the memory;
//                                                  modes_dd.txt also has the driver's true colour modes (against a model of the pixels) and
//                                                  its clocks; in the modes with the streams processor pages are flipped there and random
//                                                  overlays shown (against a model)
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
static uint32_t ras0, ras1; static bool a0, a1, done, ewr, bz0, bz1, scgo, scwr, scst; static uint32_t rd; static int beats; static bool lra, lrv; static uint64_t lrq; static long nline;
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
    d->eval(); ras0 = d->ras0; ras1 = d->ras1; a0 = d->wck0; a1 = d->wck1; done = d->c_done; rd = d->c_rd; ewr = d->e_wr; bz0 = d->busy0; bz1 = d->busy1; scgo = d->sc_go; scwr = d->sc_wr; scst = d->sc_start; beats = d->sc_beats; lra = d->lr_ack; lrv = d->lr_v; lrq = d->lr_q;
    d->clk = 1; d->eval(); d->clk = 0; nx_s += 6250; cyc++; }
static void out(int p, int v, int who = 3) { d->io_a = p; d->io_wdata = v; d->iow0 = who & 1; d->iow1 = who >> 1; tick(); d->iow0 = d->iow1 = 0; tick(); tick(); }
static void cfg(int a, int v) { d->cfg_a = a; d->cfg_wdata = v; d->cfg_wr = 1; tick(); d->cfg_wr = 0; tick(); }
static void reset() { d->rst = 1; d->ui_rst = 1; d->init_calib_complete = 0; d->iow0 = d->iow1 = d->cfg_wr = d->wcq0 = d->wcq1 = d->c_req = d->e_wv = d->mk = d->ram_req = d->lr_go = 0; rq.clear(); wd_v = false; for (int i = 0; i < 40; i++) tick(); d->ui_rst = 0; for (int i = 0; i < 40; i++) tick(); d->init_calib_complete = 1; for (int i = 0; i < 40; i++) tick(); d->rst = 0; for (int i = 0; i < 20; i++) tick(); cfg(4, 3); cfg(0x13, 0xe0); }
static void posted(bool r, bool n, uint32_t row0, uint32_t row1, uint8_t be, uint64_t v) { d->wcr0 = row0; d->wcr1 = row1; d->wcb = be; d->wcd = v; d->wcq0 = r; d->wcq1 = n; while (d->wcq0 || d->wcq1) { bool q0 = d->wcq0, q1 = d->wcq1; tick(); if (q0 && a0) d->wcq0 = 0; if (q1 && a1) d->wcq1 = 0; } }
static uint32_t card(bool we, uint32_t a, uint8_t be, uint32_t v) { d->c_io = 0; d->c_we = we; d->c_a = a & ~3u; d->c_be = be; d->c_wd = v; d->c_req = 1; for (int g = 0;; g++) { tick(); if (done) break; if (g > 3000000) { std::printf("HANG: card access %08x\n", a); std::exit(1); } } d->c_req = 0; return rd; }
static void line(uint32_t row, uint64_t* q, void (*t)() = tick) {                        // 4 rows, the wanted one first, ascending modulo 4
    d->lr_row = row; d->lr_go = 1; int n = 0; nline++; for (int g = 0; n < 4; g++) { t(); if (lrv) { if (d->lr_go) { std::printf("LINE: data before the acknowledge\n"); std::exit(1); } q[(row + n++) & 3] = lrq; } if (lra) d->lr_go = 0; if (g > 3000000) { std::printf("HANG: line read %05x\n", row); std::exit(1); } }
    for (int i = R() % 3; i; i--) { t(); if (lrv) { std::printf("LINE: more than 4 rows\n"); std::exit(1); } } }
struct Mode { int k, w, h, b; unsigned misc; std::map<int, int> R, S; int sq[5], gc[9], ac[21]; };
static std::vector<Mode> modes(const char* fn) {
    std::vector<Mode> M; std::ifstream f(fn); std::string ln; static const int SQ[5] = { 3, 1, 15, 0, 14 }, GC[9] = { 0, 0, 0, 0, 0, 0x40, 5, 15, 255 };
    while (std::getline(f, ln)) { Mode m; int pit; if (sscanf(ln.c_str(), "mode %d: %d x %d x %d pitch %d lock %*x misc %x", &m.k, &m.w, &m.h, &m.b, &pit, &m.misc) != 6) continue; auto p = ln.find(" CR "); std::istringstream s(ln.substr(p + 4)); std::string t; bool sr = false; while (s >> t) { int a, v; if (t == "SR") sr = true; if (sscanf(t.c_str(), "%x:%x", &a, &v) == 2) (sr ? m.S : m.R)[a] = v; }
        std::memcpy(m.sq, SQ, sizeof SQ); std::memcpy(m.gc, GC, sizeof GC); for (int i = 0; i < 21; i++) m.ac[i] = i < 16 ? i : i == 16 ? 0x41 : i == 18 ? 15 : 0; M.push_back(m); }
    struct V { int k, w, h; unsigned misc; int sq[5], cr[25], gc[9], ac[21]; } static const VG[] = {
        { 0x13, 320, 200, 0x63, { 3, 1, 15, 0, 14 }, { 0x5f, 0x4f, 0x50, 0x82, 0x54, 0x80, 0xbf, 0x1f, 0, 0x41, 0, 0, 0, 0, 0, 0, 0x9c, 0x8e, 0x8f, 0x28, 0x40, 0x96, 0xb9, 0xa3, 0xff }, { 0, 0, 0, 0, 0, 0x40, 5, 15, 255 }, { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0x41, 0, 15, 0, 0 } },
        { 0x12, 640, 480, 0xe3, { 3, 1, 15, 0, 6 }, { 0x5f, 0x4f, 0x50, 0x82, 0x54, 0x80, 0x0b, 0x3e, 0, 0x40, 0, 0, 0, 0, 0, 0, 0xea, 0x8c, 0xdf, 0x28, 0, 0xe7, 4, 0xe3, 0xff }, { 0, 0, 0, 0, 0, 0, 5, 15, 255 }, { 0, 1, 2, 3, 4, 5, 0x14, 7, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f, 1, 0, 15, 0, 0 } },
        { 0x03, 720, 400, 0x67, { 3, 0, 3, 0, 2 }, { 0x5f, 0x4f, 0x50, 0x82, 0x55, 0x81, 0xbf, 0x1f, 0, 0x4f, 0x0d, 0x0e, 0, 0, 0, 0x50, 0x9c, 0x8e, 0x8f, 0x28, 0x1f, 0x96, 0xb9, 0xa3, 0xff }, { 0, 0, 0, 0, 0, 0x10, 0x0e, 0, 255 }, { 0, 1, 2, 3, 4, 5, 0x14, 7, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f, 0x0c, 0, 15, 8, 0 } } };
    for (auto& v : VG) { Mode m; m.k = 1000 + v.k; m.w = v.w; m.h = v.h; m.b = 0; m.misc = v.misc; for (int i = 0; i < 25; i++) m.R[i] = v.cr[i]; std::memcpy(m.sq, v.sq, sizeof v.sq); std::memcpy(m.gc, v.gc, sizeof v.gc); std::memcpy(m.ac, v.ac, sizeof v.ac); M.push_back(m); }
    return M; }
static void sreg(int port, uint32_t v) { card(true, 0xe1000000u + port, 15, v); }                  // a streams register of the new card
static int reg(const Mode& m, int a) { auto i = m.R.find(a); return i == m.R.end() ? 0 : i->second; }
static int pitch(const Mode& m) { int hi = reg(m, 0x51) >> 4 & 3; return ((hi ? hi : reg(m, 0x43) >> 2 & 1) << 8 | reg(m, 0x13)) * 8; }
static bool streams(const Mode& m) { return m.k < 1000 && (reg(m, 0x67) & 0xc) == 0xc; }
static uint32_t cur_fg, cur_bg;
static void program(const Mode& m, int mb) {                                          // the start and the cursor of the new card <mb> megabytes higher
    if (streams(m)) { // (the format has to be there when CR67 turns the streams processor on: the length of a character depends on it)
        static const int F[16] = { 0, 0, 0, 3, 0, 5, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0 }; sreg(0x8180, F[reg(m, 0x67) >> 4 & 15] << 24); sreg(0x81c0, mb << 20); sreg(0x81c4, (mb << 20) + 0x80000); sreg(0x81c8, pitch(m)); sreg(0x81cc, 0); sreg(0x81f0, 0x10001); sreg(0x81f4, (m.w - 1) << 16 | m.h); sreg(0x81a0, 0x01000000); }
    out(0x3c2, m.misc);
    if (m.k < 1000) { // the dot clock as the driver has it, else for 75 pictures (87 fields) a second: 14.318 MHz x (M + 2) / ((N + 2) x 2^R)
        auto c = [&](int a) { return reg(m, a); }; double f = 14.31818e6, best = 1e30, t = ((c(0) | (c(0x5d) & 1) << 8) + 5.0) * (m.b == 16 ? 4 : 8) * ((c(6) | (c(7) & 1) << 8 | (c(7) >> 5 & 1) << 9 | (c(0x5e) & 1) << 10) + 2) * (c(0x42) & 0x20 ? 87 : 75); int M_ = 0, N_ = 0, D_ = 0;
        for (int r = 0; r < 4; r++) for (int n = 1; n < 32; n++) for (int k = 1; k < 128; k++) { double g = f * (k + 2) / ((n + 2) << r); if (std::abs(g - t) < best) best = std::abs(g - t), M_ = k, N_ = n | r << 5; }
        if (m.S.count(0x13)) M_ = m.S.at(0x13), N_ = m.S.at(0x12), D_ = m.S.at(0x15);
        out(0x3c4, 8); out(0x3c5, 6); out(0x3c4, 0x12); out(0x3c5, N_); out(0x3c4, 0x13); out(0x3c5, M_); out(0x3c4, 0x15); out(0x3c5, D_); }
    for (int i = 0; i < 5; i++) { out(0x3c4, i); out(0x3c5, m.sq[i]); } for (int i = 0; i < 9; i++) { out(0x3ce, i); out(0x3cf, m.gc[i]); } for (int i = 0; i < 21; i++) { out(0x3c0, i); out(0x3c0, m.ac[i]); } out(0x3c0, 0x20);
    out(0x3c6, 255); out(0x3c8, 0); for (int i = 0; i < 768; i++) out(0x3c9, R() & 63); auto g = m.R; out(0x3d4, 0x11); out(0x3d5, g[0x11] & 0x7f); out(0x3d4, 0x38); out(0x3d5, 0x48); out(0x3d4, 0x39); out(0x3d5, 0xa5);
    static const int skip[] = { 0x11, 0x38, 0x39, 0x36, 0x37, 0x30, 0x2d, 0x2e, 0x2f, 0x4a, 0x4b }; for (auto& x : g) { bool s = false; for (int k : skip) s |= x.first == k; if (!s) { out(0x3d4, x.first); out(0x3d5, x.first != 0x67 ? x.second : m.b == 32 ? 0 : x.second & ~0xc); } } out(0x3d4, 0x11); out(0x3d5, g[0x11]);
    cur_fg = R() & 0xffffff; cur_bg = R() & 0xffffff; for (int q = 0; q < 2; q++) { out(0x3d4, 0x4a + q); for (int i = 0; i < 3; i++) out(0x3d5, (q ? cur_bg : cur_fg) >> (8 * i) & 255); }
    if (m.k < 1000) { out(0x3d4, 0x58, 2); out(0x3d5, 0x13, 2); out(0x3d4, 0x69, 2); out(0x3d5, (g[0x69] & 3) | mb << 2, 2); out(0x3d4, 0x4c, 2); out(0x3d5, (g[0x4c] & 3) | mb << 2, 2);
        out(0x3d4, 0x67, 2); out(0x3d5, g[0x67], 2);    // (the reference has no streams processor and no true colour; the characters have the same length)
        if (streams(m)) { out(0x3d4, 0x69, 2); out(0x3d5, R() & 15, 2); out(0x3d4, 0x0c, 2); out(0x3d5, R() & 255, 2); // (the start in the CRTC does not count)
            } } }
// ---- the overlay in software
struct Ov { bool on = false; int fmt = 1, x0 = 0, y0 = 0, w = 0, h = 0, W0 = 0, H0 = 0, stride = 0, mode = 0; uint32_t fb = 0, key = 0; bool lin = false; std::vector<int> n, f; std::vector<uint32_t> row; } O;
static uint32_t ovpix(uint32_t line, int n) { // source pixel n of the line at this address, in RGB (the matrices of the chip, from 86Box)
    auto B = [&](uint32_t a) { return int(dram[VB + (a & 0x3fffff)]); }; auto C = [](int v) { return v < 0 ? 0 : v > 255 ? 255 : v; }; uint32_t a = line + (O.fmt == 7 ? 4 * n : O.fmt == 4 ? n & ~3 : O.fmt == 3 || O.fmt == 5 ? 2 * n : 2 * (n & ~1));
    if (O.fmt == 7) return B(a + 2) << 16 | B(a + 1) << 8 | B(a); if (O.fmt == 3 || O.fmt == 5) { int v = B(a) | B(a + 1) << 8, b = v & 31, g = O.fmt == 5 ? v >> 5 & 63 : v >> 5 & 31, r = O.fmt == 5 ? v >> 11 : v >> 10 & 31; return (r << 3 | r >> 2) << 16 | (O.fmt == 5 ? g << 2 | g >> 4 : g << 3 | g >> 2) << 8 | (b << 3 | b >> 2); }
    int y = O.fmt == 4 ? B(a + (n & 2)) : B(a + 2 * (n & 1)), u = B(a + 1), v = B(a + 3); if (O.fmt == 1) { y = 298 * (y - 16); u -= 128; v -= 128; return C((y + 409 * v + 128) >> 8) << 16 | C((y - 100 * u - 208 * v + 128) >> 8) << 8 | C((y + 516 * u + 128) >> 8); }
    y <<= 8; u = int8_t(u); v = int8_t(v); return C((y + 359 * v + 128) >> 8) << 16 | C((y - 88 * u - 183 * v + 128) >> 8) << 8 | C((y + 454 * u + 128) >> 8); }
static void ovset(const Mode& m, uint32_t base) { // a random window, stretched by 1 to 4, its registers as a driver has to set them
    O = Ov(); O.on = true; static const int F[] = { 1, 1, 2, 2, 3, 4, 5, 7 }; O.fmt = F[rr(0, 7)]; O.W0 = rr(4, std::min(m.w - 20, O.fmt == 7 ? 300 : 720) / 2) * 2; O.H0 = rr(4, m.h / 2); int z = rr(0, 3), w = z == 0 ? O.W0 : z == 1 ? O.W0 * 2 : rr(O.W0, std::min(m.w, O.W0 * 4)); w = std::min(w, m.w); int h = std::min(m.h, z == 0 ? O.H0 : int(rr(O.H0, O.H0 * 3)));
    O.w = w; O.h = h; O.x0 = rr(0, 3) ? rr(0, m.w - w) : 0; O.y0 = rr(0, 3) ? rr(0, m.h - h) : 0; O.lin = rr(0, 2); O.fb = base + (R() & 0x7fff) * 8; O.stride = (O.W0 * (O.fmt == 7 ? 4 : O.fmt == 4 ? 1 : 2) + rr(0, 40) * 8 + 7) & ~7; O.mode = rr(0, 2) ? 5 : 0; O.key = R() & 0xffffff;
    if (rr(0, 2)) O.key |= 1 << 28 | rr(0, 3) << 24; int k1 = O.W0 - 1, k2 = O.W0 - w, a = 2 * k1 - (w - 1), v1 = O.H0 - 1, v2 = O.H0 - h, va = 1 - h;
    sreg(0x8190, O.fmt << 24 | (O.lin ? rr(1, 3) : 0) << 28 | (a & 0xfff)); sreg(0x8198, (k2 & 0x7ff) << 16 | (k1 & 0x7ff)); sreg(0x8184, O.key); bool b = R() & 1; sreg(b ? 0x81d4 : 0x81d0, O.fb); sreg(b ? 0x81d0 : 0x81d4, R() & 0x3ffff8); sreg(0x81cc, b << 1); sreg(0x81d8, O.stride); sreg(0x81e0, v1 & 0x7ff); sreg(0x81e4, v2 & 0x7ff); sreg(0x81e8, va & 0xfff);
    sreg(0x81f8, (O.x0 + 1) << 16 | (O.y0 + 1)); sreg(0x81fc, (w - 1) << 16 | h); sreg(0x81a0, O.mode << 24); O.n.resize(w); O.f.resize(w); int n = 0; auto fl = [](int x) { return x >> 2; }; if (O.lin) a -= k1 - k2;
    for (int x = 0; x < w; x++) { int q = 0; for (int k = 1; k < 8; k++) if (a >= fl(8 * k2 + k * (k1 - k2))) q = k; O.n[x] = n; O.f[x] = O.lin ? q : 0; if (a >= 0) { n++; a += 2 * k2; } else a += 2 * k1; }
    uint32_t l = O.fb; O.row.resize(h); for (int y = 0; y < h; y++) { O.row[y] = l; va += 2 * v1; if (va >= 0) { va += 2 * (v2 - v1); l += O.stride; } } }
static int raster(const char* fn, int first, int step) {
    auto M = modes(fn); int bad = 0; static std::vector<uint8_t> pic(1 << 20);
    for (size_t i = first; i < M.size(); i += step) for (int pass = 0; pass < (streams(M[i]) ? 8 : M[i].b == 32 ? 3 : 2); pass++) { // 0, 1: light and heavy traffic; 2: a page flip (true colour: the cursor is moved while it is displayed); 3 on: overlays
        const Mode& m = M[i]; R.seed(1000 * pass + i); heavy = pass & 1; bool tc = m.b == 32, flip = pass == 2 && !tc, mv = pass == 2 && tc, ov = pass > 2; if (flip && m.w * m.h * m.b / 8 > 0x80000) continue;
        reset(); int mb = m.k >= 1000 ? 0 : (int(i) + 2 * pass + 1) & 3; program(m, mb); auto t0 = cyc;
        for (uint32_t r = 0; r < 131072; r++) { uint64_t v = uint64_t(R()) << 32 | R(); std::memcpy(&pic[8 * r], &v, 8); posted(true, true, r, r + (mb << 17), 255, v); }
        uint32_t obase = ((mb + 1) & 3) << 20; if (ov) { for (uint32_t r = 0; r < 131072; r++) posted(false, true, 0, r + (obase >> 3), 255, uint64_t(R()) << 32 | R()); if (pass > 5) { out(0x3d4, 0x45); out(0x3d5, 0); } ovset(m, obase); }
        int lnn = 0; int vs = 0; bool pv = false, pa = false; long eq = 0, diff = 0, act = 0, over = 0; long first_bad = -1; long tgo = 0, tlast = 0, worst = 0, least = 1 << 30; bool want = false; long limit = cyc + 14000000; int x = 0, y = 0, scan = (reg(m, 9) & 31) + 1, pt = pitch(m); long tv[5] = { 0 }; char msg[200] = "";
        int cx = (reg(m, 0x46) & 7) << 8 | reg(m, 0x47), cy = (reg(m, 0x48) & 7) << 8 | reg(m, 0x49); uint32_t ca = ((reg(m, 0x4c) & 3) << 8 | reg(m, 0x4d)) << 10; bool con = (reg(m, 0x45) & 1) && !(ov && pass > 5); uint32_t start = 0, ehold = 0;
        std::deque<std::pair<int, int>> ioq; int iogap = 0, ncx = 0, ncy = 0; bool moved = false; // (a moved cursor counts from the next frame on: it is never in two pieces)
        if (mv) { con = true; cx = 60; cy = 40; for (auto& r : { std::pair<int, int>(0x45, 1), { 0x46, 0 }, { 0x47, cx }, { 0x48, 0 }, { 0x49, cy } }) { out(0x3d4, r.first); out(0x3d5, r.second); } }
        while (vs < 4 && long(cyc) < limit) { // from the second vertical sync on every clock must be equal; meanwhile other writes elsewhere
            if (!d->wcq1 && R() % (heavy ? 3 : 200) == 0 && m.k < 1000) { d->wcq1 = 1; d->wcr1 = (((mb + 2) & 3) << 17) | (R() & 0x1ffff); d->wcb = R(); d->wcd = uint64_t(R()) << 32 | R(); }
            if (!d->lr_go && !lnn && R() % (heavy ? 4 : 150) == 0 && m.k < 1000) { d->lr_go = 1; d->lr_row = R() & 0x7ffff; lnn = 4; nline++; }
            if (mv && vs == 2 && !moved && y == cy + 9 && x == 5) { moved = true; ncx = cx + 23; ncy = cy + 14; for (auto& r : { std::pair<int, int>(0x3d4, 0x47), { 0x3d5, ncx }, { 0x3d4, 0x49 }, { 0x3d5, ncy } }) ioq.push_back(r); }
            if (iogap) iogap--; else if (!ioq.empty()) { d->io_a = ioq.front().first; d->io_wdata = ioq.front().second; d->iow0 = d->iow1 = 1; ioq.pop_front(); iogap = 3; }
            bool q = d->wcq1; tick(); d->iow0 = d->iow1 = 0; if (q && a1) d->wcq1 = 0; if (lra) d->lr_go = 0; if (lrv) lnn--;
            bool v = ras0 >> 26 & 1, ce = ras0 >> 28, a = ras0 >> 24 & 1; if (v && !pv) { tv[vs] = cyc; vs++; y = 0; if (moved && vs == 3) cx = ncx, cy = ncy; if (flip && vs == 2) { sreg(0x81cc, 1); out(0x3d4, 0x69, 1); out(0x3d5, 2, 1); } if (flip && vs == 3) start = 0x80000; } pv = v;
            if (scgo) { tgo = cyc; want = beats != 0; } if (scwr) tlast = cyc; if (scst && want && vs >= 2) { worst = std::max(worst, tlast - tgo); least = std::min(least, long(cyc) - tlast); want = false; }
            uint32_t e = !ce && a && (tc || O.on) ? (ras0 & 0x1f000000) | ehold : ras0; if (ce && a) { // this dot: what has to be there
                int il = d->il1 ? 2 : 1, line = il == 2 ? 2 * y + d->fl1 : y / scan, sl = il == 2 ? line : y; uint32_t base = ras0 & 0xffffff; int hc = 0; if (con) { int j = x - cx, l = sl - cy; if (j >= 0 && j < 64 && l >= 0 && l < 64) { uint8_t* p = &pic[ca + 16 * l + 4 * (j >> 4)]; int aw = p[0] << 8 | p[1], xw = p[2] << 8 | p[3], b = 15 - (j & 15); hc = !(aw >> b & 1) ? (xw >> b & 1 ? 2 : 1) : xw >> b & 1 ? 3 : 0; } }
                if (tc) { uint32_t z; std::memcpy(&z, &pic[(start + line * pt + 4 * x) & 0xfffff], 4); base = z & 0xffffff; if (hc == 1) base = cur_bg; else if (hc == 2) base = cur_fg; else if (hc == 3) base ^= 0xffffff; e = (ras0 & 0x1f000000) | base; }
                else if (O.on && x >= O.x0 && x < O.x0 + O.w && sl >= O.y0 && sl < O.y0 + O.h) { uint32_t pr = hc == 3 ? base ^ 0xffffff : base; bool show = true; if (O.mode == 5 && hc != 1 && hc != 2) { uint32_t dm = m.b == 16 ? ((reg(m, 0x67) >> 4) == 5 ? 0xf8fcf8 : 0xf8f8f8) : 0xfcfcfc; int s = 7 - (O.key >> 24 & 7); uint32_t km = (0xff << s & 0xff) * 0x10101; if (O.key >> 28 & 1) show = !(((pr & dm) ^ O.key) & km); else { uint8_t b = pic[(sl * pt + (m.b == 16 ? 2 * x + 1 : x)) & 0xfffff]; show = !(b & 0x80); } }
                    if (show && hc != 1 && hc != 2) { int k = x - O.x0; uint32_t l = O.row[sl - O.y0], p = ovpix(l, O.n[k]), n = ovpix(l, std::min(O.n[k] + 1, O.W0 - 1)), z = 0; for (int c = 0; c < 24; c += 8) { int g = p >> c & 255, h = n >> c & 255; z |= uint32_t(g + ((h - g) * O.f[k] >> 3) & 255) << c; } over++; e = (ras0 & 0x1f000000) | (hc == 3 ? z ^ 0xffffff : z); } }
                act += vs >= 2; ehold = e & 0xffffff; }
            if (vs >= 2) { uint32_t mask = a ? 0x1fffffff : 0x1f000000; if ((e ^ ras1) & mask) { if (diff < 12 && getenv("DBG")) std::printf("dot %d line %d got %06x want %06x\n", x, y, ras1 & 0xffffff, e & 0xffffff); if (!diff++) first_bad = cyc, std::snprintf(msg, sizeof msg, "; first at dot %d of line %d (clock %ld): %08x expected %08x", x, y, first_bad - long(t0), ras1, e); } else eq++; }
            if (ce) { if (a) x++; else if (pa) { x = 0; y++; } pa = a; } }
        bool ok = diff == 0 && act > 100000 && vs == 4 && (!mv || (moved && ioq.empty())) && (!ov || over > 0 || O.mode == 5); bad += !ok; const char* what = flip ? ", page flip" : mv ? ", cursor moved" : tc ? ", true colour" : heavy ? ", heavy traffic" : "";
        std::printf("mode %4d %4dx%-4dx%-2d at %d MB%s: %ld clocks equal, %ld differ, %ld dots, %.1f Hz%s", m.k, m.w, m.h, m.b, mb, what, eq, diff, act, 160e6 / (tv[3] - tv[2]), ok ? "" : "  <== WRONG"); if (worst) std::printf("; display line %ld clocks after its request, %ld before it is needed", worst, least);
        if (ov) std::printf("; overlay format %d %dx%d to %dx%d at %d,%d%s%s key %08x, %ld dots of it", O.fmt, O.W0, O.H0, O.w, O.h, O.x0, O.y0, O.lin ? " filtered" : "", O.mode == 5 ? " keyed" : "", O.key, over); std::printf("%s\n", msg); std::fflush(stdout); O = Ov(); }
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
        if (rr(0, 2) == 0) for (int j = rr(1, 6); j; j--) { uint64_t q[4]; line(R() & 0x7ffff, q, etick); }          // (while the engine draws: only that it goes on)
        int acc = rr(0, 1) ? rr(0, 12) : 0; if (acc) { idle(); for (int j = 0; j < 40; j++) etick(); }   // (as a driver does: the CPU touches the memory when the engine is idle)
        uint32_t c = R() % MS; for (int j = 0; j < acc; j++) { c = rr(0, 2) ? (c + 4) % MS : R() % MS; c &= ~3u; int t = rr(0, 4); uint32_t v = R(); uint8_t be = rr(0, 2) ? 15 : R() & 15;
            if (t == 0) { uint32_t g = card(false, 0xe0000000u + c, 15, 0), x; std::memcpy(&x, &M0[c], 4); reads++; if (g != x) { std::printf("READ %06x: %08x, expected %08x after %s\n", c, g, x, what); return 1; } }
            else if (t > 2) { uint64_t q[4], x[4]; line(c >> 3, q); std::memcpy(x, &M0[c & ~31u], 32); reads++; if (std::memcmp(q, x, 32)) { for (int k = 0; k < 4; k++) if (q[k] != x[k]) std::printf("LINE %06x row %d: %016llx, expected %016llx after %s\n", c, k, (unsigned long long)q[k], (unsigned long long)x[k], what); return 1; } }
            else if (t == 1) { card(true, 0xe0000000u + c, be, v); for (int b = 0; b < 4; b++) if (be >> b & 1) M0[c + b] = v >> (8 * b); writes++; }
            else { uint64_t v8 = uint64_t(v) << 32 | R(); uint8_t b8 = R(); posted(false, true, 0, c >> 3, b8, v8); for (int b = 0; b < 8; b++) if (b8 >> b & 1) M0[(c & ~7u) + b] = v8 >> (8 * b); writes++; } }
        idle(); if (!cmp(what)) return 1; }
    std::printf("%d commands, %ld CPU reads, %ld writes, %ld lines: memory equal\n", n, reads, writes, nline); return 0; }
int main(int argc, char** argv) { Verilated::commandArgs(argc, argv); dram = (uint8_t*)std::calloc(1u << 28, 1); d = new Vtop; std::string c = argc > 1 ? argv[1] : "";
    if (c == "raster") return raster(argv[2], argc > 3 ? std::atoi(argv[3]) : 0, argc > 4 ? std::atoi(argv[4]) : 1);
    if (c == "engine") return engine(std::atoi(argv[3]), std::atoi(argv[4]), argv[2]); std::printf("usage: raster <modes.txt> [first step] | engine <modes.txt> <seed> <commands>\n"); return 2; }
