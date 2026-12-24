// scalermap.cpp: which dot of the PC's picture does the HDMI scaler (soc/pc_video_scaler_720p.sv, simulated by Verilator) put where? It gets a picture whose dots have their own place as
// colour ((row + 1) << 12 | column + 1); the 1280x720 dots that come out go to a file, uint32 each, 0 = black border.   For test_view.py, which compares KU5View's arithmetic with them.
//   scalermap <width> <height> <file>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include "Vpc_video_scaler_720p.h"
#include "verilated.h"
int main(int c, char **v) {
  if (c < 4) return 2;
  const int w = atoi(v[1]), h = atoi(v[2]), ht = w + 40, vt = h + 10; auto *d = new Vpc_video_scaler_720p; std::vector<uint8_t> mem(32u << 19); std::vector<uint32_t> out(1280 * 720);
  int sx = 0, sy = 0, frames = 0; uint32_t line = 0, n = 0, k = 0; bool was = false; d->src_rst = d->pix_rst = 1; d->src_ce = 1; d->fw_rdy = 1; d->diag_status = 31; d->src_ilace = d->src_field = 0;
  for (uint64_t t = 0; frames < 2; t++) {
    if (t == 20) d->src_rst = d->pix_rst = 0;
    for (int i = 0; i < 2; i++) {                                    // two clocks of the source and the frame store ...
      bool de = sx < w && sy < h; d->src_de = de; d->src_vs = sy >= h + 3 && sy < h + 5; d->src_rgb = de ? (sy + 1) << 12 | (sx + 1) : 0;
      d->fr_v = k < n; d->fr_i = k; if (k < n) memcpy(&d->fr_d[0], &mem[32 * ((line + k) & 0x7FFFF)], 32);
      d->src_clk = 0; d->eval(); bool go = d->fr_go, took = d->fr_v && d->fr_rdy; uint32_t gl = d->fr_line, gn = d->fr_n; if (d->fw_v) memcpy(&mem[32 * (size_t)d->fw_line], &d->fw_d[0], 32);
      d->src_clk = 1; d->eval(); if (go) { line = gl; n = gn; k = 0; } else if (took) k++;
      if (t >= 20 && ++sx == ht) { sx = 0; if (++sy == vt) sy = 0; } }
    d->pix_clk = 0; d->eval(); if (d->hdmi_de) { out[d->hdmi_y * 1280 + d->hdmi_x] = d->hdmi_rgb; was = true; } else if (was && d->hdmi_y >= 720) { was = false; frames++; }     // ... one of the output; the second frame shows the picture
    d->pix_clk = 1; d->eval(); }
  FILE *f = fopen(v[3], "wb"); if (!f) return 1; fwrite(out.data(), 4, out.size(), f); fclose(f); return 0; }
