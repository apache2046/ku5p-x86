// ============================================================================
// tb_ddr4_bridge.cpp — Standalone Async-CDC Unit Test for ku5p_ddr4_bridge.sv
// Tests 122.92 MHz soc_clk <-> 250.00 MHz ui_clk asynchronous boundary:
//   [D1] Basic 256-bit cache-line Write + Readback + app_addr BL8 mapping
//   [D2] Asymmetric MIG backpressure: cmd-before-wdf, wdf-before-cmd, stalled
//   [D3] Variable MIG read latency + spurious/delayed app_rd_data_valid check
//   [D4] Back-to-back zero-idle re-issue hazard (!ram_ack gating)
//   [D5] Soft soc_rst mid-transaction recovery & post-reset resync
//   [D6] 1,000-op randomized 256-bit PRBS read/write stress under jittered CDC
// ============================================================================
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <unordered_map>
#include <vector>

#include "Vku5p_ddr4_bridge.h"
#include "verilated.h"

struct Line256 {
  uint32_t w[8];
  bool operator==(const Line256& o) const { return std::memcmp(w, o.w, 32) == 0; }
};

static uint64_t rng_s = 0x123456789ABCDEF0ULL;
static uint32_t xrand32() {
  rng_s ^= rng_s << 13;
  rng_s ^= rng_s >> 7;
  rng_s ^= rng_s << 17;
  return static_cast<uint32_t>(rng_s);
}

static Line256 rand_line() {
  Line256 l{};
  for (int i = 0; i < 8; i++) l.w[i] = xrand32();
  return l;
}

class BridgeHarness {
 public:
  Vku5p_ddr4_bridge dut;
  // Picosecond event-driven dual-clock scheduler (122.917 MHz vs 250.000 MHz)
  uint64_t t_ps = 0;
  uint64_t next_soc = 4068; // half-period ~4068 ps (122.91 MHz)
  uint64_t next_ui  = 2000; // half-period 2000 ps (250.00 MHz)
  uint64_t soc_cycles = 0;
  uint64_t ui_cycles  = 0;

  // MIG behavioral model
  std::unordered_map<uint32_t, Line256> dram;
  bool     cmd_pending = false;
  bool     wdf_pending = false;
  uint32_t wr_addr_q   = 0;
  Line256  wr_data_q{};
  struct RdItem { uint32_t addr; int delay; };
  std::deque<RdItem> rd_q;

  // Configurable MIG stall knobs
  int  rdy_mode  = 0; // 0=always, 1=cmd_first, 2=wdf_first, 3=random
  int  rd_lat    = 6;
  int  ui_stall_ctr = 0;
  int  app_en_cnt = 0;
  int  app_wdf_cnt = 0;

  BridgeHarness() {
    dut.soc_clk = 0;
    dut.soc_rst = 1;
    dut.ram_req = 0;
    dut.ram_wr  = 0;
    dut.ram_line_addr = 0;
    for (int i = 0; i < 8; i++) dut.ram_wdata[i] = 0;
    dut.ui_clk = 0;
    dut.ui_rst = 1;
    dut.init_calib_complete = 0;
    dut.app_rdy = 1;
    dut.app_wdf_rdy = 1;
    dut.app_rd_data_valid = 0;
    for (int i = 0; i < 8; i++) dut.app_rd_data[i] = 0;
    dut.eval();
  }

  void ui_posedge_sample_before_clk() {
    ui_cycles++;
    // Sample DUT outputs at posedge BEFORE DUT flops update!
    bool en  = dut.app_en && dut.app_rdy;
    bool wdf = dut.app_wdf_wren && dut.app_wdf_rdy;
    if (en) {
      app_en_cnt++;
      assert((dut.app_addr & 7U) == 0 && "app_addr must be 8-aligned (BL8)!");
      uint32_t line = (dut.app_addr >> 3) & 0x3FFFFFU;
      if (dut.app_cmd == 0) {
        assert(!cmd_pending && "Double MIG write command without completion!");
        // Strict Xilinx PG150 enforcement: write data must already be pushed in UI_WR_WDF!
        assert(wdf_pending && "PG150 violation: app_en (WR) fired before app_wdf_wren accepted!");
        cmd_pending = true;
        wr_addr_q   = line;
      } else if (dut.app_cmd == 1) {
        int lat = (rdy_mode == 3) ? (2 + (xrand32() % 18)) : rd_lat;
        rd_q.push_back({line, lat});
      } else {
        assert(false && "Invalid app_cmd!");
      }
    }
    if (wdf) {
      app_wdf_cnt++;
      assert(dut.app_wdf_end == 1 && "app_wdf_end must match app_wdf_wren!");
      assert(dut.app_wdf_mask == 0 && "app_wdf_mask must be 0!");
      assert(!wdf_pending && "Double MIG WDF write without completion!");
      wdf_pending = true;
      for (int i = 0; i < 8; i++) wr_data_q.w[i] = dut.app_wdf_data[i];
    }
    if (cmd_pending && wdf_pending) {
      dram[wr_addr_q] = wr_data_q;
      cmd_pending = false;
      wdf_pending = false;
    }
  }

  void ui_posedge_drive_after_clk() {
    // Update MIG outputs (registered in MIG on posedge ui_clk) for next cycle
    dut.app_rd_data_valid = 0;
    if (!rd_q.empty()) {
      if (rd_q.front().delay > 0) {
        rd_q.front().delay--;
      } else {
        uint32_t a = rd_q.front().addr;
        rd_q.pop_front();
        Line256 d{};
        auto it = dram.find(a);
        if (it != dram.end()) d = it->second;
        dut.app_rd_data_valid = 1;
        for (int i = 0; i < 8; i++) dut.app_rd_data[i] = d.w[i];
      }
    }

    ui_stall_ctr++;
    if (rdy_mode == 0) {
      dut.app_rdy = 1;
      dut.app_wdf_rdy = 1;
    } else if (rdy_mode == 1) {
      dut.app_rdy = 1;
      dut.app_wdf_rdy = ((ui_stall_ctr % 7) == 0) ? 1 : 0;
    } else if (rdy_mode == 2) {
      dut.app_rdy = ((ui_stall_ctr % 7) == 0) ? 1 : 0;
      dut.app_wdf_rdy = 1;
    } else {
      dut.app_rdy     = ((xrand32() % 3) != 0) ? 1 : 0;
      dut.app_wdf_rdy = ((xrand32() % 3) != 0) ? 1 : 0;
    }
  }

  // Advance simulation by exactly 1 soc_clk rising edge (ticking ui_clk accurately)
  void step_soc() {
    while (true) {
      if (next_ui <= next_soc) {
        t_ps = next_ui;
        next_ui += 2000;
        bool rising = (dut.ui_clk == 0);
        if (rising) ui_posedge_sample_before_clk();
        dut.ui_clk ^= 1;
        dut.eval();
        if (rising) {
          ui_posedge_drive_after_clk();
          dut.eval();
        }
      } else {
        t_ps = next_soc;
        next_soc += 4068;
        dut.soc_clk ^= 1;
        dut.eval();
        if (dut.soc_clk) {
          soc_cycles++;
          return;
        }
      }
    }
  }

  void reset_all() {
    dut.soc_rst = 1;
    dut.ui_rst = 1;
    dut.init_calib_complete = 0;
    dut.ram_req = 0;
    cmd_pending = wdf_pending = false;
    rd_q.clear();
    for (int i = 0; i < 16; i++) step_soc();
    dut.ui_rst = 0;
    for (int i = 0; i < 8; i++) step_soc();
    dut.init_calib_complete = 1;
    for (int i = 0; i < 8; i++) step_soc();
    dut.soc_rst = 0;
    for (int i = 0; i < 4; i++) step_soc();
  }

  void do_write(uint32_t line_addr, const Line256& val, bool hold_req = true) {
    if (!hold_req && dut.ram_ack) step_soc(); // 1-cycle pulse requires idle (!ram_ack)
    dut.ram_req = 1;
    dut.ram_wr  = 1;
    dut.ram_line_addr = line_addr;
    for (int i = 0; i < 8; i++) dut.ram_wdata[i] = val.w[i];
    int guard = 0;
    while (true) {
      step_soc();
      if (!hold_req) dut.ram_req = 0;
      if (dut.ram_ack) break;
      assert(++guard < 500 && "Timeout waiting for write ram_ack!");
    }
    dut.ram_req = 0;
  }

  Line256 do_read(uint32_t line_addr, bool hold_req = true) {
    if (!hold_req && dut.ram_ack) step_soc(); // 1-cycle pulse requires idle (!ram_ack)
    dut.ram_req = 1;
    dut.ram_wr  = 0;
    dut.ram_line_addr = line_addr;
    int guard = 0;
    while (true) {
      step_soc();
      if (!hold_req) dut.ram_req = 0;
      if (dut.ram_ack) break;
      assert(++guard < 500 && "Timeout waiting for read ram_ack!");
    }
    Line256 got{};
    for (int i = 0; i < 8; i++) got.w[i] = dut.ram_rdata[i];
    dut.ram_req = 0;
    return got;
  }
};

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  BridgeHarness h;
  h.reset_all();

  // [D1] Basic 256-bit WR + RD + address check
  {
    Line256 w0 = rand_line(), w1 = rand_line();
    h.do_write(0x000001, w0);
    h.do_write(0x3FFFFF, w1); // top of 128 MiB window
    Line256 r0 = h.do_read(0x000001);
    Line256 r1 = h.do_read(0x3FFFFF);
    assert(r0 == w0 && r1 == w1);
    std::printf("PASS [D1] Basic 256-bit WR/RD + 128 MiB top-boundary BL8 mapping\n");
  }

  // [D2] Asymmetric MIG backpressure: cmd-first & wdf-first
  {
    h.rdy_mode = 1; // cmd accepted before wdf
    Line256 a = rand_line();
    h.do_write(0x100, a);
    assert(h.do_read(0x100) == a);

    h.rdy_mode = 2; // wdf accepted before cmd
    Line256 b = rand_line();
    h.do_write(0x101, b);
    assert(h.do_read(0x101) == b);
    h.rdy_mode = 0;
    std::printf("PASS [D2] Asymmetric MIG backpressure (cmd-before-wdf & wdf-before-cmd)\n");
  }

  // [D3] Variable MIG read latency (0..20 cycles)
  {
    Line256 ref = rand_line();
    h.do_write(0x200, ref);
    for (int lat : {0, 1, 5, 19}) {
      h.rd_lat = lat;
      assert(h.do_read(0x200) == ref);
    }
    h.rd_lat = 6;
    std::printf("PASS [D3] Variable MIG read latency (0/1/5/19 ui_clk cycles)\n");
  }

  // [D4] Back-to-back sustained ram_req=1 (verifies !ram_ack prevents double-fire!)
  {
    Line256 ref = rand_line();
    h.do_write(0x300, ref);
    for (int i = 0; i < 12; i++) h.step_soc(); // let posted write drain into MIG before sampling en_before
    assert(!h.dut.ram_ack);
    int en_before = h.app_en_cnt;
    // Hold ram_req=1 across the ram_ack cycle, then deassert on the cycle AFTER ram_ack
    h.dut.ram_req = 1;
    h.dut.ram_wr  = 0;
    h.dut.ram_line_addr = 0x300;
    int guard = 0;
    while (!h.dut.ram_ack) {
      h.step_soc();
      assert(++guard < 200);
    }
    // Keep ram_req=1 for the posedge where ram_ack==1 (modeling registered L2 deassert),
    // then clear ram_req right after that posedge!
    h.step_soc();
    h.dut.ram_req = 0;
    for (int i = 0; i < 20; i++) {
      h.step_soc();
      assert(!h.dut.ram_ack && "Spurious second ram_ack from missing !ram_ack gate!");
    }
    assert(h.app_en_cnt == en_before + 1 && "Spurious second MIG app_en fired!");
    std::printf("PASS [D4] Back-to-back ram_req=1 gating (!ram_ack prevents double-fire)\n");
  }

  // [D5] Mid-transaction soc_rst soft-reset recovery (WITHOUT clearing MIG state!)
  {
    // (a) Soft reset mid-WRITE while app_rdy=0 (WDF accepted, CMD still stalled!)
    h.rdy_mode = 2; // wdf_rdy=1, app_rdy=1 only every 7th cycle
    h.dut.ram_req = 1;
    h.dut.ram_wr  = 1;
    h.dut.ram_line_addr = 0x400;
    Line256 pre = rand_line();
    for (int i = 0; i < 8; i++) h.dut.ram_wdata[i] = pre.w[i];
    for (int i = 0; i < 5; i++) h.step_soc(); // in-flight in UI_WR_CMD!
    h.dut.soc_rst = 1;
    h.dut.ram_req = 0;
    for (int i = 0; i < 20; i++) h.step_soc(); // MIG MUST finish the in-flight write cleanly!
    assert(!h.cmd_pending && !h.wdf_pending && "soc_rst left MIG write cmd/wdf pointers desynced!");
    h.rdy_mode = 0;
    h.dut.soc_rst = 0;
    for (int i = 0; i < 6; i++) h.step_soc();

    // (b) Soft reset mid-READ with long MIG latency (orphaned app_rd_data_valid must drain!)
    Line256 stale = rand_line(), fresh = rand_line();
    h.do_write(0x402, stale);
    h.do_write(0x403, fresh);
    h.rd_lat = 25;
    h.dut.ram_req = 1;
    h.dut.ram_wr  = 0;
    h.dut.ram_line_addr = 0x402;
    for (int i = 0; i < 5; i++) h.step_soc(); // RD_CMD accepted, waiting in UI_RD_WAIT!
    h.dut.soc_rst = 1;
    h.dut.ram_req = 0;
    for (int i = 0; i < 25; i++) h.step_soc(); // Let orphaned app_rd_data_valid drain cleanly!
    assert(h.rd_q.empty() && "Orphaned MIG read still queued after soc_rst drain!");
    h.rd_lat = 6;
    h.dut.soc_rst = 0;
    for (int i = 0; i < 6; i++) h.step_soc();

    // First post-reset write & read must get exact fresh data (zero pointer drift / stale read!)
    Line256 post = rand_line();
    h.do_write(0x401, post);
    assert(h.do_read(0x403) == fresh && "Orphaned pre-reset read corrupted post-reset read!");
    assert(h.do_read(0x401) == post);
    std::printf("PASS [D5] Mid-transaction soc_rst preserves MIG WDF/CMD balance & drains orphaned reads\n");
  }

  // [D6] 1,000-op randomized 256-bit PRBS stress under random MIG stalls & jitter
  {
    h.rdy_mode = 3;
    std::unordered_map<uint32_t, Line256> shadow;
    std::vector<uint32_t> addrs;
    for (int i = 0; i < 64; i++) addrs.push_back(0x1000 + i * 17);
    // Seed all 64 addresses first
    for (uint32_t a : addrs) {
      Line256 l = rand_line();
      shadow[a] = l;
      h.do_write(a, l, (xrand32() & 1) != 0);
    }
    int rd_cnt = 0, wr_cnt = 0;
    for (int op = 0; op < 1000; op++) {
      uint32_t a = addrs[xrand32() % addrs.size()];
      if ((xrand32() & 1) == 0) {
        Line256 l = rand_line();
        shadow[a] = l;
        h.do_write(a, l, (xrand32() & 1) != 0);
        wr_cnt++;
      } else {
        Line256 got = h.do_read(a, (xrand32() & 1) != 0);
        assert(got == shadow[a] && "Data mismatch during randomized async CDC stress!");
        rd_cnt++;
      }
    }
    std::printf("PASS [D6] 1,000-op async CDC PRBS stress (WR=%d RD=%d, soc_cyc=%llu ui_cyc=%llu)\n",
                wr_cnt, rd_cnt, (unsigned long long)h.soc_cycles, (unsigned long long)h.ui_cycles);
  }

  // [D7] Strict Xilinx PG150 prolonged app_wdf_rdy=0 stall while app_rdy=1
  {
    h.rdy_mode = 1; // app_rdy=1, app_wdf_rdy=0 for 6 cycles at a time
    for (int k = 0; k < 8; k++) {
      Line256 w = rand_line();
      h.do_write(0x500 + k, w);
      assert(h.do_read(0x500 + k) == w);
    }
    h.rdy_mode = 0;
    std::printf("PASS [D7] PG150 sequential UI_WR_WDF->UI_WR_CMD under prolonged app_wdf_rdy=0 stalls\n");
  }

  // [D8] Posted-Write 4-entry FIFO burst latency (1 soc_clk/write!) + immediate RAW hazard coherence
  {
    h.rdy_mode = 0;
    for (int i = 0; i < 12; i++) h.step_soc();
    Line256 b0 = rand_line(), b1 = rand_line(), b2 = rand_line(), b3 = rand_line();
    uint64_t t0 = h.soc_cycles;
    h.do_write(0x600, b0, false);
    h.do_write(0x601, b1, false);
    h.do_write(0x602, b2, false);
    h.do_write(0x603, b3, false);
    uint64_t wr4_cyc = h.soc_cycles - t0;
    assert(wr4_cyc <= 12 && "Posted-write 4-burst should complete in <= 12 soc_clk!");
    // Immediate back-to-back RAW reads while writes are draining in ui_clk!
    assert(h.do_read(0x603) == b3);
    assert(h.do_read(0x600) == b0);
    assert(h.do_read(0x602) == b2);
    assert(h.do_read(0x601) == b1);
    std::printf("PASS [D8] Posted-Write 4-burst (%llu soc_cyc) + immediate RAW coherence\n",
                (unsigned long long)wr4_cyc);
  }

  std::printf("=== ALL 8/8 KU5P DDR4 ASYNC-CDC BRIDGE TESTS PASSED ===\n");
  return 0;
}
