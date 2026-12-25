// trans <operands per instruction> <seed> [instruction 0..7 | -1] : rtl/x87_trans.sv against exact values.
// Reference: fixed point numbers with 64 + 320 bits and series of its own (nothing from tools/x87_trans_gen.py); FPREM with integers; special operands from the
// tables of the manual. For each instruction: the largest error of the sum before the rounding and of the result rounded to nearest, in units of the last place of
// the 64 bit result, wrong roundings, clocks from start to done. The other rounding modes have to be right if the exact value is not within 0.01 units of a number of
// 64 bits, and always where it is just below one by nature (cosine next to 1, sine and arc tangent of small numbers: a cosine must never be above 1). Then: runs of neighbouring operands where the functions are flat (the results must not go back),
// and random sequences with pairs of sine and cosine, aborts and short pauses, where every result is compared, too.
#include "Vtrans_wrap.h"
#include "verilated.h"
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>
typedef unsigned __int128 u128; typedef uint64_t u64; typedef int64_t i64;
static std::mt19937_64 R; static u64 rr(u64 a, u64 b) { return a + R() % (b - a + 1); }

// ---------------------------------------------------------------- numbers: two's complement, w[5] integer part
enum { N = 6, FB = 64 * (N - 1) };
struct Fx { u64 w[N]; };
static Fx zero() { Fx r; std::memset(&r, 0, sizeof r); return r; }
static Fx num(i64 v) { Fx r = zero(); r.w[N - 1] = u64(v); return r; }
static bool neg(const Fx& a) { return a.w[N - 1] >> 63; }
static bool isz(const Fx& a) { for (u64 x : a.w) if (x) return false; return true; }
static Fx operator+(const Fx& a, const Fx& b) { Fx r; u64 c = 0; for (int i = 0; i < N; i++) { u128 t = u128(a.w[i]) + b.w[i] + c; r.w[i] = u64(t); c = u64(t >> 64); } return r; }
static Fx operator-(const Fx& a) { Fx r; u64 c = 1; for (int i = 0; i < N; i++) { u128 t = u128(~a.w[i]) + c; r.w[i] = u64(t); c = u64(t >> 64); } return r; }
static Fx operator-(const Fx& a, const Fx& b) { return a + -b; }
static Fx mag(const Fx& a) { return neg(a) ? -a : a; }
static bool less(const Fx& a, const Fx& b) { return neg(a - b); }                                                        // (no overflow here)
static Fx umul(const Fx& a, const Fx& b) { u64 t[2 * N] = {}; for (int i = 0; i < N; i++) { u64 c = 0; for (int j = 0; j < N; j++) { u128 x = u128(a.w[i]) * b.w[j] + t[i + j] + c; t[i + j] = u64(x); c = u64(x >> 64); } t[i + N] = c; } Fx r; for (int i = 0; i < N; i++) r.w[i] = t[i + N - 1]; return r; }
static Fx operator*(const Fx& a, const Fx& b) { Fx r = umul(mag(a), mag(b)); return neg(a) != neg(b) ? -r : r; }
static Fx divs(const Fx& a, u64 d) { bool s = neg(a); Fx x = mag(a), r; u64 m = 0; for (int i = N - 1; i >= 0; i--) { u128 t = u128(m) << 64 | x.w[i]; r.w[i] = u64(t / d); m = u64(t % d); } return s ? -r : r; }
static Fx shl(const Fx& a, int n) { Fx r = zero(); int k = n / 64, b = n % 64; for (int i = N - 1; i >= k; i--) { r.w[i] = a.w[i - k] << b; if (b && i - k - 1 >= 0) r.w[i] |= a.w[i - k - 1] >> (64 - b); } return r; }
static Fx shr(const Fx& a, int n) { if (n < 0) return shl(a, -n); Fx r = zero(); if (n >= 64 * N) return r; int k = n / 64, b = n % 64; for (int i = 0; i + k < N; i++) { r.w[i] = a.w[i + k] >> b; if (b && i + k + 1 < N) r.w[i] |= a.w[i + k + 1] << (64 - b); } return r; }   // a >= 0
static int top(const Fx& a) { for (int i = N - 1; i >= 0; i--) if (a.w[i]) return 64 * i + 63 - __builtin_clzll(a.w[i]) - FB; return -9999; }     // exponent of the leading bit (a >= 0)
static Fx quot(const Fx& a, const Fx& b) { Fx x = mag(a), y = mag(b), q = zero(), r = zero(); for (int i = top(x) + 2 * FB; i >= 0; i--) { int p = i - FB; r = shl(r, 1); if (p >= 0) r.w[0] |= x.w[p / 64] >> (p % 64) & 1; if (!less(r, y)) { r = r - y; q.w[i / 64] |= 1ull << (i % 64); } } return neg(a) != neg(b) ? -q : q; }   // schoolbook, one bit a step
static double dbl(const Fx& a) { bool s = neg(a); Fx x = mag(a); double r = 0; for (int i = 0; i < N; i++) r = r / 18446744073709551616.0 + double(x.w[i]); return s ? -r : r; }
static Fx root(const Fx& a) { Fx x; double d = std::sqrt(dbl(a)); x = zero(); x.w[N - 1] = u64(d); x.w[N - 2] = u64((d - std::floor(d)) * 18446744073709551616.0); for (int i = 0; i < 5; i++) x = shr(x + quot(a, x), 1); return x; }

static Fx PI2, TWOPI_, LN2, RLN2, IF[90], IO[90], ATT[17], LNT[17];                                                      // pi/2, 2/pi, ln 2, 1/ln 2, 1/n!, 1/(2n + 1), atan(i/16), ln(1 + i/16)
static Fx oddser(const Fx& x, int s, int n) { Fx y = x * x, r = IO[n]; for (int i = n - 1; i >= 0; i--) { Fx t = r * y; r = s < 0 ? IO[i] - t : IO[i] + t; } return r * x; }                    // x -+ x^3/3 + x^5/5 ..
static Fx atan_slow(Fx x) { int k = 0; while (top(x) >= -6) { x = quot(x, num(1) + root(num(1) + x * x)); k++; } return shl(oddser(x, -1, 34), k); }
static void constants() { IF[0] = num(1); for (int i = 1; i < 90; i++) IF[i] = divs(IF[i - 1], i); for (int i = 0; i < 90; i++) IO[i] = divs(num(1), 2 * i + 1);
    PI2 = shl(atan_slow(num(1)), 1); TWOPI_ = quot(num(1), PI2); Fx s = zero(), t = divs(num(2), 3); for (int i = 0; i < 220; i++) { s = s + divs(t, 2 * i + 1); t = divs(t, 9); } LN2 = s; RLN2 = quot(num(1), LN2);  // ln 2 = 2 atanh(1/3)
    for (int i = 0; i <= 16; i++) { ATT[i] = i ? atan_slow(shr(num(i), 4)) : zero(); Fx z = divs(num(i), 32 + i), u = shl(z, 1), y = z * z, a = zero(); for (int k = 0; k < 260; k++) { a = a + divs(u, 2 * k + 1); u = u * y; } LNT[i] = a; } }
static void sincos(const Fx& r, Fx& s, Fx& c) { Fx y = r * r; int n = 74; c = IF[n]; s = IF[n + 1]; for (n -= 2; n >= 0; n -= 2) { c = IF[n] - c * y; s = IF[n + 1] - s * y; } s = s * r; }

// ---------------------------------------------------------------- exact values: v * 2^e
struct V { Fx v; int e; };
struct F { u64 m; int se; }; static F mk(int s, int e, u64 m) { return F{ m, (s << 15) | (e & 0x7fff) }; }
static int sg(F a) { return a.se >> 15; } static int xp(F a) { return a.se & 0x7fff; }
static void norm(F a, u64& m, int& e) { m = a.m; e = (xp(a) ? xp(a) : 1) - 16383; while (m && !(m >> 63)) m <<= 1, e--; }     // m * 2^(e - 63)
static Fx frac(u64 m, int k) { Fx r = zero(); r.w[N - 2] = m; return shr(r, k - 64); }                                      // m * 2^-k, k >= 64
static V trig(int op, F a, int* near) { u64 m; int e; norm(a, m, e); Fx x = zero(); if (e >= 0) { x.w[N - 1] = m >> (63 - e); x.w[N - 2] = e < 63 ? m << (e + 1) : 0; } else x = frac(m, 63 - e);
    // quadrant: x * 2/pi with the integer part of 63 bits
    Fx t = umul(x, TWOPI_) + shr(num(1), 1); u64 k = t.w[N - 1]; Fx kk = zero(); kk.w[N - 1] = k; Fx r = x - umul(kk, PI2), s, c; if (near) *near = top(mag(r)); sincos(r, s, c); int q = k & 3; Fx v;
    if (op == 2) { v = q & 1 ? c : s; if (q & 2) v = -v; if (sg(a)) v = -v; } else { v = q & 1 ? s : c; if (q == 1 || q == 2) v = -v; } return V{ v, 0 }; }
static V atan2x(F y, F x) { u64 my, mx; int ey, ex; norm(y, my, ey); norm(x, mx, ex); bool sw = ey > ex || (ey == ex && my > mx); u64 n = sw ? mx : my, d = sw ? my : mx; int ed = sw ? ey - ex : ex - ey; bool pos = !sg(x);
    Fx q0 = quot(frac(n, 64), frac(d, 64)), v; if (ed > 110) { Fx u = zero(); u.w[0] = 1; v = q0 - u; if (!sw && pos) return V{ sg(y) ? -v : v, -ed }; v = shr(q0, ed); }        // (atan q = q (1 - q^2/3): less than q, by less than 2^-220 of it)
    else { Fx q = shr(q0, ed); int i = int(q.w[N - 1] * 16 + (q.w[N - 2] >> 60)); Fx c = shr(num(i), 4), t = quot(q - c, num(1) + c * q); if (isz(q - c)) t = zero(); v = ATT[i] + oddser(t, -1, 42); }
    if (sw) v = pos ? PI2 - v : PI2 + v; else if (!pos) v = shl(PI2, 1) - v; return V{ sg(y) ? -v : v, 0 }; }
static V exp2m1(F a) { u64 m; int e; norm(a, m, e); Fx f = frac(m, 64), y = (e >= -300 ? shr(f, -(e + 1)) : zero()) * LN2; if (sg(a)) y = -y; int n = 80; Fx s = IF[n]; for (n--; n >= 1; n--) s = IF[n] + s * y; Fx v = s * LN2 * f; return V{ sg(a) ? -v : v, e + 1 }; }
static Fx lnm(const Fx& m) { int i = int(m.w[N - 2] >> 60); Fx c = num(1) + shr(num(i), 4); Fx s = quot(m - c, m + c); if (isz(m - c)) s = zero(); return LNT[i] + shl(oddser(s, 1, 36), 1); }                       // 1 <= m < 2
static V log2x(F a) { u64 m; int e; norm(a, m, e); return V{ num(e) + lnm(frac(m, 64) + frac(m, 64)) * RLN2, 0 }; }
static V log2p1(F a) { u64 m; int e; norm(a, m, e); Fx f = frac(m, 64);
    if (e < -110) { return V{ (sg(a) ? -f : f) * RLN2, e + 1 }; }                                                          // (log2(1 + a) = a / ln 2 (1 - a/2 ..): below 2^-110)
    if (e >= 0) { Fx s = shl(f, 1) + shr(num(1), e); int k = e; if (s.w[N - 1] >= 2) s = shr(s, 1), k++; return V{ num(k) + lnm(s) * RLN2, 0 }; }
    Fx s = shr(f, -(e + 1)); s = sg(a) ? num(1) - s : num(1) + s; int k = top(s); return V{ num(k) + lnm(shl(s, -k)) * RLN2, 0 }; }

// ---------------------------------------------------------------- the unit
static Vtrans_wrap* d; static u64 clk = 0;
static void tick() { d->clk = 0; d->eval(); d->clk = 1; d->eval(); clk++; }
static void put(VlWide<3>& v, F f) { v[0] = uint32_t(f.m); v[1] = uint32_t(f.m >> 32); v[2] = uint32_t(f.se); }
struct O { bool nr; F res; int cc, sgn, ex; u64 man; int grs; u64 smh, sml; int sx; bool sv; int lat; };
static const char* NM[] = { "FPREM", "FPREM1", "FSIN", "FCOS", "FPATAN", "F2XM1", "log2(x)", "log2(1+x)" };
static bool run(int op, F a, F b, O& o, int stop = 0) { d->op = op; put(d->fa, a); put(d->fb, b); d->start = 1; tick(); d->start = 0; o.sv = false; for (int i = 0; i < 3; i++) d->fa[i] = d->fb[i] = uint32_t(R());
    for (int c = 1;; c++) { if (d->sv) { o.sv = true; o.smh = u64(d->sm[3]) << 32 | d->sm[2]; o.sml = u64(d->sm[1]) << 32 | d->sm[0]; o.sx = int(d->sx << 15) >> 15; }
        if (d->done) { o.lat = c; o.nr = d->nr; o.cc = d->cc; o.res = F{ u64(d->res[1]) << 32 | d->res[0], int(d->res[2] & 0xffff) }; o.sgn = d->sg; o.ex = d->ex; u64 lo = u64(d->gr[1]) << 32 | d->gr[0]; o.man = u64(d->gr[2] & 7) << 61 | lo >> 3; o.grs = lo & 7; return true; }
        if (stop && c == stop) { d->stop = 1; tick(); d->stop = 0; return false; }
        if (c > 400) { std::printf("HANG %s %04x:%016llx %04x:%016llx\n", NM[op], a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m); std::exit(1); } tick(); } }
// rounding as in x87_fpu (rc: 0 nearest, 1 down, 2 up, 3 to zero)
static F round80(const O& o, int rc) { if (!o.nr) return o.res; int g = o.grs >> 2, s = (o.grs & 3) != 0; bool inc = rc == 0 ? g && ((o.man & 1) || s) : rc == 1 ? (g || s) && o.sgn : rc == 2 ? (g || s) && !o.sgn : false; u64 m = o.man + inc; int e = o.ex; if (inc && !m) m = 1ull << 63, e++; if (e >= 0x7fff) std::abort(); return mk(o.sgn, m >> 63 ? e : 0, m); }
// the exact value rounded to 64 bits 
static F exactly(const V& x, int rc) { Fx v = mag(x.v); bool s = neg(x.v); if (isz(v)) return mk(0, 0, 0); int t = top(v), e = t + x.e; Fx y = t >= 0 ? shr(v, t) : shl(v, -t); bool den = e < -16382; if (den) { int k = -16382 - e; if (k > 70) { y = zero(); y.w[0] = 1; } else y = shr(y, k); }
    u64 m = y.w[N - 1] << 63 | y.w[N - 2] >> 1; bool g = y.w[N - 2] & 1, st = false; for (int i = 0; i < N - 2; i++) st |= y.w[i] != 0; bool inc = rc == 0 ? g && (st || (m & 1)) : rc == 1 ? (g || st) && s : rc == 2 ? (g || st) && !s : false; int ee = den ? 1 : e + 16383; m += inc; if (inc && !m) m = 1ull << 63, ee++; return mk(s, m >> 63 ? ee : 0, m); }
// |(-1)^s (hi:lo) 2^k - x| in units of the last place of x (64 bits)
static double ulps(const V& x, u64 hi, u64 lo, int k, bool s) { Fx v = mag(x.v), z = zero(); int t = top(v), e = t + x.e, p = hi ? 127 - __builtin_clzll(hi) : lo ? 63 - __builtin_clzll(lo) : 0; if (p + k > e + 2 || p + k < e - 2) return 1e30; Fx y = t >= 0 ? shr(v, t) : shl(v, -t);      // 1 <= y < 2
    z.w[0] = lo; z.w[1] = hi; z = shl(z, FB + k - e); return std::fabs(dbl(s == neg(x.v) ? z - y : z + y)) * 9223372036854775808.0; }

// ---------------------------------------------------------------- operands
struct H { int e; u64 m; }; static const H HARD[] = {
#include "trans_hard.h"
};
static u64 man() { int t = int(rr(0, 11)); u64 m = R() | 1ull << 63; switch (t) { case 0: return 1ull << 63; case 1: return ~0ull; case 2: return 1ull << 63 | rr(0, 0xffff); case 3: return ~0ull - rr(0, 0xffff); case 4: return ~0ull << rr(0, 40) | 1ull << 63; case 5: return (R() << 40) | 1ull << 63; default: return m; } }
static F special(int s) { switch (rr(0, 12)) { case 10: return mk(s, 0, R() | 1ull << 63); case 11: return mk(s, rr(0, 1) ? 0x7fff : int(rr(16300, 16500)), R() >> 1); case 12: return mk(s, rr(0, 1) ? 0x7fff : int(rr(16300, 16500)), 0); case 0: return mk(s, 0, 0); case 1: return mk(s, 0x7fff, 1ull << 63); case 2: return mk(s, 0x7fff, R() | 3ull << 62); case 3: return mk(s, 0x7fff, (R() | 1ull << 63 | 1) & ~(1ull << 62)); case 4: case 5: return mk(s, 0, R() >> rr(1, 63)); case 6: return mk(s, 16383, 1ull << 63); default: return mk(s, int(rr(1, 0x7ffe)), man()); } }
static F around(u64 m, int e, int s) { i64 k = i64(rr(0, 40)) - 20; u64 n = m + u64(k); if (!(n >> 63)) n = m; return mk(s, e + 16383, n); }
static F fromx(const Fx& v, int s) { int t = top(v); Fx y = t >= 0 ? shr(v, t) : shl(v, -t); return around(y.w[N - 1] << 63 | y.w[N - 2] >> 1, t, s); }
static F operand(int op, int which, F other) { int k = int(rr(0, 99)), s = int(R() & 1); if (k < 4) return special(s);
    switch (op) {
    case 0: case 1: if (which) return rr(0, 3) ? mk(s, int(rr(16300, 16500)), man()) : mk(s, int(rr(1, 0x7ffe)), man()); { int x = xp(other) + int(rr(0, 9) < 7 ? i64(rr(0, 80)) - 4 : i64(rr(0, 700)) - 20); if (x < 0) x = 0; if (x > 0x7ffe) x = 0x7ffe; u64 m = man(); return mk(s, x, x ? m : m >> 1); }
    case 2: case 3: if (k < 12) { H h = HARD[rr(0, sizeof HARD / sizeof *HARD - 1)]; return mk(s, h.e + 16383, h.m); }
        if (k < 30) { Fx kk = num(i64(rr(1, k < 20 ? 64 : 1ull << rr(1, 40)))); return fromx(umul(kk, k & 1 ? PI2 : shr(PI2, 1)), s); }              // next to multiples of pi/4
        return mk(s, 16383 + int(k < 50 ? i64(rr(0, 8)) - 6 : k < 70 ? i64(rr(0, 47)) - 42 : rr(0, 64)), man());
    case 4: if (which || xp(other) < 200 || xp(other) > 32500) return rr(0, 9) ? mk(s, 16383 + int(rr(0, 12)) - 6, man()) : mk(s, int(rr(1, 0x7ffe)), man());
        if (k < 35) { u64 m; int e; norm(other, m, e); Fx q = divs(num(i64(2 * rr(0, 127) + (R() & 1))), 256); if (isz(q)) q = shr(num(1), 8); F r = fromx(frac(m, 64) * q, s); r.se = (r.se & 0x8000) | ((xp(r) + e + 1) & 0x7fff); return r; }      // quotient at the edge or in the middle of a table step
        return mk(s, xp(other) + int(k < 70 ? i64(rr(0, 20)) - 10 : i64(rr(0, 180)) - 90), k < 80 ? man() : other.m);
    case 5: if (k < 30) return fromx(divs(num(i64(rr(1, 511))), 512), s); return mk(s, 16383 - int(k < 70 ? rr(1, 12) : k < 95 ? rr(1, 90) : rr(1, 16383)), man());
    case 6: if (k < 24) return mk(0, 16383 + (k & 1 ? 0 : -1), k & 1 ? 1ull << 63 | R() >> rr(1, 62) : ~(R() >> rr(1, 62))); if (k < 50) { F r = fromx(num(1) + divs(num(i64(rr(0, 511))), 512), 0); r.se += int(rr(0, 6)) - 3; return r; } return mk(rr(0, 40) == 0, k < 90 ? 16383 + int(rr(0, 40)) - 20 : int(rr(1, 0x7ffe)), man());
    default: if (k < 16) { Fx v = num(1) + divs(num(i64(rr(0, 511))), 512); v = shr(v, int(rr(0, 3))) - num(1); if (isz(v)) v = shr(num(1), 9); return fromx(mag(v), neg(v)); } if (k < 22) return mk(1, 16382, ~(R() >> rr(1, 62))); return mk(s, 16383 + int(k < 60 ? i64(rr(0, 14)) - 12 : k < 78 ? i64(rr(0, 80)) - 78 : k < 88 ? i64(rr(0, 100)) : i64(rr(0, 16500)) - 16382), man()); } }

// ---------------------------------------------------------------- special operands (Intel SDM; true: the result is in w, condition codes in cc)
static bool nan_(F a) { return xp(a) == 0x7fff && (a.m << 1); } static bool inf_(F a) { return xp(a) == 0x7fff && a.m == 1ull << 63; } static bool zer_(F a) { return !xp(a) && !a.m; } static bool unsup(F a) { return xp(a) && !(a.m >> 63); } static F quiet(F a) { a.m |= 1ull << 62; return a; }
static bool rule(int op, F a, F b, F& w, int& cc) { const F IND = mk(1, 0x7fff, 3ull << 62), ONE = mk(0, 16383, 1ull << 63); const u64 P = 0xC90FDAA22168C235ull; cc = 0; bool two = op < 2 || op == 4; u64 ma; int ea; norm(a, ma, ea); int s = sg(a); if (unsup(a) || (two && unsup(b))) { w = IND; return true; }
    if (nan_(a) || (two && nan_(b))) { if (!two || !nan_(b)) w = quiet(a); else if (!nan_(a)) w = quiet(b); else w = (a.m << 1) >= (b.m << 1) ? quiet(a) : quiet(b); return true; }
    switch (op) {
    case 0: case 1: if (inf_(a) || zer_(b)) { w = IND; return true; } if (zer_(a) || inf_(b)) { w = a; return true; } return false;
    case 2: case 3: if (inf_(a)) { w = IND; return true; } if (zer_(a) || ea <= -40) { w = op == 2 ? a : ONE; return true; } if (ea >= 63) { w = a; cc = 4; return true; } return false;
    case 4: { int t = sg(b); if (zer_(b)) { w = s ? mk(t, 16384, P) : mk(t, 0, 0); return true; } if (zer_(a)) { w = mk(t, 16383, P); return true; } if (inf_(b)) { w = !inf_(a) ? mk(t, 16383, P) : s ? mk(t, 16384, 0x96CBE3F9990E91A8ull) : mk(t, 16382, P); return true; } if (inf_(a)) { w = s ? mk(t, 16384, P) : mk(t, 0, 0); return true; } return false; }
    case 5: if (zer_(a)) { w = a; return true; } if (inf_(a)) { w = s ? mk(1, 16383, 1ull << 63) : a; return true; } if (ea == 0 && ma == 1ull << 63) { w = s ? mk(1, 16382, 1ull << 63) : ONE; return true; } if (ea >= 0) { w = a; return true; } return false;
    case 6: if (zer_(a)) { w = mk(1, 0x7fff, 1ull << 63); return true; } if (s) { w = IND; return true; } if (inf_(a)) { w = a; return true; } if (ea == 0 && ma == 1ull << 63) { w = mk(0, 0, 0); return true; } return false;
    default: if (zer_(a)) { w = a; return true; } if (s && ea == 0 && ma == 1ull << 63) { w = mk(1, 0x7fff, 1ull << 63); return true; } if (s && (ea >= 0)) { w = IND; return true; } if (inf_(a)) { w = a; return true; } return false; } }
// FPREM / FPREM1: remainder and codes with integers
static F prem(int op, F a, F b, int& cc) { u64 ma, mb; int ea, eb; norm(a, ma, ea); norm(b, mb, eb); int D = ea - eb, s = sg(a); auto pack = [&](int s, u128 m, int lsb) { if (!m) return mk(s, 0, 0); int t = 0; while (!(m >> 63)) m <<= 1, t++; while (m >> 64) std::abort(); int e = lsb - t + 63 + 16383; if (e < 1) { m >>= 1 - e; e = 0; } return mk(s, e, u64(m)); }; cc = 0;
    if (D < -1 || (D < 0 && op == 0)) return pack(s, ma, ea - 63);
    if (D < 0) { if (ma > mb) { cc = 2; return pack(!s, 2 * u128(mb) - ma, ea - 63); } return pack(s, ma, ea - 63); }                      // 1/2 of the divisor < dividend < divisor
    int n = D < 64 ? D : 32 + D % 32; u128 r = ma; int q = 0; for (int i = 0; i <= n; i++) { if (i) r <<= 1; q = q << 1 & 7; if (r >= mb) r -= mb, q |= 1; } if (D >= 64) { cc = r ? 4 : 0; return pack(s, r, ea - n - 63); }
    if (op == 1 && (2 * r > mb || (2 * r == mb && (q & 1)))) r = mb - r, q = (q + 1) & 7, s = !s; if (!r) s = sg(a); cc = (q >> 1 & 1) << 3 | (q & 1) << 1 | q >> 2; return pack(s, r, eb - 63); }

static long bad = 0; struct St { long n = 0, calc = 0, wrong = 0; double es = 0, er = 0; long lsum = 0, lmin = 999, lmax = 0; F wa{}, wb{}; } st[8];
static void say(const char* t, int op, F a, F b, F g, F w) { if (bad++ < 12) std::printf("%s %s ST0 %04x:%016llx ST1 %04x:%016llx: %04x:%016llx want %04x:%016llx\n", t, NM[op], a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m, g.se, (unsigned long long)g.m, w.se, (unsigned long long)w.m); }
static bool same(F a, F b) { return a.m == b.m && a.se == b.se; }
static V value(int op, F a, F b) { return op < 4 ? trig(op, a, nullptr) : op == 4 ? atan2x(b, a) : op == 5 ? exp2m1(a) : op == 6 ? log2x(a) : log2p1(a); }
static void check(int op, F a, F b, const O& o, bool count = true) { F w; int cc; St& t = st[op]; if (count) t.n++;
    if (rule(op, a, b, w, cc)) { F g = round80(o, 0); if (!same(g, w) || o.cc != cc) say("SPECIAL", op, a, b, g, w); return; }
    if (op < 2) { w = prem(op, a, b, cc); F g = round80(o, 0); if (!same(g, w) || o.cc != cc) { say("REMAINDER", op, a, b, g, w); std::printf("   codes %x want %x\n", o.cc, cc); } if (count) { t.calc++; t.lsum += o.lat; t.lmin = std::min<long>(t.lmin, o.lat); t.lmax = std::max<long>(t.lmax, o.lat); } return; }
    V x = value(op, a, b); bool flat = isz(x.v); if (o.cc) say("CODES", op, a, b, round80(o, 0), exactly(x, 0));
    bool whole = op > 5 && !x.e; for (int i = 0; i < N - 1; i++) whole = whole && !x.v.w[i]; if (op == 7 && xp(a) > 16383 + 63) whole = false; if (o.nr && whole != !o.grs) say("INEXACT BIT", op, a, b, round80(o, 2), exactly(x, 2));
    bool below = (op == 2 || op == 3) ? xp(a) < 16383 - 36 : op == 4 && a.m == b.m && !sg(a) && xp(a) - xp(b) > 36;
    for (int rc = 0; rc < 4; rc++) { F g = round80(o, rc); w = exactly(x, rc); if (same(g, w)) continue; i64 df = i64(g.m - w.m); bool nb = g.se == w.se ? (df == 1 || df == -1) : ((g.se ^ w.se) & 0x8000) == 0 && ((xp(g) == xp(w) + 1 && g.m == 1ull << 63 && w.m == ~0ull) || (xp(w) == xp(g) + 1 && w.m == 1ull << 63 && (g.m == ~0ull || (!xp(g) && g.m == (1ull << 63) - 1)))); if (rc == 0) t.wrong++; if (!nb) { say("RESULT", op, a, b, g, w); break; }
        if (rc && g.m >> 63 && w.m >> 63) { double eg = ulps(x, 0, g.m, xp(g) - 16383 - 63, sg(g)), ew = ulps(x, 0, w.m, xp(w) - 16383 - 63, sg(w)); if (below || eg > 1.01 || std::min(eg, ew) > 0.01) { say("DIRECTED ROUNDING", op, a, b, g, w); break; } } }
    if (!count || flat || !o.nr) return; bool den = !(o.man >> 63); double es = o.sv ? ulps(x, o.smh & 0xfffffffffull, o.sml, o.sx - 16383 - 84, o.sgn) : 1e30; F g = round80(o, 0); double er = den ? 0 : ulps(x, 0, g.m, xp(g) - 16383 - 63, sg(g)); t.calc++;
    if (es > t.es) t.es = es, t.wa = a, t.wb = b; t.er = std::max(t.er, er); t.lsum += o.lat; t.lmin = std::min<long>(t.lmin, o.lat); t.lmax = std::max<long>(t.lmax, o.lat); if (es > 0.01) say("SUM", op, a, b, g, exactly(x, 0)); }

// neighbouring operands: the result must not go back
static void monotone(int runs) { long steps = 0; for (int i = 0; i < runs; i++) { int op = int(rr(2, 7)), dir = 0; F a, b = mk(0, 16383, 1ull << 63); int which = 0;
        switch (op) { case 2: case 3: { Fx kk = num(i64(rr(0, 40))); if (op == 2) kk.w[N - 1] = kk.w[N - 1] * 2 + 1; else kk.w[N - 1] *= 2; Fx v = umul(kk, PI2) + shr(num(1), int(rr(3, 38))); a = fromx(v, 0); break; }                  // sine next to its maxima, cosine at 0, pi, ..
            case 4: a = mk(int(R() & 1), 16383 - int(rr(1, 40)), man()); b = mk(0, 16383, man()); which = int(R() & 1); break; case 5: a = operand(5, 0, b); a.se = (a.se & 0x8000) | std::max(16370, std::min(xp(a), 16382)); a.m |= 1ull << 63; break;
            case 6: a = rr(0, 1) ? fromx(num(1) + divs(num(i64(2 * rr(0, 255) + 1)), 512), 0) : mk(0, 16383 + int(rr(0, 4000)), man()); break; default: a = operand(7, 0, b); a.se = 16383 - int(rr(1, 12)); a.m |= 1ull << 63; }
        O o; F pg{}; bool have = false; for (int k = 0; k < 24; k++) { F x = a, y = b; (which ? y.m : x.m) += k; if (!(x.m >> 63) || !(y.m >> 63)) break; if (!run(op, x, y, o)) break; if (!o.nr) break; F g = round80(o, 0); check(op, x, y, o, false); if (have && !same(g, pg)) { i64 v = i64(u64(xp(g))) - xp(pg); int c = v ? (v > 0 ? 1 : -1) : g.m > pg.m ? 1 : -1; if (sg(g)) c = -c; if (dir && c != dir) say("NOT MONOTONIC", op, x, y, g, pg); dir = c; } pg = g; have = true; steps++; } }
    std::printf("neighbours: %d runs, %ld operands\n", runs, steps); }

// Sine and cosine of one operand share a run: the operand x stays the same for some time, with other instructions, other operands and aborted ones in between and
// pauses of 0 .. 60 clocks. Every result is compared; the second one of a pair must come from the first run.
static void sequences(long n) {
    F x = operand(2, 0, mk(0, 16383, 1ull << 63)), prev{}; int before = -1; long pairs = 0, clocks = 0, aborted = 0; O o;
    for (long i = 0; i < n; i++) {
        int k = int(rr(0, 99)); if (k < 11) x = operand(2, 0, x); else if (k < 14) x.se ^= 0x8000; else if (k < 16 && xp(x) > 16350) x.se ^= 1;
        int op = k < 70 ? (before >= 0 && rr(0, 4) ? 5 - before : int(rr(2, 3))) : int(rr(0, 7)); bool tr = op == 2 || op == 3;
        F a = k < 70 || rr(0, 1) ? x : operand(op, 0, x), b = operand(4, 1, a); bool second = tr && before == 5 - op && prev.m == a.m && xp(prev) == xp(a);
        if (!run(op, a, b, o, rr(0, 7) ? 0 : int(rr(1, 70)))) { aborted++; before = -1; }
        else { check(op, a, b, o, false); if (tr && o.nr && o.lat > 41 && bad++ < 12) std::printf("LATE: %s takes %d clocks, %04x:%016llx\n", NM[op], o.lat, a.se, (unsigned long long)a.m);
            if (second && o.nr) { pairs++; clocks += o.lat; if (o.lat > 24 && bad++ < 12) std::printf("PAIR: the second one takes %d clocks, %04x:%016llx\n", o.lat, a.se, (unsigned long long)a.m); } before = tr ? op : -1; prev = a; }
        for (int q = rr(0, 2) ? int(rr(0, 3)) : int(rr(0, 60)); q > 0; q--) tick(); }
    std::printf("sequences: %ld instructions, %ld aborted; second one of a pair: %ld, %.1f clocks\n", n, aborted, pairs, double(clocks) / std::max(1l, pairs)); if (n > 5000 && pairs < n / 10 && bad++ < 12) std::printf("PAIR: only %ld\n", pairs); }

int main(int argc, char** argv) { Verilated::commandArgs(argc, argv); long n = argc > 1 ? std::atol(argv[1]) : 20000; R.seed(argc > 2 ? std::atoll(argv[2]) : 1); int only = argc > 3 ? std::atoi(argv[3]) : -1; constants();
    Verilated::randReset(2); Verilated::randSeed(int(R() & 0x7fffffff)); d = new Vtrans_wrap; d->rst = 1; d->start = d->stop = 0; for (int i = 0; i < 4; i++) tick(); d->rst = 0; tick(); O o;
    for (int op = 0; op < 8; op++) if (only < 0 || only == op) { for (long i = 0; i < n; i++) { F b = operand(op, op == 4 ? 1 : 1, mk(0, 16383, 1ull << 63)), a = operand(op, 0, b); if (op == 4 && (R() & 1)) std::swap(a, b); if (run(op, a, b, o)) check(op, a, b, o); for (int k = rr(0, 3) ? 0 : int(rr(0, 60)); k > 0; k--) tick(); }
            St& t = st[op]; std::printf("%-9s %8ld operands, %8ld computed; ", NM[op], t.n, t.calc); if (op > 1) std::printf("sum wrong by at most %.5f ulp, rounded result %.5f ulp, %ld roundings differ; ", t.es, t.er, t.wrong); std::printf("clocks %ld .. %ld, mean %.1f", t.lmin, t.lmax, double(t.lsum) / std::max(1l, t.calc)); if (op > 1) std::printf("  (worst: %04x:%016llx %04x:%016llx)", t.wa.se, (unsigned long long)t.wa.m, t.wb.se, (unsigned long long)t.wb.m); std::printf("\n"); std::fflush(stdout); }
    if (only < 0) { monotone(int(n / 20 + 50)); sequences(2 * n); }
    std::printf("%ld errors\n", bad); return bad != 0; }
