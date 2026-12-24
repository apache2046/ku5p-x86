// tb <n> <seed>: n random operand pairs per operation; every output of both units has to be equal. Prints the mean latency.
// Then sequences of sine and cosine of the same operand (FSINCOS, FPTAN), with other operations and aborted ones between them.
#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <random>
static std::mt19937_64 R; static Vtop* d;
struct F { uint64_t m; uint16_t se; }; static uint64_t rr(uint64_t a, uint64_t b) { return a + R() % (b - a + 1); }
static F mk(int s, int e, uint64_t m) { return F{ m, uint16_t((s << 15) | (e & 0x7fff)) }; }
static F rnd(int op, int which) { int k = rr(0, 99); int s = R() & 1; uint64_t m = R() | 1ull << 63; int t = rr(0, 9); if (t == 0) m = 1ull << 63; else if (t == 1) m = ~0ull; else if (t == 2) m = 1ull << 63 | rr(0, 0xffff); else if (t == 3) m = ~0ull << rr(0, 40) | 1ull << 63; else if (t == 4) m = (R() << 40) | 1ull << 63;
    if (k < 2) return mk(s, 0, R() >> rr(1, 63)); if (k < 3) return mk(s, 0x7fff, 1ull << 63); if (k < 4) return mk(s, 0x7fff, R() | 3ull << 62); if (k < 5) return mk(s, 0, 0); if (k < 8) return mk(s, rr(1, 0x7ffe), m);
    int lo, hi; switch (op) { case 0: case 1: lo = -20; hi = which ? 20 : 90; break; case 2: case 3: lo = -45; hi = rr(0, 3) ? 12 : 66; break; case 4: lo = -45; hi = 45; break; case 5: lo = -85; hi = -1; break; case 6: s = rr(0, 20) == 0; lo = -40; hi = 40; if (rr(0, 3) == 0) { int z = rr(0, 1); return mk(s, z ? 16383 : 16382, z ? (1ull << 63 | R() >> rr(8, 62)) : ~(R() >> rr(2, 62))); } break; default: lo = -90; hi = rr(0, 3) ? 1 : 70; if (rr(0, 1)) s = 0; break; }
    return mk(s, 16383 + lo + int(rr(0, hi - lo)), m); }
static void tick() { d->clk = 0; d->eval(); d->clk = 1; d->eval(); }
static void put(VlWide<3>& v, F f) { v[0] = uint32_t(f.m); v[1] = uint32_t(f.m >> 32); v[2] = f.se; }
static const char* N[] = { "FPREM", "FPREM1", "FSIN", "FCOS", "FPATAN", "F2XM1", "FLOG2", "FLOG2P1" }; static long bad = 0;
// one operation on both units; stop > 0: abort after so many clocks
static bool run(int op, F a, F b, long stop, long& l0, long& l1) { d->op = op; put(d->fa, a); put(d->fb, b); d->start = 1; tick(); d->start = 0; bool x0 = false, x1 = false; uint32_t o0[9], o1[9]; l0 = l1 = 0;
    for (long c = 1; !(x0 && x1); c++) { if (stop && c == stop) { d->stop = 1; tick(); d->stop = 0; for (int i = rr(0, 3); i; i--) tick(); return true; } tick();
        if (c > 20000) { std::printf("HANG %s %04x%016llx %04x%016llx (%d %d)\n", N[op], a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m, x0, x1); std::exit(1); }
        if (d->d0 && !x0) { x0 = true; l0 = c; bool q = d->nr0; o0[0] = q; o0[1] = d->c0; for (int j = 0; j < 3; j++) { o0[2 + j] = q ? 0 : d->r0[j]; o0[5 + j] = q ? d->g0[j] : 0; } o0[8] = q ? (d->s0 << 16 | d->e0) : 0; }
        if (d->d1 && !x1) { x1 = true; l1 = c; bool q = d->nr1; o1[0] = q; o1[1] = d->c1; for (int j = 0; j < 3; j++) { o1[2 + j] = q ? 0 : d->r1[j]; o1[5 + j] = q ? d->g1[j] : 0; } o1[8] = q ? (d->s1 << 16 | d->e1) : 0; } }
    for (int j = 0; j < 9; j++) if (o0[j] != o1[j]) { if (bad++ < 8) std::printf("DIFF %s a=%04x%016llx b=%04x%016llx field %d: ref %08x new %08x\n", N[op], a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m, j, o0[j], o1[j]); return false; }
    return true; }
int main(int argc, char** argv) { Verilated::commandArgs(argc, argv); int n = argc > 1 ? std::atoi(argv[1]) : 5000; R.seed(argc > 2 ? std::atoll(argv[2]) : 1); d = new Vtop; d->rst = 1; d->start = d->stop = 0; for (int i = 0; i < 4; i++) tick(); d->rst = 0; tick();
    for (int op = 0; op < 8; op++) { double c0 = 0, c1 = 0; long full = 0; for (int i = 0; i < n; i++) { long l0, l1; run(op, rnd(op, 0), rnd(op, 1), 0, l0, l1); if (l0 > 100) c0 += l0, c1 += l1, full++; }
        std::printf("%-8s %d operand pairs; computed cases: ref %6.0f cycles, new %6.0f cycles (%.1fx)\n", N[op], n, c0 / full, c1 / full, c0 / c1); }
    F x{ 1ull << 63, 16383 }; double c1 = 0; long full = 0, last = -1;
    for (int i = 0; i < 4 * n; i++) { int k = rr(0, 19); long l0, l1;
        if (k < 13) { int op = last >= 0 && rr(0, 3) ? 5 - last : rr(2, 3); if (last < 0 || rr(0, 9) == 0) x = rnd(op, 0); run(op, x, rnd(op, 1), k == 0 ? rr(1, 200) : 0, l0, l1); if (last == 5 - op && l0 > 500) c1 += l1, full++; last = k ? op : -1; }
        else if (k < 16) { x = rnd(2, 0); last = -1; }                                        // a new operand
        else { int op = rr(0, 7); run(op, rr(0, 1) ? x : rnd(op, 0), rnd(op, 1), k == 19 ? rr(1, 200) : 0, l0, l1); last = rr(0, 1) ? last : -1; } }
    std::printf("the second one of a sine and cosine pair: %.1f cycles (%ld of %d operations)\n", c1 / full, full, 4 * n);
    std::printf("%ld differences\n", bad); return bad != 0; }
