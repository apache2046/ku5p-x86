/* fliprun.c - a game's loop: draw the whole back buffer in one colour, flip, draw at once again. Every picture on the monitor must have ONE colour; a mixed one means that the driver
   was told too early that a flip was done and the drawing went into the buffer still on the screen. Two ways to draw: the engine (Blt colour fill) and the processor (Lock, rep stosd).
   usage: fliprun [ms for each part] [log file]        (own code) */
#define CINTERFACE
#include <windows.h>
#include <ddraw.h>
#include <stdio.h>
#include <stdlib.h>
typedef HRESULT (WINAPI *DDC)(GUID *, LPDIRECTDRAW *, IUnknown *);
static LRESULT CALLBACK wp(HWND w, UINT m, WPARAM a, LPARAM b) { return DefWindowProcA(w, m, a, b); }
static const int MO[][3] = { { 320, 200, 8 }, { 320, 240, 16 }, { 512, 384, 8 }, { 640, 480, 8 }, { 640, 480, 16 }, { 800, 600, 8 }, { 800, 600, 16 }, { 640, 480, 32 } };
/* colour of picture n: steps of 1 in a 5-bit channel each, so that neighbours differ: the number modulo 31 * 31 is red and green, blue is 31 as a mark */
static unsigned colour(int n, int b, unsigned gm) { unsigned r = 1 + n % 31, g = 1 + n / 31 % 31; if (b == 8) return 1 + n % 240; if (b == 32) return (r << 3 | r >> 2) << 16 | (g << 3 | g >> 2) << 8 | 255; if (gm == 0x3e0) return r << 10 | g << 5 | 31; return r << 11 | (g * 2 + (g >> 4)) << 5 | 31; }
int main(int argc, char **argv)
{
    LPDIRECTDRAW dd; LPDIRECTDRAWSURFACE s, bk; LPDIRECTDRAWPALETTE pal; DDSURFACEDESC d; DDSCAPS sc; HMODULE l = LoadLibraryA("ddraw.dll"); DDC mk; HRESULT r; int k, i, way, T = argc > 1 ? atoi(argv[1]) : 1500; HWND w; WNDCLASSA c; MSG ms; PALETTEENTRY pe[256];
    FILE *f = fopen(argc > 2 ? argv[2] : "FLIPRUN.TXT", "w"); if (!f || !l) return 1;
    mk = (DDC)GetProcAddress(l, "DirectDrawCreate"); if (!mk || mk(0, &dd, 0)) { fprintf(f, "no DirectDraw\n"); return 1; }
    ZeroMemory(&c, sizeof c); c.lpfnWndProc = wp; c.hInstance = GetModuleHandleA(0); c.lpszClassName = "fliprun"; RegisterClassA(&c);
    w = CreateWindowExA(WS_EX_TOPMOST, "fliprun", "fliprun", WS_POPUP | WS_VISIBLE, 0, 0, 640, 480, 0, 0, c.hInstance, 0); ShowCursor(FALSE);
    IDirectDraw_SetCooperativeLevel(dd, w, DDSCL_EXCLUSIVE | DDSCL_FULLSCREEN | DDSCL_ALLOWMODEX);
    for (i = 0; i < 256; i++) { int n = i - 1; pe[i].peRed = i ? (1 + n % 31) << 3 : 0; pe[i].peGreen = i ? (1 + n / 31 % 31) << 3 : 0; pe[i].peBlue = i ? 31 << 3 : 0; pe[i].peFlags = PC_NOCOLLAPSE; }
    for (k = 0; k < (int)(sizeof MO / sizeof MO[0]); k++) for (way = 0; way < 2; way++) {
        int W = MO[k][0], H = MO[k][1], b = MO[k][2], n = 0; DWORD t0, busy = 0;
        r = IDirectDraw_SetDisplayMode(dd, W, H, b); if (r) { fprintf(f, "%dx%dx%d: set failed %08lx\n", W, H, b, r); continue; }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; d.dwFlags = DDSD_CAPS | DDSD_BACKBUFFERCOUNT; d.ddsCaps.dwCaps = DDSCAPS_PRIMARYSURFACE | DDSCAPS_FLIP | DDSCAPS_COMPLEX; d.dwBackBufferCount = 1;
        if ((r = IDirectDraw_CreateSurface(dd, &d, &s, 0))) { fprintf(f, "%dx%dx%d: no back buffer %08lx\n", W, H, b, r); continue; }
        ZeroMemory(&sc, sizeof sc); sc.dwCaps = DDSCAPS_BACKBUFFER; if ((r = IDirectDrawSurface_GetAttachedSurface(s, &sc, &bk))) { fprintf(f, "no attached surface %08lx\n", r); IDirectDrawSurface_Release(s); continue; }
        pal = 0; if (b == 8) { IDirectDraw_CreatePalette(dd, DDPCAPS_8BIT | DDPCAPS_ALLOW256, pe, &pal, 0); if (pal) IDirectDrawSurface_SetPalette(s, pal); }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; IDirectDrawSurface_GetSurfaceDesc(s, &d); { unsigned gm = d.ddpfPixelFormat.dwGBitMask; LARGE_INTEGER q0, q1, qf, qs; QueryPerformanceFrequency(&qf); qs.QuadPart = 0; Sleep(200); t0 = GetTickCount();
        while (GetTickCount() - t0 < (DWORD)T) {
            unsigned v = colour(n, b, gm);
            if (!way) { DDBLTFX x; ZeroMemory(&x, sizeof x); x.dwSize = sizeof x; x.dwFillColor = v; r = IDirectDrawSurface_Blt(bk, 0, 0, 0, DDBLT_COLORFILL | DDBLT_WAIT, &x); if (r) { fprintf(f, "Blt %08lx\n", r); break; } }
            else { int y; ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; r = IDirectDrawSurface_Lock(bk, 0, &d, DDLOCK_WAIT, 0); if (r) { fprintf(f, "Lock %08lx\n", r); break; } if (b == 8) v |= v << 8; if (b < 32) v |= v << 16;
                for (y = 0; y < H; y++) { void *p = (char *)d.lpSurface + y * d.lPitch; int cnt = W * b / 32; __asm__ volatile("cld; rep stosl" : "+D"(p), "+c"(cnt) : "a"(v) : "memory"); } IDirectDrawSurface_Unlock(bk, 0); }
            QueryPerformanceCounter(&q0); r = IDirectDrawSurface_Flip(s, 0, DDFLIP_WAIT); QueryPerformanceCounter(&q1); qs.QuadPart += q1.QuadPart - q0.QuadPart; if (r) { fprintf(f, "Flip %08lx\n", r); break; }
            n++; while (PeekMessageA(&ms, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&ms);
        }
        t0 = GetTickCount() - t0; fprintf(f, "%dx%dx%d %s: %d flips in %lu ms = %lu.%lu a second, %lu us in each Flip\n", W, H, b, way ? "CPU" : "engine", n, t0, n * 1000ul / t0, n * 10000ul / t0 % 10, n ? (DWORD)(qs.QuadPart * 1000000 / qf.QuadPart / n) : 0); fflush(f); }
        IDirectDrawSurface_Release(s); if (pal) IDirectDrawPalette_Release(pal);
    }
    IDirectDraw_RestoreDisplayMode(dd); IDirectDraw_Release(dd); fprintf(f, "done\n"); fclose(f); return 0;
}
