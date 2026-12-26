// lfb_card.h — a display card for tb_k62 (--card <seed>): 4 MB of linear frame buffer at E0000000h behind the posted write port, line reads and
// device accesses, with random delays. Checks the rules of the ports; what the program must see is up to the program (sim/fuzz_lfb.py).
//   E0000000h  frame buffer; A0000h-AFFFFh its first 64 KB: writes posted, too (three quarters of the seeds), or through the device port
//   E1008118h / port 300h  command: bits 15:0 offset / 8, 23:16 length / 8 - 1, 31:24 byte to XOR; the engine works later, a row at a time
//   E1009AE8h / port 302h  1 while the engine has work
//   E1008200h  a read adds 1 to the doubleword at offset 40h and returns the old value (a write too)
//   E4000000h  16 MB of a second card that takes everything in order (Voodoo; seven of eight seeds: writes posted into a queue of its own): each doubleword written goes into a
//              checksum with its place and bytes, a read returns the checksum: order, number and content of the writes must be right
//   port 304h  a write is XORed at once into the doubleword at offset 48h; a read adds 1 to it
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
#include "Vx86_k62_top.h"
struct LfbCard {
  bool on = false, line = true, win = false, eng = false; std::vector<uint8_t> vram; uint64_t rs = 1, cyc = 0;
  struct Post { uint32_t a, d; uint8_t be; bool w, e; }; std::deque<Post> fifo; bool rdy = true; int under = 0, drain_pct = 60;
  bool lr = false; uint32_t lr_line = 0, lr_row = 0; int lr_cnt = 0, lr_wait = 0; bool rv = false; uint64_t rd = 0;
  bool m_act = false, m_ack = false, m_wr = false; uint32_t m_a = 0, m_d = 0, m_q = 0; uint8_t m_be = 0; int m_wait = 0;
  struct VPost { uint32_t a, d; uint8_t be; }; std::deque<VPost> vq; bool vd = false, vrdy = true; uint32_t vh = 0; uint64_t vposts = 0; int v_pct = 50;
  std::FILE* vlog = std::getenv("VLOG") ? std::fopen(std::getenv("VLOG"), "w") : nullptr;               // the writes to the second card, one a line
  void vwr(uint32_t a, uint32_t d, uint8_t be) { uint32_t m = 0; for (int b = 0; b < 4; b++) if (be >> b & 1) m |= 0xFFu << (8 * b); if (vlog) std::fprintf(vlog, "%06x %x %08x\n", a & 0xFFFFFC, be, d & m); vh = (vh ^ ((a & 0xFFFFFC) | (uint32_t)be << 24)) * 0x01000193u; vh = (vh ^ (d & m)) * 0x01000193u + 1; }
  uint32_t cmd = 0; int e_left = 0, e_wait = 0; uint32_t e_a = 0; uint8_t e_x = 0; uint64_t posts = 0, wposts = 0, eposts = 0, lines = 0, devs = 0, efx = 0;
  uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 21); }
  void init(uint64_t seed) { on = true; vram.assign(4u << 20, 0); rs = seed * 0x9E3779B97F4A7C15ull + 88172645463325252ull; for (int i = 0; i < 8; i++) rnd(); drain_pct = 15 + rnd() % 85; win = seed % 4 != 1; eng = seed % 8 != 2; vd = seed % 8 != 5; v_pct = 3 + rnd() % 97; }
  uint32_t rd32(uint32_t a) { uint32_t v; std::memcpy(&v, &vram[a & 0x3FFFFC], 4); return v; }
  void wr32(uint32_t a, uint32_t d, uint8_t be) { for (int b = 0; b < 4; b++) if (be >> b & 1) vram[(a & 0x3FFFFC) + b] = (uint8_t)(d >> (8 * b)); }
  void fail(const char* s) { std::printf("CARD ERROR @%llu: %s\n", (unsigned long long)cyc, s); std::exit(3); }
  void start(uint32_t c) { if (e_left) fail("a command while the engine works"); e_a = (c & 0xFFFF) * 8; e_left = (c >> 16 & 255) + 1; e_x = c >> 24; e_wait = 3 + rnd() % 120; }
  uint32_t dev(bool w, uint32_t a, uint32_t d, uint8_t be) {
    if ((a >> 22) == 0xE0000000u >> 22 || (a >> 16) == 0xA) { uint32_t o = (a >> 16) == 0xA ? a & 0xFFFF : a; if (w) wr32(o, d, be); return rd32(o); }
    if ((a >> 24) == 0xE4) { if (w) vwr(a, d, be); return vh ^ (a & 0xFFFFFC); }
    if ((a & ~3u) == 0xE1008118u) { if (w) start(d); return 0; }
    if ((a & ~3u) == 0xE1009AE8u) return e_left != 0;
    if ((a & ~3u) == 0xE1008200u) { uint32_t v = rd32(0x40); wr32(0x40, v + 1, 15); ++efx; return v; }
    return 0xFFFFFFFFu; }
  uint32_t io_rd(uint16_t p) { if (p == 0x302) return e_left != 0; if (p == 0x304) { uint32_t v = rd32(0x48); wr32(0x48, v + 1, 15); return v; } return 0xFFFFFFFFu; }
  void io_wr(uint16_t p, uint32_t d) { if (p == 0x300) start(d); else if (p == 0x304) wr32(0x48, rd32(0x48) ^ d, 15); }
  bool io_mine(uint16_t p) const { return p >= 0x300 && p < 0x308; }
  bool io_ok() const { return fifo.empty() && !lr && !under; }                                    // (like the bridge: after all posted writes)
  void drive(Vx86_k62_top* d) {
    d->ext_mmio_en = 1; d->ext_lfb_en = 1; d->ext_win_en = win; d->ext_eng_en = eng; d->ext_vd_en = vd; d->ext_vd_tag = 0xE4; d->ext_vd_rdy = vrdy; d->ext_lfb_tag = 0xE00; d->ext_lfb_4m = 1; d->ext_lfb_rd_en = line; d->ext_lfb_rdy = rdy; d->ext_mmio_ack = m_ack; d->ext_mmio_rdata = m_q;
    d->ext_lfb_rv = rv; d->ext_lfb_rdata = rv ? rd : ((uint64_t)rnd() << 32 | rnd()); }
  void step(bool pv, bool pw, bool pe, uint32_t pa, uint32_t pd, uint8_t pbe, bool rq, uint32_t line, uint32_t row, bool mq, bool mw, uint32_t ma, uint32_t md, uint8_t mbe, bool vv, uint32_t vhi) { // the ports before the clock edge
    ++cyc; rv = false; m_ack = false;
    if (pv) { if (lr) fail("a posted write during a line read"); if (pw && !win) fail("a posted window write that is not allowed"); wposts += pw; if (pe && !eng) fail("a posted register write that is not allowed"); eposts += pe; if (fifo.size() >= 32) fail("too many posted writes"); fifo.push_back({ pe ? 0xE1000000u | ((pa << 2) & 0xFFFF) : pw ? (pa << 2) & 0x1FFFF : pa << 2, pd, pbe, pw, pe }); ++posts; }
    if (vv) { if (!vd) fail("a posted write to the second card that is not allowed"); if (pv) fail("two posted writes at once"); if (vq.size() >= 16) fail("too many posted writes to the second card"); vq.push_back({ 0xE4000000u | vhi << 22 | pa << 2, pd, pbe }); ++vposts; }
    if (!vq.empty() && (int)(rnd() % 100) < v_pct) { vwr(vq.front().a, vq.front().d, vq.front().be); vq.pop_front(); }
    vrdy = vq.size() < 11 && (rnd() % 16 || vrdy);
    if (rq) { if (lr) fail("a second line read"); lr = true; lr_line = line << 5; lr_row = row; lr_cnt = 0; lr_wait = 2 + rnd() % (rnd() % 4 ? 8 : 50); ++lines; }
    if (!fifo.empty() && (int)(rnd() % 100) < drain_pct) { Post p = fifo.front(); fifo.pop_front(); if (p.e) dev(true, p.a, p.d, p.be); else if (!p.w || p.a < 0x10000) wr32(p.a, p.d, p.be); }
    else if (lr && fifo.empty()) { if (lr_wait) --lr_wait; else if (rnd() % 4 || lr_cnt == 0) { uint32_t a = lr_line + ((lr_row + lr_cnt) & 3) * 8; std::memcpy(&rd, &vram[a & 0x3FFFF8], 8); rv = true; if (++lr_cnt == 4) lr = false; } }
    else if (m_act) { if (m_wait) --m_wait; else { m_q = dev(m_wr, m_a, m_d, m_be); m_ack = true; m_act = false; ++devs; } }
    if (mq && !m_act && !m_ack && !ack_was && fifo.empty() && !lr && !pv && !vv && ((ma >> 24) != 0xE4 || vq.empty())) { m_act = true; m_wr = mw; m_a = ma; m_d = md; m_be = mbe; m_wait = 1 + rnd() % 7; }
    ack_was = m_ack;
    if (e_left) { if (e_wait) --e_wait; else if (rnd() % 3 == 0) { for (int b = 0; b < 8; b++) vram[(e_a + b) & 0x3FFFFF] ^= e_x; e_a += 8; --e_left; } }
    rdy = fifo.size() < 12 && !lr && !rq && !mq && (rnd() % 16 || rdy); }
  bool ack_was = false;
  void report() { uint32_t c = ~0u; for (uint32_t i = 0; i < 0x10000; i++) { c ^= vram[i]; for (int b = 0; b < 8; b++) c = (c >> 1) ^ ((c & 1) ? 0xEDB88320u : 0); } std::printf("CARD crc=%08x posts=%llu lines=%llu device=%llu effects=%llu left=%zu window=%llu engine=%llu second=%llu\n", ~c, (unsigned long long)posts, (unsigned long long)lines, (unsigned long long)devs, (unsigned long long)efx, fifo.size(), (unsigned long long)wposts, (unsigned long long)eposts, (unsigned long long)vposts); }
};
