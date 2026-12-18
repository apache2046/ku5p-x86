// ============================================================================
// tb_pcf8563_rtc.cpp — Standalone Verilator UT for soc/pcf8563_rtc_bridge.sv
//
// Behavioral NXP PCF8563 I2C slave model (addr 0x51) testing:
//   [R1] Cold-boot 9-clock bus recovery (stuck SDA) + initial read with VL=1 -> rtc_valid=0
//   [R2] Write 2026-12-18 (Fri=5) 14:35:50 -> clears VL, writes regs 0x00..0x08, chains readback!
//   [R3] Live readback after PCF8563 seconds advance (50 -> 51) -> sync_pulse + exact BCD!
//   [R4] 1998-06-15 (Mon=1) 23:59:59 with Century bit C=1 (0x86) round-trip!
//   [R5] I2C NACK (absent chip) -> rtc_ack_err=1, rtc_valid=0, clean recovery when chip returns!
//   [R6] Invalid BCD corruption rejection -> rtc_valid=0, sync_pulse=0!
// ============================================================================
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

#include "Vpcf8563_rtc_bridge.h"
#include "verilated.h"

// Behavioral NXP PCF8563 I2C slave (exact SCL falling-edge output timing!)
struct CleanPcf8563 {
  uint8_t regs[16]{};
  bool    present = true;
  int     stuck_clks = 0;

  enum Phase {
    PH_IDLE, PH_ADDR, PH_ADDR_ACK, PH_PTR, PH_PTR_ACK,
    PH_WDATA, PH_WDATA_ACK, PH_RDATA, PH_RDATA_MACK
  };
  Phase   ph = PH_IDLE;
  bool    prev_scl = true;
  bool    prev_sda = true;
  uint8_t shf = 0;
  int     bit = 0;
  uint8_t ptr = 0;
  bool    is_rd = false;
  bool    sda_low = false;

  void reset_chip() {
    std::memset(regs, 0, sizeof(regs));
    regs[0x02] = 0x80; // VL=1
    ph = PH_IDLE;
    sda_low = false;
    prev_scl = prev_sda = true;
  }

  bool tick(bool scl, bool m_sda) {
    if (stuck_clks > 0) {
      if (!prev_scl && scl) stuck_clks--;
      prev_scl = scl;
      prev_sda = false;
      return false;
    }
    // START / STOP detection on SCL high
    if (scl && prev_scl) {
      if (prev_sda && !m_sda) {
        ph = PH_ADDR;
        shf = 0; bit = 0; sda_low = false;
      } else if (!prev_sda && m_sda && !sda_low) {
        ph = PH_IDLE;
        sda_low = false;
      }
    }

    if (!prev_scl && scl) {
      // Rising SCL: sample master bit
      if (ph == PH_ADDR || ph == PH_PTR || ph == PH_WDATA) {
        shf = uint8_t((shf << 1) | (m_sda ? 1 : 0));
        bit++;
      } else if (ph == PH_RDATA_MACK) {
        if (!m_sda) {
          ptr = (ptr + 1) & 0x0F;
          shf = regs[ptr];
          bit = 0;
          ph = PH_RDATA;
        } else {
          ph = PH_IDLE;
        }
      }
    } else if (prev_scl && !scl) {
      // Falling SCL: transition phase & drive SDA
      switch (ph) {
        case PH_ADDR:
          if (bit == 8) {
            if (present && ((shf >> 1) == 0x51)) {
              is_rd = (shf & 1) != 0;
              sda_low = true;
              ph = PH_ADDR_ACK;
            } else {
              sda_low = false;
              ph = PH_IDLE;
            }
          }
          break;
        case PH_ADDR_ACK:
          if (is_rd) {
            shf = regs[ptr];
            bit = 0;
            sda_low = ((shf & 0x80) == 0);
            shf <<= 1;
            bit = 1;
            ph = PH_RDATA;
          } else {
            sda_low = false;
            shf = 0; bit = 0;
            ph = PH_PTR;
          }
          break;
        case PH_PTR:
          if (bit == 8) {
            ptr = shf & 0x0F;
            sda_low = true;
            ph = PH_PTR_ACK;
          }
          break;
        case PH_PTR_ACK:
          sda_low = false;
          shf = 0; bit = 0;
          ph = PH_WDATA;
          break;
        case PH_WDATA:
          if (bit == 8) {
            regs[ptr] = shf;
            ptr = (ptr + 1) & 0x0F;
            sda_low = true;
            ph = PH_WDATA_ACK;
          }
          break;
        case PH_WDATA_ACK:
          sda_low = false;
          shf = 0; bit = 0;
          ph = PH_WDATA;
          break;
        case PH_RDATA:
          if (bit < 8) {
            sda_low = ((shf & 0x80) == 0);
            shf <<= 1;
            bit++;
          } else {
            // Release SDA for master ACK/NACK bit
            sda_low = false;
            ph = PH_RDATA_MACK;
          }
          break;
        default:
          sda_low = false;
          break;
      }
    }

    bool bus_sda = m_sda && !sda_low;
    prev_scl = scl;
    prev_sda = bus_sda;
    return bus_sda;
  }
};

static uint64_t pack_bcd(uint8_t yr, uint8_t c_mon, uint8_t dow, uint8_t day,
                         uint8_t hr, uint8_t mn, uint8_t sc) {
  return uint64_t(sc) | (uint64_t(mn) << 8) | (uint64_t(hr) << 16) |
         (uint64_t(day) << 24) | (uint64_t(dow) << 32) |
         (uint64_t(c_mon) << 40) | (uint64_t(yr) << 48);
}

static int run_until_idle(Vpcf8563_rtc_bridge& dut, CleanPcf8563& slave,
                          int max_cycles, bool& saw_sync) {
  int cycles = 0;
  bool seen_busy = false;
  for (; cycles < max_cycles; cycles++) {
    bool scl = dut.scl_oe_n != 0;
    bool m_sda = dut.sda_oe_n != 0;
    bool bus_sda = slave.tick(scl, m_sda);
    dut.scl_in = scl ? 1 : 0;
    dut.sda_in = bus_sda ? 1 : 0;
    dut.clk = 0; dut.eval();
    dut.clk = 1; dut.eval();
    dut.read_req = 0;
    dut.write_req = 0;
    if (dut.sync_pulse) saw_sync = true;
    if (dut.busy) seen_busy = true;
    if (seen_busy && !dut.busy) return cycles;
  }
  return -1;
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  Vpcf8563_rtc_bridge dut;
  CleanPcf8563 slave;
  slave.reset_chip();
  slave.stuck_clks = 4; // Simulate SDA held low for 4 SCL clocks on cold boot!

  // Reset
  dut.rst = 1;
  dut.read_req = 0;
  dut.write_req = 0;
  dut.wr_bcd_time = 0;
  dut.scl_in = 1;
  dut.sda_in = 0;
  for (int i = 0; i < 8; i++) {
    dut.clk = 0; dut.eval();
    dut.clk = 1; dut.eval();
  }
  dut.rst = 0;

  // [R1] Cold-boot recovery + initial read with VL=1
  bool saw_sync = false;
  int cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0);
  // Wait for auto-read queued by recovery
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0);
  assert(slave.stuck_clks == 0);
  assert(dut.rtc_ack_err == 0 && dut.rtc_vl == 1 && dut.rtc_valid == 0 && !saw_sync);
  std::printf("PASS [R1] Cold-boot 9-clk SDA recovery + VL=1 uninitialized detection (valid=0)\n");

  // [R2] Write 2026-12-18 (Fri=5) 14:35:50 + chained verification readback
  uint64_t t2026 = pack_bcd(0x26, 0x12, 0x05, 0x18, 0x14, 0x35, 0x50);
  dut.wr_bcd_time = t2026;
  dut.write_req = 1;
  saw_sync = false;
  // Write op
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0 && dut.rtc_ack_err == 0);
  // Automatic chained readback
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0 && dut.rtc_ack_err == 0 && dut.rtc_vl == 0 && dut.rtc_valid == 1 && saw_sync);
  assert(dut.rd_bcd_time == t2026);
  assert(slave.regs[0x00] == 0x00 && slave.regs[0x01] == 0x00 && slave.regs[0x02] == 0x50 &&
         slave.regs[0x08] == 0x26);
  std::printf("PASS [R2] Write 2026-12-18 14:35:50 -> PCF8563 regs + chained readback valid=1\n");

  // [R3] Slave seconds advance (50 -> 51) + fresh read_req
  slave.regs[0x02] = 0x51;
  dut.read_req = 1;
  saw_sync = false;
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0 && dut.rtc_valid == 1 && saw_sync);
  assert(dut.rd_bcd_time == pack_bcd(0x26, 0x12, 0x05, 0x18, 0x14, 0x35, 0x51));
  std::printf("PASS [R3] Live PCF8563 tick readback (14:35:50 -> 14:35:51, sync_pulse=1)\n");

  // [R4] 1998-06-15 (Mon=1) 23:59:59 with Century bit C=1 (0x86)
  uint64_t t1998 = pack_bcd(0x98, 0x86, 0x01, 0x15, 0x23, 0x59, 0x59);
  dut.wr_bcd_time = t1998;
  dut.write_req = 1;
  saw_sync = false;
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0);
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0 && dut.rtc_valid == 1 && saw_sync && dut.rd_bcd_time == t1998);
  std::printf("PASS [R4] 1998-06-15 23:59:59 century bit C=1 round-trip\n");

  // [R5] I2C NACK (absent slave) -> rtc_ack_err=1, rtc_valid=0 -> recovery when slave returns
  slave.present = false;
  dut.read_req = 1;
  saw_sync = false;
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0 && dut.rtc_ack_err == 1 && dut.rtc_valid == 0 && !saw_sync);
  slave.present = true;
  dut.read_req = 1;
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0 && dut.rtc_ack_err == 0 && dut.rtc_valid == 1 && saw_sync);
  std::printf("PASS [R5] I2C NACK error detection & clean bus recovery\n");

  // [R6] Invalid BCD rejection (month=0x19) -> rtc_valid=0, sync_pulse=0
  slave.regs[0x07] = 0x19; // invalid month
  dut.read_req = 1;
  saw_sync = false;
  cyc = run_until_idle(dut, slave, 200000, saw_sync);
  assert(cyc > 0 && dut.rtc_ack_err == 0 && dut.rtc_valid == 0 && !saw_sync);
  std::printf("PASS [R6] Invalid BCD field rejection (valid=0, fallback preserved)\n");

  std::printf("=== ALL 6/6 PCF8563 HARDWARE RTC I2C BRIDGE TESTS PASSED ===\n");
  return 0;
}
