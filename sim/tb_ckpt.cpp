// ============================================================================
// tb_ckpt.cpp — run x86_k62_top from a full-system checkpoint of a REAL workload
//
// A checkpoint = 128 MiB guest physical RAM image + CPU architectural state taken
// from QEMU while Win98 runs a real game (StarCraft MASS200, WarCraft II, ...), or
// from the FPGA board or QEMU with SNAP.EXE (tools/lab/guest/snap.c, sim/snap_ckpt.py).
// The RTL then executes the same guest code with real page tables, real kernel,
// real timer interrupts and a small PC device model, so every RTL variant can be
// compared on identical real-world instruction streams.
//
//   tb_ckpt --ram sc.ram --regs sc.regs [--insns N] [--warm N] [--ddr-lat 25]
//           [--irq0-us 1000] [--no-irq] [--mhz 160] [--br-trace f] [--quiet]
//           [--vram sc.vram] [--dump-ram f]   (writes the memory when SNAP's code says "SNAP ready", and ends)
// Without --vram the display memory comes from the file of that name beside the regs file, if there is one (tools/lab/board/snap.py writes it).
//
// regs file: "key hex [hex...]" lines written by sim/qemu_ckpt.py or sim/snap_ckpt.py. Besides the registers: lfb <address> <MB> (place of
// the frame buffer; without it FC000000 and 1 MB, QEMU's Cirrus), vga <PCI device and vendor>, cmos <128 bytes>
// ============================================================================
#include <verilated.h>
#include "Vx86_k62_top.h"
#include "Vx86_k62_top___024root.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <string>
#include <vector>
#include <algorithm>

static Vx86_k62_top* dut;
static uint64_t cyc = 0;

// ---- top-down probe back-end (RTL side: sim/perf_probe_*.svh, build with -DPERF_PROBE) ----
static int64_t pp[256]; static int pp_on = 0, pp_fe = 0;
extern "C" int  perf_on() { return pp_on; }
extern "C" void perf_add(int id, int n) { pp[id & 255] += n; }
extern "C" void perf_set_fe(int r) { pp_fe = r; }
extern "C" int  perf_fe_reason() { return pp_fe; }
extern "C" void perf_flush_kind(int) {}
#include <unordered_map>
struct UcEv { uint32_t miss = 0, miss_nofill = 0, fill = 0, nocache = 0, drop = 0; };
static std::unordered_map<uint32_t, UcEv> uc_ev;
extern "C" void perf_uc_ev(int pc, int kind) {
  UcEv& e = uc_ev[(uint32_t)pc];
  if (kind == 0) { if (pp_on) { e.miss++; if (!e.fill) e.miss_nofill++; } } else if (kind == 1) e.fill++; else if (kind == 2) e.nocache++; else e.drop++;
}
static void uc_ev_report(double ki) {
  double m = 0, nf = 0, nc = 0, dr = 0, once = 0, re = 0; std::vector<std::pair<uint32_t, uint32_t>> v;
  for (auto& k : uc_ev) { const UcEv& e = k.second; if (!e.miss) continue; m += e.miss;
    if (e.fill == 0) { nf += e.miss; if (e.nocache) nc += e.miss; else if (e.drop) dr += e.miss; if (e.miss == 1) once++; } else re += e.miss;
    v.push_back({e.miss, k.first}); }
  if (m == 0) return;
  std::sort(v.rbegin(), v.rend());
  std::printf("  UCMISS/kI=%.2f: never-filled=%.2f (non-cacheable=%.2f dropped=%.2f single=%.2f) filled-but-missed=%.2f | distinct=%zu\n    top:", m / ki, nf / ki, nc / ki, dr / ki, once / ki, re / ki, v.size());
  for (size_t i = 0; i < v.size() && i < 24; i++) { const UcEv& e = uc_ev[v[i].second]; std::printf(" %08x:m%u/f%u/nc%u/d%u", v[i].second, e.miss, e.fill, e.nocache, e.drop); }
  std::printf("\n");
}
static uint64_t wipe_n[3]; static std::map<std::pair<int, uint32_t>, int> wipe_a;
extern "C" void perf_wipe(int kind, int addr) { if (pp_on) { wipe_n[kind]++; wipe_a[{kind, (uint32_t)addr}]++; } }
static void wipe_report(double ki) {
  std::printf("  UCWIPE/kI: l1i-snoop=%.4f evicted-page=%.4f sys=%.4f |", wipe_n[0] / ki, wipe_n[1] / ki, wipe_n[2] / ki);
  std::vector<std::pair<int, std::pair<int, uint32_t>>> v; for (auto& k : wipe_a) v.push_back({k.second, k.first}); std::sort(v.rbegin(), v.rend());
  for (size_t i = 0; i < v.size() && i < 14; i++) std::printf(" k%d:%08x x%d", v[i].second.first, v[i].second.second, v[i].first); std::printf("\n");
}
static FILE* brf = nullptr;
extern "C" void perf_branch(int pc, int flags, int info) { if (brf && pp_on) { uint32_t r[2] = {(uint32_t)pc, (uint32_t)flags | ((uint32_t)info << 6)}; std::fwrite(r, 4, 2, brf); } }
struct SysStat { uint64_t n = 0, cyc = 0, inval = 0; std::map<uint32_t, uint64_t> pcs; };
static std::map<int, SysStat> g_sys;
extern "C" void perf_sys(int op, int ev, int c, int inval, int pc) { auto& s = g_sys[op == 63 || op >= 56 ? 1000 + op * 100 + ev : op]; ++s.n; s.cyc += c; s.inval += inval != 0; ++s.pcs[(uint32_t)pc]; }
static void perf_report() {
  if (!pp[0]) return;
  double slots = 3.0 * pp[0]; auto P = [&](int i) { return 100.0 * pp[i] / slots; }; auto C = [&](int i) { return 100.0 * pp[i] / pp[0]; };
  double bad = 0; for (int i = 11; i <= 17; ++i) bad += P(i);
  double wp = 100.0 * (pp[1] - pp[2]) / slots;
  std::printf("  TOPDOWN slots%%: retire=%.1f wrongpath=%.1f flush_refill=%.1f [cond=%.1f ret=%.1f ind=%.1f rep=%.1f mmu=%.1f viol=%.1f sys=%.1f] sysfreeze=%.1f [walk=%.1f drain_walk=%.1f drain_sys=%.1f sysunit=%.1f smc=%.1f halt=%.1f]\n",
    P(2), wp, bad, P(11), P(12), P(13), P(14), P(15), P(16), P(17), P(21) + P(22) + P(23) + P(24) + P(25) + P(20), P(22), P(23), P(24), P(21), P(25), P(20));
  std::printf("    frontend=%.1f [itlb=%.1f l1i=%.1f dec_redir=%.1f uc_ovr=%.1f dec_bw=%.1f uc_fill=%.1f uc_miss=%.1f uc_short=%.1f redir=%.1f]\n",
    P(30) + P(31) + P(32) + P(33) + P(34) + P(35) + P(36) + P(37) + P(38), P(31), P(32), P(33), P(34), P(35), P(36), P(37), P(38), P(30));
  double be = 0; for (int i = 50; i <= 64; ++i) be += P(i);
  std::printf("    backend=%.1f [rob=%.1f prf=%.1f flg=%.1f cf=%.1f fp=%.1f ckpt=%.1f lq=%.1f sq=%.1f iq0=%.1f iq1=%.1f iq2=%.1f iqld=%.1f iqst=%.1f iqfp=%.1f other=%.1f]\n",
    be, P(50), P(51), P(52), P(53), P(54), P(55), P(56), P(57), P(58), P(59), P(60), P(61), P(62), P(63), P(64));
  std::printf("    head-stall cyc%%: empty=%.1f exc=%.1f sys=%.1f done_blk=%.1f LOAD=%.1f store=%.1f br=%.1f fp=%.1f alu=%.1f | ROB occ/8: %.0f %.0f %.0f %.0f %.0f %.0f %.0f %.0f %.0f\n",
    C(70), C(71), C(72), C(73), C(74), C(75), C(76), C(77), C(78), C(80), C(81), C(82), C(83), C(84), C(85), C(86), C(87), C(88));
  std::printf("    issue/cyc: alu0=%.2f alu1=%.2f alu2=%.2f ld=%.2f st=%.2f | extra-ready/cyc: %.2f %.2f %.2f ld=%.2f st=%.2f | alu-imbalance=%.1f%% ld-blocked-by-dtlb=%.1f%%\n",
    C(96) / 100, C(97) / 100, C(98) / 100, C(99) / 100, C(100) / 100, C(90) / 100, C(91) / 100, C(92) / 100, C(93) / 100, C(94) / 100, C(101), C(95));
  double ki = pp[250] / 1000.0;
  std::printf("    dtlb/kI: ld_acc=%.0f ld_miss=%.2f (->ROBwalk %.2f, cross %.2f, stlbmiss %.2f) st_acc=%.0f st_miss=%.2f (->ROBwalk %.2f, cross %.2f, stlbmiss %.2f) spec_busy=%.1f%%cyc retry_flush=%.2f\n",
    pp[106] / ki, pp[102] / ki, pp[103] / ki, pp[110] / ki, pp[108] / ki, pp[107] / ki, pp[104] / ki, pp[105] / ki, pp[111] / ki, pp[109] / ki, C(112), pp[113] / ki);
  if (!g_sys.empty()) {
    std::vector<std::pair<uint64_t, int>> v; for (auto& k : g_sys) v.push_back({k.second.cyc, k.first}); std::sort(v.rbegin(), v.rend());
    std::printf("    sys ops (subop: n/kI, avg cyc, %%cyc, UC-inval/kI, top pc):\n");
    for (size_t i = 0; i < v.size() && i < 14; ++i) { auto& s = g_sys[v[i].second]; uint32_t bp = 0; uint64_t bn = 0; for (auto& q : s.pcs) if (q.second > bn) { bn = q.second; bp = q.first; }
      std::printf("      op%-6d n/kI=%.3f avg=%.0f cyc=%.1f%% inval/kI=%.3f top=%08x(%.0f%%)\n", v[i].second, s.n / ki, (double)s.cyc / s.n, 100.0 * s.cyc / pp[0], s.inval / ki, bp, 100.0 * bn / s.n); }
  }
  std::printf("    fe: UCcyc=%.1f%% uops/UCline=%.2f UCuops=%.1f%% DECcyc=%.1f%% ucmiss/kI=%.2f d2redir/kI=%.2f ucovr/kI=%.2f ucinval/kI=%.3f ucfill/kI=%.2f\n",
    C(130), (double)pp[131] / (pp[130] ? pp[130] : 1), 100.0 * pp[131] / (pp[131] + pp[132] + 1), C(138), pp[133] / ki, pp[134] / ki, pp[135] / ki, pp[136] / ki, pp[137] / ki);
  uc_ev_report(ki); wipe_report(ki);
}

// ---------------------------------------------------------------------------
// Mini PC device model (enough for Win98 VMM/VTD/VPICD + a VGA/LFB framebuffer)
// ---------------------------------------------------------------------------
struct Pic {
  uint8_t irr = 0, isr = 0, imr = 0xFF, base = 8;
  bool rsel = false; int icw = 0; bool autoeoi = false;
  int pend() const {                       // highest priority unmasked request above in-service
    uint8_t r = irr & ~imr;
    for (int i = 0; i < 8; ++i) {
      if (isr & (1 << i)) return -1;
      if (r & (1 << i)) return i;
    }
    return -1;
  }
  void wr(int a, uint8_t v) {
    if (a == 0) {
      if (v & 0x10) { icw = 1; imr = 0; isr = 0; irr = 0; rsel = false; }
      else if (v & 0x08) { if ((v & 3) == 2) rsel = false; else if ((v & 3) == 3) rsel = true; }
      else {
        int op = v >> 5;
        if (op == 1 || op == 5) { for (int i = 0; i < 8; ++i) if (isr & (1 << i)) { isr &= ~(1 << i); break; } }
        else if (op == 3 || op == 7) isr &= ~(1 << (v & 7));
      }
    } else {
      if (icw == 1) { base = v & 0xF8; icw = 2; }
      else if (icw == 2) { icw = 3; }
      else if (icw == 3) { autoeoi = (v & 2) != 0; icw = 0; }
      else imr = v;
    }
  }
  uint8_t rd(int a) const { return a ? imr : (rsel ? isr : irr); }
};
static Pic pic0, pic1;

static double   g_mhz = 160.0;
static uint32_t pit_reload = 1193;         // ch0 period in 1.193182 MHz ticks
static uint64_t pit_next_cyc = 0;
static uint16_t pit_latch = 0; static bool pit_latched = false; static int pit_rl = 0;
static uint8_t  pit_lo = 0; static int pit_wl = 0;
static bool     irq_enable = true;
static uint64_t irq_cyc = 0;
static FILE*    stb = nullptr, *cyb = nullptr;
static uint32_t ulin_lo = 0, ulin_hi = 0;
static bool     det = false;           // --det: no IRQs, device time = retired instructions -> identical PC/store streams for every RTL variant
static uint64_t st_cnt = 0, io_rds_det = 0;   // both are architectural (independent of uop fusion / fetch mode)
static uint64_t st_bytes = 0;      // bytes written by committed stores (does not depend on how writes are grouped)
static uint64_t dev_time() { return det ? st_bytes * 4 + io_rds_det * 64 : cyc; }
static uint8_t  cmos[128]; static uint8_t cmos_idx = 0;
static uint8_t  port61 = 0;
static uint8_t  crtc_i = 0, seq_i = 0, gr_i = 0, crtc[256], seqr[256], grr[256];
static uint32_t pci_addr = 0;
static uint64_t io_rds = 0, io_wrs = 0, mmio_rds = 0, mmio_wrs = 0, irqs_taken = 0;
static std::map<uint32_t, uint64_t> io_hist;
static bool     verbose_io = false;
static bool     s3 = false;                // the display card is an S3 Trio64V+ (the board): its drawing engine is always idle here
static std::string e9_line; static int e9_ready = 0;     // Bochs' console port: SNAP's code writes there

static double pit_ticks_per_cyc() { return 1.193182 / g_mhz; }
static uint16_t pit_count() {
  if (det) return (uint16_t)(pit_reload - 1 - ((uint64_t)(dev_time() * pit_ticks_per_cyc()) % pit_reload));
  double left = (double)(int64_t)(pit_next_cyc - cyc) * pit_ticks_per_cyc();
  if (left < 0) left = 0;
  uint32_t c = (uint32_t)left;
  return (uint16_t)std::min<uint32_t>(c, pit_reload);
}
static void raise_irq(int n) { if (n < 8) pic0.irr |= 1 << n; else { pic1.irr |= 1 << (n - 8); } }
static int intr_vec() {
  if (pic1.pend() >= 0) pic0.irr |= 4; else pic0.irr &= ~4;
  int p = pic0.pend();
  if (p < 0) return -1;
  if (p == 2) { int s = pic1.pend(); return s < 0 ? -1 : pic1.base + s; }
  return pic0.base + p;
}
static void do_inta() {
  int p = pic0.pend(); if (p < 0) return;
  ++irqs_taken;
  if (p == 2) { int s = pic1.pend(); if (s >= 0) { pic1.irr &= ~(1 << s); if (!pic1.autoeoi) pic1.isr |= 1 << s; } }
  pic0.irr &= ~(1 << p); if (!pic0.autoeoi) pic0.isr |= 1 << p;
}

static uint8_t io_rb(uint16_t p) {
  switch (p) {
    case 0x20: case 0x21: return pic0.rd(p & 1);
    case 0xA0: case 0xA1: return pic1.rd(p & 1);
    case 0x40: {
      uint16_t v = pit_latched ? pit_latch : pit_count();
      uint8_t r = (pit_rl & 1) ? (v >> 8) : (v & 0xFF);
      if (pit_rl & 1) pit_latched = false;
      pit_rl ^= 1; return r;
    }
    case 0x42: return (uint8_t)(dev_time() >> 7);
    case 0x61: port61 ^= 0x10; return (port61 & 0x1F) | (((dev_time() >> 14) & 1) << 5);
    case 0x71: return cmos[cmos_idx & 0x7F];
    case 0x64: return 0x1C;                // no keyboard data
    case 0x60: return 0x00;
    case 0x3C1: return 0; case 0x3C5: return seqr[seq_i]; case 0x3CF: return grr[gr_i];
    case 0x3C4: return seq_i; case 0x3CE: return gr_i; case 0x3D4: return crtc_i; case 0x3D5: return crtc[crtc_i];
    case 0x3CC: return 0x67; case 0x3C7: return 0; case 0x3C9: return 0;
    case 0x3DA: { uint64_t f = dev_time() % (uint64_t)(g_mhz * 1e6 / 60.0); return f < (uint64_t)(g_mhz * 1000) ? 0x09 : ((dev_time() >> 11) & 1); }
    case 0x1F7: case 0x3F6: return 0x50; case 0x177: case 0x376: return 0x00;
    case 0x22A: return 0xAA; case 0x22E: return 0x00; case 0x22C: return 0x00; case 0x388: return 0x06;
    case 0x3FD: return 0x60; case 0x3FA: return 0x01;
    case 0x42E8: case 0x42E9: case 0x9AE8: if (s3) return 0x00; return 0xFF;         // S3: no vertical interrupt; engine: queue empty, not busy
    case 0x9AE9: if (s3) return 0x04; return 0xFF;
    default: return 0xFF;
  }
}
static void io_wb(uint16_t p, uint8_t v) {
  switch (p) {
    case 0x20: case 0x21: pic0.wr(p & 1, v); break;
    case 0xA0: case 0xA1: pic1.wr(p & 1, v); break;
    case 0x43: if ((v >> 6) == 0) { if (((v >> 4) & 3) == 0) { pit_latch = pit_count(); pit_latched = true; pit_rl = 0; } else { pit_wl = 0; pit_rl = 0; } } break;
    case 0x40: if (!(pit_wl & 1)) pit_lo = v; else { pit_reload = (v << 8) | pit_lo; if (!pit_reload) pit_reload = 65536; pit_next_cyc = cyc + (uint64_t)(pit_reload / pit_ticks_per_cyc()); } pit_wl ^= 1; break;
    case 0x61: port61 = v & 0x0F; break;
    case 0x70: cmos_idx = v & 0x7F; break;
    case 0x71: cmos[cmos_idx & 0x7F] = v; break;
    case 0x3C4: seq_i = v; break; case 0x3C5: seqr[seq_i] = v; break;
    case 0x3CE: gr_i = v; break; case 0x3CF: grr[gr_i] = v; break;
    case 0x3D4: crtc_i = v; break; case 0x3D5: crtc[crtc_i] = v; break;
    case 0xE9: if (v != '\n') { e9_line += (char)v; break; }
      std::printf("E9: %s\n", e9_line.c_str()); if (e9_line.compare(0, 10, "SNAP ready") == 0) ++e9_ready; e9_line.clear(); break;
    default: break;
  }
}

// ---------------------------------------------------------------------------
struct PipeRd { uint64_t ret; uint32_t d[8]; };

static uint32_t hx(const std::string& s) { return (uint32_t)std::strtoul(s.c_str(), nullptr, 16); }

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  std::string ram_f, regs_f, br_f, pc_f, hash_f, prof_f, vram_f, dump_f;
  uint64_t n_insns = 10'000'000, n_warm = 2'000'000, max_cyc = ~0ULL;
  uint32_t ddr_lat = 25; double irq0_us = 0; bool quiet = false; uint32_t io_lat = 4, mmio_wlat = 1, mmio_rlat = 8, line_lat = 6; bool lfb_post = true, lfb_line = true; // write: 2 cycles per dword = 304 MB/s as measured on the board (S3BENCH LFB write)
  uint64_t pc_n = 0, st_from = 0; FILE* stf = nullptr; FILE* mmf = nullptr;
  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    auto nx = [&]() { return std::string(argv[++i]); };
    if (a == "--ram") ram_f = nx(); else if (a == "--regs") regs_f = nx();
    else if (a == "--insns") n_insns = std::strtoull(nx().c_str(), 0, 0);
    else if (a == "--warm") n_warm = std::strtoull(nx().c_str(), 0, 0);
    else if (a == "--max-cycles") max_cyc = std::strtoull(nx().c_str(), 0, 0);
    else if (a == "--ddr-lat") ddr_lat = std::atoi(nx().c_str());
    else if (a == "--irq0-us") irq0_us = std::atof(nx().c_str());
    else if (a == "--no-irq") irq_enable = false;
    else if (a == "--irq-cyc") irq_cyc = std::strtoull(nx().c_str(), nullptr, 0);     // one timer interrupt every N cycles
    else if (a == "--st-bin") stb = std::fopen(nx().c_str(), "wb");                    // every logged store: addr, be (hi<<4|lo), lo, hi (4 x u32)
    else if (a == "--cyc-bin") cyb = std::fopen(nx().c_str(), "wb");                   // every cycle: retired uops, branches, mispredictions, PC of the last retired instruction
    else if (a == "--ulin") { ulin_lo = hx(nx()); ulin_hi = hx(nx()); }                // store log/hash: only pages mapped in this linear range
    else if (a == "--det") { det = true; irq_enable = false; }
    else if (a == "--hash-log") hash_f = nx();
    else if (a == "--br-trace") brf = std::fopen(nx().c_str(), "wb");
    else if (a == "--st-log") { stf = std::fopen(nx().c_str(), "w"); st_from = std::strtoull(nx().c_str(), 0, 0); }
    else if (a == "--mhz") g_mhz = std::atof(nx().c_str());
    else if (a == "--prof") prof_f = nx();
    else if (a == "--pc-trace") { pc_f = nx(); pc_n = std::strtoull(nx().c_str(), 0, 0); }
    else if (a == "--io-hist") verbose_io = true;
    else if (a == "--quiet") quiet = true;
    else if (a == "--vram") vram_f = nx();
    else if (a == "--dump-ram") dump_f = nx();
    else if (a == "--no-post") lfb_post = false;
    else if (a == "--no-line") lfb_line = false;
    else if (a == "--line-lat") line_lat = std::atoi(nx().c_str());
    else if (a == "--mmio-wlat") mmio_wlat = std::atoi(nx().c_str());
    else if (a == "--mmio-rlat") mmio_rlat = std::atoi(nx().c_str());
    else if (a == "--mmio-log") mmf = std::fopen(nx().c_str(), "wb");                  // every device read: cycle, PC, address, byte enables (4 x u32)
    else { std::fprintf(stderr, "unknown option %s\n", a.c_str()); return 2; }
  }
  if (ram_f.empty() || regs_f.empty()) { std::fprintf(stderr, "need --ram and --regs\n"); return 2; }

  std::vector<uint8_t> mem(128u << 20, 0);
  { std::ifstream f(ram_f, std::ios::binary); f.read((char*)mem.data(), (std::streamsize)mem.size()); if (f.gcount() < 1024) { std::fprintf(stderr, "bad ram\n"); return 2; } }
  std::vector<uint32_t> lfb(4u << 20 >> 2, 0);
  std::map<std::string, std::vector<uint32_t>> R;
  { std::ifstream f(regs_f); std::string ln; while (std::getline(f, ln)) { std::istringstream s(ln); std::string k, v; s >> k; if (k.empty() || k[0] == '#') continue; while (s >> v) R[k].push_back(hx(v)); } }
  auto r1 = [&](const char* k, uint32_t d = 0) { auto it = R.find(k); return it == R.end() || it->second.empty() ? d : it->second[0]; };
  uint32_t lfb_at = 0xFC000000, lfb_sz = 1u << 20; if (R.count("lfb") && R["lfb"].size() > 1) { lfb_at = R["lfb"][0]; lfb_sz = R["lfb"][1] >= 4 ? 4u << 20 : 1u << 20; }
  s3 = (r1("vga") & 0xFFFF) == 0x5333;
  if (vram_f.empty()) { std::string v = regs_f.substr(0, regs_f.rfind('.')) + ".vram"; if (std::ifstream(v).good()) vram_f = v; }
  if (!vram_f.empty()) { std::ifstream f(vram_f, std::ios::binary); f.read((char*)lfb.data(), 4 << 20); if (f.gcount() < 1024) { std::fprintf(stderr, "bad vram\n"); return 2; } }

  dut = new Vx86_k62_top;
  dut->warm_rst = 0; dut->ext_nmi = 0; dut->ext_a20m = 0; dut->dma_req = 0; dut->dma_wr = 0; dut->dma_addr = 0; dut->dma_wdata = 0; dut->dma_be = 0;
  dut->dbg_step_mode = 0; dut->ext_intr = 0; dut->ext_intr_vec = 0;
  dut->sys_mode = 1; dut->ext_io_en = 1; dut->ext_mmio_en = 1; dut->ext_io_ack = 0; dut->ext_mmio_ack = 0;
  dut->ext_io_rdata = 0; dut->ext_mmio_rdata = 0;
#ifndef NO_LFB_POST
  dut->ext_win_en = lfb_post; dut->ext_lfb_en = lfb_post; dut->ext_lfb_tag = lfb_at >> 20; dut->ext_lfb_4m = lfb_sz > (1u << 20); dut->ext_lfb_rdy = 1;
  dut->ext_lfb_rv = 0; int ln_cnt = -1; uint32_t ln_line = 0, ln_row = 0; uint64_t ln_t = 0, ln_n = 0;   // line reads: the first row <line_lat> cycles after the pulse
#endif
  dut->cfg_es_base = dut->cfg_cs_base = dut->cfg_ss_base = dut->cfg_ds_base = dut->cfg_fs_base = dut->cfg_gs_base = 0;
  dut->entry_pc = r1("eip"); dut->init_gpr_en = 1;
  dut->init_eax = r1("eax"); dut->init_ecx = r1("ecx"); dut->init_edx = r1("edx"); dut->init_ebx = r1("ebx");
  dut->init_esp = r1("esp"); dut->init_ebp = r1("ebp"); dut->init_esi = r1("esi"); dut->init_edi = r1("edi");
  dut->init_cr0 = r1("cr0"); dut->init_cr3 = r1("cr3"); dut->init_eflags = r1("eflags");
  dut->init_gdtr_base = R["gdt"][0]; dut->init_gdtr_lim = R["gdt"][1]; dut->init_idtr_base = R["idt"][0]; dut->init_idtr_lim = R["idt"][1];
  const char* sn[6] = {"es", "cs", "ss", "ds", "fs", "gs"};
  // regs file segment order: sel base limit_raw(20b) flags(86Box layout, see qemu_ckpt.py)
  for (int i = 0; i < 6; ++i) { auto& v = R[sn[i]]; dut->init_seg_sel[i] = v[0]; dut->init_seg_base[i] = v[1]; dut->init_seg_lim[i] = v[2]; dut->init_seg_flags[i] = v[3]; }
  { auto& v = R["ldt"]; dut->init_ldtr_sel = v[0]; dut->init_ldtr_base = v[1]; dut->init_ldtr_lim = v[2]; dut->init_ldtr_flags = v[3]; }
  { auto& v = R["tr"]; dut->init_tr_sel = v[0]; dut->init_tr_base = v[1]; dut->init_tr_lim = v[2]; dut->init_tr_flags = v[3]; }
  dut->cfg_cs_d_mode = (R["cs"][3] >> 7) & 1; dut->cfg_ss_b_mode = (R["ss"][3] >> 7) & 1;
  if (R.count("pic0")) { auto& v = R["pic0"]; pic0.irr = v[0]; pic0.imr = v[1]; pic0.isr = v[2]; pic0.base = v[3]; }
  if (R.count("pic1")) { auto& v = R["pic1"]; pic1.irr = v[0]; pic1.imr = v[1]; pic1.isr = v[2]; pic1.base = v[3]; }
  if (R.count("pit")) pit_reload = r1("pit");
  if (irq0_us > 0) pit_reload = (uint32_t)(irq0_us * 1.193182);
  // keep only the timer: other devices (disk, mouse, sound) are not modelled
  pic0.irr &= 1; pic1.irr = 0;
  for (int i = 0; i < 128; ++i) cmos[i] = 0;
  cmos[0x0A] = 0x26; cmos[0x0B] = 0x02; cmos[0x0D] = 0x80; cmos[0x32] = 0x20;
  if (R.count("cmos")) for (size_t i = 0; i < R["cmos"].size() && i < 128; ++i) cmos[i] = (uint8_t)R["cmos"][i];

  dut->mem_ack = 0; dut->mem_pipe_en = 1; dut->mem_cmd_ack = 0; dut->mem_rd_valid = 0;
  for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = 0;
#ifndef NO_FCW_INIT   // RTL before the presettable FPU control word
  dut->eval();        // (runs the initial blocks first)
  if (R.count("fcw")) dut->rootp->x86_k62_top__DOT__u_be__DOT__fpcw_reset = (uint16_t)R["fcw"][0];
#endif
  dut->init_we = 0; dut->rst = 1;
  for (int i = 0; i < 4; ++i) { dut->clk = 0; dut->eval(); dut->clk = 1; dut->eval(); }
  dut->rst = 0; dut->init_we = 1; dut->clk = 0; dut->eval(); dut->clk = 1; dut->eval(); dut->init_we = 0;

  std::deque<PipeRd> rdq; bool cmd_ack_q = false;
  uint32_t io_cnt = 0, mm_cnt = 0; bool io_ack_q = false, mm_ack_q = false; uint32_t io_rd_q = 0, mm_rd_q = 0;
  pit_next_cyc = irq_cyc ? irq_cyc : (uint64_t)(pit_reload / pit_ticks_per_cyc());
  std::vector<bool> upg;   // --ulin: physical pages mapped in the linear range when the checkpoint was taken
  if (ulin_hi > ulin_lo) {
    upg.assign(mem.size() >> 12, false); uint32_t cr3 = (uint32_t)R["cr3"][0] & ~0xFFFu, n = 0;
    auto rd = [&](uint32_t pa) { uint32_t v = 0; if (pa + 4 <= mem.size()) std::memcpy(&v, &mem[pa], 4); return v; };
    for (uint32_t la = ulin_lo & ~0xFFFu; la < ulin_hi; la += 4096) { uint32_t d = rd(cr3 + ((la >> 22) << 2)); if (!(d & 1) || (d & 0x80)) continue;
      uint32_t e = rd((d & ~0xFFFu) + (((la >> 12) & 1023) << 2)); if ((e & 5) == 5 && (e >> 12) < upg.size()) { upg[e >> 12] = true; ++n; } }
    std::printf("ulin %08x-%08x: %u user pages\n", ulin_lo, ulin_hi, n);
  }
  uint64_t base_cyc = 0, last_ret_cyc = 0; uint64_t insns = 0, uops0 = 0; bool measuring = false; uint32_t last_uops = 0;
  struct Ctr { uint64_t v[24]; } c0{}, c{}; std::memset(&c, 0, sizeof c);
  enum { C_INS, C_UOP, C_BR, C_MISP, C_L1IH, C_L1IM, C_L1DLM, C_L1DSM, C_L2H, C_L2M, C_SQF, P_L1DM, P_HUM, P_L2M, P_TLBW, P_UC, P_FL, F0, F1, F2, F3, F4, F5, F6 };
  uint32_t prev[11] = {0};
  uint64_t hash = 1469598103934665603ULL; uint32_t last_pc = 0; uint64_t user_ins = 0, halt_cyc = 0, c0_user = 0, c0_events = 0, c0_halt = 0;
  std::vector<uint64_t> pc_hashes, st_hashes, st_cycs; uint64_t st_hash = 1469598103934665603ULL;
  std::unordered_map<uint32_t, std::pair<uint64_t, uint64_t>> prof;   // pc -> {cycles at the ROB head, retired insns}
  FILE* pcf = pc_f.empty() ? nullptr : std::fopen(pc_f.c_str(), "wb");
  uint64_t end_ins = n_warm + n_insns; const char* status = "OK";

  while (cyc < max_cyc) {
    // ---- drive inputs ----
    dut->mem_cmd_ack = cmd_ack_q; dut->mem_rd_valid = 0;
    if (!rdq.empty() && cyc >= rdq.front().ret) { for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = rdq.front().d[w]; dut->mem_rd_valid = 1; }
#ifndef NO_LFB_POST
    dut->ext_lfb_rd_en = lfb_line;     // (here: the first eval() gives the ports their default values)
    dut->ext_lfb_rv = 0;
    if (ln_cnt >= 0 && cyc >= ln_t) { uint32_t ix = (ln_line & ((lfb_sz >> 5) - 1)) * 8 + ((ln_row + ln_cnt) & 3) * 2; dut->ext_lfb_rv = 1; dut->ext_lfb_rdata = (uint64_t)lfb[ix + 1] << 32 | lfb[ix]; if (++ln_cnt == 4) ln_cnt = -1; }
#endif
    dut->ext_io_ack = io_ack_q; dut->ext_io_rdata = io_rd_q; dut->ext_mmio_ack = mm_ack_q; dut->ext_mmio_rdata = mm_rd_q;
    if (irq_enable && cyc >= pit_next_cyc) { raise_irq(0); pit_next_cyc = cyc + (irq_cyc ? irq_cyc : (uint64_t)(pit_reload / pit_ticks_per_cyc())); }
    int vec = intr_vec(); dut->ext_intr = vec >= 0; if (vec >= 0) dut->ext_intr_vec = (uint8_t)vec;
    dut->clk = 0; dut->eval();

    bool acc = dut->mem_req && !cmd_ack_q && (dut->mem_wr || rdq.size() < 4);
    bool wr = dut->mem_wr; uint32_t la = dut->mem_addr; uint32_t wd[8];
    if (acc && wr) for (int w = 0; w < 8; ++w) wd[w] = dut->mem_wdata[w];
    bool iord = dut->ext_io_rd, iowr = dut->ext_io_wr; uint16_t iop = dut->ext_io_port; uint8_t iow = dut->ext_io_width; uint32_t iod = dut->ext_io_wdata;
    bool mreq = dut->ext_mmio_req, mwr = dut->ext_mmio_wr; uint32_t ma = dut->ext_mmio_addr, md = dut->ext_mmio_wdata; uint8_t mbe = dut->ext_mmio_be;
    bool rv = dut->mem_rd_valid;

    dut->clk = 1; dut->eval(); ++cyc;

    if (dut->ext_inta) do_inta();
    // ---- memory ----
    if (rv) rdq.pop_front();
    cmd_ack_q = false;
    if (acc) {
      cmd_ack_q = true; uint64_t ba = (uint64_t)la << 5;
      if (wr) { if (ba + 32 <= mem.size() && (!s3 || ba < 0xA0000 || ba >= 0x100000)) std::memcpy(&mem[ba], wd, 32); }      // (the board has ROMs in block RAM there)
      else {
        PipeRd p; p.ret = cyc + ddr_lat; if (!rdq.empty() && p.ret < rdq.back().ret + 4) p.ret = rdq.back().ret + 4;
        if (ba + 32 <= mem.size()) std::memcpy(p.d, &mem[ba], 32); else std::memset(p.d, 0xFF, 32);
        rdq.push_back(p);
      }
    }
    // ---- port I/O (ISA-like fixed latency) ----
    if (io_ack_q) io_ack_q = false;
    else if (iord || iowr) {
      if (++io_cnt >= io_lat) {
        io_cnt = 0; io_ack_q = true; int nb = iow == 0 ? 1 : iow == 1 ? 2 : 4;
        if (verbose_io) io_hist[((uint32_t)iowr << 16) | iop]++;
        if (iord) {
          ++io_rds; ++io_rds_det; io_rd_q = 0xFFFFFFFF;
          if (iop == 0xCF8 && nb == 4) io_rd_q = pci_addr;
          else if (iop >= 0xCFC && iop <= 0xCFF) io_rd_q = 0xFFFFFFFF;
          else for (int b = 0; b < nb; ++b) { io_rd_q &= ~(0xFFu << (8 * b)); io_rd_q |= (uint32_t)io_rb(iop + b) << (8 * b); }
        } else {
          ++io_wrs; if (iop == 0xCF8 && nb == 4) pci_addr = iod; else for (int b = 0; b < nb; ++b) io_wb(iop + b, (iod >> (8 * b)) & 0xFF);
        }
      }
    }
    // ---- MMIO / linear framebuffer ----
#ifndef NO_LFB_POST   // RTL before the posted LFB write port
    if (dut->ext_lfb_v) { uint32_t m = 0, be = dut->ext_lfb_be; for (int b = 0; b < 4; ++b) if (be & (1 << b)) m |= 0xFFu << (8 * b);
      uint32_t& w = lfb[dut->ext_lfb_win ? 0x28000 | (dut->ext_lfb_addr & 0x7FFF) : dut->ext_lfb_addr & ((lfb_sz >> 2) - 1)]; w = (w & ~m) | (dut->ext_lfb_wdata & m); ++mmio_wrs; }
#endif
#ifndef NO_LFB_POST
    if (dut->ext_lfb_rreq) { if (ln_cnt >= 0) { std::printf("second line read\n"); return 1; } ln_cnt = 0; ln_line = dut->ext_lfb_rline; ln_row = dut->ext_lfb_rrow; ln_t = cyc + line_lat; ++ln_n; }
#endif
    if (mm_ack_q) mm_ack_q = false;
    else if (mreq) {
      if (++mm_cnt >= (mwr ? mmio_wlat : mmio_rlat)) {
        mm_cnt = 0; mm_ack_q = true; uint32_t ix = (ma & 0x3FFFFF) >> 2;
        bool is_lfb = ma - lfb_at < (16u << 20) || (ma >> 17) == 5;
        if (mwr) { ++mmio_wrs; if (is_lfb) { uint32_t m = 0; for (int b = 0; b < 4; ++b) if (mbe & (1 << b)) m |= 0xFFu << (8 * b); lfb[ix] = (lfb[ix] & ~m) | (md & m); } }
        else { ++mmio_rds; mm_rd_q = is_lfb ? lfb[ix] : s3 && ma - lfb_at == 0x1008118 ? 0x0400 : 0; if (mmf) { uint32_t w[4] = {(uint32_t)cyc, (uint32_t)dut->dbg_rob_head_pc, ma, mbe}; std::fwrite(w, 4, 4, mmf); } }
      }
    }
    // ---- counters ----
    uint32_t now[11] = {dut->cnt_retired_insns, dut->cnt_retired_uops, dut->cnt_branches, dut->cnt_mispredicts, dut->cnt_l1i_hits, dut->cnt_l1i_misses, dut->cnt_l1d_ld_misses, dut->cnt_l1d_st_misses, dut->cnt_l2_hits, dut->cnt_l2_misses, dut->cnt_sq_forwards};
    for (int i = 0; i < 11; ++i) { c.v[i] += (uint32_t)(now[i] - prev[i]); prev[i] = now[i]; }
    c.v[P_L1DM] += dut->pmu_l1d_miss_cyc; c.v[P_HUM] += dut->pmu_hum_hit; c.v[P_L2M] += dut->pmu_l2_miss_cyc; c.v[P_TLBW] += dut->pmu_tlb_walk_busy; c.v[P_UC] += dut->pmu_uc_hit_cyc; c.v[P_FL] += dut->pmu_flush_cyc;
    for (int b = 0; b < 7; ++b) c.v[F0 + b] += (dut->pmu_flush_vec >> b) & 1;
    halt_cyc += dut->halted;
    if (!prof_f.empty() && measuring) prof[dut->dbg_rob_cnt ? (uint32_t)dut->dbg_rob_head_pc : last_pc].first++;
    if (dut->dbg_ret_insn_v) {
      uint32_t pcs[3] = {dut->dbg_ret_insn_pc0, dut->dbg_ret_insn_pc1, dut->dbg_ret_insn_pc2};
      for (int k = 0; k < 3; ++k) if (dut->dbg_ret_insn_v & (1 << k)) {
        ++insns; last_pc = pcs[k]; if (insns <= end_ins) hash = (hash ^ pcs[k]) * 1099511628211ULL; if (dut->arch_cpl == 3) ++user_ins;
        if (insns % 20000 == 0) pc_hashes.push_back(hash);
        if (!prof_f.empty() && measuring) prof[pcs[k]].second++;
        if (pcf && insns > n_warm && pc_n) { std::fwrite(&pcs[k], 4, 1, pcf); --pc_n; }
      }
      last_ret_cyc = cyc;
    }
    if (dut->dbg_st_commit_v && !dut->rootp->x86_k62_top__DOT__mmu_hold_l1d &&   // committed stores (page-table A/D writes excluded)
        (upg.empty() || ((dut->dbg_st_commit_addr >> 12) < upg.size() && upg[dut->dbg_st_commit_addr >> 12]))) {
      auto fold = [&](uint32_t v) { st_hash = (st_hash ^ v) * 1099511628211ULL; };
      auto mask = [](uint32_t d, uint32_t be) { uint32_t m = 0; for (int b = 0; b < 4; ++b) if (be & (1u << b)) m |= 0xFFu << (8 * b); return d & m; };
      fold(dut->dbg_st_commit_addr); fold(dut->dbg_st_commit_be | (dut->dbg_st_commit_hi_be << 4)); fold(mask(dut->dbg_st_commit_wdata, dut->dbg_st_commit_be)); fold(mask(dut->dbg_st_commit_hi_wdata, dut->dbg_st_commit_hi_be));
      if (stb) { uint32_t w[4] = {dut->dbg_st_commit_addr, (uint32_t)(dut->dbg_st_commit_be | (dut->dbg_st_commit_hi_be << 4)), dut->dbg_st_commit_wdata, dut->dbg_st_commit_hi_wdata}; std::fwrite(w, 4, 4, stb); }
      ++st_cnt;
      uint64_t sb = st_bytes; st_bytes += __builtin_popcount(dut->dbg_st_commit_be) + __builtin_popcount(dut->dbg_st_commit_hi_be);
      if (sb / 20000 != st_bytes / 20000) { st_hashes.push_back(st_hash); st_cycs.push_back(cyc); }     // same work = same number of bytes written
      if (stf && st_cnt >= st_from && st_cnt < st_from + 6000) std::fprintf(stf, "%llu %08x %x%x %08x %08x pc=%08x\n", (unsigned long long)st_cnt, dut->dbg_st_commit_addr, dut->dbg_st_commit_hi_be, dut->dbg_st_commit_be, mask(dut->dbg_st_commit_wdata, dut->dbg_st_commit_be), mask(dut->dbg_st_commit_hi_wdata, dut->dbg_st_commit_hi_be), last_pc);
    }
    if (cyb) { uint32_t w[4] = {dut->cnt_retired_uops, dut->cnt_branches, dut->cnt_mispredicts, last_pc}; std::fwrite(w, 4, 4, cyb); }
    if (dut->cnt_retired_uops != last_uops) { last_uops = dut->cnt_retired_uops; last_ret_cyc = cyc; }
    if (!measuring && insns >= n_warm) { measuring = true; pp_on = 1; base_cyc = cyc; c0 = c; c0_user = user_ins; c0_events = insns; c0_halt = halt_cyc; }
    if (e9_ready && !dump_f.empty()) { std::ofstream f(dump_f, std::ios::binary); f.write((char*)mem.data(), (std::streamsize)mem.size()); std::printf("memory written after %llu instructions, %llu cycles\n", (unsigned long long)insns, (unsigned long long)cyc); break; }
    if (insns >= end_ins) break;
    if (cyc - last_ret_cyc > 3'000'000) { status = "STUCK";
#ifdef DBG_STUCK
      auto* r = dut->rootp;
#define L1D(x) (unsigned long long)r->x86_k62_top__DOT__u_l1d__DOT__##x
      std::printf("STUCK l1d: state=%llu sgb_v=%llu full=%llu force=%llu run=%llu s1=%llu st_s1=%llu st_rep=%llu wb_v=%llu wb_infl=%llu pf_pend=%llu | sys_use=%d sm_st=%d st_req=%d ld_req=%d mmu_hold=%d\n", L1D(state), L1D(sgb_v_q), L1D(sgb_full_q), L1D(sgb_force_q), L1D(sgb_run_q), L1D(sgb_s1_v_q), L1D(st_s1_v_q), L1D(st_rep_q), L1D(wb_v_q), L1D(wb_inflight_q), L1D(l1pf_pend_v_q),
        (int)r->x86_k62_top__DOT__sys_use_l1d, (int)r->x86_k62_top__DOT__sm_st_q, (int)r->x86_k62_top__DOT__l1d_st_req, (int)r->x86_k62_top__DOT__l1d_ld_req, (int)r->x86_k62_top__DOT__mmu_hold_l1d);
#endif
      break; }
  }
  if (cyc >= max_cyc) status = "MAXCYC";
  if (pcf) std::fclose(pcf);
  if (!prof_f.empty()) { std::ofstream h(prof_f); for (auto& k : prof) h << std::hex << k.first << std::dec << " " << k.second.first << " " << k.second.second << "\n"; }
  if (brf) std::fclose(brf);
  if (stb) std::fclose(stb);
  if (cyb) std::fclose(cyb);
  if (!hash_f.empty()) { std::ofstream h(hash_f); for (size_t i = 0; i < pc_hashes.size(); ++i) h << "P " << i << " " << std::hex << pc_hashes[i] << std::dec << "\n"; for (size_t i = 0; i < st_hashes.size(); ++i) h << "S " << i << " " << std::hex << st_hashes[i] << std::dec << " " << st_cycs[i] << "\n"; }
  uint64_t dc = cyc - base_cyc, di = c.v[C_INS] - c0.v[C_INS]; auto D = [&](int i) { return (double)(c.v[i] - c0.v[i]); };
  double ki = di / 1000.0; const double events = std::max<double>(1.0, (double)(insns - c0_events));  // (reports of the retirement, one for an entry of the ROB that ends an instruction: --insns, --warm,
                                                                                                              //  the hashes and user% count these; insns=, IPC and "/kI" count instructions: a fused pair is one report)
  std::printf("CKPT %s insns=%llu cyc=%llu IPC=%.4f upi=%.3f user=%.1f%% halt=%.1f%% lastpc=%08x cpl=%d hash=%016llx\n", status, (unsigned long long)di, (unsigned long long)dc, di / (double)dc, D(C_UOP) / di, 100.0 * (user_ins - c0_user) / events, 100.0 * (halt_cyc - c0_halt) / dc, last_pc, dut->arch_cpl, (unsigned long long)hash);
  if (!quiet) {
    std::printf("  flush/kI=%.2f cond=%.2f ret=%.2f ind=%.2f rep=%.2f mmu=%.2f viol=%.2f sys=%.2f | br/kI=%.1f misp=%.2f%%\n", D(P_FL) / ki, D(F0) / ki, D(F1) / ki, D(F2) / ki, D(F3) / ki, D(F4) / ki, D(F5) / ki, D(F6) / ki, D(C_BR) / ki, 100 * D(C_MISP) / std::max(1.0, D(C_BR)));
    std::printf("  per-cycle%%: UC=%.1f L1Dbusy=%.1f L2mem=%.1f TLBwalk=%.1f | /kI: L1Imiss=%.2f L1Dldmiss=%.2f L1Dstmiss=%.2f L2miss=%.2f SQfwd=%.1f\n", 100 * D(P_UC) / dc, 100 * D(P_L1DM) / dc, 100 * D(P_L2M) / dc, 100 * D(P_TLBW) / dc, D(C_L1IM) / ki, D(C_L1DLM) / ki, D(C_L1DSM) / ki, D(C_L2M) / ki, D(C_SQF) / ki);
    std::printf("  devices: line_rd=%llu io_rd=%llu io_wr=%llu mmio_rd=%llu mmio_wr=%llu irqs=%llu pit_reload=%u\n", (unsigned long long)ln_n, (unsigned long long)io_rds, (unsigned long long)io_wrs, (unsigned long long)mmio_rds, (unsigned long long)mmio_wrs, (unsigned long long)irqs_taken, pit_reload);
    pp[250] = (int64_t)di; perf_report();
    if (verbose_io) { std::vector<std::pair<uint64_t, uint32_t>> h; for (auto& k : io_hist) h.push_back({k.second, k.first}); std::sort(h.rbegin(), h.rend()); for (size_t i = 0; i < h.size() && i < 24; ++i) std::printf("    %s %04x : %llu\n", (h[i].second >> 16) ? "OUT" : "IN ", h[i].second & 0xFFFF, (unsigned long long)h[i].first); }
  }
  dut->final(); delete dut; return 0;
}
