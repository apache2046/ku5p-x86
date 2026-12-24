/* colors.c - pictures with every level of every colour, to compare the monitor's signal bit by bit: 8 bits a pixel: a palette with all 64 levels of red, green, blue and grey (a VGA DAC has 6 bits);
   16 and 32 bits a pixel: all levels in patterns of x and y. usage: colors [ms for each] [log file]     (own code) */
#define CINTERFACE
#include <windows.h>
#include <ddraw.h>
#include <stdio.h>
#include <stdlib.h>
typedef HRESULT (WINAPI *DDC)(GUID *, LPDIRECTDRAW *, IUnknown *);
static LRESULT CALLBACK wp(HWND w, UINT m, WPARAM a, LPARAM b) { return DefWindowProcA(w, m, a, b); }
static const int MO[][3] = { { 640, 480, 8 }, { 800, 600, 8 }, { 640, 480, 16 }, { 640, 480, 32 }, { 800, 600, 32 }, { 1024, 768, 32 }, { 320, 240, 8 }, { 320, 240, 32 } };
int main(int argc, char **argv)
{
    LPDIRECTDRAW dd; LPDIRECTDRAWSURFACE s; LPDIRECTDRAWPALETTE pal; DDSURFACEDESC d; HMODULE l = LoadLibraryA("ddraw.dll"); DDC mk; HRESULT r; int k, i, x, y, T = argc > 1 ? atoi(argv[1]) : 1200; HWND w; WNDCLASSA c; PALETTEENTRY pe[256]; FILE *f = fopen(argc > 2 ? argv[2] : "COLORS.TXT", "w"); if (!f || !l) return 1;
    mk = (DDC)GetProcAddress(l, "DirectDrawCreate"); if (!mk || mk(0, &dd, 0)) { fprintf(f, "no DirectDraw\n"); return 1; }
    ZeroMemory(&c, sizeof c); c.lpfnWndProc = wp; c.hInstance = GetModuleHandleA(0); c.lpszClassName = "colors"; RegisterClassA(&c); w = CreateWindowExA(WS_EX_TOPMOST, "colors", "colors", WS_POPUP | WS_VISIBLE, 0, 0, 640, 480, 0, 0, c.hInstance, 0); ShowCursor(FALSE);
    IDirectDraw_SetCooperativeLevel(dd, w, DDSCL_EXCLUSIVE | DDSCL_FULLSCREEN | DDSCL_ALLOWMODEX);
    for (i = 0; i < 256; i++) { int v = (i & 63) << 2 | (i & 63) >> 4, g = i >> 6; pe[i].peRed = g == 0 || g == 3 ? v : 0; pe[i].peGreen = g == 1 || g == 3 ? v : 0; pe[i].peBlue = g == 2 || g == 3 ? v : 0; pe[i].peFlags = PC_NOCOLLAPSE; }
    for (k = 0; k < (int)(sizeof MO / sizeof MO[0]); k++) {
        int W = MO[k][0], H = MO[k][1], b = MO[k][2]; r = IDirectDraw_SetDisplayMode(dd, W, H, b); if (r) { fprintf(f, "%dx%dx%d: set failed %08lx\n", W, H, b, r); continue; }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; d.dwFlags = DDSD_CAPS; d.ddsCaps.dwCaps = DDSCAPS_PRIMARYSURFACE; if ((r = IDirectDraw_CreateSurface(dd, &d, &s, 0))) { fprintf(f, "%dx%dx%d: no surface %08lx\n", W, H, b, r); continue; }
        pal = 0; if (b == 8) { IDirectDraw_CreatePalette(dd, DDPCAPS_8BIT | DDPCAPS_ALLOW256, pe, &pal, 0); if (pal) IDirectDrawSurface_SetPalette(s, pal); }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; r = IDirectDrawSurface_Lock(s, 0, &d, DDLOCK_WAIT, 0); if (r) { fprintf(f, "Lock %08lx\n", r); continue; }
        for (y = 0; y < H; y++) { char *p = (char *)d.lpSurface + y * d.lPitch; for (x = 0; x < W; x++) if (b == 8) p[x] = (x + 3 * y) & 255; else if (b == 16) ((unsigned short *)p)[x] = (unsigned short)(x * 257 + y * 4093); else ((unsigned *)p)[x] = (x & 255) << 16 | ((x + y) & 255) << 8 | ((y * 3 + (x >> 2)) & 255); }
        fprintf(f, "%dx%dx%d: green mask %lx\n", W, H, b, d.ddpfPixelFormat.dwGBitMask); fflush(f); IDirectDrawSurface_Unlock(s, 0); Sleep(T); IDirectDrawSurface_Release(s); if (pal) IDirectDrawPalette_Release(pal);
    }
    IDirectDraw_RestoreDisplayMode(dd); IDirectDraw_Release(dd); fprintf(f, "done\n"); fclose(f); return 0;
}
