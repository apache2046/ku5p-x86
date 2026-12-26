/* vdtdraw.c: a small software Voodoo Graphics (one TMU) that replays a .vdt file: proves that the trace is complete, gives reference pictures and exact pixel counts.
   Written from the SST-1 specification; independent of the RTL. Not claimed to be exact in the last bit (LOD and perspective are computed in double precision).
     cc -O2 -o vdtdraw vdtdraw.c -lm;  ./vdtdraw file.vdt [out prefix]  ->  <prefix>_<frame>.ppm (the buffer that the swap brings to the front), <prefix>.tex (the 4 MB of texture memory at the first frame), <prefix>_<frame>.raw (color 640x480x16 then depth x16) and one line of numbers per frame */
#include <math.h>
#include "vdt.h"
#define W 1024
#define H 1024
typedef int64_t i64;
static uint32_t R[256], T[256];                                       /* registers of the FBI and of TMU0, by offset / 4 */
static uint16_t col[2][H][W], aux[H][W]; static uint8_t tex[1 << 22]; static uint32_t pal[256]; static int front, width, height, yorg;
static uint8_t fogb[64], fogd[64];
static struct { i64 tri, fill, in, clip, stip, chroma, zfail, afail, out, blend, dst, textured, bilinear, lfb, texw, rows, fillpix; double area; } st;
static uint32_t warn;
#define RG(o) R[(o) >> 2]
#define TG(o) T[(o) >> 2]
#define CL(x) ((x) < 0 ? 0 : (x) > 255 ? 255 : (x))
static void once(int b, const char *t) { if (!(warn >> b & 1)) { warn |= 1u << b; fprintf(stderr, "note: %s\n", t); } }

/* ---- texture memory ---- */
typedef struct { int w, h, two, n; int base[9], lw[9], lh[9], res[9]; } tl_t;
static void layout(tl_t *t) {
  uint32_t m = TG(0x300), l = TG(0x304); int k, p = 0, split = l >> 19 & 1, odd = l >> 18 & 1, multi = (l >> 24 & 1) && !(l >> 28);
  t->two = m >> 11 & 1 ? 2 : 1; t->w = t->h = 256; if (l >> 20 & 1) t->h >>= l >> 21 & 3; else t->w >>= l >> 21 & 3;
  for (k = 0; k < 9; k++) {
    int b = k > 2 ? 3 : k; t->lw[k] = t->w >> k ? t->w >> k : 1; t->lh[k] = t->h >> k ? t->h >> k : 1; t->res[k] = !split || (k & 1) == odd;
    t->base[k] = ((multi ? T[(0x30c >> 2) + b] : TG(0x30c)) & 0x7FFFF) * 8 + p; if (t->res[k]) p += t->lw[k] * t->lh[k] * t->two;
  }
}
static void texwrite(uint32_t o, uint32_t d, int be) {
  tl_t t; int lod = o >> 17 & 15, tt = o >> 9 & 255, s, i; uint32_t m = TG(0x300);
  st.texw++; if (o >> 21 & 3 || lod > 8) return;
  layout(&t); if (!t.res[lod] || tt >= t.lh[lod]) return;
  if (t.two == 2) s = (o >> 2 & 127) * 4; else if (m >> 31) s = (o >> 2 & 63) * 4; else s = (o >> 3 & 63) * 4;
  for (i = 0; i < 4; i++) if (be >> i & 1 && s + i < t.lw[lod] * t.two) tex[(t.base[lod] + tt * t.lw[lod] * t.two + s + i) & 0x3FFFFF] = d >> 8 * i;
}
static uint32_t ncc(int v, int tab) {
  const uint32_t *n = T + ((tab ? 0x354 : 0x324) >> 2); int y = n[(v >> 6) & 3] >> 8 * ((v >> 4) & 3) & 255, i = v >> 2 & 3, q = v & 3, r, g, b; uint32_t a = n[4 + i], c = n[8 + q];
#define S9(x) (((int)((x) << 23)) >> 23)
  r = y + S9(a >> 18 & 511) + S9(c >> 18 & 511); g = y + S9(a >> 9 & 511) + S9(c >> 9 & 511); b = y + S9(a & 511) + S9(c & 511); return CL(r) << 16 | CL(g) << 8 | CL(b);
}
static uint32_t texel(const tl_t *t, int lod, int x, int y) {
  uint32_t m = TG(0x300); int a = (t->base[lod] + (y * t->lw[lod] + x) * t->two) & 0x3FFFFF, v = tex[a], f = m >> 8 & 15, r, g, b, al = 255; if (t->two == 2) v |= tex[(a + 1) & 0x3FFFFF] << 8;
  switch (f) {
  case 0: r = v >> 5; g = v >> 2 & 7; b = v & 3; r = r << 5 | r << 2 | r >> 1; g = g << 5 | g << 2 | g >> 1; b *= 85; break;
  case 1: return 0xFF000000u | ncc(v, m >> 5 & 1);
  case 2: r = g = b = al = v; break;
  case 3: r = g = b = v; break;
  case 4: r = g = b = (v & 15) * 17; al = (v >> 4) * 17; break;
  case 5: return 0xFF000000u | (pal[v] & 0xFFFFFF);
  case 8: r = v >> 5 & 7; g = v >> 2 & 7; b = v & 3; r = r << 5 | r << 2 | r >> 1; g = g << 5 | g << 2 | g >> 1; b *= 85; al = v >> 8; break;
  case 9: return (uint32_t)(v >> 8) << 24 | ncc(v & 255, m >> 5 & 1);
  case 10: r = v >> 11; g = v >> 5 & 63; b = v & 31; r = r << 3 | r >> 2; g = g << 2 | g >> 4; b = b << 3 | b >> 2; break;
  case 11: r = v >> 10 & 31; g = v >> 5 & 31; b = v & 31; r = r << 3 | r >> 2; g = g << 3 | g >> 2; b = b << 3 | b >> 2; al = v >> 15 ? 255 : 0; break;
  case 12: r = (v >> 8 & 15) * 17; g = (v >> 4 & 15) * 17; b = (v & 15) * 17; al = (v >> 12) * 17; break;
  case 13: r = g = b = v & 255; al = v >> 8; break;
  case 14: return (uint32_t)(v >> 8) << 24 | (pal[v & 255] & 0xFFFFFF);
  default: once(1, "texture format that is not known"); return 0xFFFF00FF;
  }
  return (uint32_t)al << 24 | r << 16 | g << 8 | b;
}
static int wrap(int v, int n, int clamp) { return clamp ? v < 0 ? 0 : v >= n ? n - 1 : v : v & (n - 1); }
static uint32_t sample(const tl_t *t, i64 is, i64 it, i64 iw, double lodb) {
  uint32_t m = TG(0x300), l = TG(0x304), c[4], o = 0; double s = is / 262144.0, tt = it / 262144.0, lod = lodb; int L, k, mag, bi, lmin = (l & 63) << 6, lmax = (l >> 6 & 63) << 6, bias = ((int)(l << 14) >> 26) << 6, lf, r[4];
  if (m & 1) { double w = iw / 1073741824.0; if (iw == 0) w = 1e-9; s /= w; tt /= w; lod += log2(1 / fabs(w)); }
  if (m >> 3 & 1 && iw < 0) s = tt = 0;
  lf = (int)floor(lod * 256) + bias; if (lf < lmin) lf = lmin; mag = lf <= lmin; if (lf > lmax) lf = lmax; if (lf > 8 * 256) lf = 8 * 256; if (m >> 4 & 1) once(2, "LOD dither is not done");
  L = lf >> 8; if (!t->res[L] && L < 8) L++; bi = mag ? m >> 2 & 1 : m >> 1 & 1;
  if (s > 1e6) s = 1e6; if (s < -1e6) s = -1e6; if (tt > 1e6) tt = 1e6; if (tt < -1e6) tt = -1e6;
  if (!bi) o = texel(t, L, wrap((int)floor(ldexp(s, -L)), t->lw[L], m >> 6 & 1), wrap((int)floor(ldexp(tt, -L)), t->lh[L], m >> 7 & 1));
  else {
    int S = (int)floor(ldexp(s, 4 - L)) - 8, V = (int)floor(ldexp(tt, 4 - L)) - 8, fs = S & 15, ft = V & 15, x0 = wrap(S >> 4, t->lw[L], m >> 6 & 1), x1 = wrap((S >> 4) + 1, t->lw[L], m >> 6 & 1), y0 = wrap(V >> 4, t->lh[L], m >> 7 & 1), y1 = wrap((V >> 4) + 1, t->lh[L], m >> 7 & 1);
    c[0] = texel(t, L, x0, y0); c[1] = texel(t, L, x1, y0); c[2] = texel(t, L, x0, y1); c[3] = texel(t, L, x1, y1); st.bilinear++;
    for (k = 0; k < 4; k++) { int q[4], j; for (j = 0; j < 4; j++) q[j] = c[j] >> 8 * k & 255; o |= (uint32_t)((q[0] * (16 - fs) * (16 - ft) + q[1] * fs * (16 - ft) + q[2] * (16 - fs) * ft + q[3] * fs * ft) >> 8) << 8 * k; }
  }
  /* texture combine with "other" = 0 (the only TMU) */
  for (k = 0; k < 4; k++) {
    int a = k == 3, sh = a ? 21 : 12, z = m >> sh, loc = o >> 8 * k & 255, la = o >> 24, x = 0, f;
    if (z >> 1 & 1) x -= loc;
    switch (z >> 2 & 7) { case 1: f = loc; break; case 3: f = la; break; case 4: f = lf >> 3 > 255 ? 255 : lf >> 3; break; case 5: f = lf & 255; break; default: f = 0; }
    if (!(z >> 5 & 1)) f ^= 255;
    x = x * (f + 1) >> 8; if (z >> 6 & 1) x += loc; if (z >> 7 & 1) x += la; x = CL(x); if (z >> 8 & 1) x ^= 255; r[k] = x;
  }
  return (uint32_t)r[3] << 24 | r[2] << 16 | r[1] << 8 | r[0];
}

/* ---- pixels ---- */
static const uint8_t D4[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5}, D2[16] = {2, 10, 2, 10, 14, 6, 14, 6, 2, 10, 2, 10, 14, 6, 14, 6};
static int pack565(uint32_t m, int r, int g, int b, int x, int y) {
  if (m >> 8 & 1) { int d = (m >> 11 & 1 ? D2 : D4)[(y & 3) * 4 + (x & 3)]; r = ((r << 1) - (r >> 4) + (r >> 7) + d) >> 4; g = ((g << 2) - (g >> 4) + (g >> 6) + d) >> 4; b = ((b << 1) - (b >> 4) + (b >> 7) + d) >> 4; } else { r >>= 3; g >>= 2; b >>= 3; }
  return r << 11 | g << 5 | b;
}
static int wfl(i64 iw) { uint64_t v = (uint64_t)iw << 2; uint32_t t; int e; if (iw < 0 || v >> 32) return 0; t = v; if (!(t >> 16)) return 0xFFFF; e = __builtin_clz(t); return ((e << 12) | (~t >> (19 - e) & 0xFFF)) + 1; }
static int cmpf(int f, int a, int b) { return (f & 1 && a < b) || (f & 2 && a == b) || (f & 4 && a > b); }
static int fac(int c, int sa, int da, int oc, int src, int pre) {
  switch (c) { case 0: return 0; case 1: return sa + 1; case 2: return oc + 1; case 3: return da + 1; case 4: return 256; case 5: return 256 - sa; case 6: return 256 - oc; case 7: return 256 - da; case 15: return src ? (sa < 256 - da ? sa : 256 - da) + 1 : pre + 1; default: once(3, "blend factor that is not known"); return 0; }
}
static void pixel(int x, int sy, i64 ir, i64 ig, i64 ib, i64 ia, i64 iz, i64 iw, uint32_t tx) {
  uint32_t m = RG(0x110), cp = RG(0x104), am = RG(0x10c), fm = RG(0x108); int y = m >> 17 & 1 ? yorg - sy : sy, k, z, d, old, a[4], c[4], it[4], cz, w = 0, buf = (m >> 14 & 3) == 0 ? front : !front, pre[4], al, ao;
  uint32_t c0 = RG(0x144), c1 = RG(0x148); uint16_t *cb, *zb;
  st.in++;
  if (m & 1 && (x < (int)(RG(0x118) >> 16 & 1023) || x >= (int)(RG(0x118) & 1023) || sy < (int)(RG(0x11c) >> 16 & 1023) || sy >= (int)(RG(0x11c) & 1023))) { st.clip++; return; }
  if (x < 0 || y < 0 || x >= W || y >= H) { st.clip++; return; }
  if (m >> 2 & 1) once(4, "stipple is not done"); if ((m >> 14 & 3) > 1) once(5, "drawing into the auxiliary buffer");
  cb = &col[buf][y][x]; zb = &aux[y][x];
  if (cp >> 28 & 1) {
    it[0] = ib < 0 ? 0 : ib >> 12 > 255 ? 255 : ib >> 12; it[1] = ig < 0 ? 0 : ig >> 12 > 255 ? 255 : ig >> 12; it[2] = ir < 0 ? 0 : ir >> 12 > 255 ? 255 : ir >> 12; it[3] = ia < 0 ? 0 : ia >> 12 > 255 ? 255 : ia >> 12; cz = iz < 0 ? 0 : iz >> 12 > 65535 ? 65535 : iz >> 12;
  } else {
    i64 q[4] = {ib, ig, ir, ia}; for (k = 0; k < 4; k++) { int v = q[k] >> 12 & 0xFFF; it[k] = v == 0xFFF ? 0 : v == 0x100 ? 255 : v & 255; }
    cz = iz >> 12 & 0xFFFFF; cz = cz == 0xFFFFF ? 0 : cz == 0x10000 ? 65535 : cz & 65535;
  }
  if (m >> 3 & 1 || (fm & 1 && !(fm >> 5 & 1))) w = wfl(iw);
  z = m >> 3 & 1 ? w : cz; if (m >> 16 & 1) { z += (int16_t)RG(0x130); z = z < 0 ? 0 : z > 65535 ? 65535 : z; }
  if (m >> 4 & 1) { d = m >> 20 & 1 ? (int)(RG(0x130) & 65535) : z; old = *zb; if (!cmpf(m >> 5 & 7, d, old)) { st.zfail++; return; } }
  /* color path */
  { int co[4], cl[4], x3, f, sel = cp >> 4 & 1, ta = tx >> 24; if (cp >> 7 & 1) sel = ta >> 7;
    for (k = 0; k < 3; k++) { switch (cp & 3) { case 0: co[k] = it[k]; break; case 1: co[k] = tx >> 8 * k & 255; break; case 2: co[k] = c1 >> 8 * k & 255; break; default: co[k] = 0; } cl[k] = sel ? c0 >> 8 * k & 255 : it[k]; }
    switch (cp >> 2 & 3) { case 0: ao = it[3]; break; case 1: ao = ta; break; case 2: ao = c1 >> 24; break; default: ao = 0; }
    switch (cp >> 5 & 3) { case 0: al = it[3]; break; case 1: al = c0 >> 24; break; default: al = cz >> 8; }
    if (m >> 1 & 1 && ((uint32_t)co[2] << 16 | co[1] << 8 | co[0]) == (RG(0x134) & 0xFFFFFF)) { st.chroma++; return; }
    if (m >> 13 & 1 && !(ao & 1)) { st.afail++; return; }
    for (k = 0; k < 3; k++) {
      x3 = cp >> 8 & 1 ? 0 : co[k]; if (cp >> 9 & 1) x3 -= cl[k];
      switch (cp >> 10 & 7) { case 1: f = cl[k]; break; case 2: f = ao; break; case 3: f = al; break; case 4: f = ta; break; default: f = 0; }
      if (!(cp >> 13 & 1)) f ^= 255;
      x3 = x3 * (f + 1) >> 8; if (cp >> 14 & 1) x3 += cl[k]; if (cp >> 15 & 1) x3 += al; x3 = CL(x3); if (cp >> 16 & 1) x3 ^= 255; c[k] = x3;
    }
    x3 = cp >> 17 & 1 ? 0 : ao; if (cp >> 18 & 1) x3 -= al;
    switch (cp >> 19 & 7) { case 1: case 3: f = al; break; case 2: f = ao; break; case 4: f = ta; break; default: f = 0; }
    if (!(cp >> 22 & 1)) f ^= 255;
    x3 = x3 * (f + 1) >> 8; if (cp >> 23 & 3) x3 += al; x3 = CL(x3); if (cp >> 25 & 1) x3 ^= 255; c[3] = x3;
  }
  if (am & 1 && !cmpf(am >> 1 & 7, c[3], am >> 24)) { st.afail++; return; }
  for (k = 0; k < 4; k++) pre[k] = c[k];
  if (fm & 1) {
    uint32_t fc = RG(0x12c); int f, q;
    if (fm >> 5 & 1) for (k = 0; k < 3; k++) c[k] = CL(c[k] + (int)(fc >> 8 * k & 255));
    else {
      if (fm >> 4 & 1) f = cz >> 8; else if (fm >> 3 & 1) f = it[3]; else f = fogb[w >> 10] + ((fogd[w >> 10] * (w >> 2 & 255)) >> 10);
      for (k = 0; k < 3; k++) { q = fm >> 1 & 1 ? 0 : (int)(fc >> 8 * k & 255); if (!(fm >> 2 & 1)) q -= c[k]; q = q * (f + 1) >> 8; c[k] = CL(fm >> 2 & 1 ? q : c[k] + q); }
    }
  }
  if (am >> 4 & 1) {
    int v = *cb, ds[4], q, da = 255; ds[2] = v >> 11; ds[1] = v >> 5 & 63; ds[0] = v & 31; ds[2] = ds[2] << 3 | ds[2] >> 2; ds[1] = ds[1] << 2 | ds[1] >> 4; ds[0] = ds[0] << 3 | ds[0] >> 2; st.blend++; if ((am >> 12 & 15) || (am >> 8 & 15) == 2 || (am >> 8 & 15) == 3 || (am >> 8 & 15) > 5) st.dst++;
    if (m >> 19 & 1) { int dd = (m >> 11 & 1 ? D2 : D4)[(y & 3) * 4 + (x & 3)]; ds[2] = ((ds[2] << 1) + 15 - dd) >> 1; ds[1] = ((ds[1] << 2) + 15 - dd) >> 2; ds[0] = ((ds[0] << 1) + 15 - dd) >> 1; for (k = 0; k < 3; k++) ds[k] = CL(ds[k]); }
    if (m >> 18 & 1) da = *zb & 255;
    for (k = 0; k < 3; k++) { int s = c[k]; q = (s * fac(am >> 8 & 15, c[3], da, ds[k], 1, pre[k]) >> 8) + (ds[k] * fac(am >> 12 & 15, c[3], da, s, 0, pre[k]) >> 8); a[k] = CL(q); }
    for (k = 0; k < 3; k++) c[k] = a[k];
  }
  if (m >> 9 & 1) *cb = pack565(m, c[2], c[1], c[0], x, y);
  if (m >> 10 & 1) *zb = m >> 18 & 1 ? c[3] : z;
  st.out++;
}
static i64 fx(uint32_t v, int f) { float a; memcpy(&a, &v, 4); return (i64)floor((double)a * (double)(1ll << f)); }
static i64 par(const uint32_t *r, int o, int flt, int f, int bits) { i64 v = flt ? fx(r[(o + 0x80) >> 2], f) : (int32_t)r[o >> 2]; return bits == 24 ? (i64)((int32_t)((uint32_t)v << 8) >> 8) : v; }
/* fixed point registers always hold the last value written, by either name */
static uint32_t P[2][32];                                             /* FBI, TMU0: 12.4 vertices and fixed parameters by fixed offset / 4 */
static void triangle(uint32_t cmd) {
  int ax = (int16_t)P[0][2], ay = (int16_t)P[0][3], bx = (int16_t)P[0][4], by = (int16_t)P[0][5], cx = (int16_t)P[0][6], cy = (int16_t)P[0][7], y, y0, y1, neg = cmd >> 31, t = RG(0x104) >> 27 & 1, k, rows = 0; tl_t L; double lb = 0; i64 S[8], X[8], Y[8], TS[3], TX[3], TY[3];
#define P24(v) ((i64)((int32_t)((v) << 8) >> 8))
  for (k = 0; k < 8; k++) { int n = k == 3 || k > 4; S[k] = n ? (int32_t)P[0][8 + k] : P24(P[0][8 + k]); X[k] = n ? (int32_t)P[0][16 + k] : P24(P[0][16 + k]); Y[k] = n ? (int32_t)P[0][24 + k] : P24(P[0][24 + k]); }
  for (k = 0; k < 3; k++) { TS[k] = (int32_t)P[1][13 + k]; TX[k] = (int32_t)P[1][21 + k]; TY[k] = (int32_t)P[1][29 + k]; }
  if (RG(0x104) >> 26 & 1) { int dx = 8 - (ax & 15), dy = 8 - (ay & 15); for (k = 0; k < 8; k++) S[k] += (dy * Y[k] + dx * X[k]) >> 4; for (k = 0; k < 3; k++) TS[k] += (dy * TY[k] + dx * TX[k]) >> 4; }
  if (t) { double a = TX[0] / 262144.0, b = TX[1] / 262144.0, c = TY[0] / 262144.0, d = TY[1] / 262144.0, m = a * a + b * b, n = c * c + d * d; if (n > m) m = n; lb = m > 0 ? log2(m) / 2 : -100; layout(&L); }
  st.tri++; st.area += fabs((double)(bx - ax) * (cy - ay) - (double)(cx - ax) * (by - ay)) / 512; y0 = (ay + 7) >> 4; y1 = (cy + 7) >> 4;
  for (y = y0; y < y1; y++) {
    int fy = y * 16 + 8, x, x0, x1; double l = ax + (double)(cx - ax) * (fy - ay) / (cy - ay), m = fy < by ? ax + (double)(bx - ax) * (fy - ay) / (by - ay) : bx + (double)(cx - bx) * (fy - by) / (cy - by), a = neg ? m : l, b = neg ? l : m;
    if (by <= ay && fy >= by && cy == by) continue;
    (void)neg; if (a > b) { double q = a; a = b; b = q; }
    x0 = (int)ceil((a - 8) / 16); x1 = (int)ceil((b - 8) / 16); if (x1 > x0) rows++;
    for (x = x0; x < x1; x++) {
      i64 dx = x - (ax >> 4), dy = y - (ay >> 4), v[8]; uint32_t tx = 0; for (k = 0; k < 8; k++) v[k] = S[k] + dx * X[k] + dy * Y[k];
      if (t) { tx = sample(&L, TS[0] + dx * TX[0] + dy * TY[0], TS[1] + dx * TX[1] + dy * TY[1], TS[2] + dx * TX[2] + dy * TY[2], lb); st.textured++; }
      pixel(x, y, v[0], v[1], v[2], v[4], (int32_t)v[3], v[7], tx);
    }
  }
  st.rows += rows;
}
static void fill(void) {
  uint32_t m = RG(0x110), c = RG(0x148); int x, y, l = RG(0x118) >> 16 & 1023, r = RG(0x118) & 1023, a = RG(0x11c) >> 16 & 1023, b = RG(0x11c) & 1023, buf = (m >> 14 & 3) == 0 ? front : !front; st.fill++;
  for (y = a; y < b; y++) for (x = l; x < r; x++) { int yy = m >> 17 & 1 ? yorg - y : y; if (yy < 0 || yy >= H) continue; if (m >> 9 & 1) col[buf][yy][x] = pack565(m, c >> 16 & 255, c >> 8 & 255, c & 255, x, yy); if (m >> 10 & 1) aux[yy][x] = RG(0x130); st.fillpix++; }
}
static void lfb(uint32_t o, uint32_t d, int be) {
  uint32_t m = RG(0x114); int f = m & 15, x = o >> 1 & 1023, y = o >> 11 & 1023, k, buf = (m >> 4 & 3) == 0 ? front : !front; st.lfb++; if (m >> 8 & 1 || (f != 0 && f != 15)) { once(6, "frame buffer write in another mode than 565/depth without pipeline: not drawn"); return; }
  if (m >> 13 & 1) y = yorg - y; if (y < 0) return;
  for (k = 0; k < 2; k++) if ((be >> 2 * k & 3) == 3) { if (f == 0) col[buf][y][x + k] = d >> 16 * k; else aux[y][x + k] = d >> 16 * k; }
}
static const uint8_t ALT[24] = {8, 16, 24, 9, 17, 25, 10, 18, 26, 11, 19, 27, 12, 20, 28, 13, 21, 29, 14, 22, 30, 15, 23, 31};   /* alternate map: R, dRdX, dRdY, G ... */
static void reg(uint32_t o, uint32_t d) {
  int r = o & 0x3FC, chip = o >> 10 & 15, k; if (!chip) chip = 15;
  if (r >= 8 && r < 0x100 && r != 0x80 && r != 0x84) {
    int flt = r >= 0x88, i = (r & 0x7F) >> 2; uint32_t v = d; if (i >= 8 && o >> 21 & 1 && RG(0x21c) & 1) i = ALT[i - 8];
    if (flt) { int f = i < 8 ? 4 : i >= 8 && ((i - 8) & 7) < 5 ? 12 : ((i - 8) & 7) == 7 ? 30 : 18; i64 q = i < 8 ? (i64)floor((double)*(float *)&d * 16 + 0.5) : fx(d, f); v = (uint32_t)q; }
    if (chip & 1) P[0][i] = v; if (chip & 2) P[1][i] = v; return;
  }
  if (r >= 0x324 && r < 0x384 && chip & 2 && d >> 31 && ((r - 0x324) >> 2) % 12 >= 4 && r < 0x354) { pal[(d >> 23 & 0xFE) | ((r - 0x324) >> 2 & 1)] = d & 0xFFFFFF; return; }
  if (chip & 1) R[r >> 2] = d; if (chip & 2) T[r >> 2] = d;
  switch (r) {
  case 0x80: case 0x100: triangle(d); break;
  case 0x124: fill(); break;
  case 0x20c: width = (d & 1023) + 1; height = d >> 16 & 1023; break;
  case 0x21c: yorg = d >> 22; break;
  default: if (r >= 0x160 && r < 0x1E0) { k = (r - 0x160) >> 1; fogd[k] = d; fogb[k] = d >> 8; fogd[k + 1] = d >> 16; fogb[k + 1] = d >> 24; }
  }
}
int main(int c, char **v) {
  vdt_t t; uint32_t i, f = 0; FILE *o; char n[512]; if (c < 2 || !vdt_open(&t, v[1])) { fprintf(stderr, "vdtdraw FILE.vdt [prefix]\n"); return 1; }
  for (i = 0; i < t.n; i++) {
    uint32_t a = vdt_addr(&t, i), d = vdt_data(&t, i); if (i == t.init + t.state) { memset(&st, 0, sizeof st); if (getenv("VDT_GARBAGE")) { memset(col, 0xAA, sizeof col); memset(aux, 0x55, sizeof aux); } if (c > 2) { snprintf(n, sizeof n, "%s.tex", v[2]); o = fopen(n, "wb"); fwrite(tex, 1, sizeof tex, o); fclose(o); } }
    if (vdt_kind(&t, i) != VDT_MEM) continue;
    if (a >= 0x800000) texwrite(a - 0x800000, d, vdt_be(&t, i)); else if (a >= 0x400000) lfb(a - 0x400000, d, vdt_be(&t, i)); else reg(a, d);
    if (vdt_is_swap(&t, i)) {
      int x, y; front ^= 1; if (i < t.init + t.state) continue;
      printf("frame %u tri %lld area %.0f pixels %lld clip %lld chroma %lld zfail %lld afail %lld out %lld blend %lld dstread %lld textured %lld bilinear %lld spans %lld fills %lld fillpixels %lld texwords %lld lfbwords %lld\n", t.w[VDT_H_FIRST] + f, st.tri, st.area, st.in, st.clip, st.chroma, st.zfail, st.afail, st.out, st.blend, st.dst, st.textured, st.bilinear, st.rows, st.fill, st.fillpix, st.texw, st.lfb);
      if (c > 2) {
        snprintf(n, sizeof n, "%s_%u.ppm", v[2], t.w[VDT_H_FIRST] + f); o = fopen(n, "wb"); fprintf(o, "P6\n%d %d\n255\n", width, height);
        for (y = 0; y < height; y++) for (x = 0; x < width; x++) { int p = col[front][y][x], r = p >> 11, g = p >> 5 & 63, b = p & 31; fputc(r << 3 | r >> 2, o); fputc(g << 2 | g >> 4, o); fputc(b << 3 | b >> 2, o); } fclose(o);
        snprintf(n, sizeof n, "%s_%u.raw", v[2], t.w[VDT_H_FIRST] + f); o = fopen(n, "wb"); for (y = 0; y < height; y++) fwrite(col[front][y], 2, width, o); for (y = 0; y < height; y++) fwrite(aux[y], 2, width, o); fclose(o);
      }
      memset(&st, 0, sizeof st); f++;
    }
  }
  return 0;
}
