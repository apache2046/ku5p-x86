// uvcrgb.c: user-space driver (macOS, libusb) for the 24-bit RGB format of the HDMI capture card. The card (UGREEN 95348, MS2130S) offers it, macOS does not show it.
//   cc -O2 -Wall -o uvcrgb uvcrgb.c -I/opt/homebrew/include/libusb-1.0 -L/opt/homebrew/lib -lusb-1.0
//   sudo ./uvcrgb serve [WxH]            takes the card from the system's UVC service (needs root), streams RGB24 and puts the pictures into shared memory (32 pictures, /ku5hdmi).
//                                        After the card is claimed everything runs with the rights of the user who called sudo. ctrl-C or "uvcrgb stop" gives the card back to macOS.
//   ./uvcrgb raw <file>                  one picture, RGB, top line first            (these commands need no root)
//   ./uvcrgb stat <seconds> [x y w h]    different pictures a second in the window, lost pictures
//   ./uvcrgb rec <file> <seconds> [x y w h]   every picture that differs from the one before; <file>.txt: width, height, time stamps
//   ./uvcrgb state | stop
// Only standard UVC requests and the read command B5h of the vendor interface are sent (always report 1: the stock firmware takes other reports for a flash write); the card is not changed.
#include <fcntl.h>
#include <libusb.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
enum { SLOTS = 32, NX = 24, MAXF = 1920 * 1080 * 3 };
typedef struct { _Atomic uint64_t seq, stop; uint32_t w, h, size, on; uint64_t bad, lost, usberr; uint32_t clk, act, fps1000, pad; double beat; struct { _Atomic uint64_t seq; double t; } s[SLOTS]; } Head;
static const size_t DATA = 16384; static Head *H; static uint8_t *mem; static libusb_device_handle *dev; static volatile sig_atomic_t quit_; static uint8_t *cur; static size_t fill; static int fid = -1, broken; static double t0f;
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static uint8_t *slot(uint64_t n) { return mem + DATA + (n % SLOTS) * (size_t)MAXF; }
static void onsig(int s) { (void)s; quit_ = 1; }

static int map(int make) {
  size_t z = DATA + SLOTS * (size_t)MAXF; int f; if (make) { shm_unlink("/ku5hdmi"); f = shm_open("/ku5hdmi", O_CREAT | O_RDWR | O_EXCL, 0600); if (f < 0 || ftruncate(f, z)) { perror("shared memory"); return 0; } }
  else { f = shm_open("/ku5hdmi", O_RDWR, 0); if (f < 0) { fprintf(stderr, "no pictures: start \"sudo uvcrgb serve\" first\n"); return 0; } }
  mem = mmap(0, z, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0); close(f); if (mem == MAP_FAILED) { perror("mmap"); return 0; } H = (Head *)mem; return 1;
}
static void done(int ok) {
  if (ok && fill == H->size) { uint64_t n = atomic_load(&H->seq) + 1; H->s[n % SLOTS].t = t0f; atomic_store(&H->s[n % SLOTS].seq, n); atomic_store(&H->seq, n); cur = slot(n + 1); atomic_store(&H->s[(n + 1) % SLOTS].seq, 0); }
  else if (fill) H->bad++;
  fill = 0; broken = 0;
}
static void LIBUSB_CALL cb(struct libusb_transfer *x) {
  if (x->status == LIBUSB_TRANSFER_COMPLETED && x->actual_length >= 2) {
    uint8_t *p = x->buffer; int n = x->actual_length, hl = p[0], fl = p[1];
    if (hl >= 2 && hl <= 12 && hl <= n && (fl & 0x80)) {
      if (fid >= 0 && (fl & 1) != fid) done(!broken);
      if (!fill) t0f = now(); fid = fl & 1; int d = n - hl; if (fill + d > H->size) { broken = 1; d = 0; } memcpy(cur + fill, p + hl, d); fill += d; if ((fl & 2) && fill == H->size) { done(!broken); fid ^= 1; }
    } else broken = 1;
  } else if (x->status != LIBUSB_TRANSFER_CANCELLED && x->status != LIBUSB_TRANSFER_TIMED_OUT && x->status != LIBUSB_TRANSFER_COMPLETED) { H->usberr++; if (x->status == LIBUSB_TRANSFER_NO_DEVICE) quit_ = 1; }
  if (quit_ || libusb_submit_transfer(x)) *(int *)x->user_data = 1;
}
static uint32_t reg(unsigned a) {
  uint8_t o[9] = {1, 0xb5, a >> 8, a, 0, 0, 0, 0, 0}, i[9] = {0}; if (libusb_control_transfer(dev, 0x21, 9, 0x0301, 4, o, 9, 300) != 9 || libusb_control_transfer(dev, 0xa1, 1, 0x0301, 4, i, 9, 300) != 9 || i[1] != 0xb5) return 0;
  return i[4] | i[5] << 8 | i[6] << 16 | (uint32_t)i[7] << 24;
}
static int ck(int r, const char *w) { if (r < 0) fprintf(stderr, "%s: %s\n", w, libusb_error_name(r)); return r; }

static int serve(int w, int h) {
  libusb_context *c; int fmt = 0, frm = 0, uvc = 0x100, itf = -1, sub = 0, gd = 0, ep = 0; uint32_t ival = 166666, mp; static int dead[NX]; struct libusb_transfer *X[NX];
  if (libusb_init(&c)) return 1; if (!(dev = libusb_open_device_with_vid_pid(c, 0x2b89, 0x5348))) { fprintf(stderr, "card not found\n"); return 1; }
  uint8_t d[4096]; int n = libusb_control_transfer(dev, 0x80, 6, 0x200, 0, d, sizeof d, 1000); if (ck(n, "descriptor") < 0) return 1;
  for (int i = 0; i + 2 <= n && d[i]; i += d[i]) { uint8_t *s = d + i;                                                     // format with the GUID of RGB24, frame w x h
    if (s[1] == 4) { itf = s[2]; sub = s[5] << 8 | s[6]; gd = 0; } else if (s[1] == 0x24 && sub == 0x0e01 && s[2] == 1) uvc = s[3] | s[4] << 8;
    else if (s[1] == 0x24 && sub == 0x0e02 && s[2] == 4) { gd = !memcmp(s + 5, "\x7d\xeb\x36\xe4\x4f\x52\xce\x11", 8) && s[21] == 24; if (gd) fmt = s[3]; } else if (s[1] == 0x24 && sub == 0x0e02 && s[2] == 6) gd = 0;
    else if (s[1] == 0x24 && gd && s[2] == 5 && (s[5] | s[6] << 8) == w && (s[7] | s[8] << 8) == h) { frm = s[3]; ival = s[26] | s[27] << 8 | s[28] << 16 | (uint32_t)s[29] << 24; } else if (s[1] == 5 && sub == 0x0e02) ep = s[2]; }
  (void)itf; printf("UVC %x.%02x, RGB24 is format %d, %dx%d is frame %d, interval %u, endpoint %02x\n", uvc >> 8, uvc & 255, fmt, w, h, frm, ival, ep); if (!fmt || !frm || !ep) return 1;
  if (ck(libusb_detach_kernel_driver(dev, 1), "take the card from macOS (root?)") < 0) return 1;
  int rc = 1, claimed = 0; for (int i = 0; i < 20 && !claimed; i++) { claimed = !libusb_claim_interface(dev, 1); if (!claimed) usleep(100000); } if (!claimed) { fprintf(stderr, "cannot claim the video interface\n"); goto out; } libusb_claim_interface(dev, 0); libusb_claim_interface(dev, 4);
  uid_t u = getenv("SUDO_UID") ? atoi(getenv("SUDO_UID")) : getuid(); if (seteuid(u)) perror("seteuid");
  if (!map(1)) goto out; memset(H, 0, sizeof *H); H->w = w; H->h = h; H->size = w * h * 3; cur = slot(1);
  int pl = uvc >= 0x150 ? 48 : uvc >= 0x110 ? 34 : 26; uint8_t p[48] = {1, 0, fmt, frm, ival, ival >> 8, ival >> 16, ival >> 24}, g[48] = {0};
  if (ck(libusb_control_transfer(dev, 0x21, 1, 0x100, 1, p, pl, 1000), "probe") < 0 || ck(libusb_control_transfer(dev, 0xa1, 0x81, 0x100, 1, g, pl, 1000), "probe answer") < 0) goto out;
  uint32_t fs = g[18] | g[19] << 8 | g[20] << 16 | (uint32_t)g[21] << 24; mp = g[22] | g[23] << 8 | g[24] << 16 | (uint32_t)g[25] << 24; printf("the card: format %d frame %d, picture %u bytes, payload %u bytes\n", g[2], g[3], fs, mp);
  if (g[2] != fmt || g[3] != frm || mp < 1024 || mp > 1 << 24) { fprintf(stderr, "the card refuses this format\n"); goto out; }
  if (ck(libusb_control_transfer(dev, 0x21, 1, 0x200, 1, g, pl, 1000), "commit") < 0) goto out;
  for (int i = 0; i < NX; i++) { X[i] = libusb_alloc_transfer(0); libusb_fill_bulk_transfer(X[i], dev, ep, malloc(mp + 1024), (mp + 1023) & ~1023u, cb, &dead[i], 0); if (ck(libusb_submit_transfer(X[i]), "transfer") < 0) { dead[i] = 1; } }
  H->on = 1; signal(SIGINT, onsig); signal(SIGTERM, onsig); signal(SIGHUP, onsig); printf("streaming; ctrl-C or \"uvcrgb stop\" ends it\n"); fflush(stdout); double tl = now(), tp = tl; uint64_t nl = 0; rc = 0; int shown = 0;
  while (!quit_) { struct timeval tv = {0, 100000}; libusb_handle_events_timeout(c, &tv); double t = now(); H->beat = t; if (atomic_load(&H->stop)) quit_ = 1;
    if (t - tl >= 1) { uint64_t q = atomic_load(&H->seq); H->fps1000 = (q - nl) / (t - tl) * 1000; nl = q; tl = t; }
    if (t - tp >= 3) { tp = t; uint32_t k = reg(0xe09c); H->clk = k >> 17 & 1 ? (uint32_t)((k & 0xffff) * 24000.0 / 4095) : 0; H->act = (reg(0xe198) & 0xffff) << 16 | (reg(0xe18c) & 0xffff); if (shown++ < 2) { printf("%llu pictures, %.1f a second, broken %llu, USB errors %llu, HDMI clock %.2f MHz, %ux%u\n", (unsigned long long)nl, H->fps1000 / 1000.0, (unsigned long long)H->bad, (unsigned long long)H->usberr, H->clk / 1000.0, H->act >> 16, H->act & 0xffff); fflush(stdout); } } }
  H->on = 0; for (int i = 0; i < NX; i++) if (!dead[i]) libusb_cancel_transfer(X[i]);
  for (int k = 0; k < 40; k++) { struct timeval tv = {0, 50000}; libusb_handle_events_timeout(c, &tv); int a = 0; for (int i = 0; i < NX; i++) a += !dead[i]; if (!a) break; }
  libusb_clear_halt(dev, ep); printf("%llu pictures, broken %llu, USB errors %llu\n", (unsigned long long)atomic_load(&H->seq), (unsigned long long)H->bad, (unsigned long long)H->usberr); shm_unlink("/ku5hdmi");
out:
  if (geteuid()) seteuid(0); libusb_release_interface(dev, 4); libusb_release_interface(dev, 1); libusb_release_interface(dev, 0); ck(libusb_attach_kernel_driver(dev, 1), "give the card back to macOS"); libusb_close(dev); libusb_exit(c); return rc;
}

static uint64_t next(uint64_t have, uint8_t *to, double *t, uint64_t *lost) {             // the picture after <have>, copied out of the ring; 0: the server is gone
  for (int k = 0; k < 3000; k++) { uint64_t q = atomic_load(&H->seq); if (now() - H->beat > 2) return 0; if (q <= have) { usleep(1000); continue; }
    uint64_t n = have + 1; if (q - n > SLOTS - 6) { *lost += q - n; n = q; } memcpy(to, slot(n), H->size); *t = H->s[n % SLOTS].t; if (atomic_load(&H->s[n % SLOTS].seq) == n) return n; }
  return 0;
}
int main(int c, char **v) {
  if (c < 2) { fprintf(stderr, "sudo uvcrgb serve [WxH] | raw <file> | stat <s> [x y w h] | rec <file> <s> [x y w h] | state | stop\n"); return 2; }
  if (!strcmp(v[1], "serve")) { int w = 1280, h = 720; if (c > 2 && sscanf(v[2], "%dx%d", &w, &h) != 2) return 2; if (w * h * 3 > MAXF) { fprintf(stderr, "at most 1920x1080\n"); return 2; } return serve(w, h); }
  if (!map(0)) return 1;
  if (!strcmp(v[1], "stop")) { atomic_store(&H->stop, 1); return 0; }
  if (!strcmp(v[1], "state")) { printf("%s, %ux%u RGB24, %llu pictures, %.2f a second, broken %llu, USB errors %llu, HDMI clock %.2f MHz, active %ux%u\n", now() - H->beat < 2 ? "streaming" : "NOT running", H->w, H->h, (unsigned long long)atomic_load(&H->seq), H->fps1000 / 1000.0, (unsigned long long)H->bad, (unsigned long long)H->usberr, H->clk / 1000.0, H->act >> 16, H->act & 0xffff); return 0; }
  int isrec = !strcmp(v[1], "rec"), israw = !strcmp(v[1], "raw"), a = isrec ? 4 : 3; if ((!isrec && !israw && strcmp(v[1], "stat")) || c < (isrec ? 4 : 3)) return 2;
  int W = H->w, x = 0, y = 0, w = W, h = H->h; if (c >= a + 4) { x = atoi(v[a]); y = atoi(v[a + 1]); w = atoi(v[a + 2]); h = atoi(v[a + 3]); } if (x < 0 || y < 0 || w < 1 || h < 1 || x + w > W || y + h > (int)H->h) { fprintf(stderr, "window outside\n"); return 2; }
  uint8_t *f = malloc(H->size), *pr = calloc(w * 3, h), *o = malloc(w * h * 3); uint64_t have = atomic_load(&H->seq), lost = 0, n = 0, ch = 0; double t = 0, ts = 0, tc = 0, still = 0, T = israw ? 0 : atof(v[isrec ? 3 : 2]); FILE *F = israw || isrec ? fopen(v[2], "wb") : 0, *G = 0; if (isrec) { char q[1024]; snprintf(q, sizeof q, "%s.txt", v[2]); G = fopen(q, "w"); fprintf(G, "%d %d RGB24\n", w, h); }
  if ((israw || isrec) && !F) { perror(v[2]); return 1; }
  while ((have = next(have, f, &t, &lost))) { if (!n) ts = tc = t; n++; int df = n == 1; for (int r = 0; r < h; r++) { uint8_t *s = f + ((y + r) * W + x) * 3; if (df || memcmp(pr + r * w * 3, s, w * 3)) { df = 1; memcpy(pr + r * w * 3, s, w * 3); } }
    if (df) { ch++; if (t - tc > still) still = t - tc; tc = t; if (F) { for (int i = 0; i < w * h; i++) { o[3 * i] = pr[3 * i + 2]; o[3 * i + 1] = pr[3 * i + 1]; o[3 * i + 2] = pr[3 * i]; } fwrite(o, 1, w * h * 3, F); if (G) fprintf(G, "%.4f %llu\n", t - ts, (unsigned long long)n); } }     // (the card sends blue first)
    if (t - ts >= T) break; }
  if (!have) { fprintf(stderr, "the server has stopped\n"); return 1; } if (F) fclose(F); if (G) fclose(G); if (t - tc > still) still = t - tc;
  if (!israw) printf("%llu pictures in %.2f s (%.2f a second), %llu different = %.2f a second, longest standstill %.0f ms, lost %llu\n", (unsigned long long)n, t - ts, (n - 1) / (t - ts), (unsigned long long)ch, (ch - 1) / (t - ts), still * 1000, (unsigned long long)lost);
  return 0;
}
