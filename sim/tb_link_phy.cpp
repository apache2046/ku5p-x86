// tb_link_phy.cpp — ku5_net behind rgmii_phy_ku5p at 1000 and at 100 Mbit/s: four ARP questions, four right answers?   usage: tb_link_phy
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>
#include "Vlink_phy_wrap.h"
#include "verilated.h"
typedef std::vector<uint8_t> V;
static uint32_t crc32(const uint8_t* b, size_t n) { uint32_t c = ~0u; for (size_t i = 0; i < n; i++) { c ^= b[i]; for (int k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xEDB88320u : c >> 1; } return ~c; }
static int test(bool gig) {
  Vlink_phy_wrap* d = new Vlink_phy_wrap; d->sys_rst_n = 1; d->is_gigabit = gig; d->rst = 1; std::vector<V> out; V nib; bool was = false;
  auto clk = [&](int lo, int hi, bool dv) {                                     // one period of the receive clock, which is the transmit clock, too
    d->eth_rxd = lo; d->eth_rx_ctl = dv; d->eval(); d->eth_rxc = 1; d->eval(); bool en = d->eth_tx_ctl; if (en) nib.push_back(d->eth_txd);
    d->eth_rxd = hi; d->eval(); d->eth_rxc = 0; d->eval(); if (en && gig) nib.push_back(d->eth_txd); if (!en && was) { out.push_back(nib); nib.clear(); } was = en;
  };
  auto byte = [&](uint8_t b) { if (gig) clk(b & 15, b >> 4, true); else { clk(b & 15, b & 15, true); clk(b >> 4, b >> 4, true); } };
  for (int i = 0; i < 20; i++) clk(0, 0, false); d->rst = 0; for (int i = 0; i < 20; i++) clk(0, 0, false);
  static const uint8_t q[42] = {255, 255, 255, 255, 255, 255, 0xAA, 0xBB, 0xCC, 1, 2, 3, 8, 6, 0, 1, 8, 0, 6, 4, 0, 1, 0xAA, 0xBB, 0xCC, 1, 2, 3, 192, 168, 246, 1, 0, 0, 0, 0, 0, 0, 10, 10, 23, 246}; V f(q, q + 42); f.resize(60, 0);
  uint32_t c = crc32(f.data(), 60); for (int k = 0; k < 4; k++) { for (int i = 0; i < 7; i++) byte(0x55); byte(0xD5); for (auto b : f) byte(b); for (int i = 0; i < 4; i++) byte(c >> 8 * i); for (int i = 0; i < 1000; i++) clk(0, 0, false); }
  int good = 0; for (auto& n : out) { size_t i = 0; while (i < n.size() && n[i] == 5) i++; V b; if (i < n.size() && n[i] == 13) for (i++; i + 1 < n.size(); i += 2) b.push_back(n[i] | n[i + 1] << 4); uint32_t w = 0; if (b.size() == 64) std::memcpy(&w, &b[60], 4); bool ok = b.size() == 64 && w == crc32(b.data(), 60); good += ok;
    if (!ok) { std::printf("  answer damaged: "); for (size_t k = 0; k < 14 && k < b.size(); k++) std::printf("%02x ", b[k]); std::printf("(should be aa bb cc 01 02 03 02 4b 55 35 50 86 08 06)\n"); } }
  std::printf("%4d Mbit/s: 4 questions, CRC errors %d, %zu answers sent, %d of them good; transmitter in state %d (0: idle, 4: gap)\n", gig ? 1000 : 100, d->n_crc, out.size(), good, d->ts); return good == 4 && out.size() == 4;
}
int main() { bool a = test(true), b = test(false); std::printf(a && b ? "tb_link_phy: PASS\n" : "tb_link_phy: FAILED\n"); return a && b ? 0 : 1; }
