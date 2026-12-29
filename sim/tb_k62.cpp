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
#include <deque>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#include "Vx86_k62_top.h"
#include "lfb_card.h"
#include "rep_io_port.h"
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

static void zero_sys_inputs(Vx86_k62_top* dut) {
  dut->warm_rst       = 0;
  dut->sys_mode       = 0;
  dut->ext_intr       = 0;
  dut->ext_intr_vec   = 0;
  dut->ext_nmi        = 0;
  dut->ext_a20m       = 0;
  dut->ext_io_en      = 0;
  dut->ext_io_rdata   = 0xFFFFFFFFu;
  dut->ext_io_ack     = 1;
  dut->ext_mmio_en    = 0;
  dut->ext_mmio_ack   = 1;
  dut->ext_mmio_rdata = 0xFFFFFFFFu;
  dut->dma_req        = 0;
  dut->dma_wr         = 0;
  dut->dma_addr       = 0;
  dut->dma_wdata      = 0;
  dut->dma_be         = 0;
  dut->init_we        = 0;
  dut->init_gpr_en    = 0;
  dut->dbg_step_mode  = 0;
  dut->init_eax       = 0;
  dut->init_ecx       = 0;
  dut->init_edx       = 0;
  dut->init_ebx       = 0;
  dut->init_ebp       = 0;
  dut->init_esi       = 0;
  dut->init_edi       = 0;
  dut->init_cr0       = 0;
  dut->init_cr3       = 0;
  dut->init_eflags    = 2;
  dut->init_gdtr_base = 0;
  dut->init_gdtr_lim  = 0;
  dut->init_idtr_base = 0;
  dut->init_idtr_lim  = 0;
  for (int i = 0; i < 6; ++i) {
    dut->init_seg_sel[i]   = 0;
    dut->init_seg_base[i]  = 0;
    dut->init_seg_lim[i]   = 0;
    dut->init_seg_flags[i] = 0;
  }
  dut->mem_pipe_en    = 0;
  dut->mem_cmd_ack    = 0;
  dut->mem_rd_valid   = 0;
  dut->init_ldtr_sel   = 0;
  dut->init_ldtr_base  = 0;
  dut->init_ldtr_lim   = 0;
  dut->init_ldtr_flags = 0;
  dut->init_tr_sel     = 0;
  dut->init_tr_base    = 0;
  dut->init_tr_lim     = 0;
  dut->init_tr_flags   = 0;
}

// --pm-stdin: one instruction (step mode). --pm-run: free running until the processor sleeps in HLT; eip is then the address of the oldest instruction, which is the HLT. (Not "until nothing
// retires for a while": a REP OUTS of 512 elements retires nothing for more than 2,000 clocks.) The same input and output lines. The first number of the answer is how it ended:
// 1 the instruction or the program is through, 0 the clocks were used up before, 2 the processor has stopped at an exception that it cannot deliver.
static int run_pm_stdin(bool to_halt) {
  constexpr size_t RAM_SZ = 64 * 1024 * 1024;
  std::vector<uint8_t> mem(RAM_SZ, 0);
  std::vector<uint8_t> shadow(RAM_SZ, 0);
  std::vector<uint32_t> dirty_addrs;
  dirty_addrs.reserve(4096);

  Vx86_k62_top* dut = nullptr;
  std::string line;
  while (std::getline(std::cin, line)) {
    if (line.empty()) continue;
    if (line == "QUIT") break;
    std::istringstream iss(line);
    std::string tag;
    iss >> tag;
    if (tag != "CASE") continue;

    delete dut;
    dut = new Vx86_k62_top();

    // Clear only bytes touched by previous test case!
    for (uint32_t a : dirty_addrs) {
      mem[a]    = 0;
      shadow[a] = 0;
    }
    dirty_addrs.clear();

    zero_sys_inputs(dut);
    uint32_t entry_eip, cr0, cr3, eflags, gpr[8];
    uint32_t gdtr_b, gdtr_l, idtr_b, idtr_l;
    uint32_t ldtr_s, ldtr_b, ldtr_l, ldtr_f;
    uint32_t tr_s, tr_b, tr_l, tr_f;
    uint32_t ss[6], sb[6], sl[6], sf[6];
    uint32_t n_ram_init, n_ram_chk, max_cyc;

    iss >> std::hex >> entry_eip >> cr0 >> cr3 >> eflags;
    for (int i = 0; i < 8; ++i) iss >> std::hex >> gpr[i];
    iss >> std::hex >> gdtr_b >> gdtr_l >> idtr_b >> idtr_l;
    iss >> std::hex >> ldtr_s >> ldtr_b >> ldtr_l >> ldtr_f;
    iss >> std::hex >> tr_s   >> tr_b   >> tr_l   >> tr_f;
    for (int i = 0; i < 6; ++i) iss >> std::hex >> ss[i] >> sb[i] >> sl[i] >> sf[i];
    iss >> std::dec >> n_ram_init >> n_ram_chk >> max_cyc;

    // Read RAM init pairs (on next line)
    if (n_ram_init > 0) {
      std::string rline;
      std::getline(std::cin, rline);
      std::istringstream riss(rline);
      for (uint32_t i = 0; i < n_ram_init; ++i) {
        uint32_t addr, val;
        riss >> std::hex >> addr >> val;
        if (addr < RAM_SZ) {
          mem[addr]    = static_cast<uint8_t>(val & 0xFF);
          shadow[addr] = static_cast<uint8_t>(val & 0xFF);
          dirty_addrs.push_back(addr);
        }
      }
    }

    // Read RAM check addresses (on next line)
    std::vector<uint32_t> chk_addrs(n_ram_chk);
    if (n_ram_chk > 0) {
      std::string cline;
      std::getline(std::cin, cline);
      std::istringstream ciss(cline);
      for (uint32_t i = 0; i < n_ram_chk; ++i) ciss >> std::hex >> chk_addrs[i];
    }

    // Drive DUT reset + architectural state injection
    dut->clk           = 0;
    dut->rst           = 1;
    dut->sys_mode      = 1;
    dut->ext_io_en     = 1;
    dut->ext_io_rdata  = 0xFFFFFFFFu;
    dut->ext_io_ack    = 1;
    dut->dbg_step_mode = to_halt ? 0 : 1;
    dut->entry_pc      = entry_eip;
    dut->init_gpr_en   = 1;
    dut->init_eax      = gpr[0];
    dut->init_ecx      = gpr[1];
    dut->init_edx      = gpr[2];
    dut->init_ebx      = gpr[3];
    dut->init_esp      = gpr[4];
    dut->init_ebp      = gpr[5];
    dut->init_esi      = gpr[6];
    dut->init_edi      = gpr[7];
    dut->init_cr0      = cr0;
    dut->init_cr3      = cr3;
    dut->init_eflags   = eflags;
    dut->init_gdtr_base= gdtr_b;
    dut->init_gdtr_lim = gdtr_l & 0xFFFFu;
    dut->init_idtr_base= idtr_b;
    dut->init_idtr_lim = idtr_l & 0xFFFFu;
    dut->init_ldtr_sel   = ldtr_s & 0xFFFFu;
    dut->init_ldtr_base  = ldtr_b;
    dut->init_ldtr_lim   = ldtr_l & 0xFFFFFu;
    dut->init_ldtr_flags = ldtr_f & 0xFFFFu;
    dut->init_tr_sel     = tr_s & 0xFFFFu;
    dut->init_tr_base    = tr_b;
    dut->init_tr_lim     = tr_l & 0xFFFFFu;
    dut->init_tr_flags   = tr_f & 0xFFFFu;
    for (int i = 0; i < 6; ++i) {
      dut->init_seg_sel[i]   = ss[i] & 0xFFFFu;
      dut->init_seg_base[i]  = sb[i];
      dut->init_seg_lim[i]   = sl[i] & 0xFFFFFu;
      dut->init_seg_flags[i] = sf[i] & 0xFFFFu;
    }
    dut->cfg_cs_d_mode = (sf[1] >> 7) & 1u;
    dut->cfg_ss_b_mode = (sf[2] >> 7) & 1u;
    dut->mem_ack       = 0;
    for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = 0;

    for (int i = 0; i < 3; ++i) {
      dut->clk = 0; dut->eval();
      dut->clk = 1; dut->eval();
    }
    dut->rst     = 0;
    dut->init_we = 1;
    dut->clk = 0; dut->eval();
    dut->clk = 1; dut->eval();
    dut->init_we = 0;

    bool     mem_busy   = false;
    bool     mem_is_w   = false;
    uint32_t mem_line   = 0;
    uint32_t mem_wbuf[8]= {0};
    bool     saw_fault  = false, last_flt = false;
    uint32_t fault_vec  = 0;
    uint32_t fault_err  = 0;
    int      how        = 0;                 // 1 done, 0 out of time, 2 stopped by an exception that cannot be delivered
    uint32_t asleep     = 0;

    for (uint32_t cyc = 0; cyc < max_cyc; ++cyc) {
      dut->mem_ack = 0;
      if (mem_busy) {
        uint64_t byte_addr = static_cast<uint64_t>(mem_line) << 5;
        if (byte_addr + 32ULL <= RAM_SZ) {
          if (mem_is_w) {
            std::memcpy(mem.data() + byte_addr, mem_wbuf, 32);
            for (uint32_t b = 0; b < 32; ++b) dirty_addrs.push_back(static_cast<uint32_t>(byte_addr + b));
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

      dut->clk = 0;
      dut->eval();

      bool req_now  = (dut->mem_req != 0);
      bool wr_now   = (dut->mem_wr != 0);
      uint32_t addr_now = dut->mem_addr;
      uint32_t wdata_now[8];
      for (int w = 0; w < 8; ++w) wdata_now[w] = dut->mem_wdata[w];

      // Capture coherent committed stores directly at L1D store-commit port!
      bool st_c_v      = (dut->dbg_st_commit_v != 0);
      uint32_t st_c_a  = dut->dbg_st_commit_addr & ~3u;
      uint32_t st_c_lo = dut->dbg_st_commit_wdata;
      uint32_t st_c_be = dut->dbg_st_commit_be;
      uint32_t st_c_hi = dut->dbg_st_commit_hi_wdata;
      uint32_t st_c_hb = dut->dbg_st_commit_hi_be;

      dut->clk = 1;
      dut->eval();

      if (st_c_v) {
        for (int b = 0; b < 4; ++b) {
          if ((st_c_be & (1u << b)) && (st_c_a + b < RAM_SZ)) {
            shadow[st_c_a + b] = static_cast<uint8_t>((st_c_lo >> (b * 8)) & 0xFFu);
            dirty_addrs.push_back(st_c_a + b);
          }
        }
        uint32_t ha = st_c_a + 4u;
        for (int b = 0; b < 4; ++b) {
          if ((st_c_hb & (1u << b)) && (ha + b < RAM_SZ)) {
            shadow[ha + b] = static_cast<uint8_t>((st_c_hi >> (b * 8)) & 0xFFu);
            dirty_addrs.push_back(ha + b);
          }
        }
      }

      if (mem_busy) {
        mem_busy = false;
      } else if (req_now) {
        mem_busy = true;
        mem_is_w = wr_now;
        mem_line = addr_now;
        for (int w = 0; w < 8; ++w) mem_wbuf[w] = wdata_now[w];
      }

      if (dut->dbg_sys_done) last_flt = dut->dbg_sys_faulted;
      if (dut->dbg_sys_done && dut->dbg_sys_faulted) {
        saw_fault = true;
        fault_vec = dut->dbg_sys_fault_vec;
        fault_err = dut->dbg_sys_fault_err;
      }

      if (dut->halted && last_flt) { how = 2; break; }
      if (to_halt) {
        asleep = (dut->dbg_sleeping && !mem_busy && dut->dbg_sq_empty) ? asleep + 1 : 0;
        if (asleep >= 2) { how = 1; break; }             // (twice: with TF = 1 HLT sleeps for one clock before the trap)
        continue;
      }
      if (dut->dbg_step_done && dut->dbg_sq_empty) {
        how = 1;
        break;
      }
      if (dut->halted && dut->dbg_sq_empty) {
        how = 1;
        break;
      }
    }

    // Emit single-line result:
    // RES <how it ended: 1, 0, 2> <fault> <fvec> <ferr> <eip> <eflags> <eax..edi> <cr0> <cpl> <6x seg sel base lim flags> <tr sel base lim flags> <ldtr sel base lim flags> <chk_bytes...>
    std::printf("RES %d %d %x %x %x %x %x %x %x %x %x %x %x %x %x %x",
                how, saw_fault ? 1 : 0, fault_vec, fault_err,
                to_halt ? dut->dbg_rob_head_pc : dut->dbg_last_ret_next_pc, dut->arch_eflags,
                dut->arch_eax, dut->arch_ecx, dut->arch_edx, dut->arch_ebx,
                dut->arch_esp, dut->arch_ebp, dut->arch_esi, dut->arch_edi,
                dut->arch_cr0, dut->arch_cpl);
    for (int i = 0; i < 6; ++i) {
      std::printf(" %x %x %x %x", dut->arch_seg_sel[i], dut->arch_seg_base[i],
                  dut->arch_seg_lim[i], dut->arch_seg_flags[i]);
    }
    std::printf(" %x %x %x %x %x %x %x %x",
                dut->arch_tr_sel, dut->arch_tr_base, dut->arch_tr_lim, dut->arch_tr_flags,
                dut->arch_ldtr_sel, dut->arch_ldtr_base, dut->arch_ldtr_lim, dut->arch_ldtr_flags);
    for (uint32_t a : chk_addrs) {
      std::printf(" %02x", (a < RAM_SZ) ? shadow[a] : 0);
    }
    std::printf("\n");
    std::fflush(stdout);
  }
  delete dut;
  return 0;
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);

  for (int i = 1; i < argc; ++i) {
    if (std::string(argv[i]) == "--pm-stdin") return run_pm_stdin(false);
    if (std::string(argv[i]) == "--pm-run") return run_pm_stdin(true);
  }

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
  bool     sys_mode_en = false, sys_faulted = false;
  bool     mmio_test_en = false;
  LfbCard  card;
  RepIoPort  riop;
  DmaMaster dma;
  bool     pipe_mem_en  = false;
  FILE*    st_log      = nullptr;
  uint32_t dump_addr   = 0;
  uint32_t dump_len    = 0;
  uint32_t dump2_addr  = 0, dump2_len = 0;       // (a second piece: --dump-mem2)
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
    } else if (a == "--sys-mode") {
      sys_mode_en = true;
    } else if (a == "--card" && i + 1 < argc) {   // a display card with frame buffer and drawing engine (lfb_card.h)
      card.init(std::stoull(argv[++i], nullptr, 10));
    } else if (a == "--card-noline") {            // ... without line reads: every read of the frame buffer is a device access
      card.line = false;
    } else if (a == "--dma" && i + 1 < argc) {    // a DMA master at work (rep_io_port.h)
      dma.mean = static_cast<uint32_t>(std::stoul(argv[++i], nullptr, 10));
    } else if (a == "--mmio-test") {
      mmio_test_en = true;
    } else if (a == "--pipe") {
      pipe_mem_en = true;
    } else if (a == "--st-log" && i + 1 < argc) {   // every committed store: cycle, address, byte enables, data
      st_log = std::fopen(argv[++i], "w");
    } else if (a == "--dump-mem" && i + 1 < argc) {
      std::string s = argv[++i];
      auto pos = s.find(':');
      if (pos != std::string::npos) {
        dump_addr = static_cast<uint32_t>(std::stoul(s.substr(0, pos), nullptr, 16));
        dump_len  = static_cast<uint32_t>(std::stoul(s.substr(pos + 1), nullptr, 10));
      }
    } else if (a == "--dump-mem2" && i + 1 < argc) {
      std::string s = argv[++i];
      auto pos = s.find(':');
      if (pos != std::string::npos) {
        dump2_addr = static_cast<uint32_t>(std::stoul(s.substr(0, pos), nullptr, 16));
        dump2_len  = static_cast<uint32_t>(std::stoul(s.substr(pos + 1), nullptr, 10));
      }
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

  // 64 MiB flat physical RAM (+ coherent store-commit shadow when dump_len > 0)
  std::vector<uint8_t> mem(64 * 1024 * 1024, 0);
  if (!load_file_to_mem(mem, bin_path, load_addr)) return 1;
  for (const auto& ef : extras) {
    if (!load_file_to_mem(mem, ef.path, ef.addr)) return 1;
  }
  std::vector<uint8_t> shadow;
  if (dump_len > 0) shadow = mem;

  FILE* tf = nullptr;
  if (trace_limit > 0) {
    tf = trace_file.empty() ? stdout : std::fopen(trace_file.c_str(), "w");
  }

  auto* dut = new Vx86_k62_top();
  zero_sys_inputs(dut);
  dut->clk           = 0;
  dut->rst           = 1;
  dut->sys_mode      = sys_mode_en ? 1 : 0;
  dut->ext_io_en     = sys_mode_en ? 1 : 0;
  dut->ext_io_ack    = 1;
  dut->ext_mmio_en   = (sys_mode_en && mmio_test_en) ? 1 : 0;
  dut->ext_mmio_ack  = 0;
  dut->ext_mmio_rdata = 0xFFFFFFFFu;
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
  dut->mem_pipe_en   = pipe_mem_en ? 1 : 0;
  dut->mem_cmd_ack   = 0;
  dut->mem_rd_valid  = 0;
  for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = 0;

  // Reset for 4 cycles
  for (int i = 0; i < 4; ++i) {
    dut->clk = 0; dut->eval();
    dut->clk = 1; dut->eval();
  }
  dut->rst = 0;

  if (sys_mode_en) {
    // Initialize clean x86 Real-Mode architectural state at configured seg_base[] (instead of 0xFFFF0000 ROM reset)
    dut->init_we         = 1;
    dut->init_gpr_en     = 0;
    dut->init_cr0        = 0x00000010u;
    dut->init_cr3        = 0;
    dut->init_eflags     = 0x00000002u;
    dut->init_gdtr_base  = 0;
    dut->init_gdtr_lim   = 0xFFFFu;
    dut->init_idtr_base  = 0;
    dut->init_idtr_lim   = 0x03FFu;
    for (int i = 0; i < 6; ++i) {
      dut->init_seg_sel[i]   = static_cast<uint16_t>((seg_base[i] >> 4) & 0xFFFFu);
      dut->init_seg_base[i]  = seg_base[i];
      dut->init_seg_lim[i]   = 0x0FFFFu;
      dut->init_seg_flags[i] = (i == 1) ? (cs_d_mode ? 0xB9A0u : 0xB920u)
                                        : (ss_b_mode && i == 2 ? 0x39A0u : 0x3920u);
    }
    dut->clk = 0; dut->eval();
    dut->clk = 1; dut->eval();
    dut->init_we = 0;
  }

  // Optional --sys-mode programmable I/O & IRQ/NMI/A20M test harness
  uint8_t  io_scratch[256] = {0};
  uint32_t io_fifo_cnt     = 0;
  uint32_t irq_delay_cfg   = 12;
  uint32_t irq_countdown   = 0;
  uint8_t  irq_pend_vec    = 0;
  bool     irq_active      = false;
  uint32_t nmi_countdown   = 0;
  uint32_t nmi_pulse_cnt   = 0;
  bool     a20m_state      = false;
  bool     sys_exit_req    = false;
  // Stateful read-sensitive MMIO test responder (--mmio-test, models S3 0xE100_BEE8)
  uint32_t mmio_sel        = 0;
  uint32_t mmio_rd_cnt     = 0;
  bool     mmio_busy       = false;
  uint32_t mmio_cnt        = 0;
  bool     mmio_is_w       = false;
  uint32_t mmio_a_lat      = 0;
  uint32_t mmio_wd_lat     = 0;
  uint32_t mmio_ack_q      = 0;
  uint32_t mmio_rdata_q    = 0xFFFFFFFFu;

  // Backing DDR4 latency state machine (legacy OR 4-entry pipelined MIG model w/ --pipe)
  bool     mem_busy = false;
  uint32_t mem_cnt  = 0;
  bool     mem_is_w = false;
  uint32_t mem_line = 0;
  uint32_t mem_wbuf[8] = {0};
  struct PipeRd {
    uint64_t ret_cyc;
    uint32_t data[8];
  };
  std::deque<PipeRd> pipe_rd_q;
  bool     pipe_cmd_ack_q = false;
  uint64_t pmu_l1d_miss = 0, pmu_hum_hit = 0, pmu_l2_miss = 0;
  uint64_t pmu_tlb_walk = 0, pmu_uc_hit = 0, pmu_flush = 0;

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
    dut->mem_ack      = 0;
    dut->mem_cmd_ack  = 0;
    dut->mem_rd_valid = 0;
    if (!pipe_mem_en) {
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
    } else {
      dut->mem_cmd_ack = pipe_cmd_ack_q ? 1 : 0;
      if (!pipe_rd_q.empty() && total_cycles >= pipe_rd_q.front().ret_cyc) {
        for (int w = 0; w < 8; ++w) dut->mem_rdata[w] = pipe_rd_q.front().data[w];
        dut->mem_rd_valid = 1;
      }
    }

    // Rising edge
    if (sys_mode_en) {
      dut->ext_intr     = irq_active ? 1 : 0;
      dut->ext_intr_vec = irq_pend_vec;
      dut->ext_nmi      = (nmi_pulse_cnt > 0) ? 1 : 0;
      dut->ext_a20m     = a20m_state ? 1 : 0;
      dut->ext_io_ack   = 1;
      if (mmio_test_en) {
        dut->ext_mmio_ack   = mmio_ack_q;
        dut->ext_mmio_rdata = mmio_rdata_q;
      }
      if (card.on) card.drive(dut);
      if (dma.mean) dma.drive(dut);
    }
    dut->clk = 0;
    dut->eval();

    bool pipe_accepted = false;
    if (pipe_mem_en && dut->mem_req && !pipe_cmd_ack_q) {
      if (dut->mem_wr || pipe_rd_q.size() < 4) {
        pipe_accepted = true;
      }
    }

    if (sys_mode_en) {
      if (dut->ext_io_rd) {
        uint16_t p = dut->ext_io_port;
        uint32_t v = 0xFFFFFFFFu;
        if (p >= 0x80 && p <= 0x8F) {
          uint32_t b0 = io_scratch[(p + 0) & 0xFF];
          uint32_t b1 = io_scratch[(p + 1) & 0xFF];
          uint32_t b2 = io_scratch[(p + 2) & 0xFF];
          uint32_t b3 = io_scratch[(p + 3) & 0xFF];
          v = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
        } else if (p == 0x94) {
          v = 0x1000u + io_fifo_cnt;
        } else if (p == 0xF2) {
          v = a20m_state ? 1u : 0u;
        }
        if (card.on && card.io_mine(p)) {
          if (card.io_ok()) v = (p == 0x304) ? card.rd32(0x48) : card.io_rd(p); else dut->ext_io_ack = 0;
        }
        if (RepIoPort::mine(p)) { v = riop.rd(p); dut->ext_io_ack = riop.ok(p); }
        dut->ext_io_rdata = v;
        dut->eval();
      } else if (dut->ext_io_wr && RepIoPort::mine(dut->ext_io_port) && !riop.ok(dut->ext_io_port)) {
        dut->ext_io_ack = 0;
        dut->eval();
      } else if (dut->ext_io_wr && card.on && card.io_mine(dut->ext_io_port) && !card.io_ok()) {
        dut->ext_io_ack = 0;
        dut->eval();
      }
    }

    // Latch new external memory request & coherent store-commit observed before posedge
    bool req_now = (dut->mem_req != 0);
    bool wr_now  = (dut->mem_wr != 0);
    uint32_t addr_now = dut->mem_addr;
    uint32_t wdata_now[8];
    for (int w = 0; w < 8; ++w) wdata_now[w] = dut->mem_wdata[w];
    bool     io_rd_now    = sys_mode_en && (dut->ext_io_rd != 0);
    bool     io_wr_now    = sys_mode_en && (dut->ext_io_wr != 0);
    uint16_t io_port_now  = dut->ext_io_port;
    uint8_t  io_width_now = dut->ext_io_width;
    uint32_t io_wdata_now = dut->ext_io_wdata;
    bool     mmio_req_now = (sys_mode_en && mmio_test_en) && (dut->ext_mmio_req != 0);
    bool     mmio_wr_now  = (dut->ext_mmio_wr != 0);
    uint32_t mmio_a_now   = dut->ext_mmio_addr;
    uint32_t mmio_wd_now  = dut->ext_mmio_wdata;
    bool     st_c_v       = (dump_len > 0 || st_log) && (dut->dbg_st_commit_v != 0);
    uint32_t st_c_a       = dut->dbg_st_commit_addr & ~3u;
    uint32_t st_c_lo      = dut->dbg_st_commit_wdata;
    uint32_t st_c_be      = dut->dbg_st_commit_be;
    uint32_t st_c_hi      = dut->dbg_st_commit_hi_wdata;
    uint32_t st_c_hb      = dut->dbg_st_commit_hi_be;

    bool io_ack_now = dut->ext_io_ack != 0, dma_ack_now = dut->dma_ack != 0;
    uint32_t dma_rd_now = dut->dma_rdata;
    const bool vd_v = dut->ext_vd_v != 0; const uint32_t vd_hi = dut->ext_vd_addr_hi;
    struct { bool pv, pw, pe, rq, mq, mw; uint32_t pa, pd, line, row, ma, md; uint8_t pbe, mbe; } cn = { dut->ext_lfb_v != 0, dut->ext_lfb_win != 0, dut->ext_lfb_eng != 0, dut->ext_lfb_rreq != 0, dut->ext_mmio_req != 0, dut->ext_mmio_wr != 0,
      dut->ext_lfb_addr, dut->ext_lfb_wdata, dut->ext_lfb_rline, dut->ext_lfb_rrow, dut->ext_mmio_addr, dut->ext_mmio_wdata, (uint8_t)dut->ext_lfb_be, (uint8_t)dut->ext_mmio_be };

    dut->clk = 1;
    dut->eval();
    total_cycles++;
    if (sys_mode_en) riop.edge(io_rd_now, io_wr_now, io_port_now, io_width_now, io_wdata_now, io_ack_now);
    if (dma.mean) dma.edge(dma_ack_now, dma_rd_now);
    if (card.on) {
      if (io_ack_now && card.io_mine(io_port_now)) {
        if (io_rd_now) card.io_rd(io_port_now);                // (the side effect of the read)
        if (io_wr_now) card.io_wr(io_port_now, io_wdata_now);
      }
      card.step(cn.pv, cn.pw, cn.pe, cn.pa, cn.pd, cn.pbe, cn.rq, cn.line, cn.row, cn.mq, cn.mw, cn.ma, cn.md, cn.mbe, vd_v, vd_hi);
    }
    if (dut->pmu_l1d_miss_cyc)  pmu_l1d_miss++;
    if (dut->pmu_hum_hit)       pmu_hum_hit++;
    if (dut->pmu_l2_miss_cyc)   pmu_l2_miss++;
    if (dut->pmu_tlb_walk_busy) pmu_tlb_walk++;
    if (dut->pmu_uc_hit_cyc)    pmu_uc_hit++;
    if (dut->pmu_flush_cyc)     pmu_flush++;

    if (st_c_v && st_log)
      std::fprintf(st_log, "%llu %08x %x%x %08x %08x\n", (unsigned long long)total_cycles, st_c_a, st_c_hb, st_c_be, st_c_lo, st_c_hi);
    if (st_c_v) {
      for (int b = 0; b < 4; ++b) {
        if ((st_c_be & (1u << b)) && (st_c_a + b < shadow.size()))
          shadow[st_c_a + b] = static_cast<uint8_t>((st_c_lo >> (b * 8)) & 0xFFu);
      }
      uint32_t ha = st_c_a + 4u;
      for (int b = 0; b < 4; ++b) {
        if ((st_c_hb & (1u << b)) && (ha + b < shadow.size()))
          shadow[ha + b] = static_cast<uint8_t>((st_c_hi >> (b * 8)) & 0xFFu);
      }
    }

    if (sys_mode_en) {
      if (dut->ext_inta) irq_active = false;
      if (irq_countdown > 0) {
        if (--irq_countdown == 0) irq_active = true;
      }
      if (nmi_pulse_cnt > 0) nmi_pulse_cnt--;
      if (nmi_countdown > 0) {
        if (--nmi_countdown == 0) nmi_pulse_cnt = 2;
      }
      if (io_rd_now && io_port_now == 0x94) {
        io_fifo_cnt++;
      }
      if (io_wr_now) {
        if (io_port_now == 0x94) {
          io_fifo_cnt = io_wdata_now & 0xFFFFu;
        } else if (io_port_now >= 0x80 && io_port_now <= 0x8F) {
          int nb = (io_width_now == 0) ? 1 : (io_width_now == 1) ? 2 : 4;
          for (int b = 0; b < nb; ++b)
            io_scratch[(io_port_now + b) & 0xFF] = static_cast<uint8_t>((io_wdata_now >> (b * 8)) & 0xFFu);
        } else if (io_port_now == 0xF0) {
          irq_pend_vec  = static_cast<uint8_t>(io_wdata_now & 0xFFu);
          irq_countdown = (irq_delay_cfg == 0) ? 1 : irq_delay_cfg;
        } else if (io_port_now == 0xF1) {
          nmi_countdown = (irq_delay_cfg == 0) ? 1 : irq_delay_cfg;
        } else if (io_port_now == 0xF2) {
          a20m_state = ((io_wdata_now & 1u) != 0);
        } else if (io_port_now == 0xF3) {
          irq_delay_cfg = io_wdata_now & 0xFFu;
        } else if (io_port_now == 0xF4) {
          sys_exit_req = true;
        }
      }
      if (mmio_test_en) {
        bool ack_was = (mmio_ack_q != 0);
        mmio_ack_q = 0;
        if (mmio_busy) {
          if (mmio_cnt == 1) {
            mmio_busy = false;
            mmio_cnt  = 0;
            mmio_ack_q = 1;
            if (mmio_is_w) {
              if (mmio_a_lat == 0xE100BEE8u) mmio_sel = mmio_wd_lat & 0xFu;
              mmio_rdata_q = 0;
            } else {
              if (mmio_a_lat == 0xE100BEE8u) {
                mmio_rdata_q = 0xE000u | (mmio_sel & 0xFu);
                mmio_sel     = (mmio_sel + 1u) & 0xFu;
                mmio_rd_cnt++;
              } else if (mmio_a_lat == 0xE100BEECu) {
                mmio_rdata_q = mmio_rd_cnt;
              } else {
                mmio_rdata_q = 0xDEADBEEFu;
              }
            }
          } else {
            mmio_cnt--;
          }
        } else if (mmio_req_now && !ack_was) {
          mmio_busy   = true;
          mmio_cnt    = 3;
          mmio_is_w   = mmio_wr_now;
          mmio_a_lat  = mmio_a_now;
          mmio_wd_lat = mmio_wd_now;
        }
      }
    }

    // Advance backing RAM FSM
    if (!pipe_mem_en) {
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
    } else {
      pipe_cmd_ack_q = false;
      if (dut->mem_rd_valid && !pipe_rd_q.empty()) {
        pipe_rd_q.pop_front();
      }
      if (pipe_accepted) {
        pipe_cmd_ack_q = true;
        uint64_t byte_addr = static_cast<uint64_t>(addr_now) << 5;
        if (wr_now) {
          if (byte_addr + 32ULL <= mem.size())
            std::memcpy(mem.data() + byte_addr, wdata_now, 32);
        } else {
          PipeRd pr{};
          uint64_t target = total_cycles + ddr_lat;
          if (!pipe_rd_q.empty() && target < pipe_rd_q.back().ret_cyc + 4)
            target = pipe_rd_q.back().ret_cyc + 4;
          pr.ret_cyc = target;
          if (byte_addr + 32ULL <= mem.size())
            std::memcpy(pr.data, mem.data() + byte_addr, 32);
          else
            std::memset(pr.data, 0, 32);
          pipe_rd_q.push_back(pr);
        }
      }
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

    // Deadlock watchdog (no retired uops for 50,000 cycles, and no answer from a port: a block of REP INS / OUTS is one uop for up to 4,096 of them)
    if (dut->cnt_retired_uops != last_ret_cnt || (io_ack_now && (io_rd_now || io_wr_now))) {      // (without an access the acknowledge is 1)
      last_ret_cnt = dut->cnt_retired_uops;
      last_ret_cyc = total_cycles;
    } else if (total_cycles - last_ret_cyc > 50000) {
      deadlock = true;
      break;
    }

    if (dut->dbg_sys_done) sys_faulted = dut->dbg_sys_faulted;
    if (dut->halted || (sys_exit_req && dut->dbg_sq_empty)) break;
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
  bool shutdown = dut->halted && sys_faulted && !sys_exit_req;                 // halted by an exception that could not be delivered, not by HLT
  bool clean_halt = !shutdown && ((dut->halted != 0) || sys_exit_req);
  std::printf("STATUS=%s CYCLES=%u INSNS=%u UOPS=%u IPC=%.4f UPC=%.4f\n",
              clean_halt ? "HALT" : shutdown ? "SHUTDOWN" : (deadlock ? "DEADLOCK" : "TIMEOUT"),
              cyc, insns, uops, ipc, upc);
  if (card.on) card.report();
  if (riop.n || riop.wn) std::printf("REPIO reads=%u writes=%u sum=%08x\n", riop.n, riop.wn, riop.sum);
  if (dma.mean) std::printf("DMA n=%llu bad=%llu maxwait=%u\n", (unsigned long long)dma.cnt, (unsigned long long)dma.bad, dma.maxwait);
  std::printf("REGS eax=%08x ecx=%08x edx=%08x ebx=%08x esp=%08x ebp=%08x esi=%08x edi=%08x\n",
              dut->arch_eax, dut->arch_ecx, dut->arch_edx, dut->arch_ebx,
              dut->arch_esp, dut->arch_ebp, dut->arch_esi, dut->arch_edi);
  if (sys_mode_en) {
    std::printf("SYS cr0=%08x eflags=%08x cpl=%u gdtr=%08x:%04x idtr=%08x:%04x\n",
                dut->arch_cr0, dut->arch_eflags, dut->arch_cpl,
                dut->arch_gdtr_base, dut->arch_gdtr_lim,
                dut->arch_idtr_base, dut->arch_idtr_lim);
  }
  for (int k = 0; k < 2; ++k) {
    uint32_t da = k ? dump2_addr : dump_addr, dl = k ? dump2_len : dump_len;
    if (dl == 0 || shadow.empty()) continue;
    std::printf("MEM %08x:", da);
    for (uint32_t i = 0; i < dl; ++i) {
      uint32_t a = da + i;
      std::printf(" %02x", (a < shadow.size()) ? shadow[a] : 0);
    }
    std::printf("\n");
  }
  std::printf("BRANCHES=%u MISP=%u (%.2f%%) FP_OPS=%u SQ_FWD=%u\n",
              dut->cnt_branches, dut->cnt_mispredicts, misp_pct,
              dut->cnt_fp_ops, dut->cnt_sq_forwards);
  std::printf("CACHE L1I=%u/%u L1D_LD=%u/%u L1D_ST=%u/%u L2=%u/%u (hits/misses)\n",
              dut->cnt_l1i_hits, dut->cnt_l1i_misses,
              dut->cnt_l1d_ld_hits, dut->cnt_l1d_ld_misses,
              dut->cnt_l1d_st_hits, dut->cnt_l1d_st_misses,
              dut->cnt_l2_hits, dut->cnt_l2_misses);
  std::printf("PMU L1DM=%llu HUM=%llu L2M=%llu TLBW=%llu UCH=%llu FLUSH=%llu\n",
              static_cast<unsigned long long>(pmu_l1d_miss),
              static_cast<unsigned long long>(pmu_hum_hit),
              static_cast<unsigned long long>(pmu_l2_miss),
              static_cast<unsigned long long>(pmu_tlb_walk),
              static_cast<unsigned long long>(pmu_uc_hit),
              static_cast<unsigned long long>(pmu_flush));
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

  int rc = clean_halt ? 0 : shutdown ? 3 : 2;
  delete dut;
  return rc;
}
