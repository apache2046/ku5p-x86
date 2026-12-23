/* modechk.c - shows an exactly known picture in every DirectDraw display mode and logs the CRTC registers (own code) */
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
/* picture: XOR texture of 5-bit colours, white 1-pixel frame, mode number as 8 blocks of 16 x 16 pixels at (32,32) */
static int idx(int x, int y, int w, int h, int m)
{
    if (x == 0 || y == 0 || x == w - 1 || y == h - 1) return 255;
    if (y >= 32 && y < 48 && x >= 32 && x < 160) return (m >> ((x - 32) >> 4)) & 1 ? 255 : 0;
    return ((x ^ y) & 127) + 1;
}
static void col(int i, int *r, int *g, int *b) { if (i == 255) *r = *g = *b = 31; else if (!i) *r = *g = *b = 0; else { *r = (i & 7) * 4 + 1; *g = ((i >> 3) & 7) * 4 + 1; *b = ((i >> 6) & 3) * 8 + 1; } }
static LRESULT CALLBACK wp(HWND w, UINT m, WPARAM a, LPARAM b) { return DefWindowProcA(w, m, a, b); }
int main(int argc, char **argv)
{
    LPDIRECTDRAW dd; LPDIRECTDRAWSURFACE s; LPDIRECTDRAWPALETTE pal; DDSURFACEDESC d; HMODULE l = LoadLibraryA("ddraw.dll"); DDC mk; HRESULT r; int k, x, y, i, hold = argc > 1 ? atoi(argv[1]) : 4000; HWND w; WNDCLASSA c; FILE *f; PALETTEENTRY pe[256]; MSG ms;
    f = fopen(argc > 2 ? argv[2] : "MODECHK.TXT", "w"); if (!f || !l) return 1;
    mk = (DDC)GetProcAddress(l, "DirectDrawCreate"); if (!mk || mk(0, &dd, 0)) { fprintf(f, "no DirectDraw\n"); return 1; }
    ZeroMemory(&c, sizeof c); c.lpfnWndProc = wp; c.hInstance = GetModuleHandleA(0); c.lpszClassName = "modechk"; RegisterClassA(&c);
    w = CreateWindowExA(WS_EX_TOPMOST, "modechk", "modechk", WS_POPUP | WS_VISIBLE, 0, 0, 640, 480, 0, 0, c.hInstance, 0); ShowCursor(FALSE);
    IDirectDraw_SetCooperativeLevel(dd, w, DDSCL_EXCLUSIVE | DDSCL_FULLSCREEN | DDSCL_ALLOWMODEX);
    M[nm].w = 0; IDirectDraw_EnumDisplayModes(dd, 0, 0, 0, cb); fprintf(f, "%d modes\n", nm);
    for (i = 0; i < 256; i++) { int R, G, B; col(i, &R, &G, &B); pe[i].peRed = R << 3; pe[i].peGreen = G << 3; pe[i].peBlue = B << 3; pe[i].peFlags = PC_NOCOLLAPSE; }
    for (k = 0; k < nm; k++) {
        if (M[k].b != 8 && M[k].b != 16) { fprintf(f, "mode %d: %d x %d x %d skipped\n", k, M[k].w, M[k].h, M[k].b); continue; }
        r = IDirectDraw_SetDisplayMode(dd, M[k].w, M[k].h, M[k].b); if (r) { fprintf(f, "mode %d: %d x %d x %d set failed %08lx\n", k, M[k].w, M[k].h, M[k].b, r); continue; }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; d.dwFlags = DDSD_CAPS; d.ddsCaps.dwCaps = DDSCAPS_PRIMARYSURFACE; if ((r = IDirectDraw_CreateSurface(dd, &d, &s, 0))) { fprintf(f, "mode %d: no primary %08lx\n", k, r); continue; }
        pal = 0; if (M[k].b == 8) { IDirectDraw_CreatePalette(dd, DDPCAPS_8BIT | DDPCAPS_ALLOW256, pe, &pal, 0); if (pal) IDirectDrawSurface_SetPalette(s, pal); }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; r = IDirectDrawSurface_Lock(s, 0, &d, DDLOCK_WAIT, 0);
        if (!r) { unsigned gm = d.ddpfPixelFormat.dwGBitMask;
            for (y = 0; y < M[k].h; y++) for (x = 0; x < M[k].w; x++) { int q = idx(x, y, M[k].w, M[k].h, k); if (M[k].b == 8) ((unsigned char *)d.lpSurface)[y * d.lPitch + x] = q;
                else { int R, G, B; col(q, &R, &G, &B); *(unsigned short *)((char *)d.lpSurface + y * d.lPitch + 2 * x) = gm == 0x3e0 ? (R << 10 | G << 5 | B) : (R << 11 | (G * 2 + (G >> 4)) << 5 | B); } }
            IDirectDrawSurface_Unlock(s, 0); }
        fprintf(f, "mode %d: %d x %d x %d pitch %ld lock %08lx misc %02x CR", k, M[k].w, M[k].h, M[k].b, d.lPitch, r, inb(0x3cc));
        for (i = 0; i < 0x70; i++) { if (i == 0x19) i = 0x30; outb(0x3d4, i); fprintf(f, " %02x:%02x", i, inb(0x3d5)); } fprintf(f, "\n"); fflush(f);
        while (PeekMessageA(&ms, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&ms);
        Sleep(hold); IDirectDrawSurface_Release(s); if (pal) IDirectDrawPalette_Release(pal);
    }
    IDirectDraw_RestoreDisplayMode(dd); IDirectDraw_Release(dd); fprintf(f, "done\n"); fclose(f); return 0;
}
