/* gdichk.c - random GDI operations on the screen (S3 driver, drawing engine) and on a DIB section (software); every pixel compared.
   For the first error of every kind: position of the wrong pixels, and what the driver has programmed into the engine (own code)
   GDICHK [n] [output file] [seed] [width height bits]: the last three choose a display mode for the test (16 or 32 bits a pixel) */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static unsigned short inw(unsigned short p) { unsigned short v; __asm__ volatile("inw %1,%0" : "=a"(v) : "Nd"(p)); return v; }
static void outw(unsigned short p, unsigned short v) { __asm__ volatile("outw %0,%1" : : "a"(v), "Nd"(p)); }
static FILE *f; static unsigned rs = 12345; static unsigned R(unsigned n) { rs = rs * 1664525u + 1013904223u; return (rs >> 10) % n; }
static void idle(void) { int i; for (i = 0; i < 1000000 && (inw(0x9ae8) & 0x200); i++) ; }
static char rg[400];
static void regs(void)
{
    static const char *n[] = { "min", "sT", "sL", "sB", "sR", "pix", "misc", "cmd", "sub", "-", "misc2" }; int i, k;
    if (!(GetVersion() & 0x80000000u)) { strcpy(rg, "(NT: a program cannot read the registers)"); return; }
    idle();
    k = sprintf(rg, "fg=%02x bg=%02x fgc=%04x bgc=%04x wm=%04x rm=%04x cur=%d,%d dst=%d,%d maj=%d", inw(0xbae8) & 255, inw(0xb6e8) & 255, inw(0xa6e8), inw(0xa2e8), inw(0xaae8), inw(0xaee8), inw(0x86e8), inw(0x82e8), inw(0x8ee8), inw(0x8ae8), inw(0x96e8));
    for (i = 0; i < 11; i++) { outw(0xbee8, 0xf000 | i); if (i != 9 && i != 8) k += sprintf(rg + k, " %s=%03x", n[i], inw(0xbee8) & (i == 7 ? 0x1fff : 0xfff)); }
}
/* The part of the screen that is used: at most 800 x 560, at most the mode. The software copy has the depth of the screen: GDI converts colours in its own way */
static int W = 800, H = 560, deep;
static void *dp, *rp, *vp;
static unsigned px(void *p, int i) { return deep ? ((unsigned *)p)[i] & 0xffffff : ((unsigned short *)p)[i] & 0x7fff; }
static void setpx(void *p, int i, unsigned v) { if (deep) ((unsigned *)p)[i] = v * 0x10305 & 0xffffff; else ((unsigned short *)p)[i] = v & 0x7fff; }
 static HDC hs, hd, hr, hv, hvm, hmo; static HBITMAP bd, br, bv, bvm, bmo; static HPEN pen; static HBRUSH sol, pat; static HFONT fo;
static HBITMAP dib(HDC c, int w, int h, void **p)
{ BITMAPINFO b; HBITMAP x; ZeroMemory(&b, sizeof b); b.bmiHeader.biSize = sizeof b.bmiHeader; b.bmiHeader.biWidth = w; b.bmiHeader.biHeight = -h; b.bmiHeader.biPlanes = 1; b.bmiHeader.biBitCount = deep ? 32 : 16; x = CreateDIBSection(c, &b, DIB_RGB_COLORS, p, 0, 0); SelectObject(c, x); return x; }
enum { DDB_COPY, DDB_AND, DDB_OR, DDB_XOR, DDB_NOTCOPY, SCR_COPY, SCR_XOR, MONO, FILL, PATT, INV, TEXT_T, TEXT_O, LINE, DIB_COPY, DDB_UP, ICONLIKE, KINDS };
static const char *N[] = { "bitmap->screen SRCCOPY", "bitmap->screen SRCAND", "bitmap->screen SRCPAINT", "bitmap->screen SRCINVERT", "bitmap->screen NOTSRCCOPY", "screen->screen SRCCOPY", "screen->screen SRCINVERT", "mono bitmap->screen", "solid fill", "pattern fill", "invert", "text transparent", "text opaque", "line", "DIB section->screen", "screen->bitmap->screen", "mask and image (icon)" };
/* Does a line pass exactly between two pixels? There the S3 driver (8514/A error term: 2 * min - max - (dx > 0)) and GDI's software lines round differently when dx < 0.
   And the driver takes the clipped end of a line that leaves the screen for its slope. Both cases are left out: every difference is an error of the engine */
int WINAPI GetRandomRgn(HDC, HRGN, INT);
/* what of the window can be seen: 'whole' or the rectangles (another window in front of it cuts the operations into pieces) */
static void seen(char *o)
{
    static char b[4096]; RGNDATA *g = (RGNDATA *)b; HRGN h = CreateRectRgn(0, 0, 0, 0); int i, n; RECT *q = (RECT *)g->Buffer; *o = 0;
    if (GetRandomRgn(hs, h, 4) != 1 || !GetRegionData(h, sizeof b, g)) { strcpy(o, "?"); DeleteObject(h); return; }
    n = g->rdh.nCount; if (n < 2) strcpy(o, "whole"); else for (i = 0; i < n && i < 8; i++) o += sprintf(o, "%ld,%ld-%ld,%ld ", q[i].left, q[i].top, q[i].right, q[i].bottom);
    DeleteObject(h);
}
static int tie(int dx, int dy) { int M = dx > dy ? dx : dy, m = dx + dy - M, a = M, b = m, c; while (b) { c = a % b; a = b; b = c; } return m && (M / a) % 2 == 0; }
static void op(HDC d, int s, int k, int x, int y, int w, int h, int sx, int sy, int z)       /* s: 1 = screen, 0 = software copy */
{
    HDC v = s ? hv : hvm; static const DWORD ro[] = { SRCCOPY, SRCAND, SRCPAINT, SRCINVERT, NOTSRCCOPY }; char t[64]; RECT r;
    switch (k) {
    case DDB_COPY: case DDB_AND: case DDB_OR: case DDB_XOR: case DDB_NOTCOPY: BitBlt(d, x, y, w, h, v, sx, sy, ro[k]); break;
    case SCR_COPY: BitBlt(d, x, y, w, h, d, sx * 3 % (W - w), sy * 2 % (H - h), SRCCOPY); break;
    case SCR_XOR: BitBlt(d, x, y, w, h, d, sx * 3 % (W - w), sy * 2 % (H - h), SRCINVERT); break;
    case MONO: SetTextColor(d, RGB(z & 248, 80, 160)); SetBkColor(d, RGB(16, z & 248, 240)); BitBlt(d, x, y, w, h, hmo, sx, sy, SRCCOPY); break;
    case FILL: SelectObject(d, sol); PatBlt(d, x, y, w, h, PATCOPY); break;
    case PATT: SetTextColor(d, 0xffffff); SetBkColor(d, 0x804020); SelectObject(d, pat); PatBlt(d, x, y, w, h, (z & 1) ? PATCOPY : PATINVERT); break;
    case INV: PatBlt(d, x, y, w, h, DSTINVERT); break;
    case TEXT_T: case TEXT_O: sprintf(t, "My Computer %d Outlook", z); t[4 + z % 18] = 0; SelectObject(d, fo); SetBkMode(d, k == TEXT_O ? OPAQUE : TRANSPARENT); SetTextColor(d, 0xffffff); SetBkColor(d, 0x808000); r.left = x; r.top = y; r.right = x + w; r.bottom = y + h; ExtTextOutA(d, x + (sx & 7) - 3, y + (sy & 3), ETO_CLIPPED | (k == TEXT_O ? ETO_OPAQUE : 0), &r, t, strlen(t), 0); break;
    case LINE: { int X = x + w - (z % (2 * w)), Y = y + h; if (X < 0) X = 0; if (X < x) while (tie(x - X, Y - y)) Y++; SelectObject(d, pen); MoveToEx(d, x, y, 0); LineTo(d, X, Y); break; }
    case DIB_COPY: BitBlt(d, x, y, w, h, hvm, sx, sy, SRCCOPY); break;
    case DDB_UP: BitBlt(v, sx, sy, w, h, d, x, y, SRCCOPY); BitBlt(d, x + 17, y + 9, w, h, v, sx, sy, SRCCOPY); break;
    case ICONLIKE: BitBlt(d, x, y, w, h, hmo, sx, sy, SRCAND); BitBlt(d, x, y, w, h, v, sx, sy, SRCPAINT); break;
    }
}
int main(int argc, char **argv)
{
    int n = argc > 1 ? atoi(argv[1]) : 2000, i, j, e, bad[KINDS] = { 0 }, cnt[KINDS] = { 0 }, big; HWND w; MSG ms; LOGBRUSH lb; static unsigned short P[8] = { 0x55, 0xaa, 0x33, 0xcc, 0x0f, 0xf0, 0x81, 0x7e }; HBITMAP pb; static unsigned char mb[128 * 16];
    f = fopen(argc > 2 ? argv[2] : "GDICHK.TXT", "w"); if (!f) return 1; if (argc > 3) rs = atoi(argv[3]);
    if (argc > 6) { DEVMODEA dm; LONG c; int m; for (m = 0; ; m++) { ZeroMemory(&dm, sizeof dm); dm.dmSize = sizeof dm; if (!EnumDisplaySettingsA(0, m, &dm)) { fprintf(f, "no mode %s x %s x %s\n", argv[4], argv[5], argv[6]); fclose(f); return 1; }
            if ((int)dm.dmPelsWidth == atoi(argv[4]) && (int)dm.dmPelsHeight == atoi(argv[5]) && (int)dm.dmBitsPerPel == atoi(argv[6])) break; }
        dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL; c = ChangeDisplaySettingsA(&dm, CDS_FULLSCREEN); fprintf(f, "mode %s x %s x %s: %ld\n", argv[4], argv[5], argv[6], c); fflush(f); if (c) { fclose(f); return 1; } Sleep(1500); }
    hs = GetDC(0); if (GetDeviceCaps(hs, HORZRES) < W) W = GetDeviceCaps(hs, HORZRES); if (GetDeviceCaps(hs, VERTRES) < H) H = GetDeviceCaps(hs, VERTRES); deep = GetDeviceCaps(hs, BITSPIXEL) == 32; ReleaseDC(0, hs);
    w = CreateWindowExA(WS_EX_TOPMOST, "STATIC", "", WS_POPUP | WS_VISIBLE, 0, 0, W, H, 0, 0, GetModuleHandleA(0), 0); for (i = 0; i < 20; i++) { while (PeekMessageA(&ms, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&ms); Sleep(10); }
    ShowCursor(0); hs = GetDC(w); fprintf(f, "%dx%d, %d bits\n", GetDeviceCaps(hs, HORZRES), GetDeviceCaps(hs, VERTRES), GetDeviceCaps(hs, BITSPIXEL));
    hd = CreateCompatibleDC(hs); hr = CreateCompatibleDC(hs); hv = CreateCompatibleDC(hs); hvm = CreateCompatibleDC(hs); hmo = CreateCompatibleDC(hs);
    bd = dib(hd, W, H, &dp); br = dib(hr, W, H, &rp); bvm = dib(hvm, 256, 256, &vp); bv = CreateCompatibleBitmap(hs, 256, 256); SelectObject(hv, bv);
    for (i = 0; i < 65536; i++) setpx(vp, i, (i & 255) * 5 + (i >> 8) * 37 * 64); for (i = 0; i < W * H; i++) setpx(dp, i, i * 3 + i / W * 1111);
    for (i = 0; i < (int)sizeof mb; i++) mb[i] = i * 37 ^ i >> 3; bmo = CreateBitmap(256, 256, 1, 1, 0); SelectObject(hmo, bmo); PatBlt(hmo, 0, 0, 256, 256, WHITENESS); for (i = 0; i < 200; i++) { SelectObject(hmo, GetStockObject(BLACK_BRUSH)); PatBlt(hmo, R(250), R(250), 1 + R(17), 1 + R(9), DSTINVERT); }
    BitBlt(hv, 0, 0, 256, 256, hvm, 0, 0, SRCCOPY); BitBlt(hs, 0, 0, W, H, hd, 0, 0, SRCCOPY);
    sol = CreateSolidBrush(RGB(16, 160, 224)); pb = CreateBitmap(8, 8, 1, 1, P); lb.lbStyle = BS_PATTERN; lb.lbHatch = (LONG)pb; pat = CreateBrushIndirect(&lb); pen = CreatePen(PS_SOLID, 1, RGB(255, 255, 0)); fo = CreateFontA(-11, 0, 0, 0, 400, 0, 0, 0, 0, 0, 0, 0, 0, "MS Sans Serif");
    for (i = 0; i < n; i++) {
        int k = R(KINDS), ww, hh, x, y, sx, sy, z = R(10000), x0, y0, x1, y1, m = 0, fx = 0, fy = 0, cl = 9999, cr = -1; unsigned a0 = 0, b0 = 0, gp = 0;
        big = R(4) == 0; ww = 1 + R(big ? 200 : 60); hh = 1 + R(big ? 100 : 40); x = R(W - ww - 20); y = R(H - hh - 12); sx = R(256 - ww > 0 ? 256 - ww : 1); sy = R(256 - hh); cnt[k]++;
        op(hd, 0, k, x, y, ww, hh, sx, sy, z); GdiFlush(); op(hs, 1, k, x, y, ww, hh, sx, sy, z); GdiFlush(); regs();
        x0 = x - 12 < 0 ? 0 : x - 12; y0 = y - 4 < 0 ? 0 : y - 4; x1 = x + ww + 32 > W ? W : x + ww + 32; y1 = y + hh + 16 > H ? H : y + hh + 16;
        BitBlt(hr, x0, y0, x1 - x0, y1 - y0, hs, x0, y0, SRCCOPY); GdiFlush();
        for (e = y0; e < y1; e++) for (j = x0; j < x1; j++) if (px(rp, e * W + j) != px(dp, e * W + j)) { if (!m++) { fx = j; fy = e; a0 = px(rp, e * W + j); b0 = px(dp, e * W + j); gp = GetPixel(hs, j, e); } if (j < cl) cl = j; if (j > cr) cr = j; }
        if (m) { if (bad[k]++ < 12) { char c[400]; seen(c); fprintf(f, "#%d, visible: %s; source on the screen %d,%d\n", i, c, sx * 3 % (W - ww), sy * 2 % (H - hh)); fprintf(f, "WRONG %s: dst %d,%d size %dx%d src %d,%d z %d: %d pixels, columns %d..%d (relative %d..%d), first at %d,%d: %04x instead of %04x (GetPixel %06x)\n    %s\n    line:", N[k], x, y, ww, hh, sx, sy, z, m, cl, cr, cl - x, cr - x, fx, fy, a0, b0, gp, rg);
                for (j = cl - 6 < x0 ? x0 : cl - 6; j < cl + 14 && j < x1; j++) fprintf(f, " %04x/%04x", px(rp, fy * W + j), px(dp, fy * W + j)); fprintf(f, "\n"); fflush(f); }
            BitBlt(hs, x0, y0, x1 - x0, y1 - y0, hd, x0, y0, SRCCOPY); GdiFlush();
            BitBlt(hr, x0, y0, x1 - x0, y1 - y0, hs, x0, y0, SRCCOPY); GdiFlush(); for (m = 0, e = y0; e < y1; e++) for (j = x0; j < x1; j++) m += px(rp, e * W + j) != px(dp, e * W + j); if (m && bad[k] < 4) fprintf(f, "    (still %d wrong after a copy from memory)\n", m); }
    }
    for (i = 0, j = 0; i < KINDS; i++) { fprintf(f, "%-28s %5d of %5d wrong\n", N[i], bad[i], cnt[i]); j += bad[i]; } fprintf(f, "%s: %d of %d operations wrong\n", j ? "ERRORS" : "ALL RIGHT", j, n); fclose(f); if (argc > 6) ChangeDisplaySettingsA(0, 0); return j != 0;
}
