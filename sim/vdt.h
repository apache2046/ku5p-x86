/* vdt.h: reads a .vdt file (format: README.md). Plain C, no dependencies; for test benches (Verilator) and for vdtdraw.c. */
#ifndef VDT_H
#define VDT_H
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
enum { VDT_MEM = 0, VDT_CFG = 1, VDT_MARK = 2 };
enum { VDT_H_MAGIC, VDT_H_VERSION, VDT_H_BYTES, VDT_H_RECORDS, VDT_H_INIT, VDT_H_STATE, VDT_H_FRAMES, VDT_H_NFRAMES, VDT_H_WIDTH, VDT_H_HEIGHT, VDT_H_FIRST, VDT_H_RUN, VDT_H_FBIINIT0, VDT_H_FBIINIT1, VDT_H_FBIINIT2, VDT_H_FBIINIT3,
       VDT_H_FBIINIT4, VDT_H_VIDEODIM, VDT_H_SWAPS, VDT_H_BUFOFFSET, VDT_H_TILES, VDT_H_NAME = 32, VDT_H_TABLE = 48 };
typedef struct { uint32_t *w; uint32_t *rec; uint32_t n, init, state, frames, nframes; } vdt_t;          /* rec: 2 words per record */
typedef struct { uint32_t start, count, triangles, regs, texwords, lfbwords, fills, ms; } vdt_frame_t;    /* start: record number in the file */
static int vdt_open(vdt_t *v, const char *f) {
  FILE *h = fopen(f, "rb"); long z; if (!h) return 0;
  fseek(h, 0, SEEK_END); z = ftell(h); rewind(h); v->w = (uint32_t *)malloc(z); if (!v->w || fread(v->w, 1, z, h) != (size_t)z) { fclose(h); return 0; } fclose(h);
  if (z < 512 || v->w[0] != 0x31544456 || v->w[1] != 1 || (uint64_t)v->w[VDT_H_BYTES] + 8ull * v->w[VDT_H_RECORDS] != (uint64_t)z) return 0;
  v->rec = v->w + v->w[VDT_H_BYTES] / 4; v->n = v->w[VDT_H_RECORDS]; v->init = v->w[VDT_H_INIT]; v->state = v->w[VDT_H_STATE]; v->frames = v->w[VDT_H_FRAMES]; v->nframes = v->w[VDT_H_NFRAMES]; return 1;
}
static const vdt_frame_t *vdt_frame(const vdt_t *v, uint32_t i) { return (const vdt_frame_t *)(v->w + VDT_H_TABLE) + i; }
static inline uint32_t vdt_kind(const vdt_t *v, uint32_t i) { return v->rec[2 * i] >> 28; }
static inline uint32_t vdt_be(const vdt_t *v, uint32_t i) { return v->rec[2 * i] >> 24 & 15; }
static inline uint32_t vdt_addr(const vdt_t *v, uint32_t i) { return v->rec[2 * i] & 0xFFFFFF; }           /* offset in the 16 MB aperture, or the configuration register */
static inline uint32_t vdt_data(const vdt_t *v, uint32_t i) { return v->rec[2 * i + 1]; }
static inline int vdt_is_swap(const vdt_t *v, uint32_t i) { return vdt_kind(v, i) == VDT_MEM && vdt_addr(v, i) < 0x400000 && (vdt_addr(v, i) & 0x3FC) == 0x128; }
#endif
