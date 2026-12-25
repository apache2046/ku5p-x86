/* hwtest fb     test picture on /dev/fb0 (colour ramps, a grid, a circle), read back and compared
   hwtest tone   two seconds of a 440 Hz / 660 Hz tone on /dev/dsp, 44.1 kHz 16 bit stereo, with the time it took
   hwtest mouse  shows the packets of /dev/input/mice until a button is pressed */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <linux/fb.h>
#include <linux/soundcard.h>
static double now(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec + t.tv_usec * 1e-6; }
static unsigned col(struct fb_var_screeninfo *v, int r, int g, int b) { return (r >> (8 - v->red.length)) << v->red.offset | (g >> (8 - v->green.length)) << v->green.offset | (b >> (8 - v->blue.length)) << v->blue.offset; }
static unsigned pic(struct fb_var_screeninfo *v, int x, int y) {
    int w = v->xres, h = v->yres, r = x * 255 / (w - 1), b = y * 8 / h; int dx = x - w / 2, dy = y - h / 2, d = dx * dx + dy * dy, q = h * 2 / 5;
    if (x == 0 || y == 0 || x == w - 1 || y == h - 1) return col(v, 255, 255, 255);
    if (d < q * q && d > (q - 3) * (q - 3)) return col(v, 255, 255, 0);
    if (x % 50 == 0 || y % 50 == 0) return col(v, 96, 96, 96);
    switch (b) { case 0: return col(v, r, 0, 0); case 1: return col(v, 0, r, 0); case 2: return col(v, 0, 0, r); case 3: return col(v, r, r, r); case 4: return col(v, r, r, 0); case 5: return col(v, 0, r, r); case 6: return col(v, r, 0, r); }
    { static const unsigned char c[8][3] = { {255,255,255}, {255,255,0}, {0,255,255}, {0,255,0}, {255,0,255}, {255,0,0}, {0,0,255}, {0,0,0} }; int i = x * 8 / w; return col(v, c[i][0], c[i][1], c[i][2]); }
}
static int fb(void) {
    int f = open("/dev/fb0", O_RDWR), x, y, bad = 0; struct fb_var_screeninfo v; struct fb_fix_screeninfo i; double t, t1, t2; unsigned char *m; unsigned *line;
    if (f < 0 || ioctl(f, FBIOGET_VSCREENINFO, &v) || ioctl(f, FBIOGET_FSCREENINFO, &i)) { printf("FAIL  no frame buffer\n"); return 1; }
    printf("frame buffer %s: %ux%u, %u bits, %u bytes a line, %u KB at %lx\n", i.id, v.xres, v.yres, v.bits_per_pixel, i.line_length, i.smem_len >> 10, i.smem_start);
    if (v.bits_per_pixel != 16 && v.bits_per_pixel != 32) { printf("only for 16 and 32 bits\n"); return 0; }
    m = mmap(0, i.line_length * v.yres, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0); if (m == MAP_FAILED) { printf("FAIL  mmap\n"); return 1; }
    m += v.yoffset * 0; line = malloc(i.line_length * v.yres);
    for (y = 0; y < v.yres; y++) for (x = 0; x < v.xres; x++) if (v.bits_per_pixel == 16) ((unsigned short *)((char *)line + y * i.line_length))[x] = pic(&v, x, y); else ((unsigned *)((char *)line + y * i.line_length))[x] = pic(&v, x, y);
    v.yoffset = 0; ioctl(f, FBIOPAN_DISPLAY, &v);
    t = now(); for (x = 0; x < 20; x++) memcpy(m, line, i.line_length * v.yres); t1 = now(); for (y = 0; y < (int)(i.line_length * v.yres / 4); y++) if (((volatile unsigned *)m)[y] != line[y]) bad++; t2 = now();
    printf("%s  frame buffer: %d words read back wrong; write %.0f MB/s, read %.0f MB/s\n", bad ? "FAIL" : "OK  ", bad, 20.0 * i.line_length * v.yres / 1e6 / (t1 - t), i.line_length * v.yres / 1e6 / (t2 - t1)); return bad != 0;
}
static int tone(void) {
    int f = open("/dev/dsp", O_WRONLY), a, n, k; static short b[4096]; double t, s = 0;
    if (f < 0) { printf("FAIL  no /dev/dsp\n"); return 1; }
    a = AFMT_S16_LE; ioctl(f, SNDCTL_DSP_SETFMT, &a); n = 1; ioctl(f, SNDCTL_DSP_STEREO, &n); k = 44100; ioctl(f, SNDCTL_DSP_SPEED, &k); t = now();
    for (n = 0; n < 43; n++) { int i; for (i = 0; i < 2048; i++, s++) { double e = 0.35 * 32767; b[2 * i] = e * sin(s * 2 * M_PI * 440 / k); b[2 * i + 1] = e * sin(s * 2 * M_PI * 660 / k); } if (write(f, b, sizeof b) != sizeof b) { printf("FAIL  write to /dev/dsp\n"); return 1; } }
    ioctl(f, SNDCTL_DSP_SYNC, 0); t = now() - t; s /= k; printf("%s  sound: %.2f s of tone at %d Hz took %.2f s%s\n", t > 0.4 * s && t < 1.25 * s ? "OK  " : "FAIL", s, k, t, fabs(t - s) < 0.35 ? "" : " (on real hardware both should be equal; in QEMU the clock of the guest may be slow)"); return !(t > 0.4 * s && t < 1.25 * s);
}
static int mouse(void) { int f = open("/dev/input/mice", O_RDONLY), x = 0, y = 0; signed char b[3]; while (f >= 0 && read(f, b, 3) == 3) { x += b[1]; y += b[2]; printf("\rbuttons %d%d%d  x %6d  y %6d ", b[0] & 1, b[0] >> 1 & 1, b[0] >> 2 & 1, x, y); fflush(stdout); if (b[0] & 7) break; } printf("\n"); return 0; }
int main(int c, char **v) { if (c > 1 && !strcmp(v[1], "fb")) return fb(); if (c > 1 && !strcmp(v[1], "tone")) return tone(); if (c > 1 && !strcmp(v[1], "mouse")) return mouse(); printf("hwtest fb|tone|mouse\n"); return 2; }
