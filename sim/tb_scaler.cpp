// ============================================================================
// tb_scaler.cpp — HDMI scaler with the frame store in DDR4: every picture sent must be exactly one complete source picture (none torn, none
// older than allowed), scaled and centred as specified; checks every pixel, the border and the CRC. Three real clocks, a model of the memory
// controller, other traffic of the video memory at the same time. The source changes every picture (each pixel depends on picture, x and y).
//   tb_scaler [0 no traffic | 1 bursts of rows in turn | 2 bursts with another line every clock | 3 as 2, and the memory stops now and then: dots are lost, but no
//   picture with a hole may be shown]
// (2 leaves the fastest picture out: 108 million dots a second beside a write to another line in every clock is more than the memory can take)
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
#include "Vvid_scaler_wrap.h"
#include "verilated.h"
typedef Vvid_scaler_wrap D; static D* d;
static uint64_t rs = 88172645463325252ULL; static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static std::vector<uint8_t> dram(1u << 28);
struct Mode { const char* name; int w, h, ht, vt; double mhz; bool ilace; int pics; int ew, eh, sx, sy; };
static const Mode M[] = {
  {"320x200 @70", 320, 200, 400, 449 / 2, 12.5875 / 2, false, 9, 960, 600, 3, 3}, {"640x480 @60", 640, 480, 800, 525, 25.175, false, 8, 640, 480, 1, 1}, {"720x400 @70", 720, 400, 900, 449, 28.322, false, 8, 720, 400, 1, 1},
  {"800x600 @60", 800, 600, 1056, 628, 40.0, false, 7, 800, 600, 1, 1}, {"640x350 @70", 640, 350, 800, 449, 25.175, false, 7, 1280, 700, 2, 2}, {"1024x768 @60", 1024, 768, 1344, 806, 65.0, false, 7, 1024, 720, 1, 1},
  {"1024x768 @75", 1024, 768, 1312, 800, 78.75, false, 8, 1024, 720, 1, 1}, {"1024x768 interlaced", 1024, 768, 1264, 408, 44.9, true, 10, 1024, 720, 1, 1}, {"643x481 @60 (odd size)", 643, 481, 800, 525, 25.175, false, 6, 643, 481, 1, 1},
  {"320x400 @70 (S3 320x200)", 320, 400, 400, 449, 12.5875, false, 7, 640, 400, 2, 1}, {"320x480 @60 (S3 320x240)", 320, 480, 400, 525, 12.5875, false, 6, 640, 480, 2, 1},
  {"400x600 @60 (S3 400x300)", 400, 600, 528, 628, 20.0, false, 6, 800, 600, 2, 1}, {"512x384 @70", 512, 384, 640, 420, 18.8, false, 6, 512, 384, 1, 1},
  // larger than the frame store: the upper left part
  {"1280x1024 @60", 1280, 1024, 1688, 1066, 108.0, false, 6, 1024, 720, 1, 1}, {"1152x864 @60", 1152, 864, 1480, 900, 80.0, false, 6, 1024, 720, 1, 1}, {"1280x1024 interlaced", 1280, 1024, 1688, 544, 78.0, true, 9, 1024, 720, 1, 1}, {"640x480 @60 again", 640, 480, 800, 525, 25.175, false, 6, 640, 480, 1, 1}};
static uint32_t px(uint32_t k, int x, int y) { uint32_t h = (k * 0x9E3779B1u) ^ (uint32_t)(x * 0x85EBCA77u) ^ (uint32_t)(y * 0xC2B2AE3Du); h ^= h >> 15; h *= 0x2C1B3C6Du; h ^= h >> 12; return (h & 0xffffff) | 0x010000; }
struct Pic { uint32_t k; int m; uint64_t t; };
static std::deque<Pic> done; static int errors = 0, frames_ok = 0, frames_old = 0; static uint32_t pic_no = 1;
#define BAD(...) do { std::printf("ERROR: "); std::printf(__VA_ARGS__); std::printf("\n"); if (++errors > 12) std::exit(1); } while (0)
static uint32_t crc16(uint32_t c, uint16_t v) { for (int i = 0; i < 16; i++) c = (c >> 1) ^ (((c ^ (v >> i)) & 1) ? 0xEDB88320u : 0); return c; }
static std::vector<uint32_t> img(1280 * 720); static int uses[4096];
static uint64_t t_ps = 0;
static uint32_t expect(const Pic& p, int x, int y) {
  const Mode& m = M[p.m]; int l = (1280 - m.ew) / 2, t = (720 - m.eh) / 2; if (x < l || x >= l + m.ew || y < t || y >= t + m.eh) return 0;
  int c = (x - l) / m.sx, r = (y - t) / m.sy; if (m.h > 720) r += r / 15; return px(m.ilace ? 7 : p.k, c, r);
}
// 720p60 sync: HS 40 dots from dot 1390 on, VS five lines, changing with the leading edge of HS
static void sync_check() { static int bad = 0; int x = d->hdmi_x, y = d->hdmi_y, p = y * 1650 + x; bool hs = x >= 1390 && x < 1430, vs = p >= 724 * 1650 + 1390 && p < 729 * 1650 + 1390; if ((d->hdmi_hs != hs || d->hdmi_vs != vs) && !bad++) BAD("sync at %d,%d: HS %d VS %d", x, y, d->hdmi_hs, d->hdmi_vs); }
static uint32_t last_crc = 0; static bool have_crc = false; static int crc_ok = 0;
static void frame_end(int skip) {
  if (skip > 0) return;
  int l = -1; for (int i = (int)done.size() - 1; i >= 0 && l < 0; i--) { bool eq = true; for (int s = 0; s < 4000 && eq; s++) { int x = rnd() % 1280, y = rnd() % 720; eq = img[y * 1280 + x] == expect(done[i], x, y); } if (eq) l = i; }
  if (l < 0) { const Pic& p = done.back(); int n = 0, fx = -1, fy = -1; for (int y = 0; y < 720; y++) for (int x = 0; x < 1280; x++) if (img[y * 1280 + x] != expect(p, x, y)) { if (!n++) fx = x, fy = y; } BAD("%s: the frame is none of the last %zu pictures; %d pixels differ from the newest, first at %d,%d: %06x expected %06x", M[p.m].name, done.size(), n, fx, fy, img[fy * 1280 + fx], expect(p, fx, fy)); return; }
  const Pic& p = done[l]; int n = 0; uint32_t c = ~0u; const Mode& m = M[p.m];
  for (int y = 0; y < 720; y++) for (int x = 0; x < 1280; x++) { uint32_t e = expect(p, x, y); if (img[y * 1280 + x] != e && !n++) BAD("%s: picture %u, pixel %d,%d: %06x expected %06x", m.name, p.k, x, y, img[y * 1280 + x], e); if (x >= (1280 - m.ew) / 2 && x < (1280 - m.ew) / 2 + m.ew && y >= (720 - m.eh) / 2 && y < (720 - m.eh) / 2 + m.eh) c = crc16(c, (uint16_t)((e >> 19 & 31) << 11 | (e >> 10 & 63) << 5 | (e >> 3 & 31))); }
  if (!n) frames_ok++; if (l + 3 < (int)done.size()) frames_old++;             last_crc = ~c; have_crc = true;    // (a 75 Hz source gets 2.25 pictures ahead)
}
struct Rd { uint8_t b[32]; uint64_t at; }; static std::deque<Rd> rq; static bool wd_v = false; static uint8_t wd_b[32]; static uint32_t wd_m; static uint64_t now_ui = 0;
int main(int argc, char** argv) {
  int stress = argc > 1 ? atoi(argv[1]) : 0; uint64_t stop_at = 40000, stop_to = 0; d = new D; d->soc_rst = d->ui_rst = d->pix_rst = 1; d->app_rdy = d->app_wdf_rdy = 1; d->eval();
  uint64_t nx_s = 3125, nx_u = 2000, nx_p = 6737; int nm = sizeof(M) / sizeof(M[0]);
  int mi = 0, sx = 0, sy = 0, field = 0, n_in_mode = 0; double acc = 0; uint64_t soc = 0; int skip = 3, burst = 0; uint32_t vrow = 0; bool prev_de_frame = false; int room_low = 0; uint32_t crc_seen = 0;
  while (mi < nm) {
    if (nx_u <= nx_s && nx_u <= nx_p) {
      t_ps = nx_u; nx_u += 2000; bool up = !d->ui_clk, took = d->k_valid && d->k_ready;
      if (up && !d->ui_rst) { now_ui++; if (d->app_wdf_wren && d->app_wdf_rdy) { wd_v = true; wd_m = d->app_wdf_mask; std::memcpy(wd_b, &d->app_wdf_data[0], 32); }
        if (d->app_en && d->app_rdy) { uint32_t a = (uint32_t)d->app_addr << 2; if (d->app_cmd == 0) { if (!wd_v) BAD("write without data"); for (int i = 0; i < 32; i++) if (!(wd_m >> i & 1)) dram[a + i] = wd_b[i]; wd_v = false; } else { Rd r; std::memcpy(r.b, &dram[a], 32); r.at = now_ui + 20 + rnd() % 30; if (!rq.empty() && r.at <= rq.back().at) r.at = rq.back().at + 1; rq.push_back(r); } } }
      d->ui_clk = up; d->eval();
      if (up) { d->app_rd_data_valid = 0; if (!rq.empty() && now_ui >= rq.front().at) { d->app_rd_data_valid = 1; std::memcpy(&d->app_rd_data[0], rq.front().b, 32); rq.pop_front(); } bool ref = stress > 1 && now_ui % 1950 < 90; if (stress == 3 && now_ui > stop_at) { stop_to = now_ui + 1500; stop_at = now_ui + 4000000 + rnd() % 4000000; } ref |= now_ui < stop_to;   // (2, 3: random single lines make a real memory slow; refresh)
        if (stress) { if (d->k_valid == 0 || took) { d->k_valid = rnd() % 3 == 0; d->k_wr = rnd() % 8 != 0; d->k_addr = (0x0A000000 + (rnd() & 0x3FFFFE0)) >> 5; for (int i = 0; i < 8; i++) d->k_data[i] = rnd(); } }                  // (the disk store fills itself)
        d->app_rdy = !ref && rnd() % 100 < (stress > 1 ? 35 : 80); d->app_wdf_rdy = !ref && rnd() % 5 != 0; d->eval(); }
    } else if (nx_s <= nx_p) {
      t_ps = nx_s; nx_s += 3125; bool up = !d->soc_clk; d->soc_clk = up; d->eval();
      if (up) {
        soc++; if (soc == 60) d->ui_rst = 0; if (soc == 90) d->init_calib_complete = 1; if (soc == 200) d->soc_rst = 0; if (soc == 220) d->pix_rst = 0;
        const Mode& m = M[mi]; d->src_ce = 0; d->vm_go = 0;
        if (soc > 300) {
          acc += m.mhz / 160.0;
          if (acc >= 1) {                                            // one dot
            acc -= 1; d->src_ce = 1; int rows = m.ilace ? m.h / 2 : m.h; bool de = sx < m.w && sy < rows; d->src_de = de; d->src_vs = sy >= rows + 5 && sy < rows + 7; d->src_ilace = m.ilace; d->src_field = field;
            uint32_t v = de ? px(m.ilace ? 7 : pic_no, sx, m.ilace ? 2 * sy + field : sy) : 0; d->src_rgb = de ? v : 0; if (0) d->src_rgb = de ? ((v >> 11) << 19 | (rnd() & 7) << 16 | (v >> 5 & 63) << 10 | (rnd() & 3) << 8 | (v & 31) << 3 | (rnd() & 7)) : 0;
            if (++sx >= m.ht) { sx = 0; if (++sy == rows + 6) { done.push_back({pic_no, mi, t_ps}); if (done.size() > (stress == 3 ? 14u : 5u)) done.pop_front(); pic_no++; }
              if (sy >= m.vt) { sy = 0; field ^= 1; if (++n_in_mode >= m.pics) { std::printf("  %-24s %d frames right so far%s\n", m.name, frames_ok, errors ? " (errors)" : ""); std::fflush(stdout); mi++; if (stress == 2 && mi < nm && M[mi].mhz > 100) mi++; n_in_mode = 0; field = 0; skip = 3; } } }
          }
          room_low = d->vm_room ? 0 : room_low + 1;
          if (stress) { if (burst) { if (room_low < 3) { d->vm_go = 1; d->vm_row = stress > 1 ? rnd() & 0x7FFFF : vrow++ & 0x7FFFF; d->vm_be = 0xFF; d->vm_wd = ((uint64_t)rnd() << 32) | rnd(); burst--; } } else if (rnd() % 40 == 0) { burst = rnd() % (stress > 1 ? 6000 : 300); vrow = rnd(); } }
        }
        d->eval();
      }
    } else {
      t_ps = nx_p; nx_p += 6737; bool up = !d->pix_clk;
      if (up && !d->pix_rst) {
        if (d->hdmi_de) { if (d->hdmi_x < 1280 && d->hdmi_y < 720) img[d->hdmi_y * 1280 + d->hdmi_x] = d->hdmi_rgb; prev_de_frame = true; }
        else if (prev_de_frame && d->hdmi_y == 720) { prev_de_frame = false; if (!done.empty()) frame_end(skip); skip--; crc_seen = 0; }
        else if (d->hdmi_y == 723 && have_crc && !crc_seen) { crc_seen = 1; have_crc = false; if (d->frame_crc != last_crc) BAD("CRC %08x expected %08x", d->frame_crc, last_crc); else crc_ok++; }
      }
      if (up && !d->pix_rst && soc > 2000) sync_check();
      d->pix_clk = up; d->eval();
    }
  }
  bool bad = errors || frames_ok < 30 || (frames_old && stress < 3) || crc_ok < frames_ok - 2 || (stress == 3) != (d->lost != 0);   // (the last frame's CRC may come after the end)
  std::printf("%s: %d frames equal to a complete source picture, %d of them older than the fourth newest; CRC equal %d times; %u groups of 8 dots lost%s\n", bad ? "FAIL" : "PASS", frames_ok, frames_old, crc_ok, d->lost, stress == 3 ? " (as wanted)" : ""); return bad;
}
