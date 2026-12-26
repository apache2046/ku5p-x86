/* gtrace_src.c: the "card" of the logging Glide (gtrace_build.py copies it to init/initvg/gtrace.inc, included at the end of util.c).
   No board: 16 MB of ordinary memory, status always idle, one ICS5342 DAC for the detection; every write goes into a file, 8 bytes each:
     word 0: bits 23:0 byte offset (doubleword) in the aperture, 27:24 byte enables, 31:28 kind: 0 memory write, 1 PCI configuration write (offset = register), 2 mark
     word 1: data (16-bit writes in their lane)
   marks (offset = code): 1 after a swap: GetTickCount; 2 write lock (type | buffer << 4 | mode << 8 | stride << 16); 3 unlock (number of words found changed); 4 window opened; 5 end; 6 read lock (buffer)
   File: %GTRACE% or D:\GTRACE.BIN. */
#include <windows.h>
#define GT_SIZE 0x1000000ul
#define GT_N 0x20000                                   /* records in the buffer: 1 MB */
typedef unsigned long GtU;
static unsigned char *gt_base; static GtU *gt_buf; static unsigned gt_n; static HANDLE gt_f = INVALID_HANDLE_VALUE; static int gt_state;   /* 0 not open, 1 open, 2 stopped */
static GtU gt_cfg[64], gt_reads, gt_frames, gt_dac_idx, gt_dac_val; static int gt_lfb_ready;
extern GtU gtrace_outside; GtU gtrace_outside;

static void gt_flush(void) {
  DWORD w = 0;
  if (gt_state == 1 && gt_n && (!WriteFile(gt_f, gt_buf, gt_n * 8, &w, NULL) || w != gt_n * 8)) { CloseHandle(gt_f); gt_state = 2; }
  gt_n = 0;
}
static void gt_open(void) {
  char p[MAX_PATH]; DWORD n = GetEnvironmentVariable("GTRACE", p, sizeof(p));
  if (!n || n >= sizeof(p)) lstrcpy(p, "D:\\GTRACE.BIN");
  gt_buf = (GtU *)VirtualAlloc(NULL, GT_N * 8, MEM_COMMIT, PAGE_READWRITE);
  gt_f = gt_buf ? CreateFile(p, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL) : INVALID_HANDLE_VALUE;
  gt_state = gt_f == INVALID_HANDLE_VALUE ? 2 : 1;
}
static void gt_put(GtU a, GtU d) {
  if (!gt_state) gt_open();
  if (gt_state != 1) return;
  gt_buf[gt_n * 2] = a; gt_buf[gt_n * 2 + 1] = d; if (++gt_n == GT_N) gt_flush();
}
void gtrace_mark(GtU code, GtU v) { gt_put(0x20000000ul | code, v); }
void gtrace_close(void) { if (gt_state == 1) { gtrace_mark(5, gt_frames); gt_flush(); } if (gt_state == 1) CloseHandle(gt_f); gt_state = 2; }
#define GT_REG(o) (*(GtU *)(gt_base + (o)))
static void gt_card(void) {
  if (gt_base) return;
  gt_base = (unsigned char *)VirtualAlloc(NULL, GT_SIZE, MEM_COMMIT, PAGE_READWRITE); if (!gt_base) return;
  gt_cfg[0] = 0x0001121A; gt_cfg[2] = 0x04000002; gt_cfg[4] = 0x13000008;
  GT_REG(0x200) = 1; GT_REG(0x210) = 0x410; GT_REG(0x214) = 0x201102; GT_REG(0x218) = 0x80000040; GT_REG(0x21c) = 0x1E4000;
}
void *gtrace_map(void) { gt_card(); return gt_base; }
int gtrace_pci_get(GtU reg, GtU size, GtU dev, GtU *d) { GtU v; gt_card(); if (dev != 7) return 0; v = gt_cfg[(reg >> 2) & 63] >> 8 * (reg & 3); *d = size >= 4 ? v : v & ((1ul << 8 * size) - 1); return 1; }
int gtrace_pci_set(GtU reg, GtU size, GtU dev, GtU d) {
  GtU be = ((1ul << size) - 1) << (reg & 3), v = d << 8 * (reg & 3), m = size >= 4 ? ~0ul : ((1ul << 8 * size) - 1) << 8 * (reg & 3);
  gt_card(); if (dev != 7) return 0;
  gt_cfg[(reg >> 2) & 63] = (gt_cfg[(reg >> 2) & 63] & ~m) | (v & m); gt_put(0x10000000ul | (be & 15) << 24 | (reg & 0xfc), v); return 1;
}
void gtrace_w32(void *p, GtU v) {
  GtU o = (GtU)((unsigned char *)p - gt_base);
  if (o >= GT_SIZE) { gtrace_outside++; *(volatile GtU *)p = v; return; }
  gt_put(0x0F000000ul | o, v);
  if (o >= 0x400000) return;                           /* frame buffer and textures are not kept */
  GT_REG(o & 0x3FFC) = v;
  switch (o & 0x3FC) {
  case 0x22C: {                                        /* the DAC: what the detection asks for */
    GtU a = (v >> 8) & 7;
    if (v & 0x800) gt_dac_val = a == 5 ? (gt_dac_idx == 0xB ? 0x79 : gt_dac_idx == 1 ? 0x55 : gt_dac_idx == 7 ? 0x71 : 0) : 0;
    else if (a == 7) gt_dac_idx = v & 0xFF;
    break; }
  case 0x128: gt_frames++; gtrace_mark(1, GetTickCount()); if (gt_n > 0x4000) gt_flush(); break;
  }
}
void gtrace_wf(void *p, float f) { union { float f; GtU u; } x; x.f = f; gtrace_w32(p, x.u); }
void gtrace_w16(void *p, unsigned short v) {
  GtU o = (GtU)((unsigned char *)p - gt_base);
  if (o >= GT_SIZE) { gtrace_outside++; *(volatile unsigned short *)p = v; return; }
  gt_put((o & 2 ? 0x0C000000ul : 0x03000000ul) | (o & ~3ul), (GtU)v << 8 * (o & 2));
}
GtU gtrace_r32(void *p) {
  GtU o = (GtU)((unsigned char *)p - gt_base);
  if (o >= GT_SIZE) return *(volatile GtU *)p;
  if (o >= 0x400000) return 0;
  switch (o & 0x3FC) {
  case 0x000: gt_reads++; return 0x0FFFF03Ful | (gt_reads >> 6 & 1) << 6 | (gt_frames & 1) << 10;                /* idle, everything free, no swap pending */
  case 0x204: return gt_reads++ % 525;
  case 0x218: if (gt_cfg[16] & 4) return gt_dac_val; break;                                                     /* fbiInit2 while initEnable[2]: DAC data */
  }
  return GT_REG(o & 0x3FFC);
}
/* writes of the game itself through the pointer of grLfbLock: the memory is filled with a pattern, what differs at the unlock was written */
#define GT_PAT(i) (0x5AE3B5C1ul ^ (GtU)(i) * 0x9E3779B1ul)
void gtrace_lock(GtU write, GtU info) {
  GtU i, *m = (GtU *)(gt_base + 0x400000);
  gtrace_mark(write ? 2 : 6, info); if (!write || gt_lfb_ready) return;
  for (i = 0; i < 0x80000; i++) m[i] = GT_PAT(i);
  gt_lfb_ready = 1;
}
void gtrace_unlock(void) {
  GtU i, n = 0, *m = (GtU *)(gt_base + 0x400000);
  if (!gt_lfb_ready) return;
  for (i = 0; i < 0x80000; i++) { GtU x = m[i] ^ GT_PAT(i); if (x) { gt_put((x & 0xFFFF ? 0x03000000ul : 0) | (x >> 16 ? 0x0C000000ul : 0) | 0x400000 | i << 2, m[i]); m[i] = GT_PAT(i); n++; } }
  gtrace_mark(3, n);
}
