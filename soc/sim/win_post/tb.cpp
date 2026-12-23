// Random register settings, writes and reads through the window at A0000h (planes, chain 4, odd/even, text, banks, every write and read mode, registers in its place)
// the linear frame buffer and the engine's registers (whole drawing commands, with pixels from the processor): the card that gets posted writes has to give the same answers and the same 4 MB of video memory as the one that gets every
// access with its handshake.   tb_win_post <rounds> <seed> [accesses]
#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <vector>
static Vtop* d; static std::mt19937 R; static uint32_t rr(uint32_t a, uint32_t b) { return a + R() % (b - a + 1); }
struct Op { int t; uint32_t a, d; int be, w, gap; }; enum { WR, RD, OUT, IN, IDLE };
static std::vector<Op> O; static std::vector<uint64_t> M[2]; static uint64_t cyc, n_post, n_lin, n_vga, n_lfb, n_eng, n_cmd, n_req, n_full;
struct Port { int u; size_t i; bool busy; int gap; std::vector<uint32_t> r; int vrw, room, over; } P[2];
static void drive(Port& p) {                                         // one clock of one processor port: from the outputs before the edge to the inputs after it
    int u = p.u; bool ack = d->ack >> u & 1; if (u) d->lfb_v = 0;
    if (p.busy) { if (!ack) return; if (O[p.i].t == IDLE && d->rdata[u] & 0x200) { d->req = d->req & ~(1 << u); p.busy = false; p.gap = 3; return; } p.r.push_back(O[p.i].t == RD || O[p.i].t == IN ? d->rdata[u] : 0); p.gap = O[p.i].t == OUT || O[p.i].t == IN ? 8 : 0; p.busy = false; p.i++; d->req = d->req & ~(1 << u); }
    if (p.i >= O.size()) return; Op& o = O[p.i]; if (p.gap > 0) { p.gap--; return; } if (o.gap > 0 && u) { o.gap--; return; }
    if (u && o.t == WR) { bool win = (o.a >> 17) == 5 && d->win_en, lfb = d->lfb_en && (o.a >> 22) == (d->lfb_tag >> 2u), eng = d->eng_en && (o.a >> 16) == ((d->lfb_tag >> 6u) << 10 | 0x100u) && (o.a >> 8 & 255) != 0x83 && (o.a >> 7 & 0x1ff) != 0x103;
        if (win || lfb || eng) { if (!d->lfb_rdy) { n_full++; return; } d->lfb_v = 1; d->lfb_win = win; d->lfb_eng = eng; d->lfb_addr = o.a >> 2 & 0xfffff; d->lfb_wdata = o.d; d->lfb_be = o.be; p.r.push_back(0); p.i++; n_post++; (eng ? n_eng : lfb ? n_lfb : d->lin && !(o.a & 0x10000) ? n_lin : n_vga)++; return; } }
    if (u) n_req++;
    p.busy = true; d->req = d->req | 1 << u; d->is_io = (d->is_io & ~(1 << u)) | (o.t == OUT || o.t == IN) << u; d->we = (d->we & ~(1 << u)) | (o.t == WR || o.t == OUT) << u; d->addr[u] = o.a; d->io_width[u] = o.w; d->be[u] = o.be; d->wdata[u] = o.d; }
static bool memory(Port& p) {                                        // video memory past the first megabyte and the copy of the first one
    int u = p.u; bool ok = true;
    if (d->vm_go >> u & 1) { uint64_t& q = M[u][d->vm_row[u]]; for (int b = 0; b < 8; b++) if (d->vm_be[u] >> b & 1) q = (q & ~(255ull << (8 * b))) | (d->vm_wd[u] & (255ull << (8 * b))); if (!(d->vm_room >> u & 1) && ++p.over > 8) ok = false; }
    d->vr_done = d->vr_done & ~(1 << u); if (d->vr_req >> u & 1) { if (p.vrw < 0) p.vrw = rr(3, 40); else if (p.vrw-- == 0) { d->vr_q[u] = M[u][d->vr_row[u]]; d->vr_done = d->vr_done | 1 << u; p.vrw = -100000; } } else p.vrw = -1;
    if (p.room > 0) p.room--; else { bool on = d->vm_room >> u & 1; if (on && R() % 200) return ok; p.room = on ? rr(1, 60) : rr(1, 300); p.over = 0; d->vm_room = d->vm_room ^ 1 << u; } return ok; }
static bool lfbon;
static void idx(int port, int i, int v) { O.push_back({ OUT, uint32_t(port), uint32_t(v << 8 | i), 0, 1, 0 }); }
static void setmode() {                                              // a state that programs use, then random changes
    int k = rr(0, 9); bool c4 = k < 4, text = k == 9; O.push_back({ OUT, 0x3c2, 0x63, 0, 0, 0 }); O.push_back({ OUT, 0x3c3, 1, 0, 0, 0 }); idx(0x3d4, 0x38, 0x48); idx(0x3d4, 0x39, 0xa5);
    idx(0x3c4, 2, text ? 3 : rr(0, 2) ? 15 : rr(0, 15)); idx(0x3c4, 4, c4 ? 0x0e : text ? 2 : 6); idx(0x3ce, 0, 0); idx(0x3ce, 1, 0); idx(0x3ce, 3, 0); idx(0x3ce, 4, rr(0, 3)); idx(0x3ce, 5, c4 ? 0x40 : text ? 0x10 : 0); idx(0x3ce, 6, text ? 0x0e : 5); idx(0x3ce, 8, 0xff);
    idx(0x3d4, 0x31, rr(0, 1) ? 9 : 0); idx(0x3d4, 0x3a, rr(0, 1) ? 0x10 : 0); idx(0x3d4, 0x53, 8); idx(0x3d4, 0x40, 1); lfbon = rr(0, 4) == 0; idx(0x3d4, 0x58, lfbon ? 0x13 : 0); idx(0x3d4, 0x6a, rr(0, 3) ? rr(0, 63) : rr(0, 127)); idx(0x3d4, 0x59, 0xe0); }
static void change() {
    switch (rr(0, 15)) { case 0: case 1: case 2: idx(0x3d4, 0x6a, rr(0, 9) ? rr(0, 63) : rr(64, 127)); break; case 3: case 4: case 5: idx(0x3c4, 2, rr(0, 3) ? 1 << rr(0, 3) : rr(0, 15)); break; case 6: idx(0x3ce, 8, rr(0, 1) ? 255 : R() & 255); break; case 7: idx(0x3ce, 5, (rr(0, 1) ? 0x40 : 0) | (rr(0, 1) ? 0 : rr(0, 3)) | (rr(0, 3) ? 0 : 8) | (rr(0, 5) ? 0 : 0x10)); break;
        case 8: idx(0x3ce, 3, rr(0, 1) ? 0 : rr(0, 31)); break; case 9: idx(0x3ce, 1, rr(0, 1) ? 0 : rr(0, 15)); idx(0x3ce, 0, rr(0, 15)); break; case 10: idx(0x3ce, 6, rr(0, 1) ? 5 : rr(0, 3) << 2 | 1); break; case 11: idx(0x3c4, 4, rr(0, 7) << 1); break; case 12: O.push_back({ OUT, uint32_t(0x3c4 + (rr(0, 2) ? 10 : 0)), uint32_t(rr(0, 8)), 0, 0, 0 }); break;
        case 13: idx(0x3d4, 0x35, rr(0, 15)); idx(0x3d4, 0x51, rr(0, 3) << 2); break; case 14: O.push_back({ OUT, 0x3c2, uint32_t(rr(0, 3) ? 0x63 : 0x61), 0, 0, 0 }); break; case 15: if (rr(0, 3) == 0) idx(0x3d4, 0x53, rr(0, 1) ? 0x18 : 8); else if (rr(0, 2) == 0) idx(0x3d4, 0x58, rr(0, 1) ? 0x13 : 0); else idx(0x3d4, 0x31, rr(0, 15)); break; } }
static void er(int port, int v) { O.push_back({ WR, 0xe1000000u + (port & ~3), uint32_t(v & 0xffff) << (8 * (port & 2)), port & 2 ? 12 : 3, 0, rr(0, 7) ? 0 : rr(0, 9) }); }
static void command() {                                              // a rectangle or line of the engine, 8 bits a pixel, maybe with data from the processor; then until it is idle
    int w = rr(1, 40), h = rr(1, 6), cpu = rr(0, 3) == 0, op = cpu ? 2 : rr(0, 4) ? 2 : 1; static const int MIX[] = { 7, 5, 11, 12, 0, 2 }; n_cmd++;
    er(0xaae8, 0xffff); er(0xaee8, 0xffff); er(0xbee8, 0xa000); er(0xbee8, 0xe000); er(0xbee8, 0x1000); er(0xbee8, 0x2000); er(0xbee8, 0x3fff); er(0xbee8, 0x4fff);
    er(0xa6e8, R() & 0xffff); er(0xa2e8, R() & 0xffff); er(0xbae8, (cpu ? 0x40 : 0x20) | MIX[rr(0, 5)]); er(0xb6e8, MIX[rr(0, 5)]); er(0x86e8, rr(0, 900)); er(0x82e8, rr(0, 700)); er(0x96e8, w - 1); er(0xbee8, h - 1);
    if (op == 1) { er(0x8ae8, 2 * rr(0, w)); er(0x8ee8, rr(0, 4095)); er(0x92e8, rr(0, 4095)); }
    er(0x9ae8, op << 13 | (cpu ? 0x100 : 0) | 0xb1 | (cpu ? 0x400 : 0) | (op == 1 && rr(0, 1) ? 4 : 0));
    if (cpu) for (int i = 0; i < (w + 3) / 4 * h; i++) O.push_back({ WR, 0xe1000000u + 4 * rr(0, 255), uint32_t(R()), 15, 0, 0 });
    if (rr(0, 3) == 0) { O.push_back({ IN, 0x3c5, 0, 0, 0, 0 }); } O.push_back({ IDLE, 0xe1009ae8, 0, 3, 0, 0 }); }
static void program(int n) {
    O.clear(); setmode(); uint32_t base = 0xa0000, hot = rr(0, 0x3fff) << 2; bool old = false;
    while (int(O.size()) < n) {
        int k = rr(0, 99), g = rr(0, 3) ? 0 : rr(0, 12); if (rr(0, 60) == 0) hot = rr(0, 0x3fff) << 2; if (rr(0, 150) == 0) setmode(); if (rr(0, 40) == 0) base = rr(0, 6) ? 0xa0000 : 0xb0000 + 0x8000 * rr(0, 1);
        uint32_t a = base + (hot + 4 * rr(0, 15)) % (base == 0xa0000 ? 0x10000 : 0x8000); static const int B[] = { 1, 2, 4, 8, 3, 12, 6, 15, 15, 15, 7, 14 };
        if (k < 3) change(); else if (k < 10 && !old && rr(0, 1)) command();
        else if (k < 6) { O.push_back({ IN, 0x3c5, 0, 0, 0, g }); if (rr(0, 1)) O.push_back({ IN, 0x3cf, 0, 0, 0, g }); if (rr(0, 1)) O.push_back({ IN, 0x3d5, 0, 0, 0, g }); }
        else if (k < 18) O.push_back({ RD, a, 0, B[rr(0, 11)], 0, g });
        else if (k < (lfbon ? 60 : 20)) O.push_back({ rr(0, 3) ? WR : RD, 0xe0000000 + (rr(0, 3) << 20 | rr(0, 1) << 16 | hot) + 4 * rr(0, 15), uint32_t(R()), 15, 0, g });
        else if (k < 55) O.push_back({ WR, a, uint32_t(R()), B[rr(0, 11)], 0, g });
        else { int m = rr(2, 40), st = rr(0, 5) ? 4 : rr(1, 80) * 4, be = B[rr(0, 11)]; bool lf = lfbon && rr(0, 3); uint32_t lb = 0xe0000000 + (rr(0, 3) << 20 | rr(0, 1) << 16);
            for (int i = 0; i < m; i++) O.push_back({ WR, lf ? lb + (hot + i * st) % 0x10000 : base + ((a - base) + i * st) % (base == 0xa0000 ? 0x10000 : 0x8000), uint32_t(R()), be, 0, rr(0, 9) ? 0 : g }); } }
    // the engine's registers in place of the window: only its pixel transfer area, nothing that draws
    for (auto& o : O) { if (o.t == OUT && (o.d & 255) == 0x53 && o.a == 0x3d4) old = (o.d >> 8 & 0x10) != 0; if (old && o.a >> 24 == 0xe1) { o.t = IN; o.a = 0x3c5; } if (old && o.t == WR && o.a >= 0xa0000 && o.a < 0xc0000) o.a = 0xa0000 | (o.a & 0x7ffc); if (old && o.t == RD && o.a < 0xc0000) o.a = 0xb8000 | (o.a & 0x7ffc); } }
int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv); int rounds = argc > 1 ? std::atoi(argv[1]) : 20, seed = argc > 2 ? std::atoi(argv[2]) : 1, n = argc > 3 ? std::atoi(argv[3]) : 4000; R.seed(seed); d = new Vtop; for (auto& m : M) m.assign(1 << 19, 0); d->vm_room = 3; d->rst = 1; uint64_t ops = 0;
    auto edge = [&]() { d->clk = 1; d->eval(); d->clk = 0; d->eval(); cyc++; }; d->eval(); for (int i = 0; i < 8; i++) edge(); d->rst = 0; for (int i = 0; i < 40; i++) edge();
    for (int k = 0; k < rounds; k++) {
        program(n); for (int u = 0; u < 2; u++) P[u] = { u, 0, false, 0, {}, -1, 0, 0 }; uint64_t t0 = cyc; int idle = 0;
        while (idle < 400) { bool ok = memory(P[0]) & memory(P[1]); if (!ok) { std::printf("round %d: more than 8 writes after vm_room fell\n", k); return 1; } drive(P[0]); drive(P[1]); if (d->fill > 32) { std::printf("round %d: the write queue overflows\n", k); return 1; } edge();
            idle = P[0].i >= O.size() && P[1].i >= O.size() ? idle + 1 : 0; if (cyc - t0 > uint64_t(n) * 2000) { std::printf("round %d: HANG, accesses %zu and %zu of %zu\n", k, P[0].i, P[1].i, O.size()); return 1; } }
        ops += O.size(); size_t s = 0;
        for (size_t i = 0; i < O.size(); i++) if (O[i].t != IDLE && P[0].r[i] != P[1].r[i]) { uint32_t m = 0; for (int b = 0; b < 4; b++) if (O[i].t == IN ? b == 0 : O[i].be >> b & 1) m |= 255u << (8 * b); if ((P[0].r[i] ^ P[1].r[i]) & m) { std::printf("round %d access %zu: %s %05x be %x gives %08x, expected %08x\n", k, i, O[i].t == RD ? "read" : "in", O[i].a, O[i].be, P[1].r[i], P[0].r[i]); return 1; } }
        for (size_t i = 0; i < M[0].size(); i++) if (M[0][i] != M[1][i]) { if (!s++) std::printf("round %d: video memory %06zx: %016llx, expected %016llx\n", k, i * 8, (unsigned long long)M[1][i], (unsigned long long)M[0][i]); } if (s) { std::printf("%zu rows differ\n", s); return 1; } }
    std::printf("%llu accesses equal: %llu posted (%llu bank writes, %llu for the VGA, %llu linear, %llu for the engine in %llu commands), %llu with a handshake, %llu clocks, %llu waits for room\n", (unsigned long long)ops, (unsigned long long)n_post, (unsigned long long)n_lin, (unsigned long long)n_vga, (unsigned long long)n_lfb, (unsigned long long)n_eng, (unsigned long long)n_cmd, (unsigned long long)n_req, (unsigned long long)cyc, (unsigned long long)n_full);
    if (n_lin < ops / 50 || n_vga < ops / 50 || n_lfb < ops / 400 || n_eng < ops / 100) { std::printf("too few posted writes of one kind\n"); return 1; } return 0; }
