/* c3_card.c: gtrace_src.c without the log (c3_edit.py) */
#include <windows.h>
#define GT_SIZE 0x1000000ul
#define GT_N 0x20000                                   /* records in the buffer: 1 MB */
typedef unsigned long GtU;
static unsigned char *gt_base; static GtU *gt_buf; static unsigned gt_n; static HANDLE gt_f = INVALID_HANDLE_VALUE; static int gt_state;   /* 0 not open, 1 open, 2 stopped */
static GtU gt_cfg[64], gt_reads, gt_frames, gt_dac_idx, gt_dac_val; static int gt_lfb_ready;
extern GtU gtrace_outside; GtU gtrace_outside;

static void gt_put(GtU a, GtU d) { (void)a; (void)d; }
static void gt_flush(void) { }
void gtrace_mark(GtU code, GtU v) { (void)code; (void)v; }
void gtrace_close(void) { }
#define GT_REG(o) (*(GtU *)(gt_base + (o)))
static void gt_card(void) {
  if (gt_base) return;
  gt_base = (unsigned char *)VirtualAlloc((void *)0x60000000, GT_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE); if (!gt_base) gt_base = (unsigned char *)VirtualAlloc(NULL, GT_SIZE, MEM_COMMIT, PAGE_READWRITE); if (!gt_base) return;
  gt_cfg[0] = 0x0001121A; gt_cfg[2] = 0x04000002; gt_cfg[4] = 0x13000008;
  GT_REG(0) = 0x0FFFF03F; GT_REG(0x200) = 1; GT_REG(0x210) = 0x410; GT_REG(0x214) = 0x201102; GT_REG(0x218) = 0x80000040; GT_REG(0x21c) = 0x1E4000;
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
  *(volatile GtU *)p = v; if (o >= 0x400000) return; GT_REG(o & 0x3FFC) = v;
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
  GtU o = (GtU)((unsigned char *)p - gt_base); volatile GtU x = *(volatile GtU *)p; (void)x;
  if (o >= GT_SIZE) return *(volatile GtU *)p;
  if (o >= 0x400000) return 0;
  switch (o & 0x3FC) {
  case 0x000: gt_reads++; return 0x0FFFF03Ful | (gt_reads >> 6 & 1) << 6 | (gt_frames & 1) << 10;                /* idle, everything free, no swap pending */
  case 0x204: return gt_reads++ % 525;
  case 0x218: if (gt_cfg[16] & 4) return gt_dac_val; break;                                                     /* fbiInit2 while initEnable[2]: DAC data */
  }
  return GT_REG(o & 0x3FFC);
}
void gtrace_lock(GtU write, GtU info) { (void)write; (void)info; }
void gtrace_unlock(void) { }
