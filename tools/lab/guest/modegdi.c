/* modegdi.c - like modechk, but through ChangeDisplaySettings/GDI (the way SDL 1.2's windib driver sets modes): two-colour pattern, CRTC log */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
static unsigned char inb(unsigned short p) { unsigned char v; __asm__ volatile("inb %1,%0" : "=a"(v) : "Nd"(p)); return v; }
static void outb(unsigned short p, unsigned char v) { __asm__ volatile("outb %0,%1" : : "a"(v), "Nd"(p)); }
static LRESULT CALLBACK wp(HWND w, UINT m, WPARAM a, LPARAM b) { return DefWindowProcA(w, m, a, b); }
int main(int argc, char **argv)
{
    DEVMODEA d, L[96]; int n = 0, i, k, x, y, hold = argc > 1 ? atoi(argv[1]) : 3500; FILE *f = fopen(argc > 2 ? argv[2] : "MODEGDI.TXT", "w"); WNDCLASSA c; HWND w; MSG ms;
    ZeroMemory(&d, sizeof d); d.dmSize = sizeof d;
    for (i = 0; EnumDisplaySettingsA(0, i, &d) && n < 96; i++) { fprintf(f, "enum %d x %d x %d @ %d\n", (int)d.dmPelsWidth, (int)d.dmPelsHeight, (int)d.dmBitsPerPel, (int)d.dmDisplayFrequency); if (d.dmBitsPerPel == 8 || d.dmBitsPerPel == 16) L[n++] = d; }
    ZeroMemory(&c, sizeof c); c.lpfnWndProc = wp; c.hInstance = GetModuleHandleA(0); c.lpszClassName = "modegdi"; RegisterClassA(&c); ShowCursor(FALSE);
    for (k = 0; k < n; k++) { long r = ChangeDisplaySettingsA(&L[k], CDS_FULLSCREEN); int W = L[k].dmPelsWidth, H = L[k].dmPelsHeight; HDC h, m; HBITMAP b; unsigned char *q; int st = ((W + 31) / 32) * 4; struct { BITMAPINFOHEADER h; RGBQUAD c[2]; } bi;
        if (r) { fprintf(f, "gmode %d: %d x %d x %d set failed %ld\n", k, W, H, (int)L[k].dmBitsPerPel, r); continue; }
        w = CreateWindowExA(WS_EX_TOPMOST, "modegdi", "modegdi", WS_POPUP | WS_VISIBLE, 0, 0, W, H, 0, 0, c.hInstance, 0); SetForegroundWindow(w); for (i = 0; i < 20; i++) { while (PeekMessageA(&ms, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&ms); Sleep(10); }
        ZeroMemory(&bi, sizeof bi); bi.h.biSize = sizeof bi.h; bi.h.biWidth = W; bi.h.biHeight = -H; bi.h.biPlanes = 1; bi.h.biBitCount = 1; bi.c[1].rgbRed = bi.c[1].rgbGreen = bi.c[1].rgbBlue = 255;
        h = GetDC(w); m = CreateCompatibleDC(h); b = CreateDIBSection(m, (BITMAPINFO *)&bi, DIB_RGB_COLORS, (void **)&q, 0, 0); SelectObject(m, b);
        for (y = 0; y < H; y++) for (x = 0; x < W; x++) { int v; if (!x || !y || x == W - 1 || y == H - 1) v = 1; else if (y >= 32 && y < 48 && x >= 32 && x < 160) v = (k >> ((x - 32) >> 4)) & 1; else v = ((x ^ y) >> 3) & 1; if (v) q[y * st + (x >> 3)] |= 0x80 >> (x & 7); else q[y * st + (x >> 3)] &= ~(0x80 >> (x & 7)); }
        BitBlt(h, 0, 0, W, H, m, 0, 0, SRCCOPY); GdiFlush();
        fprintf(f, "gmode %d: %d x %d x %d pitch 0 lock 0 misc %02x CR", k, W, H, (int)L[k].dmBitsPerPel, inb(0x3cc)); for (i = 0; i < 0x70; i++) { if (i == 0x19) i = 0x30; outb(0x3d4, i); fprintf(f, " %02x:%02x", i, inb(0x3d5)); } fprintf(f, "\n"); fflush(f);
        Sleep(hold); DeleteDC(m); DeleteObject(b); ReleaseDC(w, h); DestroyWindow(w); }
    ChangeDisplaySettingsA(0, 0); fprintf(f, "done\n"); fclose(f); return 0;
}
