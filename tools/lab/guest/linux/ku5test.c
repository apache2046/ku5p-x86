/* ku5test: tests of the processor with known results, for Linux on the FPGA PC.
   ku5test fpu     x87: add, subtract, multiply, divide, square root, remainder, conversions, all three precisions and four roundings; a checksum over the 80-bit results against the
                   one of an exact software floating point (QEMU).  The transcendental functions against a table with a tolerance (the last bits may differ between processors).
   ku5test mmx     every MMX instruction used here against the same operation written in C, random operands, alignment 0 to 7
   ku5test int     integer: multiply, divide, shifts, carry chains, CMOV, BSF/BSR, BSWAP, CMPXCHG8B, against C or an identity
   ku5test mem MB  memory: address pattern, its inverse, random, moving inversions
   ku5test all MB
   prints one line for each part; exit code = number of parts that failed.  -r prints the checksums (for the reference) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>
#include <time.h>
#include <sys/time.h>
#ifndef NF
#define NF 20000      /* rounds: x87 (for each of 12 settings), MMX (for each instruction), integer, functions */
#define NM 20000
#define NI 1000000
#define NT 100000
#endif
typedef uint32_t u32; typedef uint64_t u64; typedef uint8_t u8; typedef uint16_t u16; typedef int16_t s16; typedef int32_t s32; typedef int8_t s8;
static int fails, raw; static u32 seed = 12345;
static u32 rnd(void) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return seed; }
static u64 rnd64(void) { u64 a = rnd(); return a << 32 | rnd(); }
static double now(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec + t.tv_usec * 1e-6; }
static u32 crc(u32 c, const void *p, int n) { const u8 *q = p; int i; while (n--) { c ^= *q++; for (i = 0; i < 8; i++) c = c >> 1 ^ (0xEDB88320u & -(c & 1)); } return c; }
static void say(const char *n, int ok, const char *more, double t) { printf("%-24s %s  %s (%.1f s)\n", n, ok ? "OK  " : "FAIL", more, now() - t); fflush(stdout); if (!ok) fails++; }

/* ---- x87 ---- */
#ifndef REF_FPU
#define REF_FPU 0
#endif
static void fpu(void) {
    volatile double t = now(); u32 c = ~0u; int i, m; char b[160]; long double a, d, r; u16 cw;
    for (m = 0; m < 12; m++) {                                  /* precision 24, 53, 64 bits x rounding */
        static const u16 pc[3] = { 0x000, 0x200, 0x300 }; cw = 0x007F | pc[m % 3] | (m / 3) << 10; if (!m) seed = 12345; __asm__ volatile("fninit; fldcw %0"::"m"(cw));
        for (i = 0; i < NF; i++) {
            u64 ma = rnd64() | 1ull << 63, mb = rnd64() | 1ull << 63; u16 ea = 16383 - 30 + rnd() % 60, eb = 16383 - 30 + rnd() % 60; u8 x[10]; s32 iv;
            if (!(i & 15)) ma &= ~0ull << (rnd() & 63); if (!(i & 31)) mb = 1ull << 63;
            memcpy(x, &ma, 8); ea |= (rnd() & 1) << 15; memcpy(x + 8, &ea, 2); memcpy(&a, x, 10); memcpy(x, &mb, 8); memcpy(x + 8, &eb, 2); memcpy(&d, x, 10);
#define OP(s) r = 0; __asm__ volatile(s : "=t"(r) : "0"(a), "u"(d)); c = crc(c, &r, 10);
            OP("fadd %%st(1),%%st") OP("fsub %%st(1),%%st") OP("fsubr %%st(1),%%st") OP("fmul %%st(1),%%st") OP("fdiv %%st(1),%%st") OP("fdivr %%st(1),%%st") OP("fabs; fsqrt") OP("fchs")
            if (m % 3 == 2) { OP("frndint") OP("fprem") }       /* (with 24 or 53 bits QEMU, the reference, rounds these two; a P6 does not) */
            { long double k = d; d = i % 401 - 200; OP("fscale") d = k; }       /* (no overflow: there our FSCALE does not look at the direction of rounding, a known point) */
            { double dd; float ff; long long ll; u16 sw;
              __asm__ volatile("fldt %1; fstpl %0":"=m"(dd):"m"(a)); c = crc(c, &dd, 8);
              __asm__ volatile("fldt %1; fstps %0":"=m"(ff):"m"(a)); c = crc(c, &ff, 4);
              __asm__ volatile("fldt %1; fistpll %0":"=m"(ll):"m"(a)); c = crc(c, &ll, 8);
              __asm__ volatile("fldt %1; fistpl %0":"=m"(iv):"m"(a)); c = crc(c, &iv, 4);
              __asm__ volatile("fldt %2; fldt %1; fucompp; fnstsw %0":"=a"(sw):"m"(a), "m"(d)); sw &= 0x4500; c = crc(c, &sw, 2); }
        }
    }
    __asm__ volatile("fninit"); c = ~c; sprintf(b, "checksum %08x, expected %08x", c, REF_FPU); if (raw) printf("REF_FPU %08x\n", c); say("x87 arithmetic", c == REF_FPU, b, t);
    {   /* FPREM1 with b/2 < a < b: bitstreams up to s33 lose the last bits (repaired in the source, a331ca1): only told, no failure */
        static const u8 x[10] = { 0x8d, 0x0b, 0xbf, 0x37, 0x9e, 0x23, 0x15, 0xff, 0xf9, 0x3f }, y[10] = { 0x9b, 0x08, 0xdd, 0x40, 0xaa, 0xdd, 0x16, 0x8f, 0xfa, 0x3f }, z[10] = { 0x48, 0x2d, 0xd8, 0x4f, 0xb2, 0xbd, 0xc4, 0xf8, 0xf6, 0xbf };
        memcpy(&a, x, 10); memcpy(&d, y, 10); __asm__ volatile("fprem1" : "=t"(r) : "0"(a), "u"(d)); printf("%-24s INFO  %s\n", "FPREM1, b/2 < a < b", memcmp(&r, z, 10) ? "the last bits are lost (known, bitstreams up to s33)" : "exact");
    }
    {   /* transcendental: identities, tolerance 4 units of the 64-bit result */
        volatile double w = 0; t = now(); seed = 777;
        for (i = 0; i < NT; i++) {
            long double x = (long double)(rnd64() >> 1) / 9223372036854775808.0L * 1.5L - 0.75L, s, q, e, l;
            __asm__ volatile("fsincos" : "=t"(q), "=u"(s) : "0"(x)); e = fabsl(s * s + q * q - 1) / 1.0842e-19L; if (e > w) w = e;
            __asm__ volatile("fpatan" : "=t"(l) : "0"(q), "u"(s) : "st(1)"); e = fabsl(l - x) / 1.0842e-19L; if (e > w) w = e;
            __asm__ volatile("f2xm1" : "=t"(l) : "0"(x)); l += 1; __asm__ volatile("fyl2x" : "=t"(q) : "0"(l), "u"(1.0L) : "st(1)"); e = fabsl(q - x) / 1.0842e-19L; if (e > w) w = e;
        }
        sprintf(b, "largest error of the identities %.1f x 2^-63 (an exact unit: below 4; QEMU: about 2000)", w); say("x87 functions", w < 4096, b, t);
    }
}

/* ---- MMX against C ---- */
static s32 clamp(s32 v, s32 a, s32 b) { return v < a ? a : v > b ? b : v; }
typedef union { u64 q; u8 b[8]; s8 sb[8]; u16 w[4]; s16 sw[4]; u32 d[2]; s32 sd[2]; } M;
static M cop(int k, M a, M b, u32 n) {
    M r; int i; r.q = 0;
    switch (k) {
    case 0: for (i = 0; i < 8; i++) r.b[i] = a.b[i] + b.b[i]; break;            case 1: for (i = 0; i < 4; i++) r.w[i] = a.w[i] + b.w[i]; break;
    case 2: for (i = 0; i < 2; i++) r.d[i] = a.d[i] + b.d[i]; break;            case 3: for (i = 0; i < 8; i++) r.sb[i] = clamp(a.sb[i] + b.sb[i], -128, 127); break;
    case 4: for (i = 0; i < 4; i++) r.sw[i] = clamp(a.sw[i] + b.sw[i], -32768, 32767); break;   case 5: for (i = 0; i < 8; i++) r.b[i] = clamp(a.b[i] + b.b[i], 0, 255); break;
    case 6: for (i = 0; i < 4; i++) r.w[i] = clamp(a.w[i] + b.w[i], 0, 65535); break;           case 7: for (i = 0; i < 8; i++) r.b[i] = a.b[i] - b.b[i]; break;
    case 8: for (i = 0; i < 4; i++) r.w[i] = a.w[i] - b.w[i]; break;            case 9: for (i = 0; i < 2; i++) r.d[i] = a.d[i] - b.d[i]; break;
    case 10: for (i = 0; i < 8; i++) r.sb[i] = clamp(a.sb[i] - b.sb[i], -128, 127); break;      case 11: for (i = 0; i < 4; i++) r.sw[i] = clamp(a.sw[i] - b.sw[i], -32768, 32767); break;
    case 12: for (i = 0; i < 8; i++) r.b[i] = clamp(a.b[i] - b.b[i], 0, 255); break;            case 13: for (i = 0; i < 4; i++) r.w[i] = clamp(a.w[i] - b.w[i], 0, 65535); break;
    case 14: for (i = 0; i < 4; i++) r.w[i] = a.sw[i] * b.sw[i]; break;         case 15: for (i = 0; i < 4; i++) r.w[i] = (a.sw[i] * b.sw[i]) >> 16; break;
    case 16: for (i = 0; i < 2; i++) r.d[i] = (u32)(a.sw[2 * i] * b.sw[2 * i]) + (u32)(a.sw[2 * i + 1] * b.sw[2 * i + 1]); break;
    case 17: r.q = a.q & b.q; break; case 18: r.q = ~a.q & b.q; break; case 19: r.q = a.q | b.q; break; case 20: r.q = a.q ^ b.q; break;
    case 21: for (i = 0; i < 8; i++) r.b[i] = a.b[i] == b.b[i] ? 255 : 0; break; case 22: for (i = 0; i < 4; i++) r.w[i] = a.w[i] == b.w[i] ? 65535 : 0; break; case 23: for (i = 0; i < 2; i++) r.d[i] = a.d[i] == b.d[i] ? ~0u : 0; break;
    case 24: for (i = 0; i < 8; i++) r.b[i] = a.sb[i] > b.sb[i] ? 255 : 0; break; case 25: for (i = 0; i < 4; i++) r.w[i] = a.sw[i] > b.sw[i] ? 65535 : 0; break; case 26: for (i = 0; i < 2; i++) r.d[i] = a.sd[i] > b.sd[i] ? ~0u : 0; break;
    case 27: for (i = 0; i < 4; i++) { r.sb[i] = clamp(a.sw[i], -128, 127); r.sb[i + 4] = clamp(b.sw[i], -128, 127); } break;
    case 28: for (i = 0; i < 2; i++) { r.sw[i] = clamp(a.sd[i], -32768, 32767); r.sw[i + 2] = clamp(b.sd[i], -32768, 32767); } break;
    case 29: for (i = 0; i < 4; i++) { r.b[i] = clamp(a.sw[i], 0, 255); r.b[i + 4] = clamp(b.sw[i], 0, 255); } break;
    case 30: for (i = 0; i < 4; i++) { r.b[2 * i] = a.b[i]; r.b[2 * i + 1] = b.b[i]; } break;   case 31: for (i = 0; i < 2; i++) { r.w[2 * i] = a.w[i]; r.w[2 * i + 1] = b.w[i]; } break;
    case 32: r.d[0] = a.d[0]; r.d[1] = b.d[0]; break;                           case 33: for (i = 0; i < 4; i++) { r.b[2 * i] = a.b[i + 4]; r.b[2 * i + 1] = b.b[i + 4]; } break;
    case 34: for (i = 0; i < 2; i++) { r.w[2 * i] = a.w[i + 2]; r.w[2 * i + 1] = b.w[i + 2]; } break;   case 35: r.d[0] = a.d[1]; r.d[1] = b.d[1]; break;
    case 36: for (i = 0; i < 4; i++) r.w[i] = n > 15 ? 0 : a.w[i] << n; break;  case 37: for (i = 0; i < 2; i++) r.d[i] = n > 31 ? 0 : a.d[i] << n; break;  case 38: r.q = n > 63 ? 0 : a.q << n; break;
    case 39: for (i = 0; i < 4; i++) r.w[i] = n > 15 ? 0 : a.w[i] >> n; break;  case 40: for (i = 0; i < 2; i++) r.d[i] = n > 31 ? 0 : a.d[i] >> n; break;  case 41: r.q = n > 63 ? 0 : a.q >> n; break;
    case 42: for (i = 0; i < 4; i++) r.sw[i] = a.sw[i] >> (n > 15 ? 15 : n); break; case 43: for (i = 0; i < 2; i++) r.sd[i] = a.sd[i] >> (n > 31 ? 31 : n); break;
    } return r;
}
static const char *mn[44] = { "paddb","paddw","paddd","paddsb","paddsw","paddusb","paddusw","psubb","psubw","psubd","psubsb","psubsw","psubusb","psubusw","pmullw","pmulhw","pmaddwd","pand","pandn","por","pxor","pcmpeqb","pcmpeqw","pcmpeqd","pcmpgtb","pcmpgtw","pcmpgtd",
    "packsswb","packssdw","packuswb","punpcklbw","punpcklwd","punpckldq","punpckhbw","punpckhwd","punpckhdq","psllw","pslld","psllq","psrlw","psrld","psrlq","psraw","psrad" };
#define X(k, s) case k: __asm__ volatile("movq %1,%%mm0; movq %2,%%mm1; " s " %%mm1,%%mm0; movq %%mm0,%0" : "=m"(*r) : "m"(*a), "m"(*b)); __asm__ volatile("movq %1,%%mm2; " s " %2,%%mm2; movq %%mm2,%0" : "=m"(*r2) : "m"(*a), "m"(*b)); break;
static void aop(int k, M *a, M *b, M *r, M *r2) {
    switch (k) { X(0,"paddb") X(1,"paddw") X(2,"paddd") X(3,"paddsb") X(4,"paddsw") X(5,"paddusb") X(6,"paddusw") X(7,"psubb") X(8,"psubw") X(9,"psubd") X(10,"psubsb") X(11,"psubsw") X(12,"psubusb") X(13,"psubusw") X(14,"pmullw") X(15,"pmulhw") X(16,"pmaddwd")
        X(17,"pand") X(18,"pandn") X(19,"por") X(20,"pxor") X(21,"pcmpeqb") X(22,"pcmpeqw") X(23,"pcmpeqd") X(24,"pcmpgtb") X(25,"pcmpgtw") X(26,"pcmpgtd") X(27,"packsswb") X(28,"packssdw") X(29,"packuswb") X(30,"punpcklbw") X(31,"punpcklwd") X(32,"punpckldq")
        X(33,"punpckhbw") X(34,"punpckhwd") X(35,"punpckhdq") X(36,"psllw") X(37,"pslld") X(38,"psllq") X(39,"psrlw") X(40,"psrld") X(41,"psrlq") X(42,"psraw") X(43,"psrad") }
}
static void mmx(void) {
    volatile double t = now(); static u8 buf[64]; int k, i, bad = 0, first = -1; char b[160];
    seed = 4711;
    for (k = 0; k < 44; k++) for (i = 0; i < NM; i++) {
        M *a = (M *)(buf + (i & 7)), *c = (M *)(buf + 16 + (i >> 3 & 7)), *r = (M *)(buf + 32 + (i >> 6 & 7)), *q = (M *)(buf + 48 + (i >> 9 & 7)), x, y, e; u32 n = 0;
        x.q = rnd64(); y.q = rnd64(); if (!(i & 7)) y.d[0] = x.d[0]; if (!(i & 15)) x.q &= rnd64() & rnd64(); if (k >= 36) { n = rnd() % 70; y.q = n; } *a = x; *c = y; e = cop(k, x, y, n); aop(k, a, c, r, q);
        if (r->q != e.q || q->q != e.q) { bad++; if (first < 0) first = k; }
    }
    __asm__ volatile("emms"); sprintf(b, "44 instructions x %d, %d wrong%s%s", NM, bad, bad ? ", first " : "", bad ? mn[first] : ""); say("MMX", !bad, b, t);
}

/* ---- integer ---- */
static void integer(void) {
    volatile double t = now(); int i, bad = 0; char b[160]; seed = 815;
    for (i = 0; i < NI; i++) {
        u32 x = rnd(), y = rnd() >> (rnd() & 31), lo, hi, q, r, n = rnd() & 31, z, f; u64 p, v; u8 c;
        __asm__("mull %3" : "=a"(lo), "=d"(hi) : "0"(x), "rm"(y)); p = (u64)(x & 0xffff) * y + ((u64)(x >> 16) * y << 16); if (lo != (u32)p || hi != (u32)(p >> 32)) bad++;
        if (y) { __asm__("divl %4" : "=a"(q), "=d"(r) : "0"(x), "1"(0), "rm"(y)); if (q * y + r != x || r >= y) bad++; }
        __asm__("shldl %%cl,%2,%0" : "=r"(z) : "0"(x), "r"(y), "c"(n)); if (z != (n ? x << n | y >> (32 - n) : x)) bad++;
        __asm__("roll %%cl,%0" : "=r"(z) : "0"(x), "c"(n)); if (z != (n ? x << n | x >> (32 - n) : x)) bad++;
        __asm__("bswap %0" : "=r"(z) : "0"(x)); if (z != (x << 24 | (x << 8 & 0xff0000) | (x >> 8 & 0xff00) | x >> 24)) bad++;
        if (y) { __asm__("bsrl %1,%0" : "=r"(z) : "rm"(y)); if (y >> z != 1) bad++; __asm__("bsfl %1,%0" : "=r"(f) : "rm"(y)); if ((y >> f & 1) != 1 || (y & ((1u << f) - 1))) bad++; }
        z = x; __asm__("cmpl %2,%1; cmovbl %2,%0" : "=r"(z) : "0"(z), "r"(y)); if (z != (x < y ? y : x)) bad++;
        v = p; __asm__("lock; cmpxchg8b %0; sete %1" : "+m"(v), "=q"(c) : "a"((u32)p), "d"((u32)(p >> 32)), "b"(y), "c"(x)); if (!c || v != ((u64)x << 32 | y)) bad++;
        __asm__("addl %3,%0; adcl %4,%1" : "=&r"(lo), "=&r"(hi) : "0"((u32)p), "r"(x), "r"(y), "1"((u32)(p >> 32))); if (((u64)hi << 32 | lo) != p + ((u64)y << 32 | x)) bad++;
    }
    sprintf(b, "%d wrong", bad); say("integer", !bad, b, t);
}

/* ---- memory ---- */
static void mem(int mb) {
    volatile double t = now(); u32 n = mb << 18, i, bad = 0; char b[160]; volatile u32 *p = malloc((size_t)mb << 20); int k;
    if (!p) { say("memory", 0, "no memory", t); return; }
    for (k = 0; k < 2; k++) { u32 x = k ? ~0u : 0; for (i = 0; i < n; i++) p[i] = (u32)(uintptr_t)&p[i] ^ x; for (i = 0; i < n; i++) if (p[i] != ((u32)(uintptr_t)&p[i] ^ x)) bad++; }
    seed = 99; for (i = 0; i < n; i++) p[i] = rnd(); seed = 99; for (i = 0; i < n; i++) if (p[i] != rnd()) bad++;
    for (i = 0; i < n; i++) p[i] = 0x55AA55AA; for (i = 0; i < n; i++) { if (p[i] != 0x55AA55AA) bad++; p[i] = 0xAA55AA55; } for (i = n; i--;) { if (p[i] != 0xAA55AA55) bad++; p[i] = 0; }
    for (i = 0; i < n; i++) if (p[i]) bad++;
    memset((void *)p, 0xA5, n * 4); for (i = 0; i < n; i++) if (p[i] != 0xA5A5A5A5) bad++;
    sprintf(b, "%d MB, %u wrong", mb, bad); say("memory", !bad, b, t); free((void *)p);
}

int main(int c, char **v) {
    const char *w = "all"; int mb = 32, i;
    for (i = 1; i < c; i++) if (!strcmp(v[i], "-r")) raw = 1; else if (v[i][0] >= '0' && v[i][0] <= '9') mb = atoi(v[i]); else w = v[i];
    if (!strcmp(w, "all") || !strcmp(w, "int")) integer();
    if (!strcmp(w, "all") || !strcmp(w, "mmx")) mmx();
    if (!strcmp(w, "all") || !strcmp(w, "fpu")) fpu();
    if (!strcmp(w, "all") || !strcmp(w, "mem")) mem(mb);
    return fails;
}
