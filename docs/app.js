(() => {
  const I18N = {
    en: {
      nav_silicon: "Live Silicon",
      nav_arch: "Architecture",
      nav_bench: "Benchmarks",
      nav_fpga: "XCKU5P & Timing",
      nav_era: "Iso-Freq Era",
      nav_verify: "Verification",
      eyebrow: "v6.2 Live Silicon · ATK-KU5 @ 147.50 MHz · Win98 SE & StarCraft · 192.20 MHz Core OOC",
      hero_title: "Clean-Slate 3-Wide Out-of-Order i686 + Dual-Issue ext80 x87 PC SoC for XCKU5P",
      hero_sub: "Full standalone Windows 98 SE PC SoC running live on physical AMD/Xilinx Kintex UltraScale+ (XCKU5P) silicon at 147.500 MHz (193,233 LUTs / 89.06%): Non-Blocking L1D Hit-Under-Miss (up to 3.89M hits/s), 2-in-flight pipelined L2→DDR4 + 4-entry Full-Duplex Async DDR4 Bridge (UG903 CDC/bus-skew closed), 2,048-entry 4-way BRAM L2 S-TLB + 16-entry I-TLB, live Hardware PMU, S3 Trio64V+ 60.73 Hz 16-bit 2D HAL (10/10 PASS), 720p60 HDMI A/V, and GbE UDP Disk/HID.",
      cta_silicon: "Live Silicon Showcase",
      cta_arch: "Explore Microarchitecture",
      cta_bench: "19-Benchmark Explorer",
      cta_repo: "View on GitHub",
      kpi_soc_lbl: "Live PC SoC (v6.2)",
      kpi_soc_sub: "193,233 LUTs (89.06%) · 0 DRC",
      kpi_ram_lbl: "Win98 REP MOVSD",
      kpi_ram_sub: "10.35× vs v6.0 · 2-in-flight DDR4",
      kpi_s3_lbl: "S3 Trio64V+ HAL",
      kpi_s3_sub: "10/10 PASS · 140.3 MB/s LFB",
      kpi_sc_lbl: "StarCraft Live FPS",
      kpi_sc_sub: "40.41 fps late 1× · 16.17 fps 336u",
      kpi_fmax_lbl: "Bare-Core OOC Fmax",
      kpi_fmax_sub: "nbench INT 1.96 · FP 2.34 (ext80)",
      kpi_fuzz_lbl: "Live Hardware PMU",
      kpi_fuzz_sub: "TLB walk ≤2.5% · 459 Fuzz + UT2b",
      notice_html: "<strong>Verification Scope Notice:</strong> Section 00 reports live physical-silicon measurements captured directly from the <strong>147.500 MHz ALIENTEK ATK-KU5</strong> (<code>xcku5p-ffvb676-2-i</code>, Vivado 2025.2, <code>WNS=-0.269 ns</code> / <code>141.86 MHz</code> slow corner, <code>WHS=+0.001 ns</code>, all 555 DDR4 CDC endpoints &amp; 6 Gray-pointer <code>set_bus_skew</code> checks met) running Windows 98 SE and 6 classic games across 1.84B+ retired instructions with exact DDR4 req/ack parity. Sections 02–04 preserve the <code>v5.6</code> OOC bare-core baseline (Verilator 5.054 cycles × <code>192.20 MHz</code> OOC Fmax; <code>coremark_algo</code> is a clean-room kernel).",
      sil_tag: "00 / Live Physical Silicon (v6.2 @ 147.50 MHz)",
      sil_h2: "Standalone Windows 98 SE PC SoC on Physical ATK-KU5 FPGA",
      sil_p: "Every screenshot and metric below was captured directly from the live 147.500 MHz ATK-KU5 framebuffer and JTAG USER4 Hardware PMU telemetry. v6.2 adds Non-Blocking L1D Hit-Under-Miss, 2-in-flight pipelined L2→DDR4 reads, a 4-entry full-duplex async DDR4 bridge, 2K 4-way S-TLB + 16-entry I-TLB (-3 BRAMs!), and +6.7% clock — pushing StarCraft late combat to 40.41 fps and 336-entity combat +40.9% over v6.1 (~6.5× v6.0).",
      shot_win98: "<strong>Win98 SE 800×600 16-bit</strong> — ~25s cold boot @ 147.50 MHz, 60.73 Hz S3 inside 720p60 HDMI, PCF8563 RTC",
      shot_i686: "<strong>Native Win32 i686 Proof</strong> — 24/24 FCOMI/FCMOVcc PASS, CPUID EDX=0x0000A119 (2K S-TLB + CR4.PGE)",
      shot_mass200: "<strong>StarCraft MASS200 (336 Entities)</strong> — 16.17 fps avg (peak 26 fps), peak 136.5 MIPS (IPC 0.83–0.93, ~6.5× v6.0)",
      shot_long: "<strong>StarCraft 10-Base PvZ Late Battle</strong> — 40.41 fps @ 1× (peak 44 fps, 85.8 MIPS, HUM 2.43M/s), 3.66M/s HUM @ x16",
      shot_profile: "<strong>1995 SciTech PROFILE.EXE (16bpp)</strong> — 168.15 MB/s REP MOVSD (10.35× v6.0), 58.68 MB/s VRAM clears",
      shot_s3bench: "<strong>Win98 S3BENCH.EXE 10/10 PASS</strong> — 294.13 MB/s DDRAW ColorFill, 140.25 MB/s LFB Write (3.04× v6.0)",
      sil_th_item: "Hardware Metric",
      sil_th_v60: "v6.0 (122.92 MHz)",
      sil_th_v61: "v6.1 (138.28 MHz)",
      sil_th_v62: "v6.2 (147.50 MHz)",
      sil_th_gain: "Real-Silicon Gain",
      arch_tag: "01 / Microarchitecture",
      arch_h2: "3-Wide Superscalar OoO Pipeline + Dual-Issue True 80-Bit x87",
      arch_p: "Designed natively for UltraScale+ BRAM/URAM/LUTRAM/DSP48E2 primitives instead of porting ASIC structures. Click any diagram to zoom, or inspect each subsystem below.",
      zoom_hint: "Click diagram to enlarge",
      cap_uarch: "Complete v5.6 microarchitecture: 17 SystemVerilog modules, 7 split 8-entry issue queues, 2-cycle speculative wakeup cancel.",
      bench_tag: "02 / Benchmarks",
      bench_h2: "19-Workload Performance Progression (v4.9 → v5.6)",
      bench_p: "All 19 bare-metal workloads verified with bit-exact EBX checksums at ddr_lat=25. Real throughput reflects IPC × verified Vivado 2025.2 Post-Route Fmax (v4.9: 187.90 MHz → v5.6: 192.20 MHz, +69.3% geomean real gain).",
      cap_bench: "Left: 12-hour real wall-clock throughput gains. Right: iso-frequency per-GHz positioning vs historical & modern x86 CPUs.",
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
      fpga_tag: "03 / Physical Implementation",
      fpga_h2: "XCKU5P 8-Pblock Die Floorplan & Vivado 2025.2 Timing Closure",
      fpga_p: "LLM-assisted physical synthesis across all 16 clock regions (X0Y0:X3Y3): 4 dominant modules balance within 1 ps at 192.20 MHz, TNS drops -76.3% from v5.4, and total build time is cut to 1h 01m.",
      cap_floor: "Exact 8-Pblock XCKU5P die placement from synth/k62_ku5p_pblocks.xdc (7 top-level + nested X1Y2 ALU0).",
      cap_conv: "Post-route Fmax trajectory across architecture waves and per-module slack balance in out_v56.",
      lesson1_t: "1. 8-Pblock Die Mapping + Top keep_hierarchy",
      lesson1_p: "Maps all 9 top-level units across 16 CRs (<65% LUT util per CR), pins 32 URAM288s onto X2Y0:X2Y1, and nests pblock_alu0 in X1Y2 abutting u_bpu & u_fe to cut 1.15 ns cross-die redirect wires.",
      lesson2_t: "2. 2-Cycle Speculative Wakeup Cancel",
      lesson2_p: "Decouples all 7 issue queues from late L1D tag-miss signals via ld_s2_cancel_q + g2_* tags, preserving 1-cycle back-to-back Load→ALU→ALU wakeup while eliminating 6 of the top-20 critical paths.",
      lesson3_t: "3. Zero-IPC-Cost Dispatch Tree Surgery",
      lesson3_p: "Single-subtractor rob_free/lq_free_cnt/sq_free_cnt, explicit (* keep *) ok_g0/1/2 balanced trees, and static IQ slot matching decoupled from disp_accept drop dispatch depth from 25 to ~8 LUTs.",
      lesson4_t: "4. -no_timing_driven Synth + 4-Thread P&R",
      lesson4_p: "Avoids Vivado 2025.2's single-threaded zero-wireload Timing Opt cliff (>3h) by finishing synth in 8m45s and letting 4-thread opt_design (ExploreWithRemap) + double phys_opt_design optimize real wires.",
      era_tag: "04 / Iso-Frequency Context",
      era_h2: "How Does ku5p-x86 Compare Per-MHz Against Intel & AMD CPUs?",
      era_p: "An honest apples-to-apples positioning of our FPGA softcore's scalar IPC against landmark high-volume Intel & AMD single-core architectures across eras.",
      era_c1_t: "1997–2000: K6-2 & Pentium III",
      era_c1_p: "ku5p-x86 leads decisively per clock: 2.38× INT & 2.84× FP vs AMD K6-2, and ~1.3×–1.8× vs Pentium III (which had 2-wide ALU, 1-issue x87, 40 ROB, and simple 2-level BPU).",
      era_c2_t: "2001–2005: Athlon XP (K7) / K8 (32b)",
      era_c2_p: "On compact scalar 32-bit workloads, ku5p-x86 (10.20 INT/GHz, 12.19 FP/GHz, 1.99 DMIPS/MHz) lands squarely in the Athlon XP / early 32-bit Athlon 64 iso-frequency bracket.",
      era_c3_t: "2021–2025: Zen 4–5 & Raptor/Lion Cove",
      era_c3_p: "Modern flagships lead ~2.2×–3.2× per clock on compact scalar code (and 3×–4.5× on large OS/SPEC workloads with 480–576 ROB, 3–4× Load/cyc, huge L3) — plus 25–30× higher clock (5–6 GHz) and 10–30× AVX-512 SIMD.",
      ver_tag: "05 / Scientific Verification & Quick Start",
      ver_h2: "Dual-Suite Regression Gate & One-Command Reproduction",
      ver_p: "Every architectural change must pass zero-warning Verilator lint, 33 conformance runs, 459 Unicorn fuzz tests, and 14 single-factor probes before sign-off.",
      v1_t: "Lint + F0 Unit",
      v1_p: "Verilator 5.054 -Wall (0 warnings) + 5 core unit tests (partial regs, mul/div, unaligned SQ fwd, REP, ext80 x87).",
      v2_t: "F1 Conformance (33)",
      v2_p: "27 corner-case suites / 33 runs: split CF rollback, CL=0 flags, FLDCW 4 rounding modes, delayed store alias, cross-32B SMC, Win32 ISA.",
      v3_t: "F2 Unicorn Fuzz (459)",
      v3_p: "9 randomized categories totaling 459 tests and 419,114 dynamic x86/x87 instructions checked bit-exact vs Unicorn 2.1.4.",
      v4_t: "P1–P3 Perf Gate",
      v4_p: "14 isolated micro-probes + 19 compiled workloads tracked in JSON baselines (v4.9 → v5.6) with automated regression flagging.",
      copy: "Copy",
      copied: "Copied!",
      footer_l: "ku5p-x86 — Clean-slate SystemVerilog x86-32/x87 softcore for XCKU5P · MIT License",
      footer_r: "Simulation: Verilator 5.054 + Unicorn 2.1.4 · Physical STA: Vivado 2025.2 OOC"
    },
    zh: {
      nav_silicon: "实体板实测",
      nav_arch: "微架构",
      nav_bench: "性能基准",
      nav_fpga: "KU5P 布局与时序",
      nav_era: "同频横向对比",
      nav_verify: "验证与复现",
      eyebrow: "v6.2 实体板实测 · ATK-KU5 @ 147.50 MHz · Win98 SE 与星际争霸 · 裸核 OOC 192.20 MHz",
      hero_title: "面向 XCKU5P 的从零重写 3 发射乱序标准 i686 + 双发射真 80 位 x87 独立 PC SoC",
      hero_sub: "在实体 AMD/Xilinx Kintex UltraScale+ (XCKU5P) 开发板上以 147.500 MHz 实板运行 Windows 98 SE 与六款经典游戏（193,233 LUT / 89.06%）：集成非阻塞 L1D Hit-Under-Miss（星际实测高达 389 万次/秒）、L2 双并发 DDR4 流水读 + 4 项全双工异步 DDR4 桥（UG903 CDC/偏斜全签收）、2,048 项 4 路 BRAM L2 S-TLB + 16 项 I-TLB、JTAG 实时硬件 PMU、S3 Trio64V+ 60.73 Hz 16-bit 2D HAL（10/10 全过）、720p60 HDMI 音视频与千兆 UDP 虚拟盘/键鼠。",
      cta_silicon: "实体板实测展示",
      cta_arch: "探索微架构",
      cta_bench: "19 项基准交互表",
      cta_repo: "访问 GitHub 仓库",
      kpi_soc_lbl: "实体 PC SoC (v6.2)",
      kpi_soc_sub: "193,233 LUT (89.06%) · 0 DRC",
      kpi_ram_lbl: "Win98 REP MOVSD",
      kpi_ram_sub: "较 v6.0 暴涨 10.35× · 双并发 DDR4",
      kpi_s3_lbl: "S3 Trio64V+ 2D",
      kpi_s3_sub: "10/10 全过 · LFB 写 140.3 MB/s",
      kpi_sc_lbl: "星际争霸硬件真帧率",
      kpi_sc_sub: "10 矿后期 40.41 fps · 336 实体 16.17 fps",
      kpi_fmax_lbl: "裸核 OOC 主频",
      kpi_fmax_sub: "nbench INT 1.96 · FP 2.34 (ext80)",
      kpi_fuzz_lbl: "实板硬件 PMU",
      kpi_fuzz_sub: "TLB 停顿 ≤2.5% · 459 Fuzz + UT2b",
      notice_html: "<strong>诚实验证口径说明：</strong>第 00 节全部画面与性能均直接采自 <strong>147.500 MHz 实体 ATK-KU5 开发板</strong>（<code>xcku5p-ffvb676-2-i</code>，Vivado 2025.2，慢角 <code>141.86 MHz</code> / <code>WNS=-0.269 ns</code>，<code>WHS=+0.001 ns</code>，全部 555 条 DDR4 CDC 路径与 6 组格雷码 <code>set_bus_skew</code> 零违例签收），单次实板连跑 Win98 SE 与星际大战超 18.4 亿条指令且 DDR4 req/ack 精确相等；第 02–04 节保留 <code>v5.6</code> 裸核 OOC 跑分（Verilator 5.054 周期 × <code>192.20 MHz</code>，<code>coremark_algo</code> 为洁净室算法内核）。",
      sil_tag: "00 / 实体板实测（v6.2 @ 147.50 MHz）",
      sil_h2: "ATK-KU5 实体板独立运行 Windows 98 SE 与经典游戏",
      sil_p: "以下全部截图与数据均直接采自 147.500 MHz ATK-KU5 实时帧缓冲与 JTAG USER4 硬件 PMU 遥测。v6.2 新增非阻塞 L1D Hit-Under-Miss、L2 双并发 DDR4 流水读、4 项全双工异步 DDR4 桥、2,048 项 4 路 S-TLB + 16 项 I-TLB（反省 -3.0 块 BRAM）并将主频推升至 147.50 MHz —— 星际 10 矿后期实战飙至 40.41 fps，极端 336 单位混战较 v6.1 再涨 +40.9%（较 v6.0 提速约 6.5 倍）。",
      shot_win98: "<strong>Win98 SE 800×600 16-bit</strong> — 147.50 MHz ~25 秒冷启动，60.73 Hz S3 刷新，720p60 HDMI 与硬件 RTC",
      shot_i686: "<strong>原生 Win32 i686 实板验证</strong> — 24/24 FCOMI/FCMOVcc 全过，CPUID EDX=0x0000A119（2K S-TLB + CR4.PGE）",
      shot_mass200: "<strong>星际争霸 MASS200（336 实体大决战）</strong> — 均帧 16.17 fps（峰 26 fps）、峰 136.5 MIPS（IPC 0.83–0.93，~6.5× v6.0）",
      shot_long: "<strong>星际争霸 10 矿 PvZ 后期团战</strong> — Fastest 1× 达 40.41 fps（峰 44、85.8 MIPS、HUM 243 万/秒），x16 达 366 万/秒 HUM",
      shot_profile: "<strong>1995 SciTech PROFILE.EXE (16bpp)</strong> — 168.15 MB/s REP MOVSD（10.35× v6.0），显存清屏 58.68 MB/s",
      shot_s3bench: "<strong>Win98 S3BENCH.EXE 10/10 全过</strong> — DDRAW ColorFill 294.13 MB/s，LFB 写 140.25 MB/s（3.04× v6.0）",
      sil_th_item: "实板测试项目",
      sil_th_v60: "v6.0 (122.92 MHz)",
      sil_th_v61: "v6.1 (138.28 MHz)",
      sil_th_v62: "v6.2 (147.50 MHz)",
      sil_th_gain: "实板提升",
      arch_tag: "01 / 微架构全景",
      arch_h2: "3 发射超标量乱序流水线 + 双发射真 80 位 x87 浮点核",
      arch_p: "不照搬 ASIC 微架构，而是针对 FPGA 原语（BRAM/URAM/LUTRAM/DSP48E2）重新设计每一级流水与多端口存储。点击任意架构图可放大高清浏览，或在下方切换查看各子系统细节。",
      zoom_hint: "点击图片放大查看",
      cap_uarch: "v5.6 完整微架构图：17 个 SystemVerilog 模块、7 个 8 项分裂发射队列、2 周期投机唤醒取消机制。",
      bench_tag: "02 / 基准性能",
      bench_h2: "19 项编译型基准演进（v4.9 → v5.6 真实壁钟吞吐）",
      bench_p: "全部 19 项裸机载荷在 ddr_lat=25 下通过 EBX 哈希比特精确校验。真实吞吐由 IPC × Vivado 2025.2 实测后布线主频换算（v4.9: 187.90 MHz → v5.6: 192.20 MHz，19 项几何平均净增 +69.3%）。",
      cap_bench: "左图：12 小时优化前后真实壁钟吞吐提升。右图：换算每 GHz 后与历代高出货量 Intel/AMD 架构的同频定位。",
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
      fpga_tag: "03 / 芯片物理实现与时序收敛",
      fpga_h2: "XCKU5P 8-Pblock 芯片级物理规划与 Vivado 2025.2 时序收敛",
      fpga_p: "LLM 辅助逐轮分析真实布线报告，将 9 个顶层模块均衡铺满全部 16 个时钟区域（X0Y0:X3Y3）：四大主力模块误差收敛在 1 ps 以内（192.20 MHz），TNS 较 v5.4 暴降 -76.3%，全流程构建仅需 1 小时 01 分钟。",
      cap_floor: "严格对应 synth/k62_ku5p_pblocks.xdc 的 XCKU5P 8-Pblock 物理规划（7 顶层 + X1Y2 嵌套 ALU0）。",
      cap_conv: "跨版本后布线 Fmax 收敛曲线与 out_v56 全部 9 个模块的后布线主频均衡分布。",
      lesson1_t: "1. 8-Pblock 物理规划 + 顶层 keep_hierarchy",
      lesson1_p: "全片 16 个 CR 均低于 65% LUT 利用率，u_l2 精准钉在 X2Y0:X2Y1 的 32 块 URAM 列上，嵌套 pblock_alu0 (X1Y2) 紧贴 u_bpu 与 u_fe，斩断 1.15 ns 跨区重定向长线。",
      lesson2_t: "2. 2 周期投机唤醒取消机制",
      lesson2_p: "通过 ld_s2_cancel_q + g2_* 标记将全部 7 个 IQ 唤醒网从慢速 L1D 缺失信号彻底解耦，在 0 损失保留背靠背 Load→ALU→ALU 1 拍唤醒的同时消融 Top-20 中 6 条关键路径。",
      lesson3_t: "3. 零 IPC 代价派发树外科手术",
      lesson3_p: "单减法器 rob_free/lq_free_cnt/sq_free_cnt、(* keep *) 显式平衡 ok_g0/1/2 派发树、以及将 7 路 IQ 静态槽位匹配从 disp_accept 解耦，将派发深度从 25 级压至 ~8 级 LUT。",
      lesson4_t: "4. -no_timing_driven 综合 + 4 线程物理优化",
      lesson4_p: "规避 Vivado 2025.2 综合阶段单线程零线载爬山 3h+ 悬崖（综合仅 8m45s），由 4 线程 opt_design (ExploreWithRemap) 与双轮 phys_opt_design 基于真实布线延迟完成时序优化。",
      era_tag: "04 / 同频横向定位",
      era_h2: "换算同频率后，与历代主力 Intel / AMD 单核差距有多大？",
      era_p: "透明、不掺水分地将本 FPGA 软核的标量 IPC 放在 x86 历史坐标系里对比，同时清晰拆解频率、缓存与指令集口径差异。",
      era_c1_t: "1997–2000：AMD K6-2 与 Pentium III",
      era_c1_p: "同频全面反超：每 MHz 整数达 K6-2 的 2.38×、浮点达 2.84×，超越 Pentium III 约 1.3×–1.8×（PIII 仅双 ALU、单发射 x87、40 ROB 与简单二级预测器）。",
      era_c2_t: "2001–2005：Athlon XP (K7) / 32 位 K8",
      era_c2_p: "在纯 32 位标量紧凑内核上，ku5p-x86（10.20 INT/GHz、12.19 FP/GHz、1.99 DMIPS/MHz）同频效率已大致追平 Athlon XP / 早期 32 位 Athlon 64。",
      era_c3_t: "2021–2025：Zen 4–5 与 13–15 代酷睿",
      era_c3_p: "当代旗舰同频在紧凑标量内核上领先约 2.2×–3.2×（大型 OS/SPEC 下凭借 480–576 ROB、3–4 Load/拍、巨型 L3 领先 3×–4.5×），外加 25–30× 频率差（5–6 GHz）与 10–30× AVX-512 向量加速。",
      ver_tag: "05 / 科学双验证体系与一键复现",
      ver_h2: "防退化功能/性能双门禁与开箱即用构建命令",
      ver_p: "仓库完全自包含（无任何本机绝对路径依赖），每次迭代须通过 Verilator 零告警、33 项专项一致性、459 项 Unicorn 随机 Fuzz 与 14 项微架构单因子探针。",
      v1_t: "Lint + F0 基础单测",
      v1_p: "Verilator 5.054 -Wall 零告警 + 5 项核心单测（部分寄存器、8/16/32 位乘除、非对齐 SQ 转发、REP、ext80 x87）。",
      v2_t: "F1 专项边界一致性 (33)",
      v2_p: "27 类 / 33 跑次险境：独立 CF 回滚、CL=0 标志保护、FLDCW 4 舍入模式、延迟 Store 别名消歧、跨 32B SMC、Win32 指令。",
      v3_t: "F2 Unicorn 随机 Fuzz (459)",
      v3_p: "9 大类确定性随机程序共 459 例、419,114 条动态 x86/x87 指令与 Unicorn 2.1.4 逐位对齐。",
      v4_t: "P1–P3 性能防退化门禁",
      v4_p: "14 项单因子微探针 + 19 项编译载荷，全程 JSON 基线归档（v4.9 → v5.6）自动拦截退化。",
      copy: "复制",
      copied: "已复制",
      footer_l: "ku5p-x86 — 面向 XCKU5P 的从零重写 SystemVerilog x86-32/x87 软核 · MIT 许可",
      footer_r: "仿真验证：Verilator 5.054 + Unicorn 2.1.4 · 物理静态时序：Vivado 2025.2 OOC"
    }
  };

  const SUBSYSTEMS = [
    {
      id: "fe",
      label: { en: "Frontend & Uop Cache", zh: "前端与微操作缓存" },
      title: { en: "1024-Entry 4-Wide BRAM Uop Cache + Macro-Fused x86 Decode", zh: "1024 项 4 宽 BRAM 微操作缓存 + 宏融合变长译码" },
      desc: {
        en: "Eliminates x86 variable-length decode bottlenecks on hot loops by streaming up to 4 pre-decoded uops/cycle directly from 21 RAMB36 blocks, backed by a 32 KiB 2-way L1I and dual-issue x86/x87 decoder.",
        zh: "在热点循环中通过 21 块 RAMB36 直接每拍供应高达 4 条预译码微操作，彻底绕过 x86 变长译码瓶颈；未命中时由 32 KiB 2 路 L1I 与双路变长译码器无缝衔接。"
      },
      bullets: {
        en: [
          "Zero-idle redirect launch directly into F1 uop_cache & L1I on branch recovery",
          "Macro-fusion of CMP / TEST / ALU / INC / DEC + JCC with 9-bit fused immediate",
          "Speculative D1 length pre-decoder pruned 7→4 lanes (-1.5K LUTs, 4:1 single-LUT6 mux)",
          "Full hardware SMC snoop & line invalidation on self-modifying code"
        ],
        zh: [
          "分支重定向 0 空闲周期直发 F1 Uop Cache 与 L1I",
          "支持 CMP / TEST / ALU / INC / DEC + JCC 宏融合（带 9-bit 融合立即数）",
          "D1 投机长度预译码器从 7 路剪枝至 4 路（省 ~1,500 LUT、单级 LUT6 选通）",
          "完整硬件自修改代码（SMC）监听与缓存行精确作废"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "fetch_decode, uop_cache, l1i_cache" },
        { k: "Post-Route Fmax", v: "192.2 MHz (FE) / 201.5 MHz (L1I)" },
        { k: "LUTs / FFs", v: "37,974 LUT / 11,609 FF" },
        { k: "Block RAM", v: "29 RAMB36 (21 UC + 8 L1I)" }
      ]
    },
    {
      id: "bpu",
      label: { en: "TAGE-SC-L BPU", zh: "TAGE-SC-L 分支预测" },
      title: { en: "6-Table BRAM TAGE-SC-L + 3-Level RAM64M ITTAGE", zh: "6 表 BRAM TAGE-SC-L + 3 级 RAM64M 间接跳转预测" },
      desc: {
        en: "Modern geometric-history TAGE predictor implemented natively in 6 RAMB36 + 4 RAMB18 blocks, augmented with a Statistical Corrector (SC), 16-entry Local History Table, 256-FTB, 16-RAS, and indirect target predictor.",
        zh: "基于 6×RAMB36 + 4×RAMB18 原生构建的现代几何历史 TAGE 预测器，融合统计修正器（SC）、16 项局部历史表、256 项 FTB、16 层 RAS 与 3 级 RAM64M ITTAGE。"
      },
      bullets: {
        en: [
          "6 geometric history tables spanning up to 64-bit Global History Register (GHR)",
          "Cuts emu3000 misprediction from 7.72% (v4.8) down to 3.70%, huff5000 to 4.57%",
          "16-entry LHT fits in single LUT6s (zero MUXF7); parallel target match on RAM64M ITTAGE",
          "1-cycle architectural GHR & RAS checkpoint recovery on misprediction"
        ],
        zh: [
          "6 张几何历史长度表覆盖高达 64-bit 全局分支历史（GHR）",
          "将 emu3000 误预测率从 7.72% 压至 3.70%、huff5000 压至 4.57%",
          "16 项 LHT 压缩至单级 LUT6（0 MUXF7），RAM64M ITTAGE 并行目标比对",
          "分支误预测时单拍精准恢复 GHR 与 16 层 RAS 检查点"
        ]
      },
      specs: [
        { k: "RTL Module", v: "bpu.sv (pblock_bpu X1Y1)" },
        { k: "Post-Route Fmax", v: "195.5 MHz (-0.564 ns)" },
        { k: "LUTs / FFs", v: "6,562 LUT / 5,534 FF" },
        { k: "Block RAM", v: "6 RAMB36 + 4 RAMB18" }
      ]
    },
    {
      id: "be",
      label: { en: "3-Wide OoO Backend", zh: "3 发射乱序后端" },
      title: { en: "64-ROB, 3× Int ALU, Split CF RF, 7 Split IQs & 2-Cyc Spec Cancel", zh: "64 ROB、3 路并行整数 ALU、独立 CF 寄存器与 2 周期投机唤醒" },
      desc: {
        en: "Full 3-wide parallel-prefix rename right through branches, FLDCW, and rolling x87 stack mutations. Engineered around UltraScale+ RAM32M16 / RAM64M8 multi-bank LVT structures.",
        zh: "支持全 3 路并行前缀重命名直通分支、FLDCW 与滚动 x87 栈操作，所有核心表项均按 UltraScale+ RAM32M16 / RAM64M8 多体 LVT 原语深度定制。"
      },
      bullets: {
        en: [
          "Split Carry Flag (CF) physical register file eliminates false INC/DEC flag serialization",
          "3-cluster 5-bank LVT RAM64M8 Int PRF (64×32b) + 4-bank RAM32M16 ROB + 16 checkpoints",
          "2-cycle speculative wakeup cancel (ld_s2_cancel_q + g2_*) decouples all 7 IQs from L1D miss",
          "Zero-latency Move & Zero-Idiom rename elimination + Win32 CMOV/BSF/BSR/BT*/SHLD/CMPXCHG"
        ],
        zh: [
          "独立 Carry Flag (CF) 物理寄存器文件彻底消除 INC/DEC 的假标志链依赖",
          "3 簇 5-Bank LVT RAM64M8 整数 PRF + 4-Bank RAM32M16 ROB + 16 单拍检查点",
          "2 周期投机唤醒取消（ld_s2_cancel_q）在保住 Load→ALU→ALU 1 拍唤醒的同时解耦 7 路 IQ",
          "零延迟 Move/Zero-Idiom 重命名消除 + 完整 Win32 CMOV/BSF/BSR/BT*/SHLD/CMPXCHG 扩展"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "ooo_backend, int_alu, int_muldiv" },
        { k: "Post-Route Fmax", v: "192.2 MHz (BE) / 208.1 MHz (MulDiv)" },
        { k: "LUTs / LUTRAM", v: "56,660 LUT / 4,700 LUTRAM" },
        { k: "FFs / DSP", v: "14,441 FF / 4 DSP48E2" }
      ]
    },
    {
      id: "mem",
      label: { en: "LSU & 4-Bank L1D", zh: "乱序 LSU 与 4-Bank L1D" },
      title: { en: "Dual-AGU OoO LSU + 64 KiB 4-Way 4-Bank L1D Cache", zh: "双 AGU 乱序访存单元 + 64 KiB 4 路 4-Bank L1D" },
      desc: {
        en: "Issues 1 Load AGU + 1 Store AGU simultaneously every cycle with 3-cycle speculative Load-to-Use, unaligned cross-32B single-cycle L1D reads, and full out-of-order memory disambiguation.",
        zh: "每拍同时发射 1 路 Load AGU + 1 路 Store AGU，具备 3 拍投机 Load-to-Use、单拍跨 32B 非对齐 L1D 读取以及完整乱序访存违例检测与精确恢复。"
      },
      bullets: {
        en: [
          "16-entry Load Queue + 16-entry Store Queue with partial-byte store-to-load forwarding",
          "2-stage pure-FF memory violation encoder (viol_vec_q) + pipelined 4×256b SMC Bloom filter",
          "64 KiB 4-way 4-bank L1D (32 RAMB36 + 4 RAMB18) + 16×64B write-combining + fast REP MOVSD",
          "Aligned-0 fast path in x87_expand bypasses 96→64 byte barrel shifter"
        ],
        zh: [
          "16 项 LQ + 16 项 SQ，支持任意非对齐与部分字节 Store-to-Load 精确前递",
          "2 级纯 FF 访存违例编码器（viol_vec_q）+ 流水化 4×256b SMC 布隆过滤器",
          "64 KiB 4 路 4-Bank L1D（32 RAMB36 + 4 RAMB18）+ 16×64B 写合并 + REP 加速",
          "x87_expand 对齐 0 偏移直通路径绕过 96→64 桶形移位器，斩断关键路径"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "lsu, x87_expand, l1d_cache" },
        { k: "Post-Route Fmax", v: "192.2 MHz (LSU & L1D)" },
        { k: "LUTs / FFs", v: "16,924 LUT / 8,167 FF" },
        { k: "Block RAM", v: "32 RAMB36 + 4 RAMB18" }
      ]
    },
    {
      id: "l2",
      label: { en: "1 MiB URAM288 L2", zh: "1 MiB URAM288 L2 缓存" },
      title: { en: "1 MiB 4-Way Unified On-Chip UltraRAM L2 + Stream Prefetcher", zh: "1 MiB 4 路片上统一 UltraRAM L2 缓存 + 硬件流式预取" },
      desc: {
        en: "Exploits half of the XCKU5P's dedicated UltraRAM288 fabric (32 blocks on the X2Y0:X2Y1 column) to absorb working sets completely on-chip at 230.8 MHz with positive timing slack.",
        zh: "充分利用 XCKU5P 半数专用 UltraRAM288 资源（精确布局于 X2Y0:X2Y1 列的 32 块 URAM），以 230.8 MHz 正时序裕量把热点数据集全部留在片上。"
      },
      bullets: {
        en: [
          "4-way set-associative 256-bit data path (32× URAM288 = 1,024 KiB data + 16 RAMB36 tags)",
          "Hardware stream prefetcher detects sequential miss strides & prefetches ahead of DDR latency",
          "Handles dirty writebacks, L1I/L1D fills, and coherent SMC snoop invalidations",
          "Zero timing pressure: +0.217 ns positive slack @ 219.8 MHz (230.8 MHz post-route)"
        ],
        zh: [
          "4 路组相联 256-bit 宽数据通路（32×URAM288 = 1,024 KiB 数据 + 16 RAMB36 标签）",
          "硬件流式预取器自动识别连续访存步长，提前隐藏片外 DDR 延迟",
          "统一服务 L1I/L1D 填充、脏行写回与一致性监听",
          "在 219.8 MHz 目标下仍具 +0.217 ns 正裕量（后布线实测 230.8 MHz）"
        ]
      },
      specs: [
        { k: "RTL Module", v: "l2_uram_cache.sv (pblock_l2)" },
        { k: "Post-Route Fmax", v: "230.8 MHz (+0.217 ns)" },
        { k: "UltraRAM / BRAM", v: "32 URAM288 (50%) + 16 RAMB36" },
        { k: "LUTs / FFs", v: "3,408 LUT / 2,639 FF" }
      ]
    },
    {
      id: "fpu",
      label: { en: "Dual-Issue ext80 x87", zh: "双发射真 80 位 x87 FPU" },
      title: { en: "Full-Clock Dual-Issue True 80-Bit Extended-Precision x87 FPU", zh: "全主频双发射真 80 位扩展精度 x87 浮点单元" },
      desc: {
        en: "Dedicated dual-pipe ext80 execution engine backed by 49 DSP48E2 slices, 8 RAMB36 initial-approximation ROMs, 64×80b LVT FP PRF, and out-of-order FLDCW control-word renaming.",
        zh: "采用 49 块 DSP48E2 与 8 块 RAMB36 初始近似查找表打造的双流水真 80 位浮点引擎，搭配 64×80b 3-Bank LVT 浮点寄存器堆与乱序 FLDCW 重命名，nbench FP 飙升至 2.343。"
      },
      bullets: {
        en: [
          "Pipe 0: 3-cycle FADD / FSUB / FCOM / FCHS / FABS / FNSTSW; Pipe 1: 3c FMUL, 9c FDIV, 12c FSQRT",
          "True 64-bit significand + 15-bit exponent IEEE-754 ext80 with all 4 rounding & precision modes",
          "Parallel round_ext80 incrementer & sticky-OR cuts FDIV/FSQRT writeback slack cleanly",
          "Drives nb_nnet to 3.31× real speedup and nb_lu to 2.02× (2.84× AMD K6-2 FP per MHz)"
        ],
        zh: [
          "Pipe 0：3 拍 FADD/FSUB/FCOM/MISC；Pipe 1：3 拍 FMUL、9 拍 FDIV、12 拍 FSQRT",
          "完整 64 位尾数 + 15 位指数真 ext80 精度，完整支持 4 种 IEEE-754 舍入与 24/53/64 位精度模式",
          "round_ext80 并行舍入加法器与粘滞位规约并行计算，零延迟代价收敛时序",
          "nb_nnet 真实提速 3.31×、nb_lu 提速 2.02×，同频浮点效率达 AMD K6-2 的 2.84×"
        ]
      },
      specs: [
        { k: "RTL Modules", v: "x87_fpu, x87_divsqrt_rom" },
        { k: "Post-Route Fmax", v: "194.3 MHz (-0.597 ns)" },
        { k: "DSP48E2 / BRAM", v: "49 DSP48E2 + 8 RAMB36" },
        { k: "LUTs / FFs", v: "10,969 LUT / 5,390 FF" }
      ]
    }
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
    { item: { en: "Full PC SoC LUTs / BRAM / Clock", zh: "整机 LUT / BRAM 与主频" }, v60: "202,910 (93.5%) @ 122.92 MHz", v61: "191,848 (88.4%) @ 138.28 MHz", v62: "193,233 (89.1%) · 389.5 BRAM @ 147.50 MHz", gain: "+20.0% Fmax & -3 BRAM vs v6.1", cls: "c-emerald" },
    { item: { en: "SciTech PROFILE REP MOVSD (16bpp / 8bpp)", zh: "SciTech PROFILE 系统内存 REP MOVSD" }, v60: "16.24 MB/s", v61: "111.68 MB/s (62.84 MB/s 16b)", v62: "168.15 MB/s (129.63 MB/s 8b)", gain: "10.35× vs v6.0 (+50.6% peak)", cls: "c-emerald" },
    { item: { en: "SciTech PROFILE 640×480×8 Clears / Blt", zh: "SciTech PROFILE 640×480×8 显存清屏/拷贝" }, v60: "42.05 / 41.74 MB/s", v61: "54.79 / 52.87 MB/s", v62: "58.68 / 56.92 MB/s (200.3 clr/s)", gain: "+39.5% / +36.4% vs v6.0", cls: "c-cyan" },
    { item: { en: "Win98 S3BENCH 2D Self-Tests", zh: "Win98 S3BENCH 2D 像素回读自检" }, v60: "8 / 10 PASS", v61: "10 / 10 PASS", v62: "10 / 10 PASS", gain: "100% bit-exact HAL", cls: "c-emerald" },
    { item: { en: "S3BENCH DDRAW HW ColorFill (512×384)", zh: "S3BENCH DDRAW 硬件 ColorFill" }, v60: "177.21 MB/s", v61: "278.13 MB/s", v62: "294.13 MB/s (147.1 Mpix/s)", gain: "+66.0% vs v6.0", cls: "c-emerald" },
    { item: { en: "S3BENCH DDRAW CPU Lock() LFB Write", zh: "S3BENCH DDRAW CPU LFB 写带宽" }, v60: "46.08 MB/s", v61: "130.98 MB/s", v62: "140.25 MB/s (70.1 Mpix/s)", gain: "3.04× vs v6.0", cls: "c-emerald" },
    { item: { en: "S3BENCH TextOutA / Bresenham Vectors", zh: "S3BENCH 硬件文字 / 矢量画线" }, v60: "76,067 ch/s · 7,942 ln/s", v61: "178,533 ch/s · 15,099 ln/s", v62: "190,133 ch/s · 16,058 ln/s", gain: "2.50× / 2.02× vs v6.0", cls: "c-cyan" },
    { item: { en: "StarCraft Early/Mid Base (LONG.REP 1×)", zh: "星际争霸前中期基地（LONG.REP 1×）" }, v60: "23.77 fps", v61: "33.65 fps (56.9 MIPS)", v62: "36.47 fps (peak 42 · 87.0 MIPS)", gain: "+53.4% FPS · HUM 1.86M/s", cls: "c-purple" },
    { item: { en: "StarCraft 10-Base PvZ Late Battle (1×)", zh: "星际争霸 10 矿后期 PvZ 团战（1×）" }, v60: "11.0–20.6 fps", v61: "32.04 fps (58.8 MIPS)", v62: "40.41 fps (peak 44 · 85.8 MIPS)", gain: "+26.1% vs v6.1 · HUM 2.43M/s", cls: "c-emerald" },
    { item: { en: "StarCraft 336-Entity Battle (MASS200)", zh: "星际争霸 336 实体同屏大混战（MASS200）" }, v60: "2.22–2.72 fps (~24.5 MIPS)", v61: "11.48 fps (124.2 MIPS)", v62: "16.17 fps (peak 26 · 136.5 MIPS)", gain: "+40.9% vs v6.1 (~6.5× v6.0)", cls: "c-emerald" },
    { item: { en: "Live Hardware PMU (StarCraft Stall Profile)", zh: "实板硬件 PMU（星际实战停顿拆解）" }, v60: "N/A", v61: "N/A", v62: "HUM 1.44–3.89M/s · TLB 1.6–2.5% · L2 5.4–7.5%", gain: "Live JTAG USER4 Bank 5", cls: "c-cyan" }
  ];

  const F49 = 187.90, F56 = 192.20;
  let lang = (navigator.language || "").toLowerCase().startsWith("zh") ? "zh" : "en";
  let activeSubsys = "fe";
  let activeCat = "all";
  let activeMetric = "real";

  function renderSiliconTable() {
    const tbody = document.getElementById("siliconTbody");
    if (!tbody) return;
    tbody.innerHTML = SILICON_ROWS.map((r) => `
      <tr>
        <td><strong>${r.item[lang]}</strong></td>
        <td>${r.v60}</td>
        <td>${r.v61}</td>
        <td><strong>${r.v62}</strong></td>
        <td class="${r.cls}"><strong>${r.gain}</strong></td>
      </tr>
    `).join("");
  }

  function applyLang() {
    const d = I18N[lang];
    document.documentElement.lang = lang === "zh" ? "zh-CN" : "en";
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
    renderSubsystems();
    renderBenchTable();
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

  document.addEventListener("DOMContentLoaded", () => {
    const langBtn = document.getElementById("langToggle");
    if (langBtn) {
      langBtn.addEventListener("click", () => {
        lang = lang === "en" ? "zh" : "en";
        applyLang();
      });
    }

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

    // Lightbox for SVG diagrams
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
          await navigator.clipboard.writeText(cmdCode.innerText);
          copyBtn.textContent = I18N[lang].copied;
          setTimeout(() => { copyBtn.textContent = I18N[lang].copy; }, 1600);
        } catch (_) {}
      });
    }

    applyLang();
  });
})();
