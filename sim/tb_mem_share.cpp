// ============================================================================
// tb_mem_share.cpp — how much of the DDR4 the 3D card gets while the processor reads and writes, too (ku5p_ddr4_bridge). Unlike in the other benches the memory costs time as a DDR4 does:
// for every change between reads and writes and for a row that is not open. Without that an arbiter that changes the direction all the time looks as good as any other:
// vd16 let the writes of the processor go first after 64 clocks, the simulation said "Voodoo -1.7 %", and Unreal was 4 % slower on the board.
//   usage: tb_mem_share <writes of the processor per 1000 clocks of the memory> <reads per 1000> <clocks>
// The 3D card always wants something: 8 lines read, 8 lines written. Contents are not compared here (tb_vid_port.cpp does that).
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include "Vku5p_ddr4_bridge.h"
#include "verilated.h"
static uint64_t rs = 88172645463325252ULL;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 16); }
static const int TO_READ = 6, TO_WRITE = 3, ROW = 4, LATENCY = 25;      // clocks of 4 ns: CWL + BL/2 + tWTR_L; CL + BL/2 + 2 - CWL; what is left of tRP + tRCD behind the accesses to other banks; a read
int main(int c, char** v) {
  double w = c > 1 ? atof(v[1]) : 10, r = c > 2 ? atof(v[2]) : 20; uint64_t N = c > 3 ? strtoull(v[3], 0, 0) : 1000000;
  auto* d = new Vku5p_ddr4_bridge; const uint64_t t_ui = 2000, t_soc = 2958;                                    // half periods in ps: 250 and 169 MHz
  uint64_t nu = t_ui, ns = t_soc, now = 0, free_at = 0, T = 0, g_n = 0, turns = 0, cw = 0, cr = 0, wmax = 0, t0 = 0; bool last_rd = true; int row[16]; for (int& x : row) x = -1;
  std::deque<uint64_t> rq; int burst = 0, out = 0; bool g_wr = false, req = false, wr = false; uint32_t g_a = 0; double need_w = 0, need_r = 0;
  d->ui_rst = d->soc_rst = 1; d->ram_pipe_en = 1; d->init_calib_complete = 1; d->g_valid = 0; d->g_be = ~0u;
  auto next_g = [&] { if (++burst == 8) { burst = 0; g_wr = !g_wr; if (!g_wr) g_a = (rnd() % 0x18000) & ~7u; } d->g_wr = g_wr; d->g_addr = 0x420000 + ((g_a + burst) & 0x1FFFF); };
  next_g();
  while (now < N) {
    if (nu <= ns) {
      T = nu; nu += t_ui; d->ui_clk = !d->ui_clk;
      if (d->ui_clk) {                                                   // (the outputs are sampled before the edge, the inputs change behind it)
        if (d->app_en && d->app_rdy) {
          bool rd = d->app_cmd == 1; uint32_t line = d->app_addr >> 3; int b = line & 15, ro = line >> 11, cost = 1;
          if (rd != last_rd) { cost += rd ? TO_READ : TO_WRITE; turns++; }
          if (row[b] != ro) { cost += ROW; row[b] = ro; }
          last_rd = rd; free_at = now + cost; if (rd) rq.push_back(now + LATENCY);
        }
        if (d->g_ready && d->g_valid) { g_n++; next_g(); }
        now++; d->eval();
        d->ui_rst = now < 20; if (now > 60) d->g_valid = 1; d->app_rdy = now >= free_at; d->app_wdf_rdy = 1; d->app_rd_data_valid = 0; if (!rq.empty() && now >= rq.front()) { d->app_rd_data_valid = 1; rq.pop_front(); }
      }
      d->eval();
    } else {
      T = ns; ns += t_soc; d->soc_clk = !d->soc_clk;
      if (d->soc_clk) {
        if (d->ram_cmd_ack && req) { if (wr) { cw++; if (now - t0 > wmax) wmax = now - t0; } else { cr++; out++; } req = false; }
        if (d->ram_rd_valid && out) out--;
        d->eval(); d->soc_rst = now < 40;
        if (now > 80) {
          need_w += w * t_soc / t_ui / 1000; need_r += r * t_soc / t_ui / 1000; if (need_w > 64) need_w = 64; if (need_r > 64) need_r = 64;      // (what it wants in vain is not kept for ever)
          if (!req) { if (need_r >= 1 && out < 4) { need_r--; req = true; wr = false; } else if (need_w >= 1) { need_w--; req = true; wr = true; } if (req) { t0 = now; d->ram_line_addr = rnd() & 0x3FFFFF; } }
        }
        d->ram_req = req; d->ram_wr = wr;
      }
      d->eval();
    }
  }
  if (req && wr && now - t0 > wmax) wmax = now - t0;                     // (one that still waits at the end)
  double k = 1000.0 / now; std::printf("card %.1f writes %.2f reads %.2f turns %.1f longest %llu\n", g_n * k, cw * k, cr * k, turns * k, (unsigned long long)wmax);
}
