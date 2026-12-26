(() => {
  const I18N = {
    en: {
      page_title: "ku5p-x86 — v6.4 3-Wide OoO i686 + Dual-Issue ext80 x87 Standalone PC SoC for XCKU5P",
      nav_silicon: "Live Silicon",
      nav_arch: "Architecture",
      nav_bench: "Benchmarks",
      nav_fpga: "XCKU5P & Timing",
      nav_era: "Iso-Freq Era",
      nav_verify: "Verification",
      eyebrow: "v6.4 Live Silicon · ATK-KU5 @ 160.000 MHz (WNS +0.000 ns) · Win98 SE & 6 Classic Games · 192.20 MHz Core OOC",
      hero_title: "Clean-Slate 3-Wide Out-of-Order i686 + Dual-Issue ext80 x87 PC SoC for XCKU5P",
      hero_sub: "Complete standalone Windows 98 SE PC SoC running live on physical AMD/Xilinx Kintex UltraScale+ (XCKU5P) silicon at 160.000 MHz with ZERO -2I 100 °C timing violations (WNS +0.000 ns, 162,304 LUTs / 74.81%, -30,803 LUTs vs v6.3!): 8,192-entry 32 MiB L2 S-TLB + dual-pipe speculative D-TLB refill, 4-stream signed-stride L2 prefetcher + 4-in-flight DDR4 pipeline, zero-flush PUSHFD/POPFD/Sreg/RDTSC + livelock-proof REP Trip-Count Predictor, and S3 Trio64V+ 64-bit streaming ColorFill (443.6–470.8 MB/s) & 3.67× funnel-shifted VRAM BitBLT (204.53 MB/s).",
      cta_silicon: "Live Silicon Showcase",
      cta_arch: "Explore v6.4 SoC & Core",
      cta_fpga: "160 MHz Timing & Resources",
      cta_bench: "19-Benchmark Explorer",
      cta_repo: "View on GitHub ↗",
      kpi_soc_lbl: "Live PC SoC (v6.4)",
      kpi_soc_sub: "WNS +0.000 ns · 162,304 LUTs (74.8%)",
      kpi_ram_lbl: "S3 64b VRAM BitBLT",
      kpi_ram_sub: "3.67× vs v6.3 · LFB 304.4 MB/s",
      kpi_s3_lbl: "S3 Trio64V+ HAL",
      kpi_s3_sub: "10/10 PASS · 217.0k ch/s",
      kpi_sc_lbl: "StarCraft 336-Entity",
      kpi_sc_sub: "1.044 IPC · 167.0 MIPS · peak 34",
      kpi_fmax_lbl: "StarCraft 10-Base",
      kpi_fmax_sub: "1× peak 41 · x16 0.851 IPC (136 MIPS)",
      kpi_fuzz_lbl: "Live Hardware PMU",
      kpi_fuzz_sub: "Flush 1.25–1.58% · 3.65M/s HUM",
      notice_html: "<strong>Engineering Honesty &amp; Verification Scope:</strong> <strong>Section 00 &amp; Section 03 (v6.4)</strong> report live physical-silicon measurements captured directly from the <strong>160.000 MHz ALIENTEK ATK-KU5</strong> (<code>xcku5p-ffvb676-2-i</code>, Vivado 2025.2, integer <code>1500 MHz</code> VCO; <strong><code>-2I 100 °C / 0.825V</code> industrial slow-corner 100% CLOSED: <code>WNS=+0.000 ns</code>, <code>TNS=0.000 ns</code>, <code>WHS=+0.004 ns</code>, <code>0</code> DRC, <code>0</code> Latches</strong>, <code>162,304</code> LUTs / <code>74.81%</code>, all 555 DDR4 CDC endpoints <code>+1.367/+1.359 ns</code> &amp; 6 Gray-pointer <code>set_bus_skew ≤0.886 ns</code> met). <strong>Sections 02 &amp; 04</strong> preserve the <code>v5.6</code> OOC bare-core benchmark baseline (Verilator 5.054 cycles × <code>192.20 MHz</code> OOC Fmax; <code>coremark_algo</code> is a clean-room kernel).",
      sil_tag: "00 / Live Physical Silicon (v6.4 @ 160.000 MHz, WNS +0.000 ns)",
      sil_h2: "Standalone Windows 98 SE PC SoC on Physical ATK-KU5 FPGA",
      sil_p: "Every screenshot and metric below was captured directly from the live 160.000 MHz ATK-KU5 framebuffer and JTAG USER4 Bank 5 + Bank 6 Hardware PMU telemetry. v6.4 delivers three waves of microarchitectural throughput upgrades while cutting -30,803 LUTs (89.01% → 74.81%) and closing full -2I 100 °C industrial timing at 160.000 MHz (+15.24 MHz slow-corner Fmax): pushing MASS200 336-entity combat +15.7% to 24.87 fps (sustained 1.044 IPC / 167.0 MIPS, peak 34 fps), LONG.REP x16 +9.0% to 0.851 IPC / 136.2 MIPS, and S3 DDRAW VRAM BitBLT 3.67× to 204.53 MB/s!",
      shot_win98: "<strong>Win98 SE 800×600 16-bit</strong> — ~12–15s cold boot @ 160.00 MHz (WNS +0.000 ns), 60.73 Hz S3 inside 720p60 HDMI, PCF8563 RTC",
      shot_i686: "<strong>Native Win32 i686 Proof</strong> — 24/24 FCOMI/FCMOVcc PASS @ 160.00 MHz, CPUID EDX=0x0000A119 + CR4.PGE",
      shot_mass200: "<strong>StarCraft MASS200 (336 Entities)</strong> — 24.87 fps avg (peak 34 fps), 1.044 IPC / 167.0 MIPS (+15.7% vs v6.3, ~10× v6.0!)",
      shot_long: "<strong>StarCraft 10-Base Late Game (LONG.REP)</strong> — 34.78 fps @ 1× (peak 41), x16 0.851 IPC / 136.2 MIPS (peak 39, L2_DDR4 2.6%)",
      shot_s3bench: "<strong>Win98 S3BENCH.EXE 10/10 PASS</strong> — 443.6–470.8 MB/s ColorFill, 204.53 MB/s 3.67× VRAM Blt, 304.41 MB/s 64b WC LFB!",
      shot_wc2: "<strong>WarCraft II: Tides of Darkness</strong> — Smooth SVGA gameplay + SB16/OPL3 HDMI audio running live on ATK-KU5",
      compat_title: "Real-World Software & 6 Classic Games Verified Live on Physical XCKU5P Silicon",
      compat_tags: "<span class='game-pill game-pill-em'>Microsoft Windows 98 SE</span><span class='game-pill game-pill-em'>StarCraft: Brood War</span><span class='game-pill'>WarCraft II</span><span class='game-pill'>WarCraft I</span><span class='game-pill'>Command &amp; Conquer: Red Alert</span><span class='game-pill'>Diablo I</span><span class='game-pill'>KKND</span><span class='game-pill'>Chinese Paladin 1 (仙剑 1)</span><span class='game-pill'>ScanDisk / DirectDraw HAL</span>",
      shot_profile_mini: "<strong>1995 SciTech PROFILE.EXE</strong><br>104.4 MB/s STOSD · 5,753 ln/s · Click to zoom",
      cap_sil_evo: "Real-silicon progression (v6.0 → v6.4): StarCraft MASS200 FPS/IPC (~10×), S3 Trio64V+ 64-bit 2D bandwidth (up to 3.67×), and -30.8K LUT diet achieving 160.00 MHz -2I 100 °C closure.",
      pmu_tag: "LIVE JTAG USER4 HARDWARE PMU (BANK 5 + BANK 6)",
      pmu_h3: "Data-Driven Silicon Telemetry: How Bank 5 & Bank 6 Guided v6.2 → v6.4",
      pmu_p: "Non-intrusive BSCANE2 USER4 hardware counters sample real-time IPC, cache/DDR4 stalls, TLB page-table walks, Uop Cache hit rate, L1D Hit-Under-Miss rate, and a 7-way mutually exclusive pipeline flush breakdown directly on running Windows 98 games.",
      sil_th_item: "Hardware Metric",
      sil_th_v60: "v6.0 (122.92 MHz)",
      sil_th_v61: "v6.1 (138.28 MHz)",
      sil_th_v62: "v6.2 (147.50 MHz)",
      sil_th_v63: "v6.3 (160.00 MHz)",
      sil_th_v64: "v6.4 (160.00 MHz)",
      sil_th_gain: "Real-Silicon Gain",
      arch_tag: "01 / Full PC SoC & Core Microarchitecture",
      arch_h2: "v6.4 Standalone PC SoC + 3-Wide Superscalar OoO i686 & ext80 x87 Core",
      arch_p: "Engineered natively for UltraScale+ BRAM/URAM/LUTRAM/DSP48E2 primitives — spanning a full 3-wide OoO i686/x87 CPU core, 8K-entry L2 S-TLB, 1 MiB URAM L2, DDR4 async-CDC bridge, S3 Trio64V+ 2D GPU, 720p60 HDMI + SB16/OPL3, PC/AT chipset, Gigabit RGMII UDP Disk/HID, and JTAG PMU.",
      fig_soc_btn: "v6.4 Full Standalone PC SoC + Core",
      fig_core_btn: "v5.6 Bare-Core Pipeline Detail",
      arch_loc_chips: "<span class='stat-chip'>22 Core SV Modules (32,594 LOC)</span><span class='stat-chip'>71 SoC HDL Files (21,853 LOC)</span><span class='stat-chip'>Total: 93 Files · 54,447 LOC</span>",
      cap_soc_uarch: "Complete v6.4 standalone PC SoC & 3-wide OoO i686/x87 core: 162,304 LUTs (74.81%), 418 BRAM, 64/64 URAM, 71 DSP, closed at 160.000 MHz (-2I 100 °C, WNS +0.000 ns).",
      cap_core_uarch: "Detailed v5.6 bare-core pipeline diagram: 7 split 8-entry issue queues, 2-cycle speculative wakeup cancel, 192.20 MHz OOC sign-off.",
      zoom_hint: "Click to enlarge",
      bench_tag: "02 / Core Benchmarks & IPC Parity",
      bench_h2: "19-Workload Bare-Core Progression (v4.9 → v5.6) & v6.4 IPC Parity",
      bench_p: "All 19 bare-metal workloads verified with bit-exact EBX checksums at ddr_lat=25. Real throughput reflects IPC × verified Vivado 2025.2 Post-Route OOC Fmax (v4.9: 187.90 MHz → v5.6: 192.20 MHz, +69.3% geomean real gain).",
      v64_parity_html: "<strong>v6.4 Full-System Core Regression Parity:</strong> Even after integrating full protected-mode/V86 system control, 2-level paging, 8K S-TLB, exact SMC bitmap, and physical-synthesis LUT reductions, <strong><code>v6.4</code> matches/exceeds <code>v5.6</code> core IPC</strong> — achieving <strong><code>4-Bench nbench INT Geomean IPC = 1.9264</code></strong> (<code>3.71×</code> vs baseline, Cycle Speedup <code>3.72×</code>), plus <code>[W24] 2-way MLP = 2.68×</code> (up from <code>2.09×</code> in v6.3) and <code>6MiB_TLB = 24,839c</code>.",
      cap_bench: "Left: 12-hour bare-core real wall-clock throughput gains (v4.9 → v5.6). Right: iso-frequency per-GHz positioning vs historical & modern x86 CPUs.",
      f_all: "All 19",
      f_int: "nbench INT",
      f_mem: "nbench MEM",
      f_fp: "nbench FP",
      f_std: "Dhry / CM / C-Ray",
      m_real: "Real Speedup (@Fmax)",
      m_ipc: "v5.6 IPC",
      m_cyc: "Cycle Speedup",
      th_bench: "Benchmark",
      th_cat: "Category",
      th_v49: "v4.9 Cyc",
      th_v56: "v5.6 Cyc",
      th_ipc: "v5.6 IPC",
      th_misp: "Misp%",
      th_real: "Real Gain (v5.6/v4.9)",
      th_vis: "Visual",
      fpga_tag: "03 / XCKU5P Physical Implementation & Timing Closure",
      fpga_h2: "v6.4 Zero-Violation 160.000 MHz Full PC SoC & v5.6 192.20 MHz OOC Die Floorplan",
      fpga_p: "Physical synthesis combines aggressive RTL area/logic-depth surgery with Vivado 2025.2 placement awareness: v6.4 shrinks the entire Windows 98 PC SoC by -30,803 LUTs (89.01% → 74.81%) to close -2I 100 °C at 160.000 MHz with WNS +0.000 ns, while the bare-core OOC 8-Pblock floorplan closes at 192.20 MHz across all 16 clock regions.",
      res_tag: "v6.4 FULL PC SoC POST-ROUTE SIGN-OFF (synth/reports/v6.4_pc_soc/)",
      res_h3: "xcku5p-ffvb676-2-i · Vivado 2025.2 · -2I 100 °C / 0.825V Slow-Corner CLOSED",
      hier_title: "Interactive Hierarchical Resource Breakdown (route_hier.rpt — 162,304 Total LUTs)",
      hm_lut: "Sort by LUTs",
      hm_ff: "FFs",
      hm_bram: "BRAM",
      hm_uram: "URAM",
      hm_dsp: "DSP",
      h_th_mod: "Module / Subsystem",
      h_th_dom: "Domain",
      h_th_bar: "Chip Share",
      cap_floor: "v5.6 OOC bare-core 8-Pblock die placement from synth/k62_ku5p_pblocks.xdc (7 top-level + nested X1Y2 ALU0).",
      cap_conv: "Bare-core post-route Fmax trajectory (v4.3 → v5.6 @ 192.20 MHz) and 4-module 1 ps balance.",
      lesson1_t: "1. AreaOptimized_high Escapes GCB Routing Cliff",
      lesson1_p: "Switching v6.4 full-SoC synthesis to AreaOptimized_high -no_timing_driven + opt_design ExploreArea + AltSpreadLogic_high eliminated Vivado's fetch_decode__GCB bloat and [Route 35-447] congestion cliff — cutting -30,803 LUTs (74.81%) and boosting -2I 100 °C Fmax by +15.24 MHz to 160.000 MHz (WNS +0.000 ns).",
      lesson2_t: "2. 4-Bank RAM32M16 Uop Queue & Pure-FF LSU",
      lesson2_p: "Moving uq[0:15] to 4-bank RAM32M16 LUTRAM with pre-registered uq_ra0..3_q, compacting aux_q (16→8), removing agu_st_valid from sq_xpage/alloc into pure-FF viol_chk_*_q, and preserving 1-LUT (* keep *) dep_zero cut thousands of LUTs with zero IPC loss (1.9264 nbench INT).",
      lesson3_t: "3. Multi-Domain DDR4 CDC & 1500 MHz Integer VCO",
      lesson3_p: "4-entry full-duplex async FIFO decouples 160.000 MHz CPU/SoC from 300 MHz DDR4 MIG UI clock. All 555 CDC endpoints pass with +1.367/+1.359 ns slack and all 6 Gray-pointer set_bus_skew constraints pass at ≤0.886 ns (≥+1.114 ns margin).",
      lesson4_t: "4. S3 px16/pitch Local Registering & Dual-Port URAM",
      lesson4_p: "Locally registering quasi-static px16/pitch inside s3_accel.sv shaved -1.17 ns off the s3_cr → DSP48E2 → VRAM write-enable critical path, enabling 64-bit streaming ColorFill (470.8 MB/s) & 3.67× funnel-shifted BitBLT (204.5 MB/s) at 160 MHz.",
      lesson5_t: "5. 2-Cycle Speculative Wakeup Cancel & Spec Replay",
      lesson5_p: "ld_s2_cancel_q decouples all 7 issue queues from late L1D misses while preserving 1-cycle Load→ALU→ALU wakeup. Dual-pipe spec_ld_q/spec_st_q uses 0-CE payload capture & pure-FF replay muxes to eliminate D-TLB miss flushes at 160 MHz.",
      lesson6_t: "6. OOC 8-Pblock Die Floorplan (192.20 MHz)",
      lesson6_p: "For bare-core OOC sign-off, pinning 32 URAM288s onto X2Y0:X2Y1 and nesting pblock_alu0 in X1Y2 abutting u_bpu & u_fe cut 1.15 ns cross-die redirect wires, balancing u_be, u_fe, u_lsu, and u_l1d within 1 ps at 192.20 MHz.",
      era_tag: "04 / Iso-Frequency Context",
      era_h2: "How Does ku5p-x86 Compare Per-MHz Against Intel & AMD CPUs?",
      era_p: "An honest apples-to-apples positioning of both our bare-core scalar IPC and live 160 MHz Windows 98 / S3 PC silicon against landmark x86 architectures across eras.",
      era_c1_t: "1997–2000: AMD K6-2 & Pentium III",
      era_c1_p: "ku5p-x86 leads decisively per clock: 2.38× INT & 2.84× FP vs AMD K6-2, and ~1.3×–1.8× vs Pentium III (which had 2-wide ALU, 1-issue x87, 40 ROB, and simple 2-level BPU). C-Ray 800×600 completes in 10.91s vs Pentium MMX 166 (21.4s) & K6-2 400 (~15s).",
      era_c2_t: "2001–2005: Athlon XP (K7) / K8 (32-Bit)",
      era_c2_p: "On compact scalar 32-bit workloads, ku5p-x86 (10.20 INT/GHz, 12.19 FP/GHz, 1.99 DMIPS/MHz, 2.014 IPC on CoreMark-Algo) lands squarely in the Athlon XP / early 32-bit Athlon 64 iso-frequency efficiency bracket.",
      era_c4_t: "Live 160 MHz ATK-KU5 vs Late-1990s Win98 Gaming PC",
      era_c4_p: "At 160.000 MHz on real silicon, sustained 1.044 IPC (167.0 MIPS) in 336-entity StarCraft combat matches a ~233–300 MHz Pentium II / K6-2 desktop, while our 64-bit URAM S3 Trio64V+ (470.8 MB/s ColorFill, 204.5 MB/s VRAM Blt, 304.4 MB/s LFB) outperforms a real 1995 PCI S3 Trio64V+ (~80–120 MB/s) by 3–4×!",
      era_c3_t: "2021–2025: Zen 4–5 & Raptor/Lion Cove",
      era_c3_p: "Modern flagships lead ~2.2×–3.2× per clock on compact scalar code (and 3×–4.5× on large OS/SPEC workloads via 480–576 ROB, 3–4× Load/cyc, huge L3) — plus 25–30× higher clock (5–6 GHz) and 10–30× AVX-512 SIMD throughput.",
      ver_tag: "05 / 6-Tier Verification Pyramid & Quick Start",
      ver_h2: "Zero-Regression Verification Gate & One-Command Reproduction",
      ver_p: "The repository is 100% self-contained. Every v6.4 architectural and physical-synthesis change passed all 6 verification tiers — from zero-warning lint & CDC audit through 6,100 86Box hardware cases, Unicorn bit-exact fuzzing, and live ATK-KU5 silicon.",
      v1_t: "1. Lint & Module UTs (UT0–UT7)",
      v1_p: "Verilator 5.054 -Wall (0 warnings) + UT0 (53 ASYNC_REG CDC audit), UT2/UT2b coupled 4-in-flight L2+DDR4 pipeline, UT3 GbE UDP, UT4 HDMI/Audio, UT5 PCF8563 RTC & ATA/IDE.",
      v2_t: "2. Win98 & i686 Suite (W1–W26)",
      v2_p: "26/26 PASS standard OS/i686 UTs: protected mode, paging, CR4.PSE/PGE, exact SMC, paged 4× REP #PF, [W24] MLP=2.68× & 6MiB_TLB=24,839c, [W26] Zero-Flush + REP predictor + ScanDisk D5.",
      v3_t: "3. IBM PC/AT & S3 Chipset (9/9)",
      v3_p: "9/9 PASS standalone SoC chipset tests: dual 8259 PIC, 8254 PIT, 8237 DMA, 8042 PS/2, MC146818 CMOS, ATA/IDE, and bit-exact S3 64-bit WC LFB / ColorFill / funnel-shifted BitBLT.",
      v4_t: "4. 86Box 80386 & Core Conf",
      v4_p: "122/122 files (6,100/6,100 cases) 86Box PM/V86/paging hardware validation suite + 42/42 corner-case conformance runs (split CF rollback, FLDCW 4 rounding modes, delayed store alias).",
      v5_t: "5. Unicorn 2.1.4 Fuzz & Perf Gate",
      v5_p: "151/151 fast (137,547 insns) & 459/459 full (419,114 dynamic x86/x87 insns) checked bit-exact vs Unicorn 2.1.4 + 14 single-factor probes + 4-Bench nbench INT Geomean IPC = 1.9264.",
      v6_t: "6. Live ATK-KU5 Silicon & PMU",
      v6_p: "160.000 MHz (-2I 100 °C WNS +0.000 ns) real Win98 SE, I686W98 24/24, S3BENCH 10/10, PROFILE.EXE, StarCraft MASS200 & LONG.REP, WarCraft I/II, Red Alert, Diablo, KKND, PAL1.",
      cmd_sim_tab: "Simulation & Regression Gate",
      cmd_fpga_tab: "ATK-KU5 FPGA Build, Flash & JTAG PMU",
      copy: "Copy",
      copied: "Copied!",
      footer_l: "ku5p-x86 v6.4 — Clean-slate SystemVerilog i686 + ext80 x87 Standalone PC SoC for XCKU5P · MIT License",
      footer_r: "Physical Silicon: ATK-KU5 @ 160.000 MHz (WNS +0.000 ns) · Sim: Verilator 5.054 + Unicorn 2.1.4 · STA: Vivado 2025.2"
    },
    zh: {
      page_title: "ku5p-x86 — v6.4 面向 XCKU5P 的 3 发射乱序标准 i686 + 双发射 ext80 x87 独立 PC SoC",
      nav_silicon: "实体板实测",
      nav_arch: "微架构与 SoC",
      nav_bench: "性能基准",
      nav_fpga: "KU5P 物理实现",
      nav_era: "同频对比",
      nav_verify: "验证与复现",
      eyebrow: "v6.4 实体板实测 · ATK-KU5 @ 160.000 MHz (WNS +0.000 ns) · Win98 SE 与 6 款经典游戏 · 裸核 OOC 192.20 MHz",
      hero_title: "面向 XCKU5P 的从零重写 3 发射乱序标准 i686 + 双发射真 80 位 x87 独立 PC SoC",
      hero_sub: "在实体 AMD/Xilinx Kintex UltraScale+ (XCKU5P) 开发板上以 160.000 MHz 工业慢角零违例闭合（WNS +0.000 ns、仅 162,304 LUT / 74.81%，较 v6.3 猛砍 -30,803 LUT！）实板运行 Windows 98 SE 与六款经典游戏：集成 8,192 项 32 MiB L2 S-TLB + 双通道无冲刷推测性 D-TLB 回填、4 流有符号步长 L2 预取 + 4 路并发 DDR4 流水、零刷新 PUSHFD/POPFD/Sreg/RDTSC + 防活锁 REP 行程预测器，以及 S3 Trio64V+ 64-bit 流式纯色填充（443.6–470.8 MB/s）与 3.67× 桶形移位显存 BitBLT（204.53 MB/s）！",
      cta_silicon: "实体板实测展示",
      cta_arch: "探索 v6.4 SoC 与微架构",
      cta_fpga: "160 MHz 时序与资源剖析",
      cta_bench: "19 项基准交互表",
      cta_repo: "访问 GitHub 仓库 ↗",
      kpi_soc_lbl: "实体 PC SoC (v6.4)",
      kpi_soc_sub: "WNS +0.000 ns · 162,304 LUT (74.8%)",
      kpi_ram_lbl: "S3 64b 显存 BitBLT",
      kpi_ram_sub: "较 v6.3 3.67× · LFB 304.4 MB/s",
      kpi_s3_lbl: "S3 Trio64V+ 2D",
      kpi_s3_sub: "10/10 全过 · 文字 21.7 万字/秒",
      kpi_sc_lbl: "星际 336 实体大战",
      kpi_sc_sub: "IPC 1.044 · 167.0 MIPS · 峰 34 fps",
      kpi_fmax_lbl: "星际 10 矿大后期",
      kpi_fmax_sub: "1× 峰 41 · x16 IPC 0.851 (136 MIPS)",
      kpi_fuzz_lbl: "实板硬件 PMU",
      kpi_fuzz_sub: "Flush 1.25–1.58% · HUM 365 万/秒",
      notice_html: "<strong>诚实验证口径声明：</strong><strong>第 00 节与第 03 节（v6.4）</strong>全部画面、PMU 与时序数据均直接采自 <strong>160.000 MHz 实体 ATK-KU5 开发板</strong>（<code>xcku5p-ffvb676-2-i</code>，Vivado 2025.2，整数 <code>1500 MHz</code> VCO；<strong><code>-2I 100 °C / 0.825V</code> 工业慢角 100% 零违例闭合：<code>WNS=+0.000 ns</code>、<code>TNS=0.000 ns</code>、<code>WHS=+0.004 ns</code>、0 DRC、0 Latch</strong>，仅占 <code>162,304</code> LUT / <code>74.81%</code>，全部 555 条 DDR4 CDC <code>+1.367/+1.359 ns</code> 与 6 组格雷码 <code>set_bus_skew ≤0.886 ns</code> 签收）；<strong>第 02 与 04 节</strong>保留 <code>v5.6</code> 裸核 OOC 基准（Verilator 5.054 周期 × <code>192.20 MHz</code>，<code>coremark_algo</code> 为洁净室算法内核）。",
      sil_tag: "00 / 实体板实测（v6.4 @ 160.000 MHz，WNS +0.000 ns）",
      sil_h2: "ATK-KU5 实体板独立运行 Windows 98 SE 与六款经典游戏",
      sil_p: "以下全部画面与性能指标均直接采自 160.000 MHz ATK-KU5 实时帧缓冲与 JTAG USER4 Bank 5 + Bank 6 硬件 PMU 遥测。v6.4 在猛砍 -30,803 LUT（89.01% → 74.81%）并在 -2I 100 °C 工业慢角零违例闭合 160.000 MHz（慢角 Fmax 跃升 +15.24 MHz）的同时，落盘三波次吞吐升级：星际 MASS200 336 实体大决战同频再涨 +15.7% 至 24.87 fps（稳超 1.044 IPC / 167.0 MIPS，峰 34 fps），10 矿大后期 x16 IPC 飙升 +9.0% 至 0.851 / 136.2 MIPS，S3 显存间 BitBLT 暴涨 3.67× 至 204.53 MB/s！",
      shot_win98: "<strong>Win98 SE 800×600 16-bit</strong> — 160.00 MHz (WNS +0.000 ns) ~12–15 秒冷启，60.73 Hz S3 与硬件 PCF8563 RTC",
      shot_i686: "<strong>原生 Win32 i686 实板验证</strong> — 160.00 MHz 下 24/24 FCOMI/FCMOVcc 全过，CPUID EDX=0x0000A119 + CR4.PGE",
      shot_mass200: "<strong>星际争霸 MASS200（336 实体大决战）</strong> — 均帧 24.87 fps（峰 34 fps）、IPC 1.044 / 167.0 MIPS（+15.7% vs v6.3，~10× v6.0！）",
      shot_long: "<strong>星际争霸 10 矿大后期（LONG.REP）</strong> — 1× 稳跑 34.78 fps（峰 41），x16 达 0.851 IPC / 136.2 MIPS（峰 39，L2_DDR4 2.6%）",
      shot_s3bench: "<strong>Win98 S3BENCH.EXE 10/10 全过</strong> — ColorFill 443.6–470.8 MB/s，VRAM Blt 204.53 MB/s（3.67×！），64b WC LFB 304.41 MB/s",
      shot_wc2: "<strong>魔兽争霸 II：黑潮</strong> — ATK-KU5 实体板流畅运行 SVGA 实战与 SB16/OPL3 HDMI 音频输出",
      compat_title: "ATK-KU5 实体板实测通过的操作系统与六款经典游戏（Win98 SE + DOS/VESA + DirectDraw + SB16/OPL3）",
      compat_tags: "<span class='game-pill game-pill-em'>Microsoft Windows 98 SE</span><span class='game-pill game-pill-em'>星际争霸：母巢之战</span><span class='game-pill'>魔兽争霸 II</span><span class='game-pill'>魔兽争霸 I</span><span class='game-pill'>红色警戒</span><span class='game-pill'>暗黑破坏神 I</span><span class='game-pill'>KKND 绝地风暴</span><span class='game-pill'>仙剑奇侠传 1</span><span class='game-pill'>ScanDisk / DirectDraw HAL</span>",
      shot_profile_mini: "<strong>1995 SciTech PROFILE.EXE</strong><br>RAM STOSD 104.4 MB/s · 5,753 线/秒 · 点击放大",
      cap_sil_evo: "实板性能与资源演进（v6.0 → v6.4）：星际 MASS200 帧率/IPC（~10×）、S3 Trio64V+ 64 位 2D 带宽（最高 3.67×），以及猛砍 -30.8K LUT 实现 160.00 MHz 工业慢角零违例闭合。",
      pmu_tag: "实板 JTAG USER4 硬件 PMU（BANK 5 + BANK 6）",
      pmu_h3: "数据驱动的芯片级调优：Bank 5 与 Bank 6 硬件计数器如何指导 v6.2 → v6.4",
      pmu_p: "零侵入式 BSCANE2 USER4 硬件性能计数器在真实运行 Win98 与星际争霸时实时采样 IPC、L1D/L2→DDR4 停顿、TLB 查表开销、Uop Cache 命中率、L1D 缺失下命中 (HUM) 及 7 类互斥流水线刷新分布，精准定位每一处实机瓶颈。",
      sil_th_item: "实板测试项目",
      sil_th_v60: "v6.0 (122.92 MHz)",
      sil_th_v61: "v6.1 (138.28 MHz)",
      sil_th_v62: "v6.2 (147.50 MHz)",
      sil_th_v63: "v6.3 (160.00 MHz)",
      sil_th_v64: "v6.4 (160.00 MHz)",
      sil_th_gain: "实板提升",
      arch_tag: "01 / 整机 PC SoC 与核心微架构",
      arch_h2: "v6.4 独立 PC SoC + 3 发射乱序标准 i686 与双发射 ext80 x87 核心",
      arch_p: "不照搬 ASIC 微架构，而是针对 UltraScale+ BRAM/URAM/LUTRAM/DSP48E2 原语从零定制整套系统 —— 涵盖 3 发射乱序 i686/x87 CPU 核、8K 项 L2 S-TLB、1 MiB URAM L2、DDR4 异步跨时钟桥、S3 Trio64V+ 2D 显卡、720p60 HDMI + SB16/OPL3 声卡、PC/AT 芯片组、千兆 RGMII UDP 虚拟盘/键鼠与 JTAG PMU。",
      fig_soc_btn: "v6.4 整机独立 PC SoC + 核心全景图",
      fig_core_btn: "v5.6 裸核流水线细节图",
      arch_loc_chips: "<span class='stat-chip'>22 个核心 SV 模块（32,594 行）</span><span class='stat-chip'>71 个 SoC HDL 文件（21,853 行）</span><span class='stat-chip'>总计：93 文件 · 54,447 行</span>",
      cap_soc_uarch: "v6.4 完整独立 PC SoC 与 3 发射乱序 i686/x87 核心架构：162,304 LUT（74.81%）、418 BRAM、64/64 URAM、71 DSP，-2I 100 °C 160.000 MHz 零违例签收（WNS +0.000 ns）。",
      cap_core_uarch: "v5.6 裸核详细流水线图：7 个 8 项分裂发射队列、2 周期投机唤醒取消机制，OOC 192.20 MHz 签收。",
      zoom_hint: "点击放大高清图",
      bench_tag: "02 / 裸核基准与 v6.4 IPC 对齐",
      bench_h2: "19 项裸核编译基准演进（v4.9 → v5.6）与 v6.4 IPC 回归校验",
      bench_p: "全部 19 项裸机载荷在 ddr_lat=25 下通过 EBX 哈希比特精确校验。真实吞吐由 IPC × Vivado 2025.2 OOC 后布线主频换算（v4.9: 187.90 MHz → v5.6: 192.20 MHz，19 项几何平均净增 +69.3%）。",
      v64_parity_html: "<strong>v6.4 完整系统核心 IPC 零退化校验：</strong>即便集成了完整保护模式/V86 系统控制、二级分页 MMU、8K S-TLB、精确 SMC 位图与物理综合 LUT 大瘦身，<strong><code>v6.4</code> 仍完全持平并超越 <code>v5.6</code> 裸核 IPC</strong> —— 实测 <strong><code>4 项 nbench INT 几何平均 IPC = 1.9264</code></strong>（较基线 <code>3.71×</code>、周期提速 <code>3.72×</code>），同时 <code>[W24] 双路访存并行 MLP = 2.68×</code>（v6.3 为 <code>2.09×</code>）、<code>6MiB_TLB = 24,839c</code>。",
      cap_bench: "左图：12 小时裸核优化前后真实壁钟吞吐提升（v4.9 → v5.6）。右图：换算每 GHz 后与历代高出货量 Intel/AMD 架构的同频定位。",
      f_all: "全部 19 项",
      f_int: "nbench INT",
      f_mem: "nbench MEM",
      f_fp: "nbench FP",
      f_std: "Dhry / CM / C-Ray",
      m_real: "真实加速比 (@Fmax)",
      m_ipc: "v5.6 IPC",
      m_cyc: "同频周期加速比",
      th_bench: "基准名称",
      th_cat: "分类",
      th_v49: "v4.9 周期",
      th_v56: "v5.6 周期",
      th_ipc: "v5.6 IPC",
      th_misp: "误预测率",
      th_real: "真实吞吐增益 (v5.6/v4.9)",
      th_vis: "可视化对比",
      fpga_tag: "03 / XCKU5P 芯片物理实现与时序收敛",
      fpga_h2: "v6.4 零违例 160.000 MHz 整机 PC SoC 与 v5.6 192.20 MHz 裸核物理规划",
      fpga_p: "将 RTL 面积/逻辑级数外科手术与 Vivado 2025.2 物理感知综合深度结合：v6.4 在全片整机 Win98 PC SoC 下猛砍 -30,803 LUT（89.01% → 74.81%）并在 -2I 100 °C 慢角以 WNS +0.000 ns 零违例闭合 160.000 MHz；裸核 OOC 8-Pblock 方案则在全片 16 个时钟区域收官于 192.20 MHz。",
      res_tag: "v6.4 整机 PC SoC 后布线签收（synth/reports/v6.4_pc_soc/）",
      res_h3: "xcku5p-ffvb676-2-i · Vivado 2025.2 · -2I 100 °C / 0.825V 工业慢角零违例闭合",
      hier_title: "交互式层级资源剖析（route_hier.rpt — 全片总计 162,304 LUT）",
      hm_lut: "按 LUT 排序",
      hm_ff: "寄存器 FF",
      hm_bram: "BRAM",
      hm_uram: "URAM",
      hm_dsp: "DSP",
      h_th_mod: "模块 / 子系统",
      h_th_dom: "所属域",
      h_th_bar: "全片占比",
      cap_floor: "v5.6 裸核 OOC 严格对应 synth/k62_ku5p_pblocks.xdc 的 8-Pblock 芯片规划（7 顶层 + X1Y2 嵌套 ALU0）。",
      cap_conv: "裸核跨版本后布线 Fmax 收敛曲线（v4.3 → v5.6 @ 192.20 MHz）及四大核心模块 1 ps 均衡。",
      lesson1_t: "1. AreaOptimized_high 逃离 GCB 拥塞悬崖",
      lesson1_p: "将 v6.4 整机综合切换为 AreaOptimized_high -no_timing_driven + opt_design ExploreArea + AltSpreadLogic_high，彻底消除 Vivado fetch_decode__GCB 膨胀与 [Route 35-447] 布线拥塞 —— 狂砍 -30,803 LUT（降至 74.81%），工业慢角 Fmax 跃升 +15.24 MHz 至 160.000 MHz（WNS +0.000 ns）。",
      lesson2_t: "2. 4-Bank RAM32M16 微操作队列与纯 FF LSU",
      lesson2_p: "将 uq[0:15] 迁入 4-Bank RAM32M16 LUTRAM 并预寄存读址 uq_ra0..3_q、精简 aux_q (16→8)、将 sq_xpage/alloc 移入纯 FF 流水 viol_chk_*_q 并以 1-LUT (* keep *) 守住 dep_zero 零拍唤醒 —— 省下数千 LUT 且零 IPC 损失（nbench INT 1.9264）。",
      lesson3_t: "3. 多时钟域 DDR4 异步 CDC 与 1500 MHz 整数 VCO",
      lesson3_p: "4 项全双工异步 FIFO 将 160.000 MHz SoC 域与 300 MHz DDR4 MIG UI 域彻底解耦。全部 555 条 CDC 终点裕量达 +1.367/+1.359 ns，全部 6 组格雷码 set_bus_skew 实测 ≤0.886 ns（裕量 ≥+1.114 ns）。",
      lesson4_t: "4. S3 px16/pitch 本地寄存与双口 URAM 流式引擎",
      lesson4_p: "在 s3_accel.sv 内本地寄存准静态 px16/pitch，一举从 s3_cr → DSP48E2 → 显存写使能关键路径砍掉 -1.17 ns，支撑 160 MHz 下 64-bit 流式 ColorFill（470.8 MB/s）与 3.67× 桶形移位 BitBLT（204.5 MB/s）。",
      lesson5_t: "5. 2 周期投机唤醒取消与无 CE 推测重放",
      lesson5_p: "ld_s2_cancel_q 将 7 路 IQ 从慢速 L1D 缺失解耦并保留 1 拍 Load→ALU→ALU 唤醒；双通道 spec_ld_q/spec_st_q 采用 0-CE 载荷锁存与纯 FF 重放选通，160 MHz 下彻底消除 D-TLB 缺失刷新。",
      lesson6_t: "6. 裸核 OOC 8-Pblock 芯片规划（192.20 MHz）",
      lesson6_p: "裸核 OOC 将 32 块 URAM288 精准钉在 X2Y0:X2Y1，并在 X1Y2 嵌套 pblock_alu0 紧贴 u_bpu 与 u_fe 斩断 1.15 ns 跨区重定向长线，使 u_be/u_fe/u_lsu/u_l1d 误差收敛在 1 ps 内（192.20 MHz）。",
      era_tag: "04 / 同频横向定位",
      era_h2: "换算同频率后，与历代主力 Intel / AMD 单核差距有多大？",
      era_p: "透明、不掺水分地将裸核标量 IPC 与 160 MHz 实体板 Win98/S3 体验放进 x86 历史坐标系中对比，清晰拆解频率、缓存与指令集差异。",
      era_c1_t: "1997–2000：AMD K6-2 与 Pentium III",
      era_c1_p: "同频全面反超：每 MHz 整数达 K6-2 的 2.38×、浮点达 2.84×，超越 Pentium III 约 1.3×–1.8×（PIII 仅双 ALU、单发射 x87、40 ROB 与简单二级预测器）。C-Ray 800×600 仅 10.91 秒，快于 Pentium MMX 166 (21.4s) 与 K6-2 400 (~15s)。",
      era_c2_t: "2001–2005：Athlon XP (K7) / 32 位 K8",
      era_c2_p: "在纯 32 位标量紧凑内核上，ku5p-x86（10.20 INT/GHz、12.19 FP/GHz、1.99 DMIPS/MHz、CoreMark-Algo 2.014 IPC）同频效率已落入 Athlon XP / 早期 32 位 Athlon 64 区间。",
      era_c4_t: "160 MHz 实体 ATK-KU5 vs 90 年代末 Win98 游戏主机",
      era_c4_p: "实体板 160.000 MHz 下，星际 336 实体决战稳超 1.044 IPC（167.0 MIPS），实际算力媲美 ~233–300 MHz Pentium II / K6-2 整机；而片上 64-bit URAM S3 Trio64V+（470.8 MB/s ColorFill、204.5 MB/s 显存 BitBLT、304.4 MB/s LFB）更是 1995 年原版 PCI 实体显卡（~80–120 MB/s）的 3–4 倍！",
      era_c3_t: "2021–2025：Zen 4–5 与 13–15 代酷睿",
      era_c3_p: "当代旗舰同频在紧凑标量内核上领先约 2.2×–3.2×（大型 OS/SPEC 下凭借 480–576 ROB、3–4 Load/拍、巨型 L3 领先 3×–4.5×），外加 25–30× 频率差（5–6 GHz）与 10–30× AVX-512 向量加速。",
      ver_tag: "05 / 六级防退化验证金字塔与一键复现",
      ver_h2: "全栈零退化验证门禁与开箱即用构建命令",
      ver_p: "仓库完全自包含。v6.4 每一项架构与物理综合改动均 100% 通过全部 6 级验证门禁 —— 从零告警 Lint 与 CDC 审计、6,100 例 86Box 硬件保护模式、Unicorn 逐位随机 Fuzz，到实体 ATK-KU5 上电长跑。",
      v1_t: "1. Lint 与模块单测 (UT0–UT7)",
      v1_p: "Verilator 5.054 -Wall 零告警 + UT0（53 处 ASYNC_REG CDC 审计）、UT2/UT2b 4 路并发 L2+DDR4 耦合压测、UT3 千兆 UDP、UT4 HDMI/音频、UT5 PCF8563 RTC 与 ATA/IDE。",
      v2_t: "2. Win98 与 i686 标准套 (W1–W26)",
      v2_p: "26/26 全过标准系统回归：保护模式、二级分页、CR4.PSE/PGE、精确 SMC、分页 4× REP 缺页、[W24] MLP=2.68× & 6MiB_TLB=24,839c、[W26] 零刷新 + REP 预测器 + ScanDisk D5 防活锁。",
      v3_t: "3. IBM PC/AT 与 S3 芯片组 (9/9)",
      v3_p: "9/9 全过独立 SoC 芯片组单测：双 8259 PIC、8254 PIT、8237 DMA、8042 PS/2、MC146818 CMOS、ATA/IDE，以及 S3 64-bit WC LFB / ColorFill / 桶形移位 BitBLT 逐像素校验。",
      v4_t: "4. 86Box 80386 与核心一致性",
      v4_p: "122/122 文件（6,100/6,100 用例）86Box 保护模式/V86/分页硬件验证套 + 42/42 边界险境一致性（独立 CF 回滚、FLDCW 4 种舍入、延迟 Store 别名消歧）。",
      v5_t: "5. Unicorn 2.1.4 Fuzz 与性能门禁",
      v5_p: "151/151 快速（137,547 条指令）与 459/459 全量（419,114 条动态 x86/x87 指令）与 Unicorn 2.1.4 逐位对齐 + 14 项单因子微探针 + 4 项 nbench INT 几何平均 IPC = 1.9264。",
      v6_t: "6. ATK-KU5 实体板与硬件 PMU",
      v6_p: "160.000 MHz（-2I 100 °C WNS +0.000 ns）实机 Win98 SE、I686W98 24/24、S3BENCH 10/10、PROFILE.EXE、星际 MASS200 与 LONG.REP、魔兽 I/II、红警、暗黑 1、KKND、仙剑 1。",
      cmd_sim_tab: "仿真编译与回归验证",
      cmd_fpga_tab: "ATK-KU5 FPGA 构建、烧录与 JTAG PMU",
      copy: "复制",
      copied: "已复制",
      footer_l: "ku5p-x86 v6.4 — 面向 XCKU5P 的从零重写 SystemVerilog 标准 i686 + ext80 x87 独立 PC SoC · MIT 许可",
      footer_r: "实体板：ATK-KU5 @ 160.000 MHz (WNS +0.000 ns) · 仿真：Verilator 5.054 + Unicorn 2.1.4 · 时序：Vivado 2025.2"
    }
  };

  // Live JTAG USER4 Bank 5 + Bank 6 Hardware PMU datasets (exact v6.4 live silicon captures)
  const PMU_DATA = [
    {
      id: "mass200",
      label: { en: "StarCraft MASS200 (336-Entity)", zh: "星际 MASS200（336 实体决战）" },
      kpis: [
        { k: { en: "Avg / Peak FPS", zh: "均帧 / 峰帧" }, v: "24.87 / 34", s: { en: "+15.7% vs v6.3 (~10× v6.0)", zh: "较 v6.3 +15.7% (~10× v6.0)" }, cls: "c-emerald" },
        { k: { en: "Sustained IPC", zh: "实板持续 IPC" }, v: "1.044 IPC", s: { en: "166.97 MIPS @ 160 MHz", zh: "166.97 MIPS @ 160 MHz" }, cls: "c-emerald" },
        { k: { en: "L1D Miss / L2→DDR4", zh: "L1D 缺失 / DDR4" }, v: "6.1% / 3.0%", s: { en: "-23% vs v6.3 (7.9% / 3.9%)", zh: "较 v6.3 均降 -23%" }, cls: "c-cyan" },
        { k: { en: "TLB Page Walk", zh: "TLB 查表开销" }, v: "0.8%", s: { en: "Was 10.3% in v6.2 (-92%!)", zh: "v6.2 曾高达 10.3% (-92%!)" }, cls: "c-teal" },
        { k: { en: "Uop Cache Hit", zh: "Uop Cache 命中" }, v: "57.2%", s: { en: "Up from 38.6% in v6.2", zh: "较 v6.2 (38.6%) 大涨" }, cls: "c-purple" },
        { k: { en: "Total Flush / HUM", zh: "总刷新 / L1D HUM" }, v: "1.58% / 1.36M", s: { en: "Flush cut 4.0% → 1.58%", zh: "总刷新 4.0% → 1.58%" }, cls: "c-amber" }
      ],
      flushTitle: { en: "Bank-6 (0x55A6) 7-Way Mutually-Exclusive Flush Anatomy — MASS200 Climax (15.28s)", zh: "Bank-6 (0x55A6) 7 类互斥流水线刷新分布 —— MASS200 15.28 秒决战高潮" },
      flushTotal: "Total Flush = 1.58% of cycles",
      segs: [
        { key: "cond", label: { en: "Cond Branch", zh: "条件分支" }, pct: 80.2, color: "#38bdf8" },
        { key: "mmu",  label: { en: "MMU/Walk",    zh: "MMU 查表" }, pct: 11.9, color: "#a855f7" },
        { key: "sys",  label: { en: "System/IRQ",  zh: "系统/中断" }, pct: 3.2,  color: "#fbbf24" },
        { key: "rep",  label: { en: "REP Tail",    zh: "REP 串操作" }, pct: 2.4,  color: "#34d399" },
        { key: "ret",  label: { en: "RET/RAS",     zh: "RET 返回" }, pct: 1.3,  color: "#2dd4bf" },
        { key: "ind",  label: { en: "Indirect",    zh: "间接跳转" }, pct: 0.6,  color: "#fb7185" },
        { key: "viol", label: { en: "Mem Viol",    zh: "访存违例" }, pct: 0.4,  color: "#94a3b8" }
      ],
      note: {
        en: "Engineering insight: After 8K S-TLB + dual-pipe spec refill crushed TLB_walk to 0.8%, zero-flush PUSHFD/POPFD/Sreg/RDTSC cut sys to 3.2%, and the 16-entry REP Trip-Count Predictor cut rep to 2.4%, 80.2% of remaining flushes are irreducible data-dependent conditional branches — proving the core is now genuinely execution-bound at >1.044 IPC!",
        zh: "工程洞察：在 8K S-TLB + 双通道推测回填将 TLB_walk 压至 0.8%、零刷新系统指令将 sys 压至 3.2%、16 项 REP 预测器将 rep 压至 2.4% 后，剩余刷新的 80.2% 均为纯数据相关条件分支 —— 证明芯片已在 Win98 336 单位实战中真正达成 >1.044 IPC 执行受限态！"
      }
    },
    {
      id: "long_x16",
      label: { en: "LONG.REP 10-Base (x16 Stress)", zh: "LONG.REP 10 矿大后期（x16 满压）" },
      kpis: [
        { k: { en: "Avg / Peak FPS", zh: "均帧 / 峰帧" }, v: "25.7 / 39", s: { en: "10-base PvZ x16 sim speed", zh: "10 矿大战 x16 满载快进" }, cls: "c-emerald" },
        { k: { en: "Sustained IPC", zh: "实板持续 IPC" }, v: "0.851 IPC", s: { en: "136.23 MIPS (+9.0% vs v6.3!)", zh: "136.23 MIPS (较 v6.3 +9.0%!)" }, cls: "c-emerald" },
        { k: { en: "L1D Miss / L2→DDR4", zh: "L1D 缺失 / DDR4" }, v: "11.3% / 2.6%", s: { en: "L1Dm -22% vs v6.3 (14.5%)", zh: "L1D 缺失较 v6.3 降 -22%" }, cls: "c-cyan" },
        { k: { en: "TLB Page Walk", zh: "TLB 查表开销" }, v: "1.5%", s: { en: "Was 13.7% in v6.2 (-89%!)", zh: "v6.2 曾高达 13.7% (-89%!)" }, cls: "c-teal" },
        { k: { en: "Uop Cache Hit", zh: "Uop Cache 命中" }, v: "44.4%", s: { en: "Large AI/pathing footprint", zh: "大代码足迹寻路 AI" }, cls: "c-purple" },
        { k: { en: "Total Flush / HUM", zh: "总刷新 / L1D HUM" }, v: "1.35% / 3.65M", s: { en: "3.65M L1D HUM hits/sec!", zh: "每秒 365 万次缺失下命中！" }, cls: "c-amber" }
      ],
      flushTitle: { en: "Bank-6 (0x55A6) 7-Way Flush Anatomy — LONG.REP x16 (10-Base Late Game)", zh: "Bank-6 (0x55A6) 7 类互斥流水线刷新分布 —— LONG.REP x16 10 矿大后期" },
      flushTotal: "Total Flush = 1.35% of cycles",
      segs: [
        { key: "cond", label: { en: "Cond Branch", zh: "条件分支" }, pct: 67.8, color: "#38bdf8" },
        { key: "mmu",  label: { en: "MMU/Walk",    zh: "MMU 查表" }, pct: 23.2, color: "#a855f7" },
        { key: "ind",  label: { en: "Indirect",    zh: "间接跳转" }, pct: 3.0,  color: "#fb7185" },
        { key: "sys",  label: { en: "System/IRQ",  zh: "系统/中断" }, pct: 2.5,  color: "#fbbf24" },
        { key: "ret",  label: { en: "RET/RAS",     zh: "RET 返回" }, pct: 1.4,  color: "#2dd4bf" },
        { key: "rep",  label: { en: "REP Tail",    zh: "REP 串操作" }, pct: 1.4,  color: "#34d399" },
        { key: "viol", label: { en: "Mem Viol",    zh: "访存违例" }, pct: 0.6,  color: "#94a3b8" }
      ],
      note: {
        en: "Engineering insight: On a massive 10-base late-game memory footprint, our 4-stream signed-stride L2 prefetcher + 4-in-flight DDR4 pipeline + 3.65M/s non-blocking L1D HUM hold L2→DDR4 stalls to just 2.6%, driving an iso-160 MHz +9.0% IPC leap (0.781 → 0.851) over v6.3 and +31.7% over v6.2.",
        zh: "工程洞察：面对 10 矿超大后期寻路工作集，4 流有符号步长 L2 预取 + 4 路并发 DDR4 流水 + 每秒 365 万次非阻塞 L1D HUM 将 DDR4 停顿死死压在 2.6%，在同频 160 MHz 下驱动 IPC 较 v6.3 再涨 +9.0%（较 v6.2 暴涨 +31.7%）。"
      }
    },
    {
      id: "long_1x",
      label: { en: "LONG.REP 1× (Real-Time Play)", zh: "LONG.REP 1×（正常倍速实战）" },
      kpis: [
        { k: { en: "Avg / Peak FPS", zh: "均帧 / 峰帧" }, v: "34.78 / 41", s: { en: "Locked at StarCraft Fastest cap", zh: "满跑星际 Fastest 引擎上限" }, cls: "c-emerald" },
        { k: { en: "Active MIPS / IPC", zh: "实时 MIPS / IPC" }, v: "89.54 MIPS", s: { en: "0.559 IPC (engine idle headroom)", zh: "0.559 IPC（充沛空闲算力）" }, cls: "c-cyan" },
        { k: { en: "TLB Page Walk", zh: "TLB 查表开销" }, v: "2.2%", s: { en: "8K S-TLB + CR4.PGE active", zh: "8K S-TLB + CR4.PGE 生效" }, cls: "c-teal" },
        { k: { en: "Total Flush Rate", zh: "总流水线刷新率" }, v: "1.25%", s: { en: "Lowest flush rate in v6.x", zh: "v6.x 实板最低刷新率" }, cls: "c-purple" },
        { k: { en: "Replay Timestamp", zh: "录像实战节点" }, v: "29:35", s: { en: "10-base PvZ main base view", zh: "10 矿 PvZ 主基地大视野" }, cls: "c-amber" },
        { k: { en: "Output Display", zh: "HDMI 视频输出" }, v: "60.73 Hz", s: { en: "S3 16bpp inside 1280×720p60", zh: "S3 16bpp 封装 1280×720p60" }, cls: "c-cyan" }
      ],
      flushTitle: { en: "Real-Time Playability Margin — LONG.REP 1× Fastest Speed (v6.0 → v6.4)", zh: "正常倍速实玩裕量演进 —— LONG.REP 1× Fastest（v6.0 → v6.4）" },
      flushTotal: "v6.4: 34.78 fps avg · peak 41 fps · Flush 1.25%",
      segs: [
        { key: "active", label: { en: "Game Logic + S3 Render (Active)", zh: "游戏逻辑 + S3 渲染（活跃）" }, pct: 55.9, color: "#34d399" },
        { key: "idle",   label: { en: "CPU Headroom / Frame-Pacing Idle", zh: "CPU 富余算力 / 帧率同步空闲" }, pct: 44.1, color: "#334155" }
      ],
      note: {
        en: "At standard 1× Fastest game speed on a 29:35 10-base late-game map, ku5p-x86 v6.4 comfortably hits StarCraft's frame-pacing ceiling (35–41 fps) with ~44% spare CPU headroom — a night-and-day leap from v6.0's 11–20 fps.",
        zh: "在 29:35 的 10 矿大后期地图正常 1× Fastest 速度下，ku5p-x86 v6.4 轻松触顶星际争霸引擎帧率上限（35–41 fps），且仍留有约 44% 富余 CPU 算力，较初代 v6.0（11–20 fps）实现脱胎换骨。"
      }
    }
  ];

  // 8 upgraded v6.4 Subsystem Tabs (exact routed metrics from synth/reports/v6.4_pc_soc/route_hier.rpt)
  const SUBSYSTEMS = [
    {
      id: "fe",
      label: { en: "Frontend, UC & REP", zh: "前端、UC 与 REP 预测" },
      title: { en: "64 KiB 4-Way L1I + 4-Wide Uop Cache + 4-Bank LUTRAM UQ + 16-Entry REP Predictor", zh: "64 KiB 4 路 L1I + 4 宽微操作缓存 + 4-Bank LUTRAM 队列 + 16 项 REP 预测器" },
      desc: {
        en: "Streams up to 4 pre-decoded uops/cycle from the 1,024-entry BRAM Uop Cache (57.2% live StarCraft hit rate), backed by a 64 KiB 4-way L1I with a 3×32K×1 exact physical evicted-code SMC bitmap, a compact 4-bank RAM32M16 LUTRAM Uop Queue, and a livelock-proof 16-entry REP Trip-Count Predictor.",
        zh: "1,024 项 4 路 BRAM 微操作缓存每拍直供多达 4 条预译码微操作（实板星际命中率 57.2%），后端衔接 64 KiB 4 路 L1I、3×32K×1 精确驱逐代码页 SMC 位图、4-Bank RAM32M16 LUTRAM 微操作队列与 16 项防活锁 REP 行程预测器。"
      },
      bullets: {
        en: [
          "64 KiB 4-way L1I (16 RAMB36 + 4 RAMB18) + 3× 32,768×1 BRAM exact 4 KiB evicted-code page bitmap (zero false SMC wipes)",
          "Uop Cache, FTB & RAS preserved across flat 32-bit Ring-3↔Ring-0 interrupts (lifts live MASS200 UC hit 38.6% → 57.2%)",
          "4-Bank RAM32M16 LUTRAM Uop Queue (uq_b0..b3) with pre-registered uq_ra0..3_q slashed u_fe down to 25,988 LUTs",
          "16-entry PC-indexed REP Trip-Count Predictor (0-flush loop exit + 0-flush 4×→1× tail + redirect_rep_bypass) + PUSH imm fusion"
        ],
        zh: [
          "64 KiB 4 路 L1I（16 RAMB36 + 4 RAMB18）+ 3× 32,768×1 BRAM 精确 4 KiB 驱逐代码页位图，彻底杜绝假 SMC 误杀",
          "平坦 32 位 Ring-3↔Ring-0 中断保留 UC/FTB/RAS，将实板 MASS200 UC 命中率由 38.6% 拉升至 57.2%",
          "4-Bank RAM32M16 LUTRAM 微操作队列（预寄存读址 uq_ra0..3_q）把 u_fe 压缩至仅 25,988 LUT",
          "16 项 PC 索引 REP 行程预测器（0 刷新退出/尾部切换 + redirect_rep_bypass 防活锁）+ PUSH imm 融合"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "fetch_decode, uop_cache, l1i_cache, x86_len_dec, x86_uop_dec, ucode_seq" },
        { k: "v6.4 Routed LUTs", v: "27,064 LUT (25,988 FE + 1,076 L1I)" },
        { k: "Block RAM", v: "31 RAMB36 + 5 RAMB18" },
        { k: "Live PMU Impact", v: "57.2% UC Hit · 1.4–2.4% REP Flush" }
      ]
    },
    {
      id: "bpu",
      label: { en: "TAGE-SC-L & ITTAGE", zh: "TAGE-SC-L 与 ITTAGE" },
      title: { en: "6-Table BRAM TAGE-SC-L + 3×RAMB36 ITTAGE + Architectural Rollback", zh: "6 表 BRAM TAGE-SC-L + 3×RAMB36 间接预测 + 架构态回滚" },
      desc: {
        en: "Modern geometric-history TAGE predictor implemented natively in 17 RAMB36 + 4 RAMB18 blocks, augmented with a Statistical Corrector (SC), 16-entry LHT, 256-FTB, 16-RAS, RET-excluded 3×RAMB36 ITTAGE, and full architectural GHR/PHR/RAS restoration on non-branch flushes.",
        zh: "基于 17 块 RAMB36 + 4 块 RAMB18 原生构建的现代几何历史 TAGE 预测器，集成统计修正器（SC）、16 项 LHT、256 项 FTB、16 层 RAS、剔除 RET 污染的 3×RAMB36 ITTAGE 以及非分支刷新架构态回滚。"
      },
      bullets: {
        en: [
          "6 geometric history tables spanning up to 64-bit GHR + Statistical Corrector + 16-entry single-LUT6 LHT",
          "3× RAMB36E2 ITTAGE indirect target predictor with RET excluded so function returns stay purely on the 16-entry RAS",
          "bpu_arch_restore restores exact arch_ghr / arch_phr / arch_ras_tos on MMU/system flushes, cutting ret flush to 1.3% & ind to 0.6%",
          "Bare-core benchmarks: emu3000 misprediction 3.70%, huff5000 4.57% (OOC post-route 195.5 MHz)"
        ],
        zh: [
          "6 张几何历史长度表（高达 64-bit GHR）+ 统计修正器 SC + 单级 LUT6 16 项 LHT",
          "3× RAMB36E2 ITTAGE 间接跳转预测器并排除 RET 污染，确保函数返回精准走 16 层 RAS",
          "bpu_arch_restore 在 MMU/系统刷新时精确恢复 arch_ghr/arch_phr/arch_ras_tos，实板 ret 仅 1.3%、ind 仅 0.6%",
          "裸核基准 emu3000 误预测率仅 3.70%、huff5000 仅 4.57%（OOC 后布线达 195.5 MHz）"
        ]
      },
      specs: [
        { k: "RTL Module", v: "bpu.sv" },
        { k: "v6.4 Routed LUTs", v: "4,774 LUT (818 LUTRAM)" },
        { k: "FFs / BRAM", v: "3,464 FF · 17 RAMB36 + 4 RAMB18" },
        { k: "Live Flush Share", v: "RET 1.3% · IND 0.6% (MASS200)" }
      ]
    },
    {
      id: "be",
      label: { en: "3-Wide OoO Backend", zh: "3 发射乱序后端" },
      title: { en: "64-ROB (4-Uop Retire), 3× Int ALU, Split CF, Dual-Pipe Spec Replay & Zero-Flush Sys", zh: "64 ROB（4 路内联退休）、3 路整数 ALU、独立 CF、双通道推测重放与零刷新系统控制" },
      desc: {
        en: "Full 3-wide parallel-prefix rename with 16 single-cycle branch checkpoints, 4-uop inline retire (eliminating CALL/4×REP retire bubbles), zero-flush PUSHFD/POPFD/MOV Sreg/RDTSC/IN/OUT/FWAIT, and collision-free dual-pipe spec_ld/spec_st D-TLB replay.",
        zh: "全 3 路并行前缀重命名与 16 单拍检查点，支持 4-uop 原子内联退休（消除 CALL 与 4×REP 退休气泡）、零刷新 PUSHFD/POPFD/MOV Sreg/RDTSC/IN/OUT/FWAIT 以及无冲突双通道 spec_ld/spec_st D-TLB 推测重放。"
      },
      bullets: {
        en: [
          "3-cluster 5-bank LVT RAM64M8 Int PRF (64×32b) + Split Carry Flag (CF) PRF + zero-latency Move/Zero-Idiom elimination",
          "7 split 8-entry IQs with 2-cycle speculative wakeup cancel (ld_s2_cancel_q) + pre-computed seg_base +3/+16",
          "Zero-flush arithmetic POPFD, PUSHFD, MOV reg Sreg, RDTSC, standard IN/OUT & SYS_FWAIT cut sys flush to 2.5–3.2%",
          "Full protected mode 16/32-bit, V86, GDT/LDT/IDT, hardware interrupts & 3-cycle 4×DSP48E2 Mul / Radix-4 Div"
        ],
        zh: [
          "3 簇 5-Bank LVT RAM64M8 整数 PRF + 独立 Carry Flag (CF) 寄存器堆 + 0 延迟 Move/清零消除",
          "7 个独立 8 项发射队列配 2 周期投机唤醒取消（ld_s2_cancel_q）+ 段基址 +3/+16 预计算",
          "算术 POPFD/PUSHFD/MOV Sreg/RDTSC/常规 IN/OUT 与 FWAIT 全零刷新，实板 sys 刷新压至 2.5–3.2%",
          "完整 16/32 位保护模式、V86、GDT/LDT/IDT、精确异常中断 + 3 拍 4×DSP48E2 乘法 / Radix-4 除法"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "ooo_backend, sys_unit, int_alu, int_muldiv" },
        { k: "v6.4 Routed LUTs", v: "59,335 LUT (52.3k BE + 5.1k SYS + 1.9k MD)" },
        { k: "FFs / DSP48E2", v: "18,408 FF · 5 DSP48E2" },
        { k: "Core INT IPC", v: "1.9264 Geomean (nbench INT)" }
      ]
    },
    {
      id: "mem",
      label: { en: "LSU, L1D, L2 & DDR4", zh: "LSU、L1D、L2 与 DDR4" },
      title: { en: "Dual-AGU LSU + Non-Blocking L1D HUM + 1 MiB 4-Stream Stride L2 + 4-In-Flight DDR4", zh: "双 AGU 乱序 LSU + 非阻塞 L1D HUM + 1 MiB 4 流步长 L2 + 4 路并发 DDR4" },
      desc: {
        en: "True multi-level Memory-Level Parallelism from L1D down to physical DDR4: non-blocking Load HUM + Store-HUM + 4-entry store micro-cache, 1 MiB 4-way URAM288 L2 with 4-stream signed-stride prefetcher, and a 4-in-flight full-duplex async-CDC DDR4 bridge.",
        zh: "贯穿 L1D 至实体 DDR4 的真访存级并行（MLP）：非阻塞 Load HUM + Store-HUM + 4 项存储微缓存、配 4 流有符号步长预取器的 1 MiB 4 路 URAM288 L2，以及 4 路并发全双工异步 CDC DDR4 桥。"
      },
      bullets: {
        en: [
          "16 LQ / 16 SQ with unaligned forwarding, pure-FF viol_chk_*_q violation pipeline, and 1-LUT (* keep *) 0-cyc dep_zero",
          "64 KiB 4-way 4-bank L1D (32 RAMB36 + 10 RAMB18) sustains 3.65M/s live HUM hits + 0-bubble dirty victim capture",
          "1 MiB URAM288 L2 (32 URAM + 17 RAMB36) adds 4-stream signed-stride (±1..±8 lines) prefetch pipelined into S_TAG_WAIT",
          "4-in-flight L2→DDR4 read pipeline boosts [W24] MLP to 2.68× and cuts live StarCraft L2_DDR4 stalls to 2.6–3.0%"
        ],
        zh: [
          "16 LQ / 16 SQ 支持任意非对齐前递、纯 FF viol_chk_*_q 违例流水及 1-LUT (* keep *) 0 拍 dep_zero 唤醒",
          "64 KiB 4 路 4-Bank L1D（32 RAMB36 + 10 RAMB18）实板达 365 万次/秒 HUM + 0 气泡脏替换行直采",
          "1 MiB URAM288 L2（32 URAM + 17 RAMB36）集成 4 流有符号步长（±1..±8 行）预取器（流水化进 S_TAG_WAIT）",
          "4 路并发 L2→DDR4 流水读将 [W24] MLP 推升至 2.68×，实板星际 L2_DDR4 停顿低至 2.6–3.0%"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "lsu, l1d_cache, l2_uram_cache, ku5p_ddr4_bridge" },
        { k: "v6.4 Routed LUTs", v: "20,736 LUT (+ 8,914 LUT ddr4_0 MIG)" },
        { k: "URAM / BRAM", v: "32 URAM288 + 52 RAMB36 + 18 RAMB18" },
        { k: "Live MLP / Stall", v: "[W24] 2.68× MLP · L2_DDR4 2.6–3.0%" }
      ]
    },
    {
      id: "mmu",
      label: { en: "8K S-TLB MMU", zh: "8K S-TLB 分页 MMU" },
      title: { en: "8,192-Entry (32 MiB) 4-Way BRAM L2 S-TLB + Dual-Pipe Non-Flushing Speculative Refill", zh: "8,192 项（32 MiB 覆盖）4 路 BRAM L2 S-TLB + 双通道无冲刷推测回填" },
      desc: {
        en: "100% PIPT 2-level x86 paging MMU supporting CR4.PSE (4 MiB large pages) and CR4.PGE (global kernel pages). Quadrupled in v6.4 to 8,192 entries (32 MiB reach) with collision-free dual-pipe spec_ld/spec_st L1 D-TLB refill — slashing live StarCraft TLB walks by -92%.",
        zh: "100% 物理索引物理标签（PIPT）二级分页 MMU，完整支持 CR4.PSE（4 MiB 大页）与 CR4.PGE（全局内核页）。v6.4 扩容 4 倍至 8,192 项（32 MiB 覆盖）并配双通道无冲突推测回填，将实板星际 TLB 查表开销削减 -92%。"
      },
      bullets: {
        en: [
          "8,192-entry (2,048×4 sets) 4-way BRAM L2 S-TLB + 1 RAMB18 BRAM PLRU covers 32 MiB of 4 KiB pages on-chip",
          "16-entry L1 I-TLB & 16-entry L1 D-TLB rebuilt with explicit 2-level scalar LUT6 OR-trees (-1.2 ns lookup delay)",
          "Dual-pipe spec_ld_q & spec_st_q refill L1 D-TLB from L2 S-TLB in 2 cycles with zero ROB flush + pre-registered p1_vpn_q",
          "Slashes live StarCraft MASS200 TLB_walk from 10.3% (v6.2) → 1.1% (v6.3) → 0.8% (v6.4)!"
        ],
        zh: [
          "8,192 项（2,048×4 组）4 路 BRAM L2 S-TLB + 1 块 RAMB18 PLRU，片上直接覆盖 32 MiB 4 KiB 页面",
          "16 项 L1 I-TLB 与 D-TLB 以显式 2 级标量 LUT6 OR 树重构，查表延迟直降 -1.2 ns",
          "双通道 spec_ld_q 与 spec_st_q 两拍无冲刷回填 L1 D-TLB，配合跨页预寄存 p1_vpn_q 稳闭 160 MHz",
          "实板星际 MASS200 TLB_walk 开销由 v6.2 的 10.3% → v6.3 1.1% → v6.4 0.8%（狂降 -92%）！"
        ]
      },
      specs: [
        { k: "RTL Module", v: "mmu_tlb.sv" },
        { k: "v6.4 Routed LUTs", v: "5,230 LUT · 2,577 FF" },
        { k: "Block RAM", v: "8 RAMB36 + 5 RAMB18 (32 MiB reach)" },
        { k: "Live TLB Walk", v: "0.8% MASS200 · 1.5% LONG x16" }
      ]
    },
    {
      id: "fpu",
      label: { en: "Dual-Issue ext80 x87", zh: "双发射真 80 位 x87" },
      title: { en: "Full-Clock Dual-Issue True 80-Bit Extended-Precision i686 x87 FPU", zh: "全主频双发射真 80 位扩展精度标准 i686 x87 浮点单元" },
      desc: {
        en: "Dedicated dual-pipe ext80 execution engine backed by 49 DSP48E2 slices, 9 RAMB36 + 1 RAMB18 ROMs, rolling 3-wide x87 stack rename (0-cyc FXCH), out-of-order FLDCW renaming, standard i686 FCOMI/FCMOVcc, and full hardware transcendentals.",
        zh: "基于 49 块 DSP48E2 与 9 RAMB36 + 1 RAMB18 查表打造的真 80 位双发射浮点引擎，支持 3 路滚动栈重命名（0 拍 FXCH）、乱序 FLDCW 重命名、标准 i686 FCOMI/FCMOVcc 与完整硬件超越函数。"
      },
      bullets: {
        en: [
          "Pipe 0: 3c FADD/FSUB/FCOM/FCOMI/FCMOVcc/MISC; Pipe 1: 3c FMUL, 9c FDIV, 12c FSQRT (64-bit significand ext80)",
          "Hardware transcendentals (FSIN/FCOS/FSINCOS/FPTAN/FPATAN/F2XM1/FYL2X/FSCALE/FPREM) compressed 26→3 shifters (-3,911 LUTs)",
          "Full standard i686 EFLAGS-setting FCOMI/FCOMIP/FUCOMI/FUCOMIP & 8× FCMOVcc verified 24/24 PASS on live Win98",
          "Bare-core nbench FP index 2.343 (12.19/GHz = 2.84× AMD K6-2 per MHz); C-Ray 800×600 in 10.91s"
        ],
        zh: [
          "Pipe 0：3 拍 FADD/FSUB/FCOM/FCOMI/FCMOVcc；Pipe 1：3 拍 FMUL、9 拍 FDIV、12 拍 FSQRT（真 64 位尾数 ext80）",
          "硬件超越函数（FSIN/FCOS/FPTAN/FPATAN/F2XM1/FYL2X/FSCALE/FPREM），移位器由 26 缩至 3 个省 3,911 LUT",
          "完整标准 i686 FCOMI/FCOMIP/FUCOMI/FUCOMIP 与 8 条 FCMOVcc，在 Win98 实板通过 I686W98 24/24 验证",
          "裸核 nbench FP 指数 2.343（同频达 AMD K6-2 的 2.84×）；C-Ray 800×600 仅 10.91 秒"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "x87_fpu, x87_expand, x87_trans, *_rom" },
        { k: "v6.4 Routed LUTs", v: "18,131 LUT · 6,792 FF" },
        { k: "DSP48E2 / BRAM", v: "49 DSP48E2 + 9 RAMB36 + 1 RAMB18" },
        { k: "Win32 i686 Proof", v: "I686W98 24/24 PASS · 2.84× K6-2 FP" }
      ]
    },
    {
      id: "s3",
      label: { en: "S3 2D GPU & HDMI/SB16", zh: "S3 显卡与 HDMI/声卡" },
      title: { en: "S3 Trio64V+ 64-Bit Streaming 2D GPU + 1280×720p60 HDMI + SB16/OPL3 Audio", zh: "S3 Trio64V+ 64-bit 流式 2D 显卡 + 1280×720p60 HDMI + SB16/OPL3 声卡" },
      desc: {
        en: "1 MiB on-chip UltraRAM VRAM (32 URAM288) feeding a custom 64-bit Write-Combining Posted LFB FIFO and 64-bit streaming 2D blitter (ColorFill, funnel-shifted VRAM→VRAM BitBLT, mono text expansion, Bresenham vectors), upscaled to 1280×720p60 HDMI with 48 kHz SB16 + OPL3 FM audio.",
        zh: "采用另半片 32 块 URAM288 构建 1 MiB 片上显存，搭配 64-bit 写合并 LFB FIFO 与 64-bit 流式 2D 硬件引擎（纯色填充、桶形移位显存 BitBLT、单色文字扩展、Bresenham 矢量画线），由 222 块 BRAM 封装输出 1280×720p60 HDMI 影音及 48 kHz SB16/OPL3 音频。"
      },
      bullets: {
        en: [
          "64-bit streaming E_BLT_WR ColorFill reaches 443.55–470.81 MB/s (+38.7%–+47.2% vs v6.3); 60.73 Hz 800×600×16 refresh",
          "64-bit unaligned funnel-shifted VRAM→VRAM SRCCOPY BitBLT surges 3.67× (55.80 → 204.53 MB/s) in Win98 DirectDraw HAL",
          "8-entry 64-bit Posted Write-Combining LFB FIFO pushes CPU Lock() writes to 304.41 MB/s (6.61× vs v6.0) with strict drain barriers",
          "Sound Blaster 16 DSP + full OPL3 FM synthesizer + 6-DSP 48 kHz HDMI Audio Sample Packet mixer (zero external DAC needed)"
        ],
        zh: [
          "64-bit 流式 E_BLT_WR 纯色填充实板飙至 443.55–470.81 MB/s（+38.7%–+47.2% vs v6.3），800×600×16 刷新率 60.73 Hz",
          "64-bit 非对齐桶形移位显存间 BitBLT 在 Win98 DirectDraw HAL 暴涨 3.67×（55.80 → 204.53 MB/s）！",
          "8 项 64-bit 写合并 LFB FIFO（带读/2D 排空屏障）使 CPU Lock() 写带宽达 304.41 MB/s（6.61× vs v6.0）",
          "内置 Sound Blaster 16 DSP + 完整 OPL3 FM 合成器 + 48 kHz HDMI 音频包混音，一线直出影音"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "pc_s3_pci_bridge, s3_trio64, s3_accel, pc_hdmi_av, sound/opl3" },
        { k: "v6.4 Routed LUTs", v: "10,691 LUT (7,331 S3 + 1,522 HDMI + 1,838 Audio)" },
        { k: "URAM / BRAM / DSP", v: "32 URAM · 230 RAMB36 + 8 RAMB18 · 13 DSP" },
        { k: "S3BENCH 10/10", v: "470.8 Fill · 204.5 Blt · 304.4 LFB MB/s" }
      ]
    },
    {
      id: "soc",
      label: { en: "PC/AT, GbE UDP & PMU", zh: "PC/AT、千兆 UDP 与 PMU" },
      title: { en: "IBM PC/AT Chipset + Pure-RTL Gigabit RGMII UDP Disk/HID + PCF8563 RTC + JTAG PMU", zh: "IBM PC/AT 标准芯片组 + 纯 RTL 千兆 RGMII UDP 盘/键鼠 + 硬件 RTC 与 JTAG PMU" },
      desc: {
        en: "Complete SeaBIOS & Windows 98 PnP-compatible IBM PC/AT motherboard fabric paired with a zero-CPU-overhead Gigabit Ethernet UDP virtual disk & browser HID client, onboard I²C PCF8563 battery RTC, and live JTAG USER4 Bank 5/6 telemetry.",
        zh: "完整兼容 SeaBIOS 与 Windows 98 即插即用的 IBM PC/AT 主板芯片组，搭配零 CPU 占用的纯 RTL 千兆以太网 UDP 虚拟硬盘与网页键鼠终端、板载 I²C PCF8563 纽扣电池实时时钟及 JTAG USER4 Bank 5/6 实时遥测。"
      },
      bullets: {
        en: [
          "Standard PC/AT chipset: dual 8259A PIC, 3-ch 8254 PIT, dual 8237 DMA, 8042 PS/2 kbd/mouse, ATA/IDE (PIO/LBA28), Floppy, MC146818",
          "Pure-RTL Gigabit RGMII PHY + UDP client (1,297 LUTs) boots Windows 98 SE over LAN in ~12–15s with COW disk snapshots",
          "Onboard I²C PCF8563 battery-backed RTC bridge syncs live host time via JTAG into Win98 taskbar clock automatically",
          "BSCANE2 USER4 tap provides zero-overhead Bank 5/6 PMU telemetry & live VRAM framebuffer capture (ku5_jtag_probe.py)"
        ],
        zh: [
          "完整 IBM PC/AT 芯片组：双 8259A PIC、3 通道 8254 PIT、双 8237 DMA、8042 PS/2 键鼠、ATA/IDE、软驱、MC146818 CMOS",
          "纯 RTL 千兆 RGMII + UDP 客户端（仅 1,297 LUT）经局域网约 12–15 秒冷启 Win98 SE，支持 COW 镜像快照与网页键鼠",
          "板载 I²C PCF8563 纽扣电池 RTC 桥支持经 JTAG 一键同步真实主机时间至 Win98 任务栏",
          "BSCANE2 USER4 硬件通道零开销采集 Bank 5/6 PMU 遥测与实时显存截图（ku5_jtag_probe.py）"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "pc_soc_top, pc_ata_ide, udp_disk_hid_client, pcf8563_rtc_bridge" },
        { k: "v6.4 Routed LUTs", v: "5,218 LUT (3,775 PC/AT + 1,297 UDP + 146 RTC)" },
        { k: "Block RAM / DSP", v: "24 RAMB36 + 2 RAMB18 · 1 DSP" },
        { k: "Cold Boot / Tools", v: "~12–15s Win98 · ku5_udp_server + jtag_probe" }
      ]
    }
  ];

  // Exact v6.4 Routed Hierarchical Utilization from synth/reports/v6.4_pc_soc/route_hier.rpt
  const CHIP_GAUGES = [
    { name: { en: "CLB LUTs", zh: "CLB LUT" }, used: 162304, avail: 216960, pct: 74.81, sub: { en: "151,680 Logic + 10,624 Mem (-30.8K vs v6.3)", zh: "151,680 逻辑 + 10,624 存储（较 v6.3 减 30.8K）" }, color: "#34d399" },
    { name: { en: "CLB Registers (FF)", zh: "触发器寄存器 (FF)" }, used: 76136, avail: 433920, pct: 17.55, sub: { en: "76,135 FFs · 0 Latches · 2,487 CARRY8", zh: "76,135 FF · 0 锁存器 · 2,487 CARRY8" }, color: "#38bdf8" },
    { name: { en: "Block RAM Tiles", zh: "块存储 BRAM" }, used: 418, avail: 480, pct: 87.08, sub: { en: "396 RAMB36 + 44 RAMB18 (222 HDMI + 150 Core)", zh: "396 RAMB36 + 44 RAMB18（HDMI 222 + 核心 150）" }, color: "#a855f7" },
    { name: { en: "UltraRAM (URAM288)", zh: "片上 UltraRAM" }, used: 64, avail: 64, pct: 100.0, sub: { en: "32 L2 Cache (1 MiB) + 32 S3 VRAM (1 MiB)", zh: "32 块 L2（1 MiB）+ 32 块 S3 显存（1 MiB）" }, color: "#fbbf24" },
    { name: { en: "DSP48E2 Slices", zh: "DSP48E2 单元" }, used: 71, avail: 1824, pct: 3.89, sub: { en: "49 x87 FPU + 6 S3 + 6 Mixer + 4 MulDiv + 6 Misc", zh: "49 x87 + 6 S3 + 6 混音 + 4 乘除 + 6 其它" }, color: "#2dd4bf" }
  ];

  const HIER_DATA = [
    { mod: "u_be (ooo_backend)",            dom: "Core", lut: 52348, ff: 15016, bram: 0.0,   uram: 0,  dsp: 1  },
    { mod: "u_fe (fetch_decode + UC)",      dom: "Core", lut: 25988, ff: 5662,  bram: 15.5,  uram: 0,  dsp: 0  },
    { mod: "u_fpu (x87_fpu ext80)",         dom: "Core", lut: 18131, ff: 6792,  bram: 9.5,   uram: 0,  dsp: 49 },
    { mod: "u_lsu (OoO dual-AGU LSU)",      dom: "Core", lut: 12613, ff: 6625,  bram: 7.0,   uram: 0,  dsp: 0  },
    { mod: "u_ddr4_0 (DDR4 MIG 300M UI)",   dom: "SoC",  lut: 8914,  ff: 11437, bram: 25.5,  uram: 0,  dsp: 3  },
    { mod: "u_s3_pci (S3 Trio64V+ 2D GPU)", dom: "SoC",  lut: 7331,  ff: 4101,  bram: 8.0,   uram: 32, dsp: 6  },
    { mod: "u_mmu (8K S-TLB + I/D-TLB)",    dom: "Core", lut: 5230,  ff: 2577,  bram: 10.5,  uram: 0,  dsp: 0  },
    { mod: "u_sys (PM/V86/IRQ sys_unit)",   dom: "Core", lut: 5112,  ff: 2876,  bram: 0.0,   uram: 0,  dsp: 0  },
    { mod: "u_bpu (TAGE-SC-L + ITTAGE)",    dom: "Core", lut: 4774,  ff: 3464,  bram: 19.0,  uram: 0,  dsp: 0  },
    { mod: "u_l1d (64 KiB 4-Bank HUM L1D)", dom: "Core", lut: 3905,  ff: 1266,  bram: 37.0,  uram: 0,  dsp: 0  },
    { mod: "PC/AT Chipset + BIOS/VGA ROM",  dom: "SoC",  lut: 3775,  ff: 2822,  bram: 23.0,  uram: 0,  dsp: 1  },
    { mod: "u_l2 (1 MiB 4-Stream URAM L2)", dom: "Core", lut: 3595,  ff: 4474,  bram: 17.0,  uram: 32, dsp: 0  },
    { mod: "u_muldiv (DSP48E2 Mul/Div)",    dom: "Core", lut: 1875,  ff: 516,   bram: 0.0,   uram: 0,  dsp: 4  },
    { mod: "u_sound + u_mixer (SB16/OPL3)", dom: "SoC",  lut: 1838,  ff: 1330,  bram: 4.0,   uram: 0,  dsp: 7  },
    { mod: "u_hdmi_av (720p60 Scaler/TX)",  dom: "SoC",  lut: 1522,  ff: 1085,  bram: 222.0, uram: 0,  dsp: 0  },
    { mod: "u_udp_client (GbE UDP Disk/HID)", dom: "SoC", lut: 1297, ff: 1826,  bram: 2.0,   uram: 0,  dsp: 0  },
    { mod: "u_l1i (64 KiB 4-Way L1I)",      dom: "Core", lut: 1076,  ff: 504,   bram: 18.0,  uram: 0,  dsp: 0  },
    { mod: "DDR4 CDC Bridge + RTC + JTAG",  dom: "SoC",  lut: 1386,  ff: 3747,  bram: 0.0,   uram: 0,  dsp: 0  }
  ];

  // Exact verified v4.9 (187.90 MHz) vs v5.6 (192.20 MHz) data from tests/baselines/*.json
  const BENCH_DATA = [
    { name: "nb_nnet",       cat: "fp",  tag: "nbench FP",  v49: 236673079, v56: 73221775, ipc: 1.2149, misp: "0.54%" },
    { name: "byte-table",    cat: "k",   tag: "Kernel",     v49: 261225,    v56: 111413,   ipc: 2.0589, misp: "0.00%" },
    { name: "nb_strsort",    cat: "mem", tag: "nbench MEM", v49: 31119111,  v56: 13949864, ipc: 2.7070, misp: "0.27%" },
    { name: "byte-copy",     cat: "k",   tag: "Kernel",     v49: 161896,    v56: 80723,    ipc: 2.4358, misp: "0.00%" },
    { name: "nb_lu",         cat: "fp",  tag: "nbench FP",  v49: 3164946,   v56: 1604800,  ipc: 1.8768, misp: "1.05%" },
    { name: "nb_fourier",    cat: "fp",  tag: "nbench FP",  v49: 28208937,  v56: 15092869, ipc: 0.7368, misp: "1.00%" },
    { name: "bits3",         cat: "k",   tag: "Kernel",     v49: 1277633,   v56: 690357,   ipc: 1.8659, misp: "0.00%" },
    { name: "ray96",         cat: "std", tag: "C-Ray x87",  v49: 781255,    v56: 430318,   ipc: 0.8764, misp: "3.14%" },
    { name: "nb_bitfield",   cat: "mem", tag: "nbench MEM", v49: 18332537,  v56: 10119264, ipc: 1.8670, misp: "0.00%" },
    { name: "byte-flags",    cat: "k",   tag: "Kernel",     v49: 161910,    v56: 96408,    ipc: 2.0395, misp: "0.00%" },
    { name: "dhrystone",     cat: "std", tag: "Dhrystone",  v49: 2339356,   v56: 1432627,  ipc: 1.7558, misp: "0.01%" },
    { name: "emu3000",       cat: "int", tag: "nbench INT", v49: 16608117,  v56: 10422150, ipc: 2.3484, misp: "3.70%" },
    { name: "nb_assign",     cat: "mem", tag: "nbench MEM", v49: 74313666,  v56: 49457719, ipc: 2.3926, misp: "1.30%" },
    { name: "huff5000",      cat: "int", tag: "nbench INT", v49: 942578,    v56: 657160,   ipc: 1.9662, misp: "4.57%" },
    { name: "idea4000",      cat: "int", tag: "nbench INT", v49: 480770,    v56: 349539,   ipc: 1.9368, misp: "0.05%" },
    { name: "copy8",         cat: "k",   tag: "Kernel",     v49: 667653,    v56: 490619,   ipc: 0.1566, misp: "0.00%" },
    { name: "coremark_algo", cat: "std", tag: "CoreMark*",  v49: 558182,    v56: 495618,   ipc: 2.0141, misp: "2.17%" },
    { name: "alu4",          cat: "k",   tag: "Kernel",     v49: 196690,    v56: 196691,   ipc: 3.3320, misp: "0.00%" },
    { name: "sort8111",      cat: "int", tag: "nbench INT", v49: 1382984,   v56: 1449639,  ipc: 1.4880, misp: "13.50%" }
  ];

  const SILICON_ROWS = [
    { item: { en: "Full PC SoC LUTs / Timing", zh: "整机 LUT 与时序闭合" }, v60: "202,910 (93.5%) · 119.1M slow", v61: "191,848 (88.4%) · 133.6M slow", v62: "193,233 (89.1%) · 141.9M slow", v63: "193,107 (89.0%) · 144.8M slow", v64: "162,304 (74.8%) · 160.0M WNS +0.000ns!", gain: { en: "-30,803 LUTs & +15.2 MHz slow-corner vs v6.3", zh: "较 v6.3 减 30,803 LUT · 慢角 +15.2 MHz" }, cls: "c-emerald" },
    { item: { en: "Win98 S3BENCH 2D Self-Tests", zh: "Win98 S3BENCH 2D 像素自检" }, v60: "8 / 10 PASS", v61: "10 / 10 PASS", v62: "10 / 10 PASS", v63: "10 / 10 PASS", v64: "10 / 10 PASS", gain: { en: "100% bit-exact HAL + 64b Blt/WC", zh: "100% 像素精确 HAL + 64b 引擎" }, cls: "c-emerald" },
    { item: { en: "S3BENCH DDRAW VRAM→VRAM Blt", zh: "S3BENCH DDRAW 显存间 BitBLT" }, v60: "N/A", v61: "N/A", v62: "N/A", v63: "55.80 MB/s (27.9 Mpix/s)", v64: "204.53 MB/s (102.3 Mpix/s)", gain: { en: "3.67× vs v6.3 (64b funnel-shift!)", zh: "较 v6.3 暴涨 3.67×（64b 桶形移位！）" }, cls: "c-emerald" },
    { item: { en: "S3BENCH DDRAW HW ColorFill", zh: "S3BENCH DDRAW 硬件 ColorFill" }, v60: "177.21 MB/s", v61: "278.13 MB/s", v62: "294.13 MB/s", v63: "319.82 MB/s (159.9 Mpix/s)", v64: "443.55–470.81 MB/s", gain: { en: "+38.7–47.2% vs v6.3 (+166% vs v6.0)", zh: "较 v6.3 +38.7–47.2%（较 v6.0 +166%）" }, cls: "c-emerald" },
    { item: { en: "S3BENCH DDRAW Lock() LFB Write", zh: "S3BENCH DDRAW CPU LFB 写" }, v60: "46.08 MB/s", v61: "130.98 MB/s", v62: "140.25 MB/s", v63: "299.37 MB/s (149.7 Mpix/s)", v64: "304.41 MB/s (152.2 Mpix/s)", gain: { en: "6.61× vs v6.0 (64b WC FIFO)", zh: "较 v6.0 暴涨 6.61×（64b 写合并）" }, cls: "c-cyan" },
    { item: { en: "S3BENCH DIB / TextOutA / Vectors", zh: "S3BENCH DIB / 文字 / 矢量线" }, v60: "76.1k ch/s · 7.9k ln/s", v61: "178.5k ch/s · 15.1k ln/s", v62: "124.3 MB/s · 190.1k · 16.1k", v63: "146.5 MB/s · 211.8k · 18.8k", v64: "157.9 MB/s · 217.0k · 20.9k", gain: { en: "+7.8% DIB · +11.0% vectors vs v6.3", zh: "较 v6.3 DIB +7.8% · 矢量 +11.0%" }, cls: "c-cyan" },
    { item: { en: "StarCraft 336-Entity (MASS200)", zh: "星际 336 实体决战（MASS200）" }, v60: "2.22–2.72 fps (~24.5 MIPS)", v61: "11.48 fps (124.2 MIPS)", v62: "16.17 fps (0.833 IPC)", v63: "21.49 fps (pk 31 · 0.992 IPC)", v64: "24.87 fps (pk 34 · 1.044 IPC · 167.0 MIPS)", gain: { en: "+15.7% FPS & >1.0 IPC vs v6.3 (~10× v6.0!)", zh: "同频 +15.7% FPS、稳超 1.0 IPC（~10× v6.0！）" }, cls: "c-emerald" },
    { item: { en: "StarCraft 10-Base (LONG.REP x16)", zh: "星际 10 矿大后期（LONG x16）" }, v60: "N/A", v61: "23.32 fps (89.2 MIPS)", v62: "21.27 fps (0.646 IPC)", v63: "27.85 fps (0.781 IPC · 125.0 MIPS)", v64: "24.9–25.7 fps (pk 39 · 0.851 IPC · 136.2 MIPS)", gain: { en: "+9.0% IPC/MIPS vs v6.3 · L2_DDR4 2.6%", zh: "同频 IPC/MIPS 再涨 +9.0% · DDR4 2.6%" }, cls: "c-emerald" },
    { item: { en: "StarCraft 10-Base (LONG.REP 1×)", zh: "星际 10 矿大后期（LONG 1×）" }, v60: "11.0–20.6 fps", v61: "32.04 fps", v62: "40.41 fps", v63: "34.99 fps (pk 37)", v64: "34.78 fps (pk 41 · Flush 1.25%)", gain: { en: "Locked at >35 fps engine cap", zh: "满跑 35–41 fps 引擎帧率上限" }, cls: "c-purple" },
    { item: { en: "Live Hardware PMU (Bank 5 + 6)", zh: "实板硬件 PMU（Bank 5 + 6）" }, v60: "N/A", v61: "N/A", v62: "TLB 10.3–13.7% · Flush 4.0%", v63: "TLB 1.1–1.8% · UC 55.9% · Flush 1.8%", v64: "TLB 0.8–1.5% · UC 57.2% · Flush 1.25–1.58%", gain: { en: "L2_DDR4 2.6–3.0% · 3.65M/s HUM", zh: "L2_DDR4 2.6–3.0% · HUM 365 万/秒" }, cls: "c-cyan" }
  ];

  const QUICK_CMDS = {
    sim: `git clone https://github.com/apache2046/ku5p-x86.git
cd ku5p-x86

# 1. Zero-warning Verilator -Wall lint + module UTs (UT0..UT7 incl. CDC & L2+DDR4)
make lint
make ut

# 2. Standard Win98/i686 compatibility suite (W1..W26, 26/26 PASS)
python3 sim/test_win98_std.py

# 3. Standalone PC SoC + IBM PC/AT & S3 64-bit 2D chipset UTs (9/9 PASS)
make test-soc

# 4. Core conformance (42/42) + Unicorn 2.1.4 bit-exact fuzz (151 fast / 459 full)
make test          # fast gate (~2m)
make fuzz          # full 459-test / 419,114-insn sign-off (~7m)

# 5. 14 single-factor probes & full 19-benchmark suite vs v5.6 baseline
make probes
make bench-full`,
    fpga: `# 1. Vivado 2025.2 full ATK-KU5 PC SoC build (v6.4: 160.000 MHz, WNS +0.000 ns, 74.8% LUTs)
cd fpga
vivado -mode batch -nojournal -nolog -source build_ku5p_pc.tcl

# 2. Program ALIENTEK ATK-KU5 (xcku5p-ffvb676-2-i) over JTAG
openFPGALoader -c ft2232 --fpga-part xcku5p out_pc_soc/ku5p_pc_top.bit

# 3. Start host Gigabit UDP Disk Server + Browser Keyboard/Mouse Console (http://127.0.0.1:8651)
cd ..
python3 tools/ku5_udp_server.py --disk win98.img --cow win98.cow --fpga-ip 10.10.23.246 --hid-web

# 4. Sync onboard PCF8563 RTC, read live JTAG USER4 Bank 5/6 PMU, or snap live VRAM framebuffer
python3 tools/ku5_jtag_probe.py --set-rtc now
python3 tools/ku5_jtag_probe.py --fps 15
python3 tools/ku5_jtag_probe.py --snap live_screen.png`
  };

  const F49 = 187.90, F56 = 192.20;
  let lang = (navigator.language || "").toLowerCase().startsWith("zh") ? "zh" : "en";
  let activePmu = "mass200";
  let activeArchFig = "soc";
  let activeSubsys = "fe";
  let activeCat = "all";
  let activeMetric = "real";
  let activeHierMetric = "lut";
  let activeCmdTab = "sim";

  function renderSiliconTable() {
    const tbody = document.getElementById("siliconTbody");
    if (!tbody) return;
    tbody.innerHTML = SILICON_ROWS.map((r) => `
      <tr>
        <td><strong>${r.item[lang]}</strong></td>
        <td>${r.v60}</td>
        <td>${r.v61}</td>
        <td>${r.v62}</td>
        <td>${r.v63}</td>
        <td class="col-v64"><strong>${r.v64}</strong></td>
        <td class="${r.cls}"><strong>${r.gain[lang]}</strong></td>
      </tr>
    `).join("");
  }

  function renderPmu() {
    const tabsEl = document.getElementById("pmuTabs");
    const bodyEl = document.getElementById("pmuBody");
    if (!tabsEl || !bodyEl) return;

    tabsEl.innerHTML = PMU_DATA.map((p) =>
      `<button class="pill ${p.id === activePmu ? "active" : ""}" data-pmu="${p.id}">${p.label[lang]}</button>`
    ).join("");

    tabsEl.querySelectorAll("[data-pmu]").forEach((btn) => {
      btn.addEventListener("click", () => {
        activePmu = btn.getAttribute("data-pmu");
        renderPmu();
      });
    });

    const cur = PMU_DATA.find((p) => p.id === activePmu) || PMU_DATA[0];
    bodyEl.innerHTML = `
      <div class="pmu-kpi-row">
        ${cur.kpis.map((x) => `
          <div class="pmu-stat">
            <div class="k">${x.k[lang]}</div>
            <div class="v ${x.cls}">${x.v}</div>
            <div class="s">${x.s[lang]}</div>
          </div>
        `).join("")}
      </div>
      <div class="flush-box">
        <div class="flush-title">
          <span>${cur.flushTitle[lang]}</span>
          <span class="flush-sub">${cur.flushTotal}</span>
        </div>
        <div class="stacked-bar">
          ${cur.segs.map((s) => `
            <div class="stack-seg" style="width:${s.pct}%; background:${s.color}; color:${s.color === '#334155' ? '#e2e8f0' : '#020617'}" title="${s.label[lang]}: ${s.pct}%">
              ${s.pct >= 8 ? `${s.pct}%` : ""}
            </div>
          `).join("")}
        </div>
        <div class="flush-legend">
          ${cur.segs.map((s) => `
            <span class="leg-item"><span class="leg-dot" style="background:${s.color}"></span>${s.label[lang]}: <strong>${s.pct}%</strong></span>
          `).join("")}
        </div>
        <div class="pmu-note">${cur.note[lang]}</div>
      </div>
    `;
  }

  function renderArchFigure() {
    const img = document.getElementById("archDiagramImg");
    const cap = document.getElementById("archDiagramCap");
    const d = I18N[lang];
    if (!img || !cap) return;
    if (activeArchFig === "soc") {
      img.src = "assets/soc_architecture_v64.svg";
      img.alt = "ku5p-x86 v6.4 Full Standalone PC SoC and Microarchitecture Diagram";
      cap.textContent = d.cap_soc_uarch;
    } else {
      img.src = "assets/microarchitecture.svg";
      img.alt = "ku5p-x86 v5.6 Bare-Core Pipeline Detail Diagram";
      cap.textContent = d.cap_core_uarch;
    }
    document.querySelectorAll("[data-archfig]").forEach((b) => {
      b.classList.toggle("active", b.getAttribute("data-archfig") === activeArchFig);
    });
  }

  function renderSubsystems() {
    const tabsEl = document.getElementById("subsysTabs");
    const panelEl = document.getElementById("subsysPanel");
    if (!tabsEl || !panelEl) return;

    tabsEl.innerHTML = SUBSYSTEMS.map((s) =>
      `<button class="tab-btn ${s.id === activeSubsys ? "active" : ""}" data-id="${s.id}">${s.label[lang]}</button>`
    ).join("");

    tabsEl.querySelectorAll(".tab-btn").forEach((b) => {
      b.addEventListener("click", () => {
        activeSubsys = b.getAttribute("data-id");
        renderSubsystems();
      });
    });

    const cur = SUBSYSTEMS.find((s) => s.id === activeSubsys) || SUBSYSTEMS[0];
    panelEl.innerHTML = `
      <div>
        <h3>${cur.title[lang]}</h3>
        <p>${cur.desc[lang]}</p>
        <ul class="subsys-bullets">
          ${cur.bullets[lang].map((x) => `<li>${x}</li>`).join("")}
        </ul>
      </div>
      <div class="spec-grid">
        ${cur.specs.map((sp) => `
          <div class="spec-box">
            <div class="k">${sp.k}</div>
            <div class="v">${sp.v}</div>
          </div>
        `).join("")}
      </div>
    `;
  }

  function renderChipGauges() {
    const el = document.getElementById("chipGauges");
    if (!el) return;
    el.innerHTML = CHIP_GAUGES.map((g) => `
      <div class="gauge-box">
        <div class="gauge-top">
          <span class="gauge-name">${g.name[lang]}</span>
          <span class="gauge-pct" style="color:${g.color}">${g.pct.toFixed(g.pct === 100 ? 0 : 1)}%</span>
        </div>
        <div class="gauge-bar-bg">
          <div class="gauge-bar-fg" style="width:${g.pct}%; background:${g.color}"></div>
        </div>
        <div class="gauge-sub">${g.used.toLocaleString()} / ${g.avail.toLocaleString()} · ${g.sub[lang]}</div>
      </div>
    `).join("");
  }

  function renderHierTable() {
    const tbody = document.getElementById("hierTbody");
    if (!tbody) return;
    const totals = { lut: 216960, ff: 433920, bram: 480, uram: 64, dsp: 1824 };
    const maxMap = { lut: 55000, ff: 16000, bram: 225, uram: 32, dsp: 50 };
    const sorted = [...HIER_DATA].sort((a, b) => b[activeHierMetric] - a[activeHierMetric]);
    const denom = maxMap[activeHierMetric];
    const chipTot = totals[activeHierMetric];

    tbody.innerHTML = sorted.map((r) => {
      const val = r[activeHierMetric];
      const barPct = val > 0 ? Math.min(100, Math.max(3, (val / denom) * 100)) : 0;
      const chipPct = (val / chipTot) * 100;
      const domCls = r.dom === "Core" ? "cat-core" : "cat-soc";
      const barCls = r.dom === "Core" ? "mini-bar-fg" : "mini-bar-fg mini-bar-soc";
      return `
        <tr>
          <td><strong>${r.mod}</strong></td>
          <td><span class="badge-cat ${domCls}">${r.dom}</span></td>
          <td class="num">${activeHierMetric === "lut" ? `<strong>${r.lut.toLocaleString()}</strong>` : r.lut.toLocaleString()}</td>
          <td class="num">${activeHierMetric === "ff" ? `<strong>${r.ff.toLocaleString()}</strong>` : r.ff.toLocaleString()}</td>
          <td class="num">${activeHierMetric === "bram" ? `<strong>${r.bram.toFixed(1)}</strong>` : (r.bram > 0 ? r.bram.toFixed(1) : "—")}</td>
          <td class="num">${activeHierMetric === "uram" && r.uram > 0 ? `<strong class="c-amber">${r.uram}</strong>` : (r.uram > 0 ? r.uram : "—")}</td>
          <td class="num">${activeHierMetric === "dsp" && r.dsp > 0 ? `<strong class="c-teal">${r.dsp}</strong>` : (r.dsp > 0 ? r.dsp : "—")}</td>
          <td class="bar-cell">
            <div style="display:flex; align-items:center; gap:8px;">
              <div class="mini-bar-bg"><div class="${barCls}" style="width:${barPct.toFixed(1)}%"></div></div>
              <span style="font-family:var(--font-mono); font-size:0.75rem; color:var(--text-muted); min-width:44px; text-align:right;">${chipPct.toFixed(1)}%</span>
            </div>
          </td>
        </tr>
      `;
    }).join("");
  }

  function renderBenchTable() {
    const tbody = document.getElementById("benchTbody");
    if (!tbody) return;
    const rows = BENCH_DATA
      .filter((r) => activeCat === "all" || r.cat === activeCat)
      .map((r) => {
        const cycSpd = r.v49 / r.v56;
        const realSpd = (r.v49 / F49) / (r.v56 / F56);
        return { ...r, cycSpd, realSpd };
      })
      .sort((a, b) => {
        if (activeMetric === "ipc") return b.ipc - a.ipc;
        if (activeMetric === "cyc") return b.cycSpd - a.cycSpd;
        return b.realSpd - a.realSpd;
      });

    const maxVal = activeMetric === "ipc" ? 3.5 : 3.4;
    tbody.innerHTML = rows.map((r) => {
      const val = activeMetric === "ipc" ? r.ipc : (activeMetric === "cyc" ? r.cycSpd : r.realSpd);
      const pct = Math.min(100, Math.max(4, (val / maxVal) * 100));
      const catCls = `cat-${r.cat}`;
      const spdColor = r.realSpd >= 1.5 ? "c-emerald" : (r.realSpd >= 1.0 ? "c-cyan" : "c-amber");
      return `
        <tr>
          <td><strong>${r.name}</strong></td>
          <td><span class="badge-cat ${catCls}">${r.tag}</span></td>
          <td class="num">${r.v49.toLocaleString()}</td>
          <td class="num"><strong>${r.v56.toLocaleString()}</strong></td>
          <td class="num">${r.ipc.toFixed(3)}</td>
          <td class="num">${r.misp}</td>
          <td class="num ${spdColor}"><strong>${r.realSpd.toFixed(3)}×</strong></td>
          <td class="bar-cell">
            <div class="mini-bar-bg"><div class="mini-bar-fg" style="width:${pct.toFixed(1)}%"></div></div>
          </td>
        </tr>
      `;
    }).join("");
  }

  function renderQuickCmd() {
    const el = document.getElementById("quickCmd");
    if (!el) return;
    el.textContent = QUICK_CMDS[activeCmdTab] || QUICK_CMDS.sim;
    document.querySelectorAll("[data-cmd]").forEach((b) => {
      b.classList.toggle("active", b.getAttribute("data-cmd") === activeCmdTab);
    });
  }

  function applyLang() {
    const d = I18N[lang];
    document.documentElement.lang = lang === "zh" ? "zh-CN" : "en";
    if (d.page_title) document.title = d.page_title;
    document.querySelectorAll("[data-i18n]").forEach((el) => {
      const k = el.getAttribute("data-i18n");
      if (d[k] !== undefined) el.textContent = d[k];
    });
    document.querySelectorAll("[data-i18n-html]").forEach((el) => {
      const k = el.getAttribute("data-i18n-html");
      if (d[k] !== undefined) el.innerHTML = d[k];
    });
    const btn = document.getElementById("langToggle");
    if (btn) btn.textContent = lang === "zh" ? "EN" : "中文";
    renderSiliconTable();
    renderPmu();
    renderArchFigure();
    renderSubsystems();
    renderChipGauges();
    renderHierTable();
    renderBenchTable();
    renderQuickCmd();
  }

  document.addEventListener("DOMContentLoaded", () => {
    // Optional ?lang=zh or ?lang=en override for easy sharing / QA
    const qsLang = new URLSearchParams(window.location.search).get("lang");
    if (qsLang === "zh" || qsLang === "en") lang = qsLang;

    const langBtn = document.getElementById("langToggle");
    if (langBtn) {
      langBtn.addEventListener("click", () => {
        lang = lang === "en" ? "zh" : "en";
        applyLang();
      });
    }

    document.querySelectorAll("[data-archfig]").forEach((b) => {
      b.addEventListener("click", () => {
        activeArchFig = b.getAttribute("data-archfig");
        renderArchFigure();
      });
    });

    document.querySelectorAll("[data-cat]").forEach((p) => {
      p.addEventListener("click", () => {
        activeCat = p.getAttribute("data-cat");
        document.querySelectorAll("[data-cat]").forEach((x) => x.classList.toggle("active", x === p));
        renderBenchTable();
      });
    });

    document.querySelectorAll("[data-metric]").forEach((p) => {
      p.addEventListener("click", () => {
        activeMetric = p.getAttribute("data-metric");
        document.querySelectorAll("[data-metric]").forEach((x) => x.classList.toggle("active", x === p));
        renderBenchTable();
      });
    });

    document.querySelectorAll("[data-hmetric]").forEach((p) => {
      p.addEventListener("click", () => {
        activeHierMetric = p.getAttribute("data-hmetric");
        document.querySelectorAll("[data-hmetric]").forEach((x) => x.classList.toggle("active", x === p));
        renderHierTable();
      });
    });

    document.querySelectorAll("[data-cmd]").forEach((p) => {
      p.addEventListener("click", () => {
        activeCmdTab = p.getAttribute("data-cmd");
        renderQuickCmd();
      });
    });

    // Lightbox for SVG diagrams & live silicon captures
    const lb = document.getElementById("lightbox");
    const lbImg = document.getElementById("lightboxImg");
    document.querySelectorAll(".zoomable").forEach((img) => {
      img.addEventListener("click", () => {
        lbImg.src = img.src;
        lbImg.alt = img.alt;
        lb.classList.add("open");
      });
    });
    if (lb) {
      lb.addEventListener("click", () => lb.classList.remove("open"));
      document.addEventListener("keydown", (e) => {
        if (e.key === "Escape") lb.classList.remove("open");
      });
    }

    // Copy quickstart commands
    const copyBtn = document.getElementById("copyCmdBtn");
    const cmdCode = document.getElementById("quickCmd");
    if (copyBtn && cmdCode) {
      copyBtn.addEventListener("click", async () => {
        try {
          await navigator.clipboard.writeText(cmdCode.textContent);
          copyBtn.textContent = I18N[lang].copied;
          setTimeout(() => { copyBtn.textContent = I18N[lang].copy; }, 1600);
        } catch (_) {}
      });
    }

    applyLang();
  });
})();
