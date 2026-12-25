// tb_card_top.cpp — the whole FPGA (ku5p_pc_top) with a card in the slot and no cable: BIOS, menu of the card, keys of the board, reset, BIOS again, boot sector of the
// chosen disk.   usage: tb_card_top <card.img> <most million clocks of the PC> [event ...]
//   event  "text=keys"   after this text on the debug port press these keys of the board one after the other: 0, 1 (each for one and a half ticks of the PC's clock)
//          "text=stop"   the test is over and good; "text=reset": KEY0 for a short time (the PC starts again from the same disk)
// The clock rate of the PC is a parameter of the build (8 MHz: the BIOS's ticks come after 440,000 clocks, not 9 million). Started by sim/test_card_soc.py.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fcntl.h>
#include <string>
#include <unistd.h>
#include <unordered_map>
#include <vector>
#include "Vku5p_pc_top.h"
#include "Vku5p_pc_top___024root.h"
#include "Vku5p_pc_top__Dpi.h"
#include "sd_card_model.h"
#include "svdpi.h"
#include "verilated.h"
#ifndef TICK
#define TICK 439560                                                                        // clocks of the PC for a tick of its clock: 8 MHz / 18.2
#endif
typedef std::array<uint8_t, 32> Line;
static std::vector<uint8_t> dram; static std::unordered_map<uint32_t, Line> high;          // the first 256 MB, and the disk store above them
static uint8_t* mem(uint32_t l) { if (l < 1u << 23) return &dram[(size_t)l * 32]; auto i = high.find(l); if (i == high.end()) { Line x; x.fill(0xA5); i = high.emplace(l, x).first; } return i->second.data(); }
struct Rd { Line b; uint64_t at; }; static std::deque<Rd> rq; static uint64_t now_ui = 0; static bool o_rdy = false, o_wrdy = false, wd_v = false; static uint32_t wd[8], wm; static uint64_t c_w = 0, c_r = 0;
void ddr_edge(svBit rst, svBit en, const svBitVecVal* cmd, const svBitVecVal* addr, svBit wren, const svBitVecVal* data, const svBitVecVal* mask, svBit* rv, svBitVecVal* rd, svBit* rdy, svBit* wrdy) {
  now_ui++; if (rst) { rq.clear(); wd_v = false; *rv = 0; *rdy = o_rdy = false; *wrdy = o_wrdy = false; return; }
  if (wren && o_wrdy) { wd_v = true; std::memcpy(wd, data, 32); wm = mask[0]; }
  if (en && o_rdy) { uint32_t l = (addr[0] & 0x1FFFFFFF) >> 3; if ((cmd[0] & 7) == 0) { if (!wd_v) std::printf("ERROR write without data\n"); uint8_t* m = mem(l); for (int i = 0; i < 32; i++) if (!(wm >> i & 1)) m[i] = ((uint8_t*)wd)[i]; wd_v = false; c_w++; } else { Rd r; std::memcpy(r.b.data(), mem(l), 32); r.at = now_ui + 24; rq.push_back(r); c_r++; } }
  *rv = 0; if (!rq.empty() && now_ui >= rq.front().at) { *rv = 1; std::memcpy(rd, rq.front().b.data(), 32); rq.pop_front(); } *rdy = o_rdy = now_ui % 13 != 0; *wrdy = o_wrdy = now_ui % 17 != 0;
}

int main(int argc, char** argv) {
  if (argc < 3) return 1; Verilated::commandArgs(argc, argv); int fd = open(argv[1], O_RDONLY); if (fd < 0) { perror(argv[1]); return 1; } off_t size = lseek(fd, 0, SEEK_END); uint64_t most = (uint64_t)(atof(argv[2]) * 1e6); dram.assign(256u << 20, 0);
  struct Ev { std::string text, keys; bool done = false; }; std::vector<Ev> ev; for (int i = 3; i < argc; i++) { std::string s = argv[i]; size_t e = s.rfind('='); ev.push_back({s.substr(0, e), s.substr(e + 1)}); }
  SdCard c; c.t_ocr = 2000000000ull; c.acc_min = 200000000; c.acc_max = 450000000; c.sectors = 124735488; c.t_od = 6000; c.tx_clk = c.tx_cmd = 2200; c.rx = 1500;          /* as the card measured on the board */ std::unordered_map<uint32_t, int> seen;
  c.image = [&](uint32_t l) { SdCard::Sec s; s.fill(0); if ((off_t)l * 512 < size) { ssize_t n = pread(fd, s.data(), 512, (off_t)l * 512); (void)n; } return s; }; std::vector<std::pair<uint32_t, uint32_t>> runs; c.on_read = [&](uint32_t l) { if (runs.empty() || runs.back().second + 1 != l) runs.push_back({l, l}); else runs.back().second = l; };
  Vku5p_pc_top* d = new Vku5p_pc_top; d->key = 3; d->uart_rxd = 1; d->ps2_bus = 15; d->iic_scl = d->iic_sda = 1; d->sd_cmd = 1; d->sd_dat = 15; d->sd_cd_n = 0; d->sys_rst_n = 0; d->eval(); auto* r = d->rootp;
  uint64_t t = 0, nu = 2000, ns = 3050, n = 0, resets = 0; std::string line, all; bool good = false, was_rst = true; std::deque<std::pair<uint64_t, int>> keys; uint64_t last = 0;                          // (clock of the PC, key register from then on)
  while (n < most && !good) {
    if (t > 1000000) d->sys_rst_n = 1;
    if (nu <= ns) {
      t = nu; nu += 2000; int clk = !d->sys_clk_p; if (clk) { c.run(t); int cc, x; c.line(t, cc, x); d->sd_cmd = cc; d->sd_dat = x; } d->sys_clk_p = clk; d->eval(); if (clk) c.host(t, d->sd_clk, d->sd_cmd__out, !d->sd_cmd__en, 15, 15);
    } else {
      t = ns; ns += 3050; d->sys_clk_n = !d->sys_clk_n; d->eval(); if (!d->sys_clk_n) continue; n++;
      if (n % 2000000 == 0) { std::printf("[%.0f M] BIOS step %02x, card %08x, %llu sectors\n", n / 1e6, r->ku5p_pc_top__DOT__dbg_post_code, r->ku5p_pc_top__DOT__card_st[0], (unsigned long long)c.n_rd); std::fflush(stdout); }
      while (!keys.empty() && keys.front().first <= n) { d->key = keys.front().second; keys.pop_front(); }
      bool rst = r->ku5p_pc_top__DOT__soc_rst; if (rst != was_rst) { std::printf("[%.2f M] the PC %s\n", n / 1e6, rst ? "is in reset" : "starts"); std::fflush(stdout); if (rst) resets++; was_rst = rst; }
      if (r->ku5p_pc_top__DOT__dbg_char_we) { char ch = r->ku5p_pc_top__DOT__dbg_char_data; all += ch; if (ch == '\n') { std::printf("[%.2f M] | %s\n", n / 1e6, line.c_str()); std::fflush(stdout); line.clear(); } else if (ch != '\r') line += ch; }
      if (n % 4096 == 0) for (auto& e : ev) if (!e.done && all.find(e.text) != std::string::npos) {
        e.done = true; std::printf("[%.2f M] \"%s\": %s\n", n / 1e6, e.text.c_str(), e.keys.c_str()); if (e.keys == "stop") { good = true; break; } if (e.keys == "reset") { keys.push_back({n + 1000, 2}); keys.push_back({n + 60000, 3}); all.clear(); continue; }
        uint64_t a = n + 2 * TICK; for (char k : e.keys) { keys.push_back({a, 3 & ~(1 << (k - '0'))}); a += TICK * 3 / 2; keys.push_back({a, 3}); a += TICK * 3 / 2; }
      }
    }
  }
  std::printf("%.1f million clocks, %.1f ms, %llu resets; card: %.0f MHz, %llu sectors, %d errors; LED %d\n", n / 1e6, t / 1e9, (unsigned long long)resets, c.mhz, (unsigned long long)c.n_rd, c.errors, d->led); for (auto& x : runs) std::printf("  sectors %u .. %u\n", x.first, x.second);
  std::printf(good && !c.errors ? "tb_card_top: PASS\n" : "tb_card_top: FAILED\n"); return good && !c.errors ? 0 : 1;
}
