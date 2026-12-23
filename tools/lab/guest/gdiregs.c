/* gdiregs.c - times GDI operations and reads back what the S3 driver programmed into the drawing engine (own code) */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
static unsigned short inw(unsigned short p) { unsigned short v; __asm__ volatile("inw %1,%0" : "=a"(v) : "Nd"(p)); return v; }
static void outw(unsigned short p, unsigned short v) { __asm__ volatile("outw %0,%1" : : "a"(v), "Nd"(p)); }
static FILE *f; static HDC h; static double fq;
static double now(void) { LARGE_INTEGER a; QueryPerformanceCounter(&a); return a.QuadPart / fq; }
static void idle(void) { int i; for (i = 0; i < 1000000 && (inw(0x9ae8) & 0x200); i++) ; }
static void regs(void)
{
    static const char *n[] = { "min", "sT", "sL", "sB", "sR", "pix", "misc", "cmd", "sub", "-", "misc2" }; int i; idle();
    fprintf(f, "    mix fg=%02x bg=%02x fgc=%04x bgc=%04x wm=%04x rm=%04x cur=%d,%d dst=%d,%d maj=%d |", inw(0xbae8) & 255, inw(0xb6e8) & 255, inw(0xa6e8), inw(0xa2e8), inw(0xaae8), inw(0xaee8), inw(0x86e8), inw(0x82e8), inw(0x8ee8), inw(0x8ae8), inw(0x96e8));
    for (i = 0; i < 11; i++) { outw(0xbee8, 0xf000 | i); if (i != 9 && i != 8) fprintf(f, " %s=%03x", n[i], inw(0xbee8) & (i == 7 ? 0x1fff : 0xfff)); } fprintf(f, "\n");
}
static HWND w; static HBRUSH sol, pat; static HDC m; static HBITMAP b; static HPEN pen;
static void op(int k, int i)
{
    static const char *T = "The quick brown fox jumps over the lazy dog 0123456789";
    switch (k) {
    case 0: SelectObject(h, sol); PatBlt(h, 0, 0, 512, 384, PATCOPY); break;
    case 1: SelectObject(h, sol); PatBlt(h, 3, 1, 509, 383, PATCOPY); break;
    case 2: PatBlt(h, 0, 0, 512, 384, BLACKNESS); break;
    case 3: SelectObject(h, sol); PatBlt(h, 0, 0, 512, 384, PATINVERT); break;
    case 4: PatBlt(h, 0, 0, 512, 384, DSTINVERT); break;
    case 5: SelectObject(h, pat); PatBlt(h, 0, 0, 512, 384, PATCOPY); break;
    case 6: BitBlt(h, 400, 0, 320, 320, h, 0, 0, SRCCOPY); break;
    case 7: BitBlt(h, 0, 0, 320, 320, h, 400, 0, SRCCOPY); break;
    case 8: BitBlt(h, 0, 0, 512, 384, h, 0, 16, SRCCOPY); break;
    case 9: BitBlt(h, 0, 16, 512, 384, h, 0, 0, SRCCOPY); break;
    case 10: BitBlt(h, 1, 0, 320, 320, h, 400, 0, SRCCOPY); break;
    case 11: BitBlt(h, 0, 0, 320, 320, h, 400, 0, SRCINVERT); break;
    case 12: BitBlt(h, 0, 0, 320, 320, m, 0, 0, SRCCOPY); break;
    case 13: TextOutA(h, 8, 8 + (i & 15) * 20, T, 54); break;
    case 14: SelectObject(h, pen); MoveToEx(h, 0, 0, 0); LineTo(h, 500, 200 + (i & 63)); break;
    case 15: SelectObject(h, sol); PatBlt(h, 0, 0, 16, 16, PATCOPY); break;
    case 16: BitBlt(h, 100, 100, 32, 32, h, 200, 200, SRCCOPY); break;
    }
}
int main(int argc, char **argv)
{
    static const struct { const char *n; int px, rep; } O[] = { { "PatBlt solid 512x384 at 0", 196608, 60 }, { "PatBlt solid 509x383 at 3,1", 194947, 60 }, { "PatBlt BLACKNESS", 196608, 60 }, { "PatBlt PATINVERT", 196608, 30 }, { "PatBlt DSTINVERT", 196608, 30 }, { "PatBlt 8x8 pattern", 196608, 30 },
        { "BitBlt copy to the right (no overlap)", 102400, 60 }, { "BitBlt copy to the left (no overlap)", 102400, 60 }, { "BitBlt scroll up 16", 196608, 40 }, { "BitBlt scroll down 16", 196608, 40 }, { "BitBlt copy, odd destination", 102400, 60 }, { "BitBlt SRCINVERT", 102400, 30 }, { "BitBlt DIB section to screen", 102400, 60 }, { "TextOut 54 characters", 54, 600 }, { "LineTo ~500", 500, 1000 }, { "PatBlt solid 16x16", 256, 4000 }, { "BitBlt 32x32", 1024, 3000 } };
    LARGE_INTEGER q; int k, i, pass; BITMAPINFO bi; void *p; LOGBRUSH lb; HBITMAP pb; static unsigned short P[8] = { 0x55, 0xaa, 0x55, 0xaa, 0x55, 0xaa, 0x55, 0xaa }; MSG ms;
    f = fopen(argc > 1 ? argv[1] : "GDIREGS.TXT", "w"); if (!f) return 1; QueryPerformanceFrequency(&q); fq = (double)q.QuadPart;
    w = CreateWindowExA(WS_EX_TOPMOST, "STATIC", "", WS_POPUP | WS_VISIBLE, 0, 0, 800, 560, 0, 0, GetModuleHandleA(0), 0); for (i = 0; i < 20; i++) { while (PeekMessageA(&ms, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&ms); Sleep(10); }
    h = GetDC(w); fprintf(f, "%d bpp\n", GetDeviceCaps(h, BITSPIXEL)); sol = CreateSolidBrush(RGB(16, 160, 224)); pb = CreateBitmap(8, 8, 1, 1, P); lb.lbStyle = BS_PATTERN; lb.lbHatch = (LONG)pb; pat = CreateBrushIndirect(&lb); pen = CreatePen(PS_SOLID, 1, RGB(255, 255, 0));
    m = CreateCompatibleDC(h); ZeroMemory(&bi, sizeof bi); bi.bmiHeader.biSize = sizeof bi.bmiHeader; bi.bmiHeader.biWidth = 320; bi.bmiHeader.biHeight = -320; bi.bmiHeader.biPlanes = 1; bi.bmiHeader.biBitCount = 16; b = CreateDIBSection(m, &bi, DIB_RGB_COLORS, &p, 0, 0); SelectObject(m, b); for (i = 0; i < 102400; i++) ((unsigned short *)p)[i] = i * 7;
    for (k = 0; k < (int)(sizeof O / sizeof O[0]); k++) { double t, best = 1e9;
        for (pass = 0; pass < 3; pass++) { GdiFlush(); idle(); t = now(); for (i = 0; i < O[k].rep; i++) op(k, i); GdiFlush(); idle(); t = now() - t; if (t < best) best = t; }
        fprintf(f, "%-38s %8.2f us each %8.2f Mpix/s\n", O[k].n, best * 1e6 / O[k].rep, O[k].px * (double)O[k].rep / best / 1e6); op(k, 0); GdiFlush(); regs(); fflush(f); }
    fprintf(f, "done\n"); fclose(f); return 0;
}
