// ============================================================================
// tb_l2_ddr4_pipe.cpp — Coupled L2 + ROM/RAM Router + Async DDR4 Bridge UT
// Regression-tests the full v6.2 pipelined DDR4 memory hierarchy:
//   [T1] Bursty HUM-collision + stream-prefetch + BIOS/VBIOS ROM interleaving
//        (catches L2 idle_idx/hum_can_go set-tag corruption under real latency!)
//   [T2] Heavy dirty L2 eviction + RAW/WAR stress under async 147.5/250 MHz MIG
//   [T3] Legacy non-pipelined mode (ram_pipe_en=0) backwards compatibility
// ============================================================================
#include "Vl2_ddr4_pipe_wrap.h"
#include "verilated.h"
#include <array>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <random>
#include <unordered_map>
#include <vector>

using Line = std::array<uint32_t, 8>;

static inline bool is_bios(uint32_t la)  { return ((la << 5) & 0xFFFF0000u) == 0x000F0000u; }
static inline bool is_vbios(uint32_t la) { return ((la << 5) & 0xFFFF0000u) == 0x000C0000u; }
static inline bool is_ram(uint32_t la)   { return ((la >> 22) == 0) && !is_bios(la) && !is_vbios(la); }

static Line expected_rom(uint32_t la) {
  Line out{};
  uint32_t v = is_bios(la)  ? (0xB1050000u | (la & 0x7FFu)) :
               is_vbios(la) ? (0x53000000u | (la & 0x7FFu)) : 0xFFFFFFFFu;
  out.fill(v);
  return out;
}

static Line get_mem(const std::unordered_map<uint32_t, Line> &m, uint32_t la) {
  auto it = m.find(la);
  if (it != m.end()) return it->second;
  Line z{};
  for (int w = 0; w < 8; w++) z[w] = 0xAA000000u ^ (la * 17u) ^ (w * 0x11111u);
  return z;
}

static bool run_phase(const char *tag, uint32_t seed, uint64_t soc_half_ps,
                      bool pipe_en, int d_prob, int i_prob, bool hot_hum, uint64_t target_ops) {
  auto *dut = new Vl2_ddr4_pipe_wrap;
  std::mt19937 rng(seed);

  uint64_t next_soc = soc_half_ps, next_ui = 2000;
  dut->soc_clk = 0; dut->soc_rst = 1;
  dut->ui_clk  = 0; dut->ui_rst  = 1;
  dut->init_calib_complete = 0;
  dut->ram_pipe_en = pipe_en ? 1 : 0;
  dut->d_req = 0; dut->d_wr = 0; dut->d_addr = 0;
  dut->i_req = 0; dut->i_addr = 0;
  dut->hum_pf_valid = 0; dut->hum_pf_addr = 0;
  dut->app_rdy = 1; dut->app_wdf_rdy = 1; dut->app_rd_data_valid = 0;

  std::unordered_map<uint32_t, Line> ddr4_mem, golden_mem;
  struct RdItem { uint64_t ret_ui_cyc; Line data; };
  std::deque<Line> wdf_q;
  std::deque<RdItem> rd_q;
  uint64_t ui_cyc = 0, soc_cyc = 0;

  std::vector<uint32_t> pool;
  for (int set = 0; set < 8; set++) {
    for (int t = 0; t < 8; t++) {
      pool.push_back((uint32_t(t) << 13) | uint32_t(0x100 + set));
    }
  }
  for (int set = 0; set < 8; set++) {
    pool.push_back((0x000F0000u >> 5) + uint32_t(set));
    pool.push_back((0x000C0000u >> 5) + uint32_t(set));
  }
  for (int k = 0; k < 32; k++) pool.push_back((0x00200000u >> 5) + uint32_t(k));

  bool d_active = false, i_active = false, d_is_wr = false;
  uint32_t d_la = 0, i_la = 0, d_wait = 0, i_wait = 0;
  Line d_wd{};
  uint64_t ops = 0, rd_chk = 0, wr_ops = 0, rom_ops = 0;
  uint32_t seq_addr = (0x00200000u >> 5);

  auto step = [&]() -> bool {
    if (next_soc <= next_ui) {
      next_soc += soc_half_ps;
      if (!dut->soc_clk) {
        soc_cyc++;
        bool d_ack_pre = (dut->d_ack != 0);
        bool i_ack_pre = (dut->i_ack != 0);
        Line d_rd_pre{}, i_rd_pre{};
        for (int w = 0; w < 8; w++) { d_rd_pre[w] = dut->d_rdata[w]; i_rd_pre[w] = dut->i_rdata[w]; }

        dut->soc_clk = 1;
        dut->eval();

        if (!dut->soc_rst) {
          if (d_active && d_ack_pre) {
            if (d_is_wr) {
              if (is_ram(d_la)) golden_mem[d_la] = d_wd;
              wr_ops++;
            } else {
              Line exp = is_ram(d_la) ? get_mem(golden_mem, d_la) : expected_rom(d_la);
              for (int w = 0; w < 8; w++) {
                if (d_rd_pre[w] != exp[w]) {
                  std::fprintf(stderr, "FAIL %s D-RD mismatch soc=%llu la=0x%x w=%d got=%08x exp=%08x\n",
                               tag, (unsigned long long)soc_cyc, d_la, w, d_rd_pre[w], exp[w]);
                  return false;
                }
              }
              rd_chk++;
              if (!is_ram(d_la)) rom_ops++;
            }
            d_active = false; dut->d_req = 0; d_wait = 0; ops++;
          }
          if (i_active && i_ack_pre) {
            Line exp = is_ram(i_la) ? get_mem(golden_mem, i_la) : expected_rom(i_la);
            for (int w = 0; w < 8; w++) {
              if (i_rd_pre[w] != exp[w]) {
                std::fprintf(stderr, "FAIL %s I-RD mismatch soc=%llu la=0x%x w=%d got=%08x exp=%08x\n",
                             tag, (unsigned long long)soc_cyc, i_la, w, i_rd_pre[w], exp[w]);
                return false;
              }
            }
            rd_chk++;
            if (!is_ram(i_la)) rom_ops++;
            i_active = false; dut->i_req = 0; i_wait = 0; ops++;
          }
          if (d_active && ++d_wait > 10000) {
            std::fprintf(stderr, "FAIL %s D-port hang soc=%llu\n", tag, (unsigned long long)soc_cyc);
            return false;
          }
          if (i_active && ++i_wait > 10000) {
            std::fprintf(stderr, "FAIL %s I-port hang soc=%llu\n", tag, (unsigned long long)soc_cyc);
            return false;
          }
          if (!d_active && int(rng() % 100) < d_prob) {
            d_active = true;
            d_is_wr = (rng() % 100) < 40;
            if ((rng() % 100) < 30) {
              d_la = seq_addr;
              seq_addr = (0x00200000u >> 5) + ((seq_addr + 1u) & 0x3Fu);
            } else {
              d_la = pool[rng() % pool.size()];
            }
            if (d_is_wr && !is_ram(d_la)) d_is_wr = false;
            if (d_is_wr) {
              for (int w = 0; w < 8; w++) { d_wd[w] = rng(); dut->d_wdata[w] = d_wd[w]; }
            }
            dut->d_req = 1; dut->d_wr = d_is_wr ? 1 : 0; dut->d_addr = d_la;
          }
          if (!i_active && int(rng() % 100) < i_prob) {
            i_active = true;
            i_la = pool[rng() % pool.size()];
            dut->i_req = 1; dut->i_addr = i_la;
          }
          if ((rng() % 100) < 40) {
            dut->hum_pf_valid = 1;
            dut->hum_pf_addr = hot_hum ? pool[rng() % 4] : pool[rng() % pool.size()];
          } else {
            dut->hum_pf_valid = 0;
          }
        }
        dut->eval();
      } else {
        dut->soc_clk = 0; dut->eval();
      }
    } else {
      next_ui += 2000;
      if (!dut->ui_clk) {
        ui_cyc++;
        bool wdf_fire = (!dut->ui_rst && dut->init_calib_complete && dut->app_wdf_wren && dut->app_wdf_rdy);
        bool cmd_fire = (!dut->ui_rst && dut->init_calib_complete && dut->app_en && dut->app_rdy);
        uint32_t cmd_pre = dut->app_cmd;
        uint32_t addr_pre = (dut->app_addr >> 3) & 0x3FFFFFu;
        Line wdf_pre{};
        for (int w = 0; w < 8; w++) wdf_pre[w] = dut->app_wdf_data[w];
        dut->ui_clk = 1; dut->eval();
        if (!dut->ui_rst && dut->init_calib_complete) {
          if (wdf_fire) wdf_q.push_back(wdf_pre);
          if (cmd_fire) {
            if (cmd_pre == 0) {
              if (wdf_q.empty()) { std::fprintf(stderr, "FAIL %s MIG WDF underflow\n", tag); return false; }
              ddr4_mem[addr_pre] = wdf_q.front(); wdf_q.pop_front();
            } else if (cmd_pre == 1) {
              uint64_t target = ui_cyc + 8 + (rng() % 28);
              if (!rd_q.empty() && target <= rd_q.back().ret_ui_cyc) target = rd_q.back().ret_ui_cyc + 1;
              rd_q.push_back({target, get_mem(ddr4_mem, addr_pre)});
            }
          }
          if (!rd_q.empty() && ui_cyc >= rd_q.front().ret_ui_cyc) {
            dut->app_rd_data_valid = 1;
            for (int w = 0; w < 8; w++) dut->app_rd_data[w] = rd_q.front().data[w];
            rd_q.pop_front();
          } else {
            dut->app_rd_data_valid = 0;
          }
          dut->app_rdy     = ((rng() % 100) < 70) ? 1 : 0;
          dut->app_wdf_rdy = ((rng() % 100) < 70) ? 1 : 0;
        }
        dut->eval();
      } else {
        dut->ui_clk = 0; dut->eval();
      }
    }
    return true;
  };

  while (soc_cyc < 40) if (!step()) { delete dut; return false; }
  dut->ui_rst = 0; dut->soc_rst = 0; dut->init_calib_complete = 1;
  while (ops < target_ops) if (!step()) { delete dut; return false; }
  std::printf("  PASS %s: ops=%llu rd=%llu wr=%llu rom=%llu soc_cyc=%llu\n",
              tag, (unsigned long long)ops, (unsigned long long)rd_chk,
              (unsigned long long)wr_ops, (unsigned long long)rom_ops,
              (unsigned long long)soc_cyc);
  delete dut;
  return true;
}

int main() {
  if (!run_phase("[T1] Bursty HUM-collision + Stream-PF + ROM (147.5MHz/250MHz)", 0x20261220u, 3390, true,  20, 10, true,  60000)) return 1;
  if (!run_phase("[T2] Heavy Dirty-Evict + RAW/WAR Stress (152.6MHz/250MHz)",     0xCAFEBABEu, 3277, true,  85, 60, false, 60000)) return 1;
  if (!run_phase("[T3] Legacy Non-Pipelined Mode (ram_pipe_en=0)",                0x13579BDFu, 3616, false, 70, 40, false, 15000)) return 1;
  std::printf("ALL 3/3 L2+ROM+DDR4 PIPELINE TESTS PASSED\n");
  return 0;
}
