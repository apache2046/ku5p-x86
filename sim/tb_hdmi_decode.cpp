// ============================================================================
// tb_hdmi_decode.cpp — the HDMI output as a monitor sees it: an independent decoder of the TMDS symbols of pc_hdmi_av_core
//   preambles and guard bands, TERC4, the BCH code of every packet header and subpacket, the check sums of the info frames,
//   audio clock regeneration (N, CTS, how often), audio samples: every one compared with what was put in (left, right, order, none lost), parity,
//   block start and channel status (consumer, linear PCM, 48 kHz, 24 bits), and the picture's sync widths
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <vector>
#include "verilated.h"
#include "Vpc_hdmi_av_core.h"

static const int T4[16] = {0x29c, 0x263, 0x2e4, 0x2e2, 0x171, 0x11e, 0x18e, 0x13c, 0x2cc, 0x139, 0x19c, 0x2c6, 0x28e, 0x271, 0x163, 0x2c3};
static int terc4(int s) { for (int i = 0; i < 16; i++) if (T4[i] == s) return i; return -1; }
static int ctl(int s) { switch (s) { case 0x354: return 0; case 0x0ab: return 1; case 0x154: return 2; case 0x2ab: return 3; } return -1; }
static uint8_t bch(uint64_t d, int n) { uint8_t e = 0; for (int i = 0; i < n; i++) { int f = (e ^ (d >> i)) & 1; e >>= 1; if (f) e ^= 0x83; } return e; }   // 1 + x^6 + x^7 + x^8, first bit = bit 0

static long errs = 0;
static void bad(const char *m, long a = 0, long b = 0) { if (errs++ < 12) std::printf("  ERROR %s (%ld, %ld)\n", m, a, b); }

struct Dec {
    enum { HUNT, CTRL, VIDEO, ISLAND, TRAIL } st = HUNT;        // HUNT: until 32 control symbols in a row (a blanking interval)
    int pre_isl = 0, pre_vid = 0, k = 0, guard = 0; long n = 0;
    uint32_t hd = 0; uint64_t sp[4] = {0, 0, 0, 0};
    std::map<int, long> types; std::vector<uint32_t> L, R; long acr = 0, first_acr = 0, last_acr = 0, N = 0; std::vector<long> cts; std::vector<int> cl, cr; bool block = false; std::vector<long> samp_t;
    long islands = 0, hs_len = 0, hs_ok = 0, lines = 0; int hs_prev = 0;
    void packet() {
        if (bch(hd & 0xffffff, 24) != (hd >> 24)) bad("header code", hd, n);
        for (int i = 0; i < 4; i++) if (bch(sp[i] & 0xffffffffffffffULL, 56) != (sp[i] >> 56)) bad("subpacket code", i, n);
        int t = hd & 0xff; types[t]++; uint8_t b[28]; for (int i = 0; i < 28; i++) b[i] = sp[i / 7] >> (8 * (i % 7));
        if (t == 1) {
            for (int i = 1; i < 4; i++) if ((sp[i] ^ sp[0]) & 0xffffffffffffffULL) bad("clock packet: the four subpackets differ");
            long c = ((b[1] & 15) << 16) | (b[2] << 8) | b[3]; N = ((b[4] & 15) << 16) | (b[5] << 8) | b[6]; cts.push_back(c); if (!acr++) first_acr = n; last_acr = n;
        } else if (t == 2) {
            int present = (hd >> 8) & 15; if ((hd >> 12) & 1) bad("audio layout is not 2 channels");
            for (int i = 0; i < 4; i++) if (present >> i & 1) {
                uint32_t l = sp[i] & 0xffffff, r = (sp[i] >> 24) & 0xffffff; int f = (sp[i] >> 48) & 0xff;
                if (__builtin_parity(l) ^ __builtin_parity(f & 15)) bad("parity of a left sample", L.size());
                if (__builtin_parity(r) ^ __builtin_parity(f >> 4)) bad("parity of a right sample", L.size());
                if ((f & 1) || (f & 16)) bad("sample marked as not valid");
                bool B = (hd >> (20 + i)) & 1; if (B) { if (block && cl.size() != 192) bad("length of a channel status block", cl.size()); if (block) status(); block = true; cl.clear(); cr.clear(); }
                cl.push_back(f >> 2 & 1); cr.push_back(f >> 6 & 1); L.push_back(l); R.push_back(r); samp_t.push_back(n);
            }
        } else if (t >= 0x80) {
            int len = (hd >> 16) & 31, s = (hd & 0xff) + ((hd >> 8) & 0xff) + ((hd >> 16) & 0xff); for (int i = 0; i <= len; i++) s += b[i]; if (s & 0xff) bad("check sum of an info frame", t, s & 0xff);
            if (t == 0x84 && ((b[1] & 7) != 1 || b[4] != 0)) bad("audio info frame: not 2 channels front left / right", b[1], b[4]);
        } else if (t != 0) bad("unknown packet", t);
    }
    long blocks = 0;
    void status() {
        auto g = [](std::vector<int> &c, int lo, int w) { int v = 0; for (int i = 0; i < w; i++) v |= c[lo + i] << i; return v; }; blocks++;
        for (auto *c : {&cl, &cr}) { if ((*c)[0]) bad("channel status: professional"); if ((*c)[1]) bad("channel status: not linear PCM"); if (g(*c, 24, 4) != 2) bad("channel status: not 48 kHz", g(*c, 24, 4)); if (g(*c, 32, 4) != 11) bad("channel status: not 24 bits", g(*c, 32, 4)); }
    }
    void sym(uint32_t s) {
        int a = s & 0x3ff, b = s >> 10 & 0x3ff, c = s >> 20 & 0x3ff; n++; int hs = -1;
        if (st == HUNT) { k = ctl(a) >= 0 && ctl(b) >= 0 && ctl(c) >= 0 ? k + 1 : 0; if (k == 32) { st = CTRL; k = 0; hs_prev = 0; } return; }
        if (st == CTRL) {
            if (pre_isl >= 8 && b == 0x133 && c == 0x133) { st = ISLAND; guard = 1; k = 0; islands++; int g = terc4(a); if (g < 12) bad("leading guard band", a); pre_isl = pre_vid = 0; return; }
            if (pre_vid >= 8 && a == 0x2cc && b == 0x133 && c == 0x2cc) { st = VIDEO; guard = 1; pre_isl = pre_vid = 0; return; }
            int x = ctl(a), y = ctl(b), z = ctl(c); if (x < 0 || y < 0 || z < 0) { bad("no control symbol", s, n); return; }
            hs = x & 1; if (y == 1 && z == 1) { pre_isl++; pre_vid = 0; } else if (y == 1 && z == 0) { pre_vid++; pre_isl = 0; } else pre_isl = pre_vid = 0;
        } else if (st == ISLAND) {
            if (guard == 1) { if (b != 0x133 || c != 0x133) bad("leading guard band is not 2 long"); guard = 2; return; }
            if (k == 0 && b == 0x133 && c == 0x133 && terc4(a) >= 12) { st = TRAIL; return; }
            int x = terc4(a), y = terc4(b), z = terc4(c); if (x < 0 || y < 0 || z < 0) { bad("no TERC4 symbol", k, n); return; }
            hs = x & 1; if (k == 0) { hd = 0; std::memset(sp, 0, sizeof sp); } if ((x >> 3 & 1) != (k != 0 || guard > 2)) bad("first-character flag", k);
            hd |= uint32_t(x >> 2 & 1) << k; for (int i = 0; i < 4; i++) sp[i] |= uint64_t(y >> i & 1) << (2 * k) | uint64_t(z >> i & 1) << (2 * k + 1);
            if (++k == 32) { packet(); k = 0; guard = 3; }
        } else if (st == TRAIL) { if (b != 0x133 || c != 0x133) bad("trailing guard band is not 2 long"); st = CTRL; }
        else { // video: 1280 pixels
            if (guard == 1) { guard = 2; k = 0; return; }
            if (++k == 1280) { st = CTRL; k = 0; lines++; }
        }
        if (hs >= 0) { if (hs) hs_len++; else if (hs_prev) { if (hs_len == 40) hs_ok++; else bad("width of the horizontal sync", hs_len); hs_len = 0; } hs_prev = hs; }
    }
};

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    auto d = std::make_unique<Vpc_hdmi_av_core>(); Dec D; std::vector<uint32_t> IL, IR;
    d->src_rst = 1; d->pix_rst = 1; d->diag_status = 7; d->eval();
    // clocks of the board: SoC 160 MHz, pixel 74.25 MHz (the ratio only matters for CTS); a sample every 160e6 / 48000 clocks (fraction kept like the mixer's)
    double src_mhz = argc > 1 ? atof(argv[1]) : 160.0, pix_mhz = 74.25; uint64_t hs = uint64_t(5e5 / src_mhz), hp = uint64_t(5e5 / pix_mhz), ns = hs, np = hp, sc = 0, pc = 0; double acc = 0; int sx = 0, sy = 0; uint32_t rnd = 1;
    const uint64_t END = 1650 * 750 * 5 / 2;
    while (pc < END) {
        if (ns <= np) {
            ns += hs; d->src_clk ^= 1;
            if (d->src_clk) {
                sc++; d->src_rst = sc < 20; d->src_ce = (sc & 7) == 0; d->aud_sample_valid = 0;
                if (d->src_ce && !d->src_rst) { d->src_de = sx < 320 && sy < 200; d->src_vs = sy >= 210 && sy < 214; d->src_rgb = d->src_de ? (sx * 0x10203 ^ sy * 0x50301) & 0xffffff : 0; if (++sx >= 400) { sx = 0; if (++sy >= 225) sy = 0; } }
                if (!d->src_rst && sc > 2000) { acc += 48000.0 / (src_mhz * 1e6); if (acc >= 1) { acc -= 1; rnd = rnd * 1664525u + 1013904223u; uint32_t l = rnd >> 8; rnd = rnd * 1664525u + 1013904223u; uint32_t r = rnd >> 8; d->aud_sample_valid = 1; d->aud_sample_l = l; d->aud_sample_r = r; IL.push_back(l); IR.push_back(r); } }
            }
        } else {
            np += hp; d->pix_clk ^= 1;
            if (d->pix_clk) { pc++; d->pix_rst = pc < 20; if (pc > 100) D.sym(d->symbols); }
        }
        d->eval();
    }
    size_t o = 0, m = D.L.size(); while (o < 40 && o < IL.size() && m && IL[o] != D.L[0]) o++; long diff = 0; for (size_t i = 0; i < m; i++) if (i + o >= IL.size() || D.L[i] != IL[i + o] || D.R[i] != IR[i + o]) diff++;
    if (diff) bad("samples differ from the ones put in", diff, m); if (m + 40 < IL.size()) bad("samples are missing", m, IL.size());
    double secs = END / (pix_mhz * 1e6); if (m < 0.98 * 48000 * secs) bad("too few samples", m, long(48000 * secs));
    if (D.N != 6144) bad("N", D.N); for (size_t i = 2; i < D.cts.size(); i++) if (std::abs(D.cts[i] - 74250) > 60) bad("CTS", D.cts[i], i);
    double acrs = D.acr > 1 ? (D.acr - 1) / ((D.last_acr - D.first_acr) / (pix_mhz * 1e6)) : 0; if (acrs < 900 || acrs > 1100) bad("clock packets per second (6144 at 48 kHz: 1000)", long(acrs));
    if (D.types[0x82] < 2 || D.types[0x84] < 2) bad("info frames missing (AVI, audio)", D.types[0x82], D.types[0x84]); if (D.blocks < 3) bad("channel status blocks", D.blocks); if (D.lines < 1500) bad("active lines", D.lines);
    std::printf("HDMI decoded: %ld lines, %ld data islands; packets:", D.lines, D.islands); for (auto &t : D.types) std::printf(" %02Xh x %ld", t.first, t.second);
    std::printf("\n  %zu samples of %zu put in, first is number %zu, %ld differ; N %ld, CTS %ld, %.0f clock packets a second, %ld channel status blocks, %ld horizontal syncs of 40\n", m, IL.size(), o, diff, D.N, D.cts.empty() ? 0 : D.cts.back(), acrs, D.blocks, D.hs_ok);
    std::printf(errs ? "=== %ld ERRORS ===\n" : "=== HDMI AUDIO AND PACKETS RIGHT ===\n", errs); return errs != 0;
}
