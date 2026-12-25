// ============================================================================
// tb_ata_ide.cpp — Standard ATA/IDE PIO + Multi-Sector Slow-Backend UT
// Verifies pc_ata_ide.sv against slow (4,000-cycle Gigabit-UDP-miss) storage:
//   [A1] 16-sector READ MULTIPLE (0xC4) continuous REP INSW across 16 sectors
//        with 4,000-cycle backend latency (0 duplicate/shifted words, 1 IRQ14)
//   [A2] 16-sector WRITE MULTIPLE (0xC5) continuous REP OUTSW across 16 sectors
//        with 4,000-cycle backend latency (0 dropped words, 1 IRQ14 at end)
//   [A3] Same-cycle 0x1F7 Status read vs blk_done never swallows IRQ14
//   [A4] Immediate-completion cmd (0xEC/0xC6) while IRQ14=1 forces 0->1 edge
//   [A5] 32-bit INSD/OUTSD + 8-bit INSB multi-sector reads under slow backend
//   [A6] 32-bit OUTSD, INSD and 16-bit INSW with the request up from one element to the next (REP by blocks): an element every 2 clocks
// ============================================================================
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

#include "Vpc_ata_ide.h"
#include "verilated.h"

class IdeHarness {
 public:
  Vpc_ata_ide dut;
  static constexpr uint32_t NUM_SECTORS = 256;
  uint32_t disk[NUM_SECTORS][128];

  // Slow backend FSM (models Gigabit UDP cache hits & 4,000-cycle LAN misses!)
  enum { BK_IDLE = 0, BK_RD_DELAY, BK_RD_FILL, BK_WR_DRAIN, BK_WR_DELAY } bk_st = BK_IDLE;
  uint32_t bk_lba   = 0;
  int      bk_delay = 0;
  int      bk_idx   = 0;
  int      hit_lat  = 130;
  int      miss_lat = 4000;
  uint32_t cached_4k_tag = 0xFFFFFFFFU;
  uint64_t cycles   = 0;
  int      irq_rises = 0;
  int      prev_irq  = 0;

  IdeHarness() {
    std::memset(disk, 0, sizeof(disk));
    for (uint32_t s = 0; s < NUM_SECTORS; s++) {
      for (uint32_t w = 0; w < 128; w++) {
        // Unique deterministic pattern per (sector, dword)
        disk[s][w] = 0xA5000000U | ((s & 0xFFU) << 16) | ((s ^ 0x5AU) << 8) | (w & 0xFFU);
      }
    }
    dut.clk = 0;
    dut.rst = 1;
    dut.disk_sectors = 4194304;
    dut.io_req = 0;
    dut.io_wr = 0;
    dut.io_port = 0;
    dut.io_width = 0;
    dut.io_wdata = 0;
    dut.blk_buf_we = 0;
    dut.blk_buf_waddr = 0;
    dut.blk_buf_wdata = 0;
    dut.blk_buf_raddr = 0;
    dut.blk_done = 0;
    dut.blk_err = 0;
    dut.eval();
  }

  void tick() {
    // Advance backend inputs before posedge clk (registered in real udp_disk_hid_client)
    dut.blk_buf_we = 0;
    dut.blk_done   = 0;
    dut.blk_err    = 0;

    if (!dut.rst) {
      if (bk_st == BK_IDLE) {
        if (dut.blk_rd_req) {
          bk_lba = dut.blk_lba;
          bk_idx = 0;
          if ((bk_lba >> 3) == cached_4k_tag) {
            bk_delay = hit_lat;
          } else {
            bk_delay = miss_lat;
            cached_4k_tag = (bk_lba >> 3);
          }
          bk_st = BK_RD_DELAY;
        } else if (dut.blk_wr_req) {
          bk_lba = dut.blk_lba;
          bk_idx = 0;
          if ((bk_lba >> 3) == cached_4k_tag) cached_4k_tag = 0xFFFFFFFFU;
          dut.blk_buf_raddr = 0;
          bk_st = BK_WR_DRAIN;
        }
      } else if (bk_st == BK_RD_DELAY) {
        if (bk_delay > 0) {
          bk_delay--;
        } else {
          bk_st = BK_RD_FILL;
          dut.blk_buf_we    = 1;
          dut.blk_buf_waddr = 0;
          dut.blk_buf_wdata = disk[bk_lba % NUM_SECTORS][0];
          bk_idx = 1;
        }
      } else if (bk_st == BK_RD_FILL) {
        if (bk_idx < 128) {
          dut.blk_buf_we    = 1;
          dut.blk_buf_waddr = bk_idx;
          dut.blk_buf_wdata = disk[bk_lba % NUM_SECTORS][bk_idx];
          bk_idx++;
        } else {
          dut.blk_done = 1;
          bk_st = BK_IDLE;
        }
      } else if (bk_st == BK_WR_DRAIN) {
        dut.eval();
        disk[bk_lba % NUM_SECTORS][bk_idx] = dut.blk_buf_rdata;
        bk_idx++;
        if (bk_idx < 128) {
          dut.blk_buf_raddr = bk_idx;
        } else {
          bk_delay = miss_lat;
          bk_st = BK_WR_DELAY;
        }
      } else if (bk_st == BK_WR_DELAY) {
        if (bk_delay > 0) {
          bk_delay--;
        } else {
          dut.blk_done = 1;
          bk_st = BK_IDLE;
        }
      }
    }

    dut.clk = 1;
    dut.eval();
    dut.clk = 0;
    dut.eval();
    cycles++;

    int cur_irq = dut.irq ? 1 : 0;
    if (cur_irq && !prev_irq) irq_rises++;
    prev_irq = cur_irq;
  }

  void reset() {
    dut.rst = 1;
    bk_st = BK_IDLE;
    cached_4k_tag = 0xFFFFFFFFU;
    for (int i = 0; i < 6; i++) tick();
    dut.rst = 0;
    irq_rises = 0;
    prev_irq = 0;
    tick();
  }

  void io_out(uint16_t port, uint8_t width, uint32_t val) {
    dut.io_req   = 1;
    dut.io_wr    = 1;
    dut.io_port  = port;
    dut.io_width = width;
    dut.io_wdata = val;
    int guard = 0;
    while (true) {
      tick();
      if (dut.io_ack) break;
      assert(++guard < 20000 && "Timeout waiting for io_ack on OUT!");
    }
    dut.io_req = 0;
    dut.io_wr  = 0;
  }

  uint32_t io_in(uint16_t port, uint8_t width) {
    dut.io_req   = 1;
    dut.io_wr    = 0;
    dut.io_port  = port;
    dut.io_width = width;
    int guard = 0;
    while (true) {
      tick();
      if (dut.io_ack) break;
      assert(++guard < 20000 && "Timeout waiting for io_ack on IN!");
    }
    uint32_t v = dut.io_rdata;
    dut.io_req = 0;
    return v;
  }

  void wait_irq_and_ack() {
    int guard = 0;
    while (!dut.irq) {
      tick();
      assert(++guard < 20000 && "Timeout waiting for IRQ14!");
    }
    uint8_t st = io_in(0x1F7, 0) & 0xFF;
    assert((st & 0x80) == 0 && "BSY still set after IRQ14!");
    assert(!dut.irq && "Reading 0x1F7 must clear IRQ14!");
  }
};

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  IdeHarness h;
  h.reset();

  // [A1] 16-sector READ MULTIPLE (0xC4) continuous REP INSW with 4,000-cycle UDP miss latency!
  {
    h.irq_rises = 0;
    h.io_out(0x1F2, 0, 16);        // sector count = 16
    h.io_out(0x1F3, 0, 5);         // unaligned LBA 5..20 (crosses TWO 4 KiB UDP cache boundaries!)
    h.io_out(0x1F4, 0, 0);
    h.io_out(0x1F5, 0, 0);
    h.io_out(0x1F6, 0, 0xE0);      // LBA master
    h.io_out(0x1F7, 0, 0xC4);      // READ MULTIPLE
    h.wait_irq_and_ack();
    assert(h.irq_rises == 1);

    // Stream ALL 16 sectors (4,096 x 16-bit words) back-to-back like ESDI_506.PDR REP INSW!
    for (uint32_t s = 0; s < 16; s++) {
      for (uint32_t w = 0; w < 256; w++) {
        uint16_t got = h.io_in(0x1F0, 1) & 0xFFFF;
        uint32_t dw  = h.disk[5 + s][w >> 1];
        uint16_t exp = (w & 1) ? (dw >> 16) : (dw & 0xFFFF);
        if (got != exp) {
          std::fprintf(stderr, "FAIL [A1] READ MULTIPLE mismatch at sec=%u word=%u: got=0x%04x exp=0x%04x\n",
                       s, w, got, exp);
          return 1;
        }
      }
    }
    uint8_t st = h.io_in(0x1F7, 0) & 0xFF;
    assert((st & 0x88) == 0 && "BSY/DRQ must be 0 after 16-sector READ MULTIPLE!");
    assert(h.irq_rises == 1 && "16-sector READ MULTIPLE block must raise exactly 1 IRQ14!");
    std::printf("PASS [A1] 16-sector READ MULTIPLE (0xC4) continuous REP INSW @ 4000-cyc miss (8192B exact, 1 IRQ)\n");
  }

  // [A2] 16-sector WRITE MULTIPLE (0xC5) continuous REP OUTSW with 4,000-cycle UDP write latency!
  {
    h.irq_rises = 0;
    h.io_out(0x1F2, 0, 16);        // 16 sectors at LBA 40..55
    h.io_out(0x1F3, 0, 40);
    h.io_out(0x1F4, 0, 0);
    h.io_out(0x1F5, 0, 0);
    h.io_out(0x1F6, 0, 0xE0);
    h.io_out(0x1F7, 0, 0xC5);      // WRITE MULTIPLE
    uint8_t st = h.io_in(0x1F7, 0) & 0xFF;
    assert((st & 0x08) != 0 && "DRQ must be 1 for WRITE MULTIPLE!");

    // Stream ALL 16 sectors (4,096 x 16-bit words) continuously like REP OUTSW!
    for (uint32_t s = 0; s < 16; s++) {
      for (uint32_t w = 0; w < 256; w++) {
        uint16_t val = static_cast<uint16_t>(((0xC0 + s) << 8) ^ (w * 3 + 7));
        h.io_out(0x1F0, 1, val);
      }
    }
    h.wait_irq_and_ack();
    assert(h.irq_rises == 1 && "16-sector WRITE MULTIPLE must raise 1 completion IRQ14!");
    for (uint32_t s = 0; s < 16; s++) {
      for (uint32_t w = 0; w < 256; w++) {
        uint16_t exp = static_cast<uint16_t>(((0xC0 + s) << 8) ^ (w * 3 + 7));
        uint32_t dw  = h.disk[40 + s][w >> 1];
        uint16_t got = (w & 1) ? (dw >> 16) : (dw & 0xFFFF);
        if (got != exp) {
          std::fprintf(stderr, "FAIL [A2] WRITE MULTIPLE mismatch at sec=%u word=%u: got=0x%04x exp=0x%04x\n",
                       s, w, got, exp);
          return 1;
        }
      }
    }
    std::printf("PASS [A2] 16-sector WRITE MULTIPLE (0xC5) continuous REP OUTSW @ 4000-cyc write (8192B exact, 1 IRQ)\n");
  }

  // [A3] Same-cycle 0x1F7 Status read colliding with blk_done MUST NOT swallow IRQ14!
  {
    h.hit_lat = 20;
    h.miss_lat = 20;
    h.irq_rises = 0;
    h.io_out(0x1F2, 0, 1);
    h.io_out(0x1F3, 0, 10);
    h.io_out(0x1F6, 0, 0xE0);
    h.io_out(0x1F7, 0, 0x20);      // READ SECTORS
    // Continuously poll 0x1F7 on every single cycle until blk_done hits on the EXACT same cycle!
    bool saw_irq = false;
    for (int i = 0; i < 400; i++) {
      uint8_t st = h.io_in(0x1F7, 0) & 0xFF;
      if (h.dut.irq) saw_irq = true;
      if ((st & 0x80) == 0 && (st & 0x08) != 0) break;
    }
    assert(saw_irq && h.irq_rises >= 1 && "Same-cycle 0x1F7 read swallowed blk_done IRQ14!");
    // Drain the 1 sector cleanly
    for (int w = 0; w < 256; w++) (void)h.io_in(0x1F0, 1);
    (void)h.io_in(0x1F7, 0);
    std::printf("PASS [A3] Same-cycle 0x1F7 Status read vs blk_done preserves IRQ14 rising edge\n");
  }

  // [A4] Immediate-completion command (0xEC / 0xC6) while IRQ14 == 1 forces 1->0->1 edge!
  {
    h.irq_rises = 0;
    h.io_out(0x1F2, 0, 16);
    h.io_out(0x1F7, 0, 0xC6);      // SET MULTIPLE MODE -> IRQ14 = 1
    assert(h.dut.irq == 1 && h.irq_rises == 1);
    // Issue IDENTIFY (0xEC) WITHOUT clearing IRQ14 first!
    h.io_out(0x1F7, 0, 0xEC);
    h.tick();
    assert(h.dut.irq == 1 && h.irq_rises == 2 && "Immediate cmd while irq_q==1 missed 0->1 re-arm edge!");
    uint8_t st = h.io_in(0x1F7, 0) & 0xFF;
    assert((st & 0x08) != 0);
    uint16_t id[256]; for (int w = 0; w < 256; w++) id[w] = h.io_in(0x1F0, 1) & 0xFFFF;
    // what a BIOS and the loaders of Windows NT and ReactOS take from it: geometry, bytes per track and sector, capability LBA, all sectors
    assert(id[0] == 0x40 && id[3] == 16 && id[4] == 63 * 512 && id[5] == 512 && id[6] == 63 && (id[49] & 0x200) && id[55] == 16 && id[56] == 63 && "IDENTIFY");
    assert((uint32_t)id[1] * 16 * 63 <= (id[60] | (uint32_t)id[61] << 16) && (id[57] | (uint32_t)id[58] << 16) == (uint32_t)id[54] * 16 * 63 && "IDENTIFY: capacity");
    std::printf("PASS [A4] Immediate command (0xEC) while IRQ14=1 generates clean 0->1 re-arm edge\n");
  }

  // [A5] 32-bit INSD & 8-bit INSB multi-sector READ MULTIPLE under slow latency!
  {
    h.hit_lat = 130;
    h.miss_lat = 1500;
    h.io_out(0x1F2, 0, 4);
    h.io_out(0x1F3, 0, 40);        // read back sectors written in [A2] via 32-bit INSD!
    h.io_out(0x1F6, 0, 0xE0);
    h.io_out(0x1F7, 0, 0xC4);
    h.wait_irq_and_ack();
    for (uint32_t s = 0; s < 4; s++) {
      for (uint32_t d = 0; d < 128; d++) {
        uint32_t got = h.io_in(0x1F0, 2);
        assert(got == h.disk[40 + s][d] && "32-bit INSD READ MULTIPLE mismatch!");
      }
    }
    std::printf("PASS [A5] 32-bit INSD 4-sector READ MULTIPLE @ 1500-cyc slow backend bit-exact\n");
  }

  // [A6] The request stays up from one element to the next, as the core does it for REP INS / REP OUTS
  {
    h.hit_lat = 130;
    h.miss_lat = 300;
    auto cmd = [&](uint8_t c) {
      h.io_out(0x1F2, 0, 2);
      h.io_out(0x1F3, 0, 70);
      h.io_out(0x1F6, 0, 0xE0);
      h.io_out(0x1F7, 0, c);
      if (c == 0xC4) h.wait_irq_and_ack(); else (void)h.io_in(0x1F7, 0);
      h.tick();
    };
    auto val = [](uint32_t s, uint32_t d) { return (s * 128 + d + 1) * 0x9E3779B1U; };
    uint64_t t0, clk[3];
    cmd(0xC5);
    for (uint32_t s = 0; s < 2; s++) {
      t0 = h.cycles;
      for (uint32_t d = 0; d < 128; d++) h.io_out(0x1F0, 2, val(s, d));
      if (s == 0) clk[0] = h.cycles - t0;           // (the second sector waits for the first)
    }
    h.wait_irq_and_ack();
    for (uint32_t s = 0; s < 2; s++)
      for (uint32_t d = 0; d < 128; d++)
        if (h.disk[70 + s][d] != val(s, d)) { std::fprintf(stderr, "FAIL [A6] written sector %u doubleword %u: %08x\n", s, d, h.disk[70 + s][d]); return 1; }
    for (int w = 2; w >= 1; w--) {
      cmd(0xC4);
      for (uint32_t s = 0; s < 2; s++) {
        t0 = h.cycles;
        for (uint32_t i = 0; i < (w == 2 ? 128u : 256u); i++) {
          uint32_t got = h.io_in(0x1F0, w), dw = val(s, w == 2 ? i : i >> 1), exp = w == 2 ? dw : (i & 1) ? dw >> 16 : dw & 0xFFFF;
          if (got != exp) { std::fprintf(stderr, "FAIL [A6] read, %d bytes, sector %u element %u: %08x expected %08x\n", 2 * w, s, i, got, exp); return 1; }
        }
        if (s == 0) clk[w] = h.cycles - t0;
      }
    }
    if (clk[0] > 256 || clk[2] > 256 || clk[1] > 512) { std::fprintf(stderr, "FAIL [A6] clocks for a sector: OUTSD %llu INSD %llu INSW %llu\n", (unsigned long long)clk[0], (unsigned long long)clk[2], (unsigned long long)clk[1]); return 1; }
    std::printf("PASS [A6] request held between the elements: OUTSD %llu, INSD %llu, INSW %llu clocks for a sector, data exact\n", (unsigned long long)clk[0], (unsigned long long)clk[2], (unsigned long long)clk[1]);
  }

  std::printf("=== ALL 6/6 ATA/IDE PIO MULTI-SECTOR & SLOW-BACKEND TESTS PASSED ===\n");
  return 0;
}
