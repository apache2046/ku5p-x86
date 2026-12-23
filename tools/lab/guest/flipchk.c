/* flipchk.c - does a DirectDraw page flip show the other buffer? In every mode that has room for a back buffer: the front buffer gets picture 0,
   the back buffer picture 1; then flips, each picture held for a while. The picture carries its number (8 blocks at (32,32)) and the mode
   (8 blocks at (32,64)). Also logs the capabilities of the driver and tries an overlay. (own code)
   usage: flipchk [hold ms] [log file] */
#define CINTERFACE
#include <windows.h>
#include <ddraw.h>
#include <stdio.h>
#include <stdlib.h>
typedef HRESULT (WINAPI *DDC)(GUID *, LPDIRECTDRAW *, IUnknown *);
static struct { int w, h, b; } M[64]; static int nm;
static HRESULT WINAPI cb(LPDDSURFACEDESC d, LPVOID c)
{
    int i; for (i = 0; i < nm; i++) if (M[i].w == (int)d->dwWidth && M[i].h == (int)d->dwHeight && M[i].b == (int)d->ddpfPixelFormat.dwRGBBitCount) return DDENUMRET_OK;
    if (nm < 64) { M[nm].w = d->dwWidth; M[nm].h = d->dwHeight; M[nm++].b = d->ddpfPixelFormat.dwRGBBitCount; } return DDENUMRET_OK;
}
static unsigned char inb(unsigned short p) { unsigned char v; __asm__ volatile("inb %1,%0" : "=a"(v) : "Nd"(p)); return v; }
static void outb(unsigned short p, unsigned char v) { __asm__ volatile("outb %0,%1" : : "a"(v), "Nd"(p)); }
static int cr(int i) { outb(0x3d4, i); return inb(0x3d5); }
static int idx(int x, int y, int w, int h, int m, int pic)
{
    if (x == 0 || y == 0 || x == w - 1 || y == h - 1) return 255;
    if (y >= 32 && y < 48 && x >= 32 && x < 160) return (pic >> ((x - 32) >> 4)) & 1 ? 255 : 0;
    if (y >= 64 && y < 80 && x >= 32 && x < 160) return (m >> ((x - 32) >> 4)) & 1 ? 255 : 0;
    return pic & 1 ? ((x + y) & 127) + 1 : ((x ^ y) & 127) + 1;
}
static void col(int i, int *r, int *g, int *b) { if (i == 255) *r = *g = *b = 31; else if (!i) *r = *g = *b = 0; else { *r = (i & 7) * 4 + 1; *g = ((i >> 3) & 7) * 4 + 1; *b = ((i >> 6) & 3) * 8 + 1; } }
static void draw(LPDIRECTDRAWSURFACE s, int k, int pic, FILE *f)
{
    DDSURFACEDESC d; HRESULT r; int x, y; ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; r = IDirectDrawSurface_Lock(s, 0, &d, DDLOCK_WAIT, 0);
    if (r) { fprintf(f, "  lock failed %08lx\n", r); return; }
    { unsigned gm = d.ddpfPixelFormat.dwGBitMask; for (y = 0; y < M[k].h; y++) for (x = 0; x < M[k].w; x++) { int q = idx(x, y, M[k].w, M[k].h, k, pic), R, G, B; col(q, &R, &G, &B);
        if (M[k].b == 8) ((unsigned char *)d.lpSurface)[y * d.lPitch + x] = q;
        else if (M[k].b == 16) *(unsigned short *)((char *)d.lpSurface + y * d.lPitch + 2 * x) = gm == 0x3e0 ? (R << 10 | G << 5 | B) : (R << 11 | (G * 2 + (G >> 4)) << 5 | B);
        else *(unsigned *)((char *)d.lpSurface + y * d.lPitch + 4 * x) = (R << 3 | R >> 2) << 16 | (G << 3 | G >> 2) << 8 | (B << 3 | B >> 2); } }
    fprintf(f, "  picture %d at %p, pitch %ld\n", pic, d.lpSurface, d.lPitch); IDirectDrawSurface_Unlock(s, 0);
}
static LRESULT CALLBACK wp(HWND w, UINT m, WPARAM a, LPARAM b) { return DefWindowProcA(w, m, a, b); }
int main(int argc, char **argv)
{
    LPDIRECTDRAW dd; LPDIRECTDRAWSURFACE s, bk; LPDIRECTDRAWPALETTE pal; DDSURFACEDESC d; DDSCAPS sc; DDCAPS hw, sw; HMODULE l = LoadLibraryA("ddraw.dll"); DDC mk; HRESULT r; int k, i, n, hold = argc > 1 ? atoi(argv[1]) : 1500; HWND w; WNDCLASSA c; FILE *f; PALETTEENTRY pe[256]; MSG ms; DWORD t, codes[32], nc = 32;
    f = fopen(argc > 2 ? argv[2] : "FLIPCHK.TXT", "w"); if (!f || !l) return 1;
    mk = (DDC)GetProcAddress(l, "DirectDrawCreate"); if (!mk || mk(0, &dd, 0)) { fprintf(f, "no DirectDraw\n"); return 1; }
    ZeroMemory(&hw, sizeof hw); hw.dwSize = sizeof hw; ZeroMemory(&sw, sizeof sw); sw.dwSize = sizeof sw; r = IDirectDraw_GetCaps(dd, &hw, &sw);
    fprintf(f, "caps %08lx: caps %08lx caps2 %08lx key %08lx fx %08lx fourcc %lu, video memory %lu total %lu free, overlays %lu, stretch %lu..%lu, align %lu %lu %lu %lu, surface caps %08lx\n", r, hw.dwCaps, hw.dwCaps2, hw.dwCKeyCaps, hw.dwFXCaps, hw.dwNumFourCCCodes, hw.dwVidMemTotal, hw.dwVidMemFree, hw.dwMaxVisibleOverlays, hw.dwMinOverlayStretch, hw.dwMaxOverlayStretch, hw.dwAlignBoundarySrc, hw.dwAlignSizeSrc, hw.dwAlignBoundaryDest, hw.dwAlignSizeDest, hw.ddsCaps.dwCaps);
    if (!IDirectDraw_GetFourCCCodes(dd, &nc, codes)) for (i = 0; i < (int)nc && i < 32; i++) fprintf(f, "  format %.4s (%08lx)\n", (char *)&codes[i], codes[i]);
    ZeroMemory(&c, sizeof c); c.lpfnWndProc = wp; c.hInstance = GetModuleHandleA(0); c.lpszClassName = "flipchk"; RegisterClassA(&c);
    w = CreateWindowExA(WS_EX_TOPMOST, "flipchk", "flipchk", WS_POPUP | WS_VISIBLE, 0, 0, 640, 480, 0, 0, c.hInstance, 0); ShowCursor(FALSE);
    IDirectDraw_SetCooperativeLevel(dd, w, DDSCL_EXCLUSIVE | DDSCL_FULLSCREEN | DDSCL_ALLOWMODEX);
    IDirectDraw_EnumDisplayModes(dd, 0, 0, 0, cb); fprintf(f, "%d modes\n", nm); for (k = 0; k < nm; k++) fprintf(f, "mode %d: %d x %d x %d\n", k, M[k].w, M[k].h, M[k].b); fflush(f);
    for (i = 0; i < 256; i++) { int R, G, B; col(i, &R, &G, &B); pe[i].peRed = R << 3; pe[i].peGreen = G << 3; pe[i].peBlue = B << 3; pe[i].peFlags = PC_NOCOLLAPSE; }
    for (k = 0; k < nm; k++) {
        if (M[k].b != 8 && M[k].b != 16 && M[k].b != 32) continue;
        r = IDirectDraw_SetDisplayMode(dd, M[k].w, M[k].h, M[k].b); if (r) { fprintf(f, "MODE %d: set failed %08lx\n", k, r); continue; }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; d.dwFlags = DDSD_CAPS | DDSD_BACKBUFFERCOUNT; d.ddsCaps.dwCaps = DDSCAPS_PRIMARYSURFACE | DDSCAPS_FLIP | DDSCAPS_COMPLEX; d.dwBackBufferCount = 1;
        if ((r = IDirectDraw_CreateSurface(dd, &d, &s, 0))) { fprintf(f, "MODE %d: %d x %d x %d no back buffer %08lx\n", k, M[k].w, M[k].h, M[k].b, r); continue; }
        ZeroMemory(&sc, sizeof sc); sc.dwCaps = DDSCAPS_BACKBUFFER; r = IDirectDrawSurface_GetAttachedSurface(s, &sc, &bk); if (r) { fprintf(f, "MODE %d: no attached surface %08lx\n", k, r); IDirectDrawSurface_Release(s); continue; }
        pal = 0; if (M[k].b == 8) { IDirectDraw_CreatePalette(dd, DDPCAPS_8BIT | DDPCAPS_ALLOW256, pe, &pal, 0); if (pal) IDirectDrawSurface_SetPalette(s, pal); }
        fprintf(f, "MODE %d: %d x %d x %d\n", k, M[k].w, M[k].h, M[k].b); draw(s, k, 0, f); draw(bk, k, 1, f);
        for (n = 0; n < 4; n++) { /* 0 is shown; after flip 1: picture 1, after flip 2: picture 0 ... */
            if (n) { r = IDirectDrawSurface_Flip(s, 0, DDFLIP_WAIT); if (r) fprintf(f, "  flip failed %08lx\n", r); }
            fprintf(f, "  shown now: picture %d; start %02x%02x CR31 %02x CR51 %02x CR67 %02x CR69 %02x\n", n & 1, cr(0x0c), cr(0x0d), cr(0x31), cr(0x51), cr(0x67), cr(0x69)); fflush(f);
            while (PeekMessageA(&ms, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&ms); Sleep(hold);
        }
        t = GetTickCount(); for (n = 0; n < 60; n++) IDirectDrawSurface_Flip(s, 0, DDFLIP_WAIT); t = GetTickCount() - t; fprintf(f, "  60 flips in %lu ms\n", t); fflush(f);
        IDirectDrawSurface_Release(s); if (pal) IDirectDrawPalette_Release(pal);
    }
    IDirectDraw_RestoreDisplayMode(dd); IDirectDraw_Release(dd); fprintf(f, "done\n"); fclose(f); return 0;
}
