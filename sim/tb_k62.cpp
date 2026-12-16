// ============================================================================
// tb_k62.cpp — High-Speed Verilator Testbench for x86_k62_ku5p
// Models 64 MiB RAM with configurable DDR4 backing latency, loads flat 32-bit
// x86 payloads (compatible with boost160/perf160 benchmarks), reports bit-exact
// EBX signature, IPC, branch/cache/LSU/FPU stats, and optional lockstep trace.
// ============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

#include "Vx86_k62_top.h"
#include "verilated.h"

struct ExtraFile {
  uint32_t addr;
  std::string path;
};

static bool load_file_to_mem(std::vector<uint8_t>& mem, const std::string& path, uint32_t base_addr) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) {
    std::fprintf(stderr, "ERROR: cannot open file: %s\n", path.c_str());
    return false;
  }
  std::streamsize sz = f.tellg();
  f.seekg(0, std::ios::beg);
  if (static_cast<uint64_t>(base_addr) + static_cast<uint64_t>(sz) > mem.size()) {
    std::fprintf(stderr, "ERROR: file %s (%lld B) overflows RAM at 0x%08x\n",
                 path.c_str(), static_cast<long long>(sz), base_addr);
    return false;
  }
  if (!f.read(reinterpret_cast<char*>(mem.data() + base_addr), sz)) {
    std::fprintf(stderr, "ERROR: failed reading %s\n", path.c_str());
    return false;
  }
  return true;
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);

  std::string bin_path;
  uint32_t load_addr   = 0x00010000;
  uint32_t entry_pc    = 0x00010010;
  uint32_t init_esp    = 0x00090000;
  uint32_t cs_d_mode   = 1;
  uint32_t ss_b_mode   = 1;
  uint32_t seg_base[6] = {0, 0, 0, 0, 0, 0}; // ES, CS, SS, DS, FS, GS
  uint32_t ddr_lat     = 25; // realistic DDR4 miss latency @ 200 MHz (~125 ns)
  uint64_t max_cycles  = 100000000ULL;
  uint64_t trace_limit = 0;
  std::string trace_file;
  std::vector<ExtraFile> extras;

  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    if (a == "--bin" && i + 1 < argc) {
      bin_path = argv[++i];
    } else if (a == "--load" && i + 1 < argc) {
      load_addr = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--entry" && i + 1 < argc) {
      entry_pc = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--esp" && i + 1 < argc) {
      init_esp = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--mode16") {
      cs_d_mode = 0;
      ss_b_mode = 0;
    } else if (a == "--ss32") {
      ss_b_mode = 1;
    } else if (a == "--es-base" && i + 1 < argc) {
      seg_base[0] = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--cs-base" && i + 1 < argc) {
      seg_base[1] = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--ss-base" && i + 1 < argc) {
      seg_base[2] = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--ds-base" && i + 1 < argc) {
      seg_base[3] = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--fs-base" && i + 1 < argc) {
      seg_base[4] = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--gs-base" && i + 1 < argc) {
      seg_base[5] = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 16));
    } else if (a == "--ddr-lat" && i + 1 < argc) {
      ddr_lat = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 10));
      if (ddr_lat < 1) ddr_lat = 1;
    } else if (a == "--max-cycles" && i + 1 < argc) {
      max_cycles = std::stoull(argv[++i], nullptr, 10);
    } else if (a == "--trace" && i + 1 < argc) {
      trace_limit = std::stoull(argv[++i], nullptr, 10);
    } else if (a == "--trace-file" && i + 1 < argc) {
      trace_file = argv[++i];
    } else if (a == "--extra" && i + 1 < argc) {
      std::string s = argv[++i];
      auto pos = s.find(':');
      if (pos != std::string::npos) {
        ExtraFile ef;
        ef.addr = static_cast<uint32_t>(std::stoul(s.substr(0, pos), nullptr, 16));
        ef.path = s.substr(pos + 1);
        extras.push_back(ef);
      }
    }
  }

  if (bin_path.empty()) {
    std::fprintf(stderr, "Usage: tb_k62 --bin <payload.bin> [--entry hex] [--esp hex] [--ddr-lat N] [--extra hex:path]\n");
    return 1;
  }

  // 64 MiB flat physical RAM
  std::vector<uint8_t> mem(64 * 1024 * 1024, 0);
  if (!load_file_to_mem(mem, bin_path, load_addr)) return 1;
  for (const auto& ef : extras) {
    if (!load_file_to_mem(mem, ef.path, ef.addr)) return 1;
  }

  FILE* tf = nullptr;
  if (trace_limit > 0) {
    tf = trace_file.empty() ? stdout : std::fopen(trace_file.c_str(), "w");
  }

  auto* dut = new Vx86_k62_top();
  dut->clk      = 0;
  dut->rst      = 1;
  dut->entry_pc      = entry_pc;
  dut->init_esp      = init_esp;
  dut->cfg_cs_d_mode = cs_d_mode;
  dut->cfg_ss_b_mode = ss_b_mode;
  dut->cfg_es_base   = seg_base[0];
  dut->cfg_cs_base   = seg_base[1];
  dut->cfg_ss_base   = seg_base[2];
  dut->cfg_ds_base   = seg_base[3];
  dut->cfg_fs_base   = seg_base[4];
  dut->cfg_gs_base   = seg_base[5];
  dut->mem_ack       = 0;
  for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = 0;

  // Reset for 4 cycles
  for (int i = 0; i < 4; ++i) {
    dut->clk = 0; dut->eval();
    dut->clk = 1; dut->eval();
  }
  dut->rst = 0;

  // Backing DDR4 latency state machine
  bool     mem_busy = false;
  uint32_t mem_cnt  = 0;
  bool     mem_is_w = false;
  uint32_t mem_line = 0;
  uint32_t mem_wbuf[8] = {0};

  uint64_t total_cycles = 0;
  uint64_t traced_insns = 0;
  uint64_t last_ret_cyc = 0;
  uint32_t last_ret_cnt = 0;
  bool     deadlock     = false;

  // Kernel-only bracket (matches PIT timer in boot.asm: call 0x10000 .. ret to 0x10037)
  bool     in_kernel     = false;
  bool     kernel_done   = false;
  uint32_t k_start_cyc   = 0, k_end_cyc   = 0;
  uint32_t k_start_insns = 0, k_end_insns = 0;
  uint32_t k_start_uops  = 0, k_end_uops  = 0;
  uint32_t k_start_br    = 0, k_end_br    = 0;
  uint32_t k_start_misp  = 0, k_end_misp  = 0;
  uint32_t k_start_fp    = 0, k_end_fp    = 0;
  uint32_t k_start_sqf   = 0, k_end_sqf   = 0;
  uint32_t k_start_l1dm  = 0, k_end_l1dm  = 0;
  uint32_t k_start_l2h   = 0, k_end_l2h   = 0;
  uint32_t k_start_l2m   = 0, k_end_l2m   = 0;

  while (total_cycles < max_cycles) {
    // Prepare combinational inputs before rising edge
    dut->mem_ack = 0;
    if (mem_busy) {
      if (mem_cnt == 1) {
        uint64_t byte_addr = static_cast<uint64_t>(mem_line) << 5;
        if (byte_addr + 32ULL <= mem.size()) {
          if (mem_is_w) {
            std::memcpy(mem.data() + byte_addr, mem_wbuf, 32);
          } else {
            uint32_t rbuf[8];
            std::memcpy(rbuf, mem.data() + byte_addr, 32);
            for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = rbuf[w];
          }
        } else {
          for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = 0;
        }
        dut->mem_ack = 1;
      }
    }

    // Rising edge
    dut->clk = 0;
    dut->eval();

    // Latch new external memory request observed before posedge
    bool req_now = (dut->mem_req != 0);
    bool wr_now  = (dut->mem_wr != 0);
    uint32_t addr_now = dut->mem_addr;
    uint32_t wdata_now[8];
    for (int w = 0; w < 8; ++w) wdata_now[w] = dut->mem_wdata[w];

    dut->clk = 1;
    dut->eval();
    total_cycles++;

    // Advance backing RAM FSM
    if (mem_busy) {
      if (mem_cnt == 1) {
        mem_busy = false;
        mem_cnt  = 0;
      } else {
        mem_cnt--;
      }
    } else if (req_now) {
      mem_busy = true;
      mem_cnt  = ddr_lat;
      mem_is_w = wr_now;
      mem_line = addr_now;
      for (int w = 0; w < 8; ++w) mem_wbuf[w] = wdata_now[w];
    }

    // Kernel bracket & optional retired-instruction trace
    if (dut->dbg_ret_insn_v != 0) {
      uint32_t pcs[3] = {dut->dbg_ret_insn_pc0, dut->dbg_ret_insn_pc1, dut->dbg_ret_insn_pc2};
      for (int k = 0; k < 3; ++k) {
        if (dut->dbg_ret_insn_v & (1u << k)) {
          if (!in_kernel && !kernel_done && pcs[k] == 0x00010000u) {
            in_kernel     = true;
            k_start_cyc   = dut->cnt_cycles;
            k_start_insns = dut->cnt_retired_insns;
            k_start_uops  = dut->cnt_retired_uops;
            k_start_br    = dut->cnt_branches;
            k_start_misp  = dut->cnt_mispredicts;
            k_start_fp    = dut->cnt_fp_ops;
            k_start_sqf   = dut->cnt_sq_forwards;
            k_start_l1dm  = dut->cnt_l1d_ld_misses + dut->cnt_l1d_st_misses;
            k_start_l2h   = dut->cnt_l2_hits;
            k_start_l2m   = dut->cnt_l2_misses;
          } else if (in_kernel && pcs[k] == 0x00010005u) {
            in_kernel     = false;
            kernel_done   = true;
            k_end_cyc     = dut->cnt_cycles;
            k_end_insns   = dut->cnt_retired_insns;
            k_end_uops    = dut->cnt_retired_uops;
            k_end_br      = dut->cnt_branches;
            k_end_misp    = dut->cnt_mispredicts;
            k_end_fp      = dut->cnt_fp_ops;
            k_end_sqf     = dut->cnt_sq_forwards;
            k_end_l1dm    = dut->cnt_l1d_ld_misses + dut->cnt_l1d_st_misses;
            k_end_l2h     = dut->cnt_l2_hits;
            k_end_l2m     = dut->cnt_l2_misses;
          }
          if (tf && traced_insns < trace_limit) {
            std::fprintf(tf, "%llu pc=%08x eax=%08x ecx=%08x edx=%08x ebx=%08x esp=%08x ebp=%08x esi=%08x edi=%08x\n",
                         static_cast<unsigned long long>(traced_insns),
                         pcs[k], dut->arch_eax, dut->arch_ecx, dut->arch_edx, dut->arch_ebx,
                         dut->arch_esp, dut->arch_ebp, dut->arch_esi, dut->arch_edi);
            traced_insns++;
          }
        }
      }
    }

    // Deadlock watchdog (no retired uops for 50,000 cycles)
    if (dut->cnt_retired_uops != last_ret_cnt) {
      last_ret_cnt = dut->cnt_retired_uops;
      last_ret_cyc = total_cycles;
    } else if (total_cycles - last_ret_cyc > 50000) {
      deadlock = true;
      break;
    }

    if (dut->halted) break;
  }

  if (tf && !trace_file.empty()) std::fclose(tf);

  uint32_t cyc   = dut->cnt_cycles;
  uint32_t insns = dut->cnt_retired_insns;
  uint32_t uops  = dut->cnt_retired_uops;
  double ipc     = cyc ? static_cast<double>(insns) / static_cast<double>(cyc) : 0.0;
  double upc     = cyc ? static_cast<double>(uops)  / static_cast<double>(cyc) : 0.0;
  double misp_pct= dut->cnt_branches ? (100.0 * dut->cnt_mispredicts / dut->cnt_branches) : 0.0;

  if (deadlock) {
    std::printf("DEADLOCK_STATE f1_pc=%08x fb_cnt=%u uq_cnt=%u rob_cnt=%u rob_h_pc=%08x rob_h_op=%u\n",
                dut->dbg_f1_pc, dut->dbg_fb_cnt, dut->dbg_uq_cnt,
                dut->dbg_rob_cnt, dut->dbg_rob_head_pc, dut->dbg_rob_head_op);
  }
  std::printf("STATUS=%s CYCLES=%u INSNS=%u UOPS=%u IPC=%.4f UPC=%.4f\n",
              dut->halted ? "HALT" : (deadlock ? "DEADLOCK" : "TIMEOUT"),
              cyc, insns, uops, ipc, upc);
  std::printf("REGS eax=%08x ecx=%08x edx=%08x ebx=%08x esp=%08x ebp=%08x esi=%08x edi=%08x\n",
              dut->arch_eax, dut->arch_ecx, dut->arch_edx, dut->arch_ebx,
              dut->arch_esp, dut->arch_ebp, dut->arch_esi, dut->arch_edi);
  std::printf("BRANCHES=%u MISP=%u (%.2f%%) FP_OPS=%u SQ_FWD=%u\n",
              dut->cnt_branches, dut->cnt_mispredicts, misp_pct,
              dut->cnt_fp_ops, dut->cnt_sq_forwards);
  std::printf("CACHE L1I=%u/%u L1D_LD=%u/%u L1D_ST=%u/%u L2=%u/%u (hits/misses)\n",
              dut->cnt_l1i_hits, dut->cnt_l1i_misses,
              dut->cnt_l1d_ld_hits, dut->cnt_l1d_ld_misses,
              dut->cnt_l1d_st_hits, dut->cnt_l1d_st_misses,
              dut->cnt_l2_hits, dut->cnt_l2_misses);
  if (kernel_done) {
    uint32_t kc = k_end_cyc - k_start_cyc;
    uint32_t ki = k_end_insns - k_start_insns;
    uint32_t ku = k_end_uops - k_start_uops;
    uint32_t kb = k_end_br - k_start_br;
    uint32_t km = k_end_misp - k_start_misp;
    double kipc = kc ? static_cast<double>(ki) / static_cast<double>(kc) : 0.0;
    double kmisp= kb ? (100.0 * km / kb) : 0.0;
    std::printf("KERNEL CYCLES=%u INSNS=%u UOPS=%u IPC=%.4f BR=%u MISP=%u (%.2f%%) FP=%u SQF=%u L1DM=%u L2=%u/%u\n",
                kc, ki, ku, kipc, kb, km, kmisp,
                k_end_fp - k_start_fp, k_end_sqf - k_start_sqf,
                k_end_l1dm - k_start_l1dm, k_end_l2h - k_start_l2h, k_end_l2m - k_start_l2m);
  }

  int rc = dut->halted ? 0 : 2;
  delete dut;
  return rc;
}
