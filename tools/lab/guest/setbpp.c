/* SETBPP <bits> [width height]: the desktop with so many bits for a dot (kept in the registry), without a question; D:\BPP.TXT tells the mode afterwards */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    DEVMODE m; FILE *f; LONG r; HDC d; memset(&m, 0, sizeof m); m.dmSize = sizeof m; m.dmBitsPerPel = argc > 1 ? atoi(argv[1]) : 8; m.dmPelsWidth = argc > 3 ? atoi(argv[2]) : GetSystemMetrics(SM_CXSCREEN);
    m.dmPelsHeight = argc > 3 ? atoi(argv[3]) : GetSystemMetrics(SM_CYSCREEN); m.dmFields = DM_BITSPERPEL | DM_PELSWIDTH | DM_PELSHEIGHT; r = ChangeDisplaySettings(&m, CDS_UPDATEREGISTRY); Sleep(500);
    d = GetDC(0); f = fopen("D:\\BPP.TXT", "w"); if (f) { fprintf(f, "%d x %d x %d result %ld\n", GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN), GetDeviceCaps(d, BITSPIXEL), (long)r); fclose(f); } ReleaseDC(0, d); return r;
}
