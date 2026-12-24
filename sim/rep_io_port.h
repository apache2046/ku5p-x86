// rep_io_port.h — what REP INS / REP OUTS are tested with in tb_k62 (--sys-mode): a port that counts its accesses and answers after a number of clocks set by
// the program, and a DMA master beside it (--dma <mean distance in clocks>). Used by sim/fuzz_rep_io.py and test_win98_std.py (W40).
//   160h  data, 8 / 16 / 32 bits. Read: the low bits of (n + 1) * 9E3779B1h, n = number of reads so far. Write: sum = rotl(sum, 5) ^ (data + bytes)
//   164h  number of data reads  (a write sets it)     168h  number of data writes (a write sets it and clears the sum)     16Ch  the sum
//   170h  write: clocks until the answer (0: in the clock of the request, 1: like the disk controller); + 100h: a random number up to that
// Rules of the bus that are checked: a request stays, with the same port, width and data, until it is answered. Without an answer the data are noise.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "Vx86_k62_top.h"
struct RepIoPort {
  uint32_t n = 0, wn = 0, sum = 0, cfg = 0, held = 0, need = 0, q_d = 0; uint16_t q_p = 0; uint8_t q_w = 0; bool q = false, q_r = false; uint64_t rs = 88172645463325252ull;
  uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 21); }
  static bool mine(uint16_t p) { return p >= 0x160 && p < 0x174; }
  static uint32_t val(uint32_t i) { return (i + 1) * 0x9E3779B1u; }
  bool ok(uint16_t p) const { return p != 0x160 || held >= need; }
  uint32_t rd(uint16_t p) { switch (p) { case 0x160: return ok(p) ? val(n) : rnd(); case 0x164: return n; case 0x168: return wn; case 0x16C: return sum; default: return 0xFFFFFFFFu; } }
  static void fail(const char* s) { std::printf("PORT ERROR: %s\n", s); std::exit(3); }
  void edge(bool r, bool w, uint16_t p, uint8_t wd, uint32_t d, bool ack) {                       // the port before the clock edge
    if (q && !((r || w) && p == q_p && wd == q_w && r == q_r && (r || d == q_d))) fail("a request changed before its answer");
    q = (r || w) && !ack; q_r = r; q_p = p; q_w = wd; q_d = d;
    if (!(r || w) || !mine(p)) return;
    if (!ack) { ++held; return; }
    uint32_t m = wd == 0 ? 0xFFu : wd == 1 ? 0xFFFFu : 0xFFFFFFFFu;
    if (p == 0x160) { if (r) ++n; else { sum = (sum << 5 | sum >> 27) ^ ((d & m) + (1u << wd)); ++wn; } }
    else if (w) { if (p == 0x164) n = d; else if (p == 0x168) { wn = d; sum = 0; } else if (p == 0x170) cfg = d; }
    held = 0; need = cfg & 0x100 ? rnd() % ((cfg & 0xFF) + 1) : cfg & 0xFF; }
};
struct DmaMaster {                                                                               // 4 KB at 3F00000h, for nobody else
  uint32_t mean = 0, mem[1024] = {0}; bool act = false, wr = false; uint32_t i = 0, d = 0, gap = 100, wait = 0, maxwait = 0; uint64_t cnt = 0, bad = 0, rs = 0x9E3779B97F4A7C15ull;
  uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)(rs >> 21); }
  void drive(Vx86_k62_top* t) { t->dma_req = act; t->dma_wr = wr; t->dma_addr = 0x3F00000u + 4 * i; t->dma_wdata = d; t->dma_be = 15; }
  void edge(bool ack, uint32_t q) {
    if (!act) { if (gap) --gap; else { act = true; wr = cnt < 1024 || rnd() % 2; i = cnt < 1024 ? (uint32_t)cnt : rnd() % 1024; d = rnd(); wait = 0; } return; }
    if (++wait > maxwait) maxwait = wait;
    if (ack) { if (wr) mem[i] = d; else if (q != mem[i]) { if (++bad < 5) std::printf("DMA ERROR at %u: %08x instead of %08x\n", i, q, mem[i]); } act = false; ++cnt; gap = 1 + rnd() % (2 * mean); } }
};
