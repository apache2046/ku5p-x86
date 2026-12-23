/* ddprobe.c - registers of all modes and an overlay; from flipchk.c - does a DirectDraw page flip show the other buffer? In every mode that has room for a back buffer: the front buffer gets picture 0,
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
static void dump(FILE *f, int k)
{
    int i, a; fprintf(f, "mode %d: %d x %d x %d pitch 0 lock 0 misc %02x CR", k, M[k].w, M[k].h, M[k].b, inb(0x3cc));
    for (i = 0; i < 0x70; i++) { if (i == 0x19) i = 0x30; fprintf(f, " %02x:%02x", i, cr(i)); } a = inb(0x3c4); fprintf(f, " SR"); for (i = 0; i < 0x20; i++) { outb(0x3c4, i); fprintf(f, " %02x:%02x", i, inb(0x3c5)); } outb(0x3c4, a); fprintf(f, "\n"); fflush(f);
}
/* a YUY2 picture: luma ramp in x, chroma blocks; written, read back, shown over the primary surface */
static void overlay(LPDIRECTDRAW dd, LPDIRECTDRAWSURFACE pr, int k, DWORD fcc, int w, int h, int dw, int dh, int hold, FILE *f)
{
    DDSURFACEDESC d; LPDIRECTDRAWSURFACE o = 0; HRESULT r; int x, y, bad = 0; RECT s, t; DDOVERLAYFX fx; DDCAPS c;
    ZeroMemory(&c, sizeof c); c.dwSize = sizeof c; IDirectDraw_GetCaps(dd, &c, 0);
    fprintf(f, "OVERLAY %.4s %dx%d to %dx%d in mode %d: %lu bytes free, stretch %lu..%lu align %lu %lu %lu %lu stride %lu, overlays %lu now %lu\n", (char *)&fcc, w, h, dw, dh, k, c.dwVidMemFree, c.dwMinOverlayStretch, c.dwMaxOverlayStretch, c.dwAlignBoundarySrc, c.dwAlignSizeSrc, c.dwAlignBoundaryDest, c.dwAlignSizeDest, c.dwAlignStrideAlign, c.dwMaxVisibleOverlays, c.dwCurrVisibleOverlays);
    ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; d.dwFlags = DDSD_CAPS | DDSD_WIDTH | DDSD_HEIGHT | DDSD_PIXELFORMAT; d.ddsCaps.dwCaps = DDSCAPS_OVERLAY | DDSCAPS_VIDEOMEMORY; d.dwWidth = w; d.dwHeight = h; d.ddpfPixelFormat.dwSize = sizeof(DDPIXELFORMAT); d.ddpfPixelFormat.dwFlags = DDPF_FOURCC; d.ddpfPixelFormat.dwFourCC = fcc; d.ddpfPixelFormat.dwYUVBitCount = 16;
    r = IDirectDraw_CreateSurface(dd, &d, &o, 0); if (r) { fprintf(f, "  create: %08lx\n", r); fflush(f); return; }
    ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; r = IDirectDrawSurface_Lock(o, 0, &d, DDLOCK_WAIT, 0); fprintf(f, "  lock %08lx at %p pitch %ld\n", r, r ? 0 : d.lpSurface, r ? 0 : d.lPitch);
    if (!r) { for (y = 0; y < h; y++) for (x = 0; x < w; x += 2) { unsigned v = (16 + x * 219 / w) | (((x >> 5) & 3) * 48 + 56) << 8 | (16 + (x + 1) * 219 / w) << 16 | (((y >> 5) & 3) * 48 + 56) << 24; *(unsigned *)((char *)d.lpSurface + y * d.lPitch + 2 * x) = v; }
        for (y = 0; y < h; y++) for (x = 0; x < w; x += 2) { unsigned v = (16 + x * 219 / w) | (((x >> 5) & 3) * 48 + 56) << 8 | (16 + (x + 1) * 219 / w) << 16 | (((y >> 5) & 3) * 48 + 56) << 24; bad += *(unsigned *)((char *)d.lpSurface + y * d.lPitch + 2 * x) != v; } IDirectDrawSurface_Unlock(o, 0); fprintf(f, "  %d dwords differ when read back\n", bad); }
    SetRect(&s, 0, 0, w, h); SetRect(&t, 64, 48, 64 + dw, 48 + dh); ZeroMemory(&fx, sizeof fx); fx.dwSize = sizeof fx;
    r = IDirectDrawSurface_UpdateOverlay(o, &s, pr, &t, DDOVER_SHOW, &fx); fprintf(f, "  show without a key: %08lx\n", r); dump(f, k); Sleep(hold);
    fx.dckDestColorkey.dwColorSpaceLowValue = fx.dckDestColorkey.dwColorSpaceHighValue = 0; r = IDirectDrawSurface_UpdateOverlay(o, &s, pr, &t, DDOVER_SHOW | DDOVER_KEYDESTOVERRIDE, &fx); fprintf(f, "  show with the key 0: %08lx\n", r); Sleep(hold);
    r = IDirectDrawSurface_SetOverlayPosition(o, 96, 80); fprintf(f, "  move: %08lx\n", r); fflush(f); Sleep(hold); r = IDirectDrawSurface_UpdateOverlay(o, 0, pr, 0, DDOVER_HIDE, 0); fprintf(f, "  hide: %08lx\n", r); IDirectDrawSurface_Release(o); fflush(f);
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
        r = IDirectDraw_SetDisplayMode(dd, M[k].w, M[k].h, M[k].b); if (r) { fprintf(f, "MODE %d: set failed %08lx\n", k, r); continue; }
        ZeroMemory(&d, sizeof d); d.dwSize = sizeof d; d.dwFlags = DDSD_CAPS; d.ddsCaps.dwCaps = DDSCAPS_PRIMARYSURFACE; if ((r = IDirectDraw_CreateSurface(dd, &d, &s, 0))) { fprintf(f, "MODE %d: no primary %08lx\n", k, r); continue; }
        pal = 0; if (M[k].b == 8) { IDirectDraw_CreatePalette(dd, DDPCAPS_8BIT | DDPCAPS_ALLOW256, pe, &pal, 0); if (pal) IDirectDrawSurface_SetPalette(s, pal); }
        draw(s, k, 0, f); dump(f, k); while (PeekMessageA(&ms, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&ms);
        if (M[k].w >= 320) { overlay(dd, s, k, MAKEFOURCC('Y', 'U', 'Y', '2'), 160, 120, 160, 120, hold, f); overlay(dd, s, k, MAKEFOURCC('Y', 'U', 'Y', '2'), 160, 120, 240, 180, hold, f); }
        IDirectDrawSurface_Release(s); if (pal) IDirectDrawPalette_Release(pal);
    }
    IDirectDraw_RestoreDisplayMode(dd); IDirectDraw_Release(dd); fprintf(f, "done\n"); fclose(f); return 0;
}
