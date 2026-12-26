> This is the README of the original v6.4, kept as it was; for the present version see [../README.md](../../README.md) (Chinese).

# ku5p-x86

**Clean-Slate 3-Wide Superscalar Out-of-Order i686 + Dual-Issue 80-Bit x87 Standalone PC SoC Running Windows 98 SE on Physical AMD/Xilinx Kintex UltraScale+ (XCKU5P)**

[![Interactive Docs](https://img.shields.io/badge/GitHub%20Pages-Architecture%20%26%20Benchmarks-0ea5e9?style=flat-square)](https://apache2046.github.io/ku5p-x86/)
[![Physical Silicon](https://img.shields.io/badge/ATK--KU5%20Silicon-Win98%20SE%20%40%20160.00%20MHz%20(WNS%20%2B0.000ns)-10b981?style=flat-square)](#physical-silicon-pc-soc-windows-98-se--classic-games)
[![OOC Core Fmax](https://img.shields.io/badge/Vivado%202025.2%20Core%20OOC-192.20%20MHz%20(XCKU5P)-0284c7?style=flat-square)](../../synth/reports/v5.6/route_timing.rpt)
[![Verilator -Wall](https://img.shields.io/badge/Verilator%20-Wall-0%20Warnings-22c55e?style=flat-square)](../../Makefile)
[![Win98 & i686 UTs](https://img.shields.io/badge/Standard%20UTs-UT0..7%20%2B%20W1..26%20%2B%209%2F9%20Chipset%20PASS-a855f7?style=flat-square)](../../sim/run_ut_suite.py)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=flat-square)](../../LICENSE)

**English** | [简体中文](README-v6.4.zh-CN.md) | [Interactive Web Page (GitHub Pages)](https://apache2046.github.io/ku5p-x86/)

---

> **Verification Scope & Engineering Honesty Notice**
> - **Verified Live on Physical XCKU5P Silicon (ALIENTEK ATK-KU5, `xcku5p-ffvb676-2-i`) — `v6.4` (`160.000 MHz`, ZERO-VIOLATION `-2I 100 °C` Closure!)**: Full standalone PC SoC closed with **ZERO timing violations at `160.000 MHz` (`6.250 ns`)** in Vivado 2025.2 (`-2I 100 °C / 0.825V` industrial slow-corner: **`WNS = +0.000 ns`**, **`TNS = 0.000 ns`** across `301,008` endpoints, **`WHS = +0.004 ns`**, **`THS = 0.000 ns`**, **`WPWS = 0.000 ns`**, **`0` DRC**, **`+15.24 MHz`** slow-corner Fmax jump over `v6.3`'s `144.76 MHz`; all `555` `clk_soc_raw ↔ mmcm_clkout0` DDR4 CDC endpoints `+1.367/+1.359 ns` & 6 Gray-pointer `set_bus_skew` checks `≤ 0.886 ns` met; **`162,304` CLB LUTs (`74.81%`, `-30,803` LUTs vs `v6.3` / `-40,606` vs `v6.0`!)**, `76,136` FFs (`17.55%`), `418` BRAM (`87.08%`), `64/64` URAM, `71` DSP; STA reports in [`synth/reports/v6.4_pc_soc/`](../../synth/reports/v6.4_pc_soc/)). Adds **8,192-entry 32 MiB 4-way BRAM L2 S-TLB + dual-pipe non-flushing speculative `spec_ld`/`spec_st` D-TLB refill**, **4-stream signed-stride L2 prefetcher + 4-in-flight DDR4 read pipeline**, **zero-flush `PUSHFD`/`POPFD`/`MOV Sreg`/`RDTSC` + `PUSH imm` fusion + livelock-proof 16-entry REP Trip-Count Predictor**, **S3 Trio64V+ 64-bit streaming Solid Fill & funnel-shifted VRAM→VRAM BitBLT**, and **`-30.8K` LUT physical-synthesis diet** (`4-bank LUTRAM Uop Queue`, `AreaOptimized_high`). Cold-boots **Microsoft Windows 98 SE** (`800×600` 16-bit High Color inside `1280×720p60` HDMI + PCF8563 hardware RTC) in **~12–15s**, passes **`I686W98.EXE` (`24/24`)**, passes **`S3BENCH.EXE` `10/10`** (**`443.55–470.81 MB/s`** DDRAW ColorFill `+38.7%–+47.2%`, **`204.53 MB/s`** DDRAW VRAM→VRAM Blt = **`3.67×` vs `v6.3`!!**, **`304.41 MB/s`** DDRAW `Lock()` LFB Write = **`6.61×` vs `v6.0`**, **`157.86 MB/s`** DIB Blit, **`216,967 chars/s`**, **`20,904 lines/s`**), and runs **StarCraft: Brood War** at **`24.87 fps` avg / peak `34 fps` / `1.044 IPC` / `166.97 MIPS`** (`+15.7%` FPS vs `v6.3`, `~10×` vs `v6.0`, sustained **`>1.0 IPC`**, `TLB_walk 0.8%`, `L2_DDR4 3.0%`, `UC_hit 57.2%`, `Flush 1.58%`) in 336-entity `MASS200` combat and **`34.78 fps` (peak `41`) @ `1×` / `0.851 IPC` (`136.23 MIPS`, `+9.0%` vs `v6.3`, `L2_DDR4 2.6%`, peak `39 fps`) @ `x16`** in 10-base late-game `LONG.REP`!
> - **Verified in Cycle-Exact Simulation (`v6.4` Full SoC UT Suite + `v5.6` OOC Core Baseline)**: Verilator 5.054 (`0` `-Wall` warnings), `UT0..UT7` incl. coupled async L2+DDR4 pipeline stress `[UT2b]` & **`W1..W26`** (`26/26`) Windows 98 / i686 compatibility UTs (`[W24]` `MLP = 2.68×` & `6MiB_TLB = 24,839c`, `[W26]` Zero-Flush + REP Trip-Count + ScanDisk `D5`), **`9/9`** PC/AT chipset UTs, **`4-Bench nbench INT Geomean IPC = 1.9264` (`3.71×` / `3.72×` cycle speedup)**, `42/42` conformance runs, `122/122` files (`6,100/6,100` cases) 86Box PM/V86/paging suite, `151/151` fast / `459/459` full randomized Unicorn 2.1.4 fuzz tests, and `192.20 MHz` OOC bare-core sign-off (`nbench`, `C-Ray`, `Dhrystone`, `CoreMark-Algo` below are computed from Verilator cycles × `192.20 MHz` OOC Fmax).

---

## Physical Silicon PC SoC (Windows 98 SE & Classic Games — `v6.4 @ 160.00 MHz`, `WNS = +0.000 ns`)

All screenshots and metrics below were captured directly from the live **160.000 MHz ATK-KU5 FPGA** (`v6.4`, `-2I 100 °C` timing-closed bitstream) framebuffer and JTAG `USER4` Bank 5 + Bank 6 hardware PMU telemetry:

| Win98 SE `800×600` 16-bit (`~12–15s` cold boot / `HDMI 1280×720p60`) | Native Win32 `-march=i686` (`FCOMI/FCMOVcc` 24/24 PASS + `PGE`) |
| :---: | :---: |
| ![Win98 800x600 16-bit Desktop](assets/silicon/win98_800x600_16bit.png) | ![i686 Hardware Verification](assets/silicon/i686_fcomi_fcmov_pass.png) |

| StarCraft: Brood War (`MASS200` 336-Entity: **`24.87 fps` / `1.044 IPC` / `167.0 MIPS`**) | StarCraft: Brood War (`LONG.REP` 10-Base Late: **`34.78 fps` @ `1×` / `0.851 IPC` @ `x16`**) |
| :---: | :---: |
| ![StarCraft 336-entity battle](assets/silicon/starcraft_mass336.png) | ![StarCraft 10-base late game](assets/silicon/starcraft_long_late.png) |

| 1995 SciTech `PROFILE.EXE` (`104.41 MB/s` RAM `STOSD` / `5,753 ln/s`) | Win98 `S3BENCH.EXE` **`10/10 PASS`** (**`443.6–470.8 MB/s`** ColorFill / **`204.5 MB/s`** `3.67×` VRAM Blt!) |
| :---: | :---: |
| ![SciTech PROFILE 640x480 16bpp](assets/silicon/scitech_profile_640x480_16bit.png) | ![S3BENCH DirectDraw 16-bit](assets/silicon/s3bench_ddraw_16bit.png) |

### Full PC SoC Silicon Progression (`v6.0` → `v6.1` → `v6.2` → `v6.3` → **`v6.4 @ 160.00 MHz`**, Vivado 2025.2)

![ku5p-x86 Real-Silicon Evolution v6.0 to v6.4](assets/silicon_evolution_v64.svg)

| Subsystem / Benchmark | `v6.0` (`122.92 MHz`) | `v6.1` (`138.28 MHz`) | `v6.2` (`147.50 MHz`) | `v6.3` (`160.00 MHz`) | **`v6.4` (`160.00 MHz`)** | Gain / Notes |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Full PC SoC Resources & Timing** | `202,910` LUT (`93.5%`)<br>slow-corner `119.12 MHz` | `191,848` LUT (`88.4%`)<br>slow-corner `133.58 MHz` | `193,233` LUT (`89.1%`)<br>slow-corner `141.86 MHz` | `193,107` LUT (`89.01%`), `408.5` BRAM<br>`WNS -0.658 ns` (`144.76 MHz` slow-corner) | **`162,304` LUT (`74.81%`)**, `76,136` FF, **`418` BRAM**, `64` URAM, `71` DSP<br>**`WNS +0.000 ns` (`TNS 0.000 ns`), `WHS +0.004 ns`**, **`160.00 MHz` `-2I 100 °C` CLOSED**, `0` DRC | **`-30,803` LUTs (`-14.2%` of FPGA) & `+15.24 MHz` slow-corner Fmax vs `v6.3`** (`-40,606` LUTs vs `v6.0`); all 555 DDR4 CDC (`+1.367/+1.359 ns`) & 6 `set_bus_skew` (`≤0.886 ns`) met |
| **Standard `i686` Silicon Proof** | `24/24 PASS` | `24/24 PASS` | `24/24 PASS` | `24/24 PASS` | **`24/24 PASS`** (`CPUID.01 EAX=0x0000058C`, `EDX=0x0000A119`) | 8,192-entry 32 MiB L2 S-TLB + dual-pipe `spec_ld`/`spec_st` refill + `CR4.PGE` |
| **Win98 `S3BENCH.EXE` (`800×600×16`)** | `8/10 PASS`<br>ColorFill `177.21 MB/s`<br>VRAM Blt `N/A`<br>LFB `46.08 MB/s` | `10/10 PASS`<br>ColorFill `278.13 MB/s`<br>LFB `130.98 MB/s`<br>`15.1k ln/s` / `178.5k ch/s` | `10/10 PASS`<br>ColorFill `294.13 MB/s`<br>LFB `140.25 MB/s`<br>`16.1k ln/s` / `190.1k ch/s` | `10/10 PASS`<br>ColorFill `319.82 MB/s`<br>VRAM Blt `55.80 MB/s`<br>LFB `299.37 MB/s`<br>DIB `146.50 MB/s` | **`10/10 PASS`**<br>**DDRAW ColorFill `443.55–470.81 MB/s`**<br>**DDRAW VRAM→VRAM Blt `204.53 MB/s`**<br>**DDRAW LFB Write `304.41 MB/s`**<br>DIB **`157.86 MB/s`**, GDI Blt **`86.99 MB/s`**<br>**`20,904 ln/s`** / **`216,967 ch/s`** | **64-bit streaming ColorFill (`+38.7%–+47.2%`) & funnel-shifted VRAM→VRAM BitBLT (`3.67×` vs `v6.3`!!)**; LFB Write **`6.61×`**, TextOut **`2.85×`**, Vectors **`2.63×`** vs `v6.0` |
| **StarCraft `MASS200` (336-Entity Battle)** | `2.22–2.72 fps`<br>(`~24.5 MIPS`) | `11.48 fps`<br>(`124.2 MIPS`) | `16.17 fps` avg (pk `26`)<br>`122.9 MIPS` (`IPC 0.833`)<br>`TLB 10.3%`, `Flush 4.0%` | `21.49 fps` avg (pk `31`)<br>`158.72 MIPS` (`IPC 0.992`)<br>`L1Dm 7.9%`, `L2m 3.9%`<br>`TLB 1.1%`, `Flush 1.8%` | **`24.87 fps` avg** (pk **`34 fps`**; post-climax `34.85 fps`/pk `37`)<br>**`166.97 MIPS`** (**`IPC 1.044`**, sustained **`>1.0`!**)<br>`L1Dm 6.1%`, `L2_DDR4 3.0%`, **`TLB_walk 0.8%`**, **`UC_hit 57.2%`**, **`Flush 1.58%`** | **`+15.7%` FPS & `+5.2%` IPC at iso-`160 MHz` vs `v6.3` (`~10×` vs `v6.0`!)**; `L1Dm` `-23%`, `L2_DDR4` `-23%`, `TLB_walk` `-27%`; Bank-6 7-way: `cond 80.2% / mmu 11.9% / sys 3.2% / rep 2.4% / ret 1.3% / ind 0.6% / viol 0.4%` |
| **StarCraft `LONG.REP` (10-Base Late Game)** | `11.0–20.6 fps` (`1×`) | `32.04 fps` @ `1×`<br>`23.32 fps` @ `x16` (`89.2 MIPS`) | `40.41 fps` @ `1×`<br>`21.27 fps` @ `x16` (`95.3 MIPS`, `IPC 0.646`) | `34.99 fps` @ `1×`<br>`27.85 fps` @ `x16` (`125.04 MIPS`, `IPC 0.781`, `L1Dm 14.5%`) | **`34.78 fps` @ `1×`** (pk **`41 fps`**, `29:35` main base, `89.54 MIPS`, `Flush 1.25%`)<br>**`x16`: `136.23 MIPS` (`IPC 0.851`!)**, `24.93–25.69 fps` avg (pk **`39 fps`**), `L1Dm 11.3%`, **`L2_DDR4 2.6%`**, `TLB 1.5%`, `Flush 1.35%`, **`HUM 3.65M/s`** | **`x16` late combat `+9.0%` IPC/MIPS at iso-`160 MHz` vs `v6.3`** (`+31.7%` IPC vs `v6.2`); `L1D_miss` `-22%`, `rep` flush **`1.4%`**, `sys` flush **`2.5%`**, `1×` locked at engine tick cap (`35–41 fps`) |

#### What Changed in `v6.4` (Three-Wave Throughput Overhaul, `-30.8K` LUT Diet & Zero-Violation `-2I 100 °C` `160.000 MHz` Closure)
- **8,192-Entry (32 MiB) 4-Way BRAM L2 S-TLB & Dual-Pipe Speculative D-TLB Refill**: Quadrupled L2 S-TLB (`2,048×4` sets, `8 RAMB36 + 4 RAMB18` + `1 RAMB18` BRAM PLRU), added collision-free dual-pipe `spec_ld_q` + `spec_st_q` speculative refill with 0-CE payload capture and pure-FF replay mux, pre-registered cross-page `p1_vpn_q`, and rebuilt 16-entry L1 I-TLB/D-TLB lookup trees as explicit 2-level scalar LUT6 OR-trees — cutting `MASS200` `TLB_walk` down to **`0.8%`**.
- **Zero-Flush `PUSHFD`/`POPFD`/`MOV Sreg`/`RDTSC`, `PUSH imm` Fusion & REP Trip-Count Predictor**: Eliminated full-ROB flushes on arithmetic-flag `POPFD`, `PUSHFD`, `MOV reg, Sreg`, and `RDTSC`; fused `PUSH imm` into a single store-immediate uop; added a compact 16-entry PC-indexed **REP Trip-Count Predictor** (`0`-flush loop exit + `0`-flush 4×→1× tail + livelock-proof `redirect_rep_bypass` immediate confidence demotion validated on Win98 ScanDisk & `[W26]` `D5`) — cutting total `Flush` down to **`1.25%–1.58%`** (`rep` `1.4%–2.4%`, `sys` `2.0%–3.2%`).
- **4-Stream Signed-Stride L2 Prefetcher & 4-In-Flight DDR4 Pipeline**: Upgraded `l2_uram_cache.sv` to 4 signed-stride (`±1..±8` lines) streams pipelined into `S_TAG_WAIT` + 4-in-flight L2→DDR4 read pipeline — boosting `[W24]` 2-way MLP to **`2.68×`** (`2.09×` in `v6.3`) and slashing live StarCraft `L2_DDR4` stalls to **`2.6%–3.0%`**.
- **S3 Trio64V+ 64-Bit Streaming Solid Fill & Funnel-Shifted VRAM→VRAM BitBLT**: Added 8-byte/beat streaming `E_BLT_WR` Solid ColorFill and 64-bit unaligned funnel-shifted `E_BLT_RD0/RD1/WR` Screen→Screen SRCCOPY BitBLT + locally registered `px16`/`pitch` in `s3_accel.sv` — pushing real-silicon **DDRAW HW VRAM→VRAM Blt `3.67×`** (`55.80 → 204.53 MB/s`) and **DDRAW HW ColorFill `+38.7%–+47.2%`** (`319.82 → 443.55–470.81 MB/s`)!
- **`-30,803` LUT Physical Synthesis Diet & Full `-2I 100 °C` `160.000 MHz` Timing Closure**: Migrated Uop Queue to 4-bank `RAM32M16` LUTRAM (`uq_b0..b3`) with pre-registered `uq_ra0..3_q`, compacted `aux_q` (`16→8`), moved SQ shift to `sq[sq_h]` drain, removed `agu_st_valid` from `sq_xpage`/`alloc`, pre-computed `seg_base +3/+16`, replicated `l1i` `hw_rep`, and synthesized with Vivado 2025.2 `AreaOptimized_high` + `ExploreArea` + `AltSpreadLogic_high` — dropping full PC SoC LUTs from **`193,107 (89.01%)` → `162,304 (74.81%)`** and closing **`WNS = +0.000 ns`, `TNS = 0.000 ns`, `WHS = +0.004 ns`** at **`160.000 MHz`** (`+15.24 MHz` slow-corner Fmax gain)!

#### Prior `v6.3` Milestone (Speculative S-TLB Refill, 64 KiB L1I, ITTAGE, Store-HUM & 64-Bit WC LFB)
- **Non-Flushing Speculative 2-Cycle L2 S-TLB → L1 D-TLB Refill & Tree-PLRU**: Eliminated full-ROB pipeline flushes on L1 D-TLB misses that hit the 2,048-entry L2 S-TLB via a livelock-proof 1-entry replay buffer in `ooo_backend.sv` + 15-bit Tree-PLRU + 2-level 4×4 balanced OR-trees (`-1.2 ns` on D-TLB lookup) — slashing live StarCraft `TLB_walk` stalls from `10.3%–13.7%` down to **`1.1%–1.8%` (`-89%`)** and accelerating `[W24] 6MiB_TLB` by **`2.32×`**.
- **Frontend, BPU & Exact 32K×1 Evicted-Code Page Bitmap**: Upgraded L1I to **64 KiB 4-way** (`16 RAMB36 + 2 RAMB36` TDP tags); replaced the 16-entry evicted-line CAM with a **3× `32,768×1` BRAM exact 4 KiB physical evicted-code page bitmap** (zero false UC/FTB/RAS wipes); preserved UC/FTB/RAS across flat 32-bit Ring-3↔Ring-0 interrupts; excluded `RET` from ITTAGE and upgraded ITTAGE to **3× `RAMB36E2`** + architectural BPU rollback (`bpu_arch_restore` restoring `arch_ghr`/`arch_phr`/`arch_ras_tos` on non-branch flushes) — lifting `MASS200` `UC_hit` from `38.6% → 55.9%` and slashing `Flush` from `4.0% → 1.8%` (`ret=1.9%`, `ind=1.1%`, `viol=0.4%`).
- **L1D Store-HUM, Non-Blocking L2 Prefetch & 64-Bit S3 Write-Combining LFB FIFO**: Added **Store Hit-Under-Miss** + **4-entry store-line way micro-cache** + **0-bubble dirty victim capture** + `refill_buf/CE` decoupling (C1a) in `l1d_cache.sv`; added non-blocking 1-cycle **`S_PF_SEND`** prefetch dispatch + clean-way rescue + `1× RAMB36` PLRU in `l2_uram_cache.sv` (`[W24]` 2-in-flight MLP jumps `1.50× → 2.09×`!); added an **8-entry 64-bit Write-Combining Posted LFB FIFO** in `pc_s3_pci_bridge.sv` / `s3_trio64.sv` with strict drain barriers before reads/2D engine ops — boosting real-silicon DirectDraw `Lock()` LFB Write **`2.13×`** (`140.25 → 299.37 MB/s`)!
- **Backend IPC, Bank-6 7-Way Flush PMU & `160.000 MHz` Timing**: Made `IN`/`OUT` (except A20/8042/PCI-CFG ports) and `SYS_FWAIT` zero-flush; extended inline retire to **4 uops/cyc** (killing the 25% retire bubble on `CALL` & 4× `REP`); deferred `mem_viol` flush past older ready instructions; split `x87_trans.sv` `ST_PREP` + shared 84-bit shifter (`C6`), pipelined `x87_expand.sv` rare path (`C10`), and exposed **JTAG `USER4` Bank 6** (`0x55A6`) 7-way mutually-exclusive flush breakdown (`cond / ret / ind / rep / mmu / viol / sys`) at **`160.000 MHz`** (integer `1500 MHz` VCO).

#### Prior `v6.2` Milestone (True Memory-Level Parallelism, 2K S-TLB & Bank-5 PMU)
- Added Non-Blocking L1D Hit-Under-Miss (HUM), 2-in-flight pipelined L2→DDR4 reads, 4-entry Full-Duplex Async-CDC DDR4 bridge (`[UT2b]`), 2,048-entry 4-way BRAM L2 S-TLB + 16-entry Fetch I-TLB, and JTAG `USER4` Bank 5 live Hardware PMU (`147.500 MHz`).

#### Prior `v6.1` Milestone (Waves A–D Real-World Win98/Game & Physical Synthesis Overhaul)
- **Wave A (Exact SMC & Paged 4× `REP`)**: Replaced saturated SMC Bloom filters with a **4× `512×19` BRAM Exact L1I Shadow Tag Mirror + 16-entry Evicted-Line CAM** + universal L1D snoop + FTB-only single-line invalidation; enabled **4× `REP STOS/MOVS` under `sys_mode=1` + `CR0.PG=1`** with exact `#PF` 1× downgrade; enabled 2/3-uop atomic inline retire; made unchanged `CLD/STD/CLI/STI/FNCLEX` zero-flush and `FWAIT` 1-uop (`W1..W23` all PASS).
- **Wave B–C (`-11,062` LUTs, S3 `60.73 Hz` & Direct LFB)**: Added non-blocking L2 URAM Victim WB buffer + chained 2-stream prefetcher; doubled S3 `800×600×16` refresh to **`60.73 Hz`** + **Direct 32-bit LFB Fast Path** onto URAM; migrated L1D metadata to `4× sdp_bram_18`, compressed `x87_trans.sv` 26→3 shifters (`-3,911` LUTs), shared INT/FP PRF read ports, and gated cold Slot-1 opcodes.

---

## Core-Only Highlights (`v5.6` OOC Baseline)

| Metric | `ku5p-x86 v5.6` (Verified) | Notes |
| :--- | :--- | :--- |
| **Post-Route Frequency (XCKU5P-2)** | **`192.20 MHz`** (`5.203 ns`) | Vivado 2025.2 OOC, `WNS -0.653 ns @ 4.550 ns`, `0` Hold / `0` PW / `0` Latches |
| **Post-Route Resource Usage** | **`132,667` LUTs (`61.15%`)** | `47,797` FFs (`11.0%`), `11,440` LUTRAM, `95` BRAM (`19.8%`), `32` URAM (`50.0%`), `53` DSP (`2.9%`) |
| **`nbench 2.2.3` INT Index** | **`1.960`** (`10.20 / GHz`) | `1.910` geomean IPC — **`2.38×` AMD K6-2 per MHz** |
| **`nbench 2.2.3` MEM Index** | **`1.778`** (`9.25 / GHz`) | `2.71` IPC on String Sort, `2.39` IPC on Assignment — **`2.16×` K6-2/MHz** |
| **`nbench 2.2.3` FP Index (ext80)** | **`2.343`** (`12.19 / GHz`) | Dual-issue true 80-bit x87 FPU — **`2.84×` AMD K6-2 per MHz** |
| **`Dhrystone 2.1`** | **`381.8 DMIPS`** (`1.986 DMIPS/MHz`) | Strict `-fno-inline` bare-metal i386 |
| **`CoreMark-Algo` (clean-room)** | **`3,878 iter/s`** (`20.18 / MHz`) | **`2.014` IPC** |
| **`C-Ray 800×600` (ext80 x87)** | **`10.91 s`** (`ray96 = 430,318 cyc`) | `1.86×` faster than `v4.9`, beats Pentium MMX 166 (`21.4 s`) & K6-2 400 (`~15 s`) |
| **Bit-Exact Verification** | **459/459 Unicorn Fuzz + 33/33 Conf** | **419,114** dynamic instructions verified bit-exact against Unicorn 2.1.4 |

---

## Full PC SoC & Core Microarchitecture (`v6.4`)

**22 clean-slate Core SystemVerilog modules** (`rtl/*.sv`, **32,594 lines**) + **71 standalone PC SoC HDL files** (`soc/`, **21,853 lines** — total **93 files / 54,447 lines**):

![ku5p-x86 v6.4 Full PC SoC & Core Microarchitecture](assets/soc_architecture_v64.svg)

### Key Microarchitectural & SoC Features (`v6.4`)
- **High-Bandwidth Frontend & Exact SMC**: 1,024-entry 4-wide BRAM Micro-Op Cache (`15 RAMB36`, up to 4 uops/cyc, `57.2%` live StarCraft hit rate, preserved across flat Ring-3↔Ring-0 IRQs), **64 KiB 4-way L1I** (`16 RAMB36 + 4 RAMB18`) with **3× `32,768×1` BRAM exact 4 KiB evicted-code page bitmap** (zero false wipes), 4-bank `RAM32M16` LUTRAM Uop Queue (`uq_b0..b3`), **Macro-Fusion** (`CMP/TEST/ALU/INC/DEC + JCC`, `PUSH imm`), and a **16-entry PC-indexed REP Trip-Count Predictor** (`0`-flush exit/tail + livelock-proof `redirect_rep_bypass`).
- **6-Table BRAM TAGE-SC-L + `3×RAMB36` ITTAGE**: 6 geometric-history TAGE tables (up to 64-bit GHR), Statistical Corrector (SC), 16-entry LHT, 256-FTB, 16-RAS, RET-excluded `3×RAMB36E2` ITTAGE, and `bpu_arch_restore` architectural rollback on non-branch flushes (`MASS200` `ret=1.3%`, `ind=0.6%`; `emu3000` `3.70%`).
- **3-Wide Out-of-Order Backend & Zero-Flush System Control**: 64-entry 4-bank `RAM32M16` ROB (**4-uop inline retire**), 16 single-cycle branch checkpoints, 3-cluster 5-bank LVT `RAM64M8` integer PRF, **split Carry-Flag (CF) RF**, zero-latency Move/Zero-Idiom elimination, 7 split 8-entry IQs with **2-cycle speculative wakeup cancel (`ld_s2_cancel_q`)**, and zero-flush `PUSHFD/POPFD/MOV Sreg/RDTSC/IN/OUT/FWAIT` (`Flush 1.25–1.58%`).
- **8,192-Entry (32 MiB) 4-Way BRAM L2 S-TLB MMU**: 100% PIPT 2-level paging (`CR4.PSE` 4M + `CR4.PGE`), 16-entry L1 I/D-TLB rebuilt as 2-level scalar LUT6 OR-trees, and collision-free dual-pipe `spec_ld_q`/`spec_st_q` 2-cycle non-flushing D-TLB refill (`TLB_walk` cut to **`0.8%`**).
- **Non-Blocking LSU + 4-Bank L1D + 1 MiB 4-Stream URAM L2 + 4-In-Flight DDR4**: Dual Load/Store AGUs, 16 LQ / 16 SQ (pure-FF `viol_chk_*_q`, 1-LUT `dep_zero`), 64 KiB 4-way 4-bank L1D with **Load HUM + Store-HUM + 4-entry store micro-cache** (`3.65M/s` live HUM), 1 MiB 4-way **URAM288 L2** (`32 URAM`) with **4-stream signed-stride prefetcher** + **4-in-flight DDR4 read pipeline** (`[W24] MLP = 2.68×`, `L2_DDR4 2.6–3.0%`).
- **Dual-Issue True 80-Bit i686 x87 FPU**: Rolling 3-wide x87 stack rename (`0-cyc FXCH`), out-of-order `FLDCW`, Pipe 0 (`3c FADD/FCOMI/FCMOVcc/MISC`) + Pipe 1 (`3c FMUL`, `9c FDIV`, `12c FSQRT`, `49 DSP48E2` + hardware transcendentals).
- **Standalone PC SoC, S3 64-Bit 2D GPU & Hardware PMU**: S3 Trio64V+ (`32 URAM` 1 MiB VRAM, 64-bit WC LFB `304.4 MB/s`, 64-bit ColorFill `443.6–470.8 MB/s`, 64-bit funnel-shifted BitBLT `204.5 MB/s`), 720p60 HDMI + 48 kHz SB16/OPL3, full IBM PC/AT chipset, pure-RTL Gigabit RGMII UDP Disk/HID, onboard PCF8563 RTC, and live JTAG `USER4` Bank 5/6 PMU.

---

## XCKU5P Physical Floorplan & Vivado 2025.2 Timing Closure

![XCKU5P Floorplan](assets/ku5p_floorplan.svg)

![Timing Convergence](assets/timing_convergence.svg)

All 9 top-level modules converge tightly across all 16 clock regions (`X0Y0:X3Y3`), with the 4 dominant units (`u_be`, `u_fe`, `u_lsu`, `u_l1d`) balanced within **1 ps** (`192.20 MHz`). Key physical synthesis techniques in [build_ku5p.tcl](../../synth/build_ku5p.tcl) & [k62_ku5p_pblocks.xdc](../../synth/k62_ku5p_pblocks.xdc):
1. **8-Pblock Die Mapping + Top-Level `(* keep_hierarchy = "yes" *)`**: Keeps LUT utilization under 65% in every clock region, pins `u_l2` squarely on the `X2Y0:X2Y1` URAM288 column, and places a nested `pblock_alu0` in `X1Y2` directly abutting `u_bpu` (`X1Y1`) & `u_fe` to eliminate cross-die branch redirect wires.
2. **Fast, Deterministic 1h01m Vivado 2025.2 Flow**: Pairs `synth_design -no_timing_driven` (`8m45s`, avoiding Vivado's single-threaded zero-wireload hill-climbing cliff) with explicit balanced `(* keep = "true" *)` dispatch trees, single-subtractor `rob_free`/`lq_free_cnt`/`sq_free_cnt`, decoupled static IQ slot matching, and 4-thread placement-aware `opt_design (ExploreWithRemap)` → `place_design (AltSpreadLogic_medium)` → double `phys_opt_design (AggressiveExplore)` → `route_design (Explore)` → `route_design -tns_cleanup`.

---

## Benchmarks & Iso-Frequency Positioning

![Benchmarks and Era Comparison](assets/benchmarks_comparison.svg)

Complete 19-benchmark breakdown (`v5.6 @ 192.20 MHz` vs `v4.9 @ 187.90 MHz`, `ddr_lat=25`, archived in [tests/baselines/v5.6.json](../../tests/baselines/v5.6.json)):

| Benchmark | Checksum (`EBX`) | `v4.9` Cycles | **`v5.6` Cycles** | Cycle Speedup | Real Speedup (`@Fmax`) | `v5.6` IPC | Misp% |
| :--- | :---: | ---: | ---: | :---: | :---: | :---: | :---: |
| `alu4` | `0c535de4` | 196,690 | **196,691** | 1.000× | **1.023×** | **3.332** | 0.00% |
| `byte-copy` | `59d78fc5` | 161,896 | **80,723** | **2.006×** | **2.051×** | **2.436** | 0.00% |
| `byte-flags` | `59d78fc5` | 161,910 | **96,408** | **1.679×** | **1.718×** | **2.040** | 0.00% |
| `byte-table` | `4d3d67c5` | 261,225 | **111,413** | **2.345×** | **2.398×** | **2.059** | 0.00% |
| `copy8` | `5e0ace18` | 667,653 | **490,619** | **1.361×** | **1.392×** | 0.157 | 0.00% |
| `bits3` | `580cfd6d` | 1,277,633 | **690,357** | **1.851×** | **1.893×** | **1.866** | 0.00% |
| **`sort8111`** *(nbench INT)* | `a093e03d` | 1,382,984 | **1,449,639** | 0.954× | 0.976× | **1.488** | 13.50% |
| **`idea4000`** *(nbench INT)* | `cdc18ec4` | 480,770 | **349,539** | **1.375×** | **1.407×** | **1.937** | 0.05% |
| **`huff5000`** *(nbench INT)* | `f212b3c3` | 942,578 | **657,160** | **1.434×** | **1.467×** | **1.966** | 4.57% |
| **`emu3000`** *(nbench INT)* | `6a8cfb8d` | 16,608,117 | **10,422,150** | **1.594×** | **1.630×** | **2.348** | 3.70% |
| **`ray96`** *(C-Ray x87)* | `0ad27b16` | 781,255 | **430,318** | **1.816×** | **1.857×** | **0.876** | 3.14% |
| **`nb_strsort`** *(nbench MEM)* | `ebbc7b8e` | 31,119,111 | **13,949,864** | **2.231×** | **2.282×** | **2.707** | 0.27% |
| **`nb_bitfield`** *(nbench MEM)* | `c3d630d6` | 18,332,537 | **10,119,264** | **1.812×** | **1.853×** | **1.867** | 0.00% |
| **`nb_assign`** *(nbench MEM)* | `8b8b7039` | 74,313,666 | **49,457,719** | **1.503×** | **1.537×** | **2.393** | 1.30% |
| **`nb_fourier`** *(nbench FP)* | `7c5f0c71` | 28,208,937 | **15,092,869** | **1.869×** | **1.912×** | 0.737 | 1.00% |
| **`nb_nnet`** *(nbench FP)* | `bc86f5b9` | 236,673,079 | **73,221,775** | **3.232×** | **3.306×** | **1.215** | 0.54% |
| **`nb_lu`** *(nbench FP)* | `e88131de` | 3,164,946 | **1,604,800** | **1.972×** | **2.017×** | **1.877** | 1.05% |
| **`dhrystone`** *(2.1)* | `081bb5b6` | 2,339,356 | **1,432,627** | **1.633×** | **1.670×** | **1.756** | 0.01% |
| **`coremark_algo`** *(clean-room)* | `19c02f24` | 558,182 | **495,618** | **1.126×** | **1.152×** | **2.014** | 2.17% |
| **19-Bench Geomean** | **19/19 PASS** | — | — | **1.655×** | **`1.693×` (+69.3%)** | — | — |

---

## Quick Start

### Prerequisites
- **Verilator 5.x** (verified with Verilator 5.054) & C++17 compiler (`clang++` / `g++`)
- **Python 3.10+** with **`unicorn`** (`pip install unicorn`, or [`uv`](https://github.com/astral-sh/uv) which is auto-detected)
- *(Optional, for FPGA P&R)* **AMD/Xilinx Vivado 2025.2** targeting `xcku5p-ffvb676-2-i`

### Build, Verify & Benchmark

```bash
git clone https://github.com/apache2046/ku5p-x86.git
cd ku5p-x86

# 1. Zero-warning Verilator -Wall lint + module UTs (UT0..UT7 incl. CDC & L2+DDR4)
make lint
make ut

# 2. Standard Win98/i686 compatibility suite (W1..W26) & PC/AT + S3 chipset UTs (9/9)
python3 sim/test_win98_std.py
make test-soc

# 3. Core conformance + Unicorn 2.1.4 bit-exact fuzz (151 fast / 459 full)
make test
make fuzz

# 4. 14 single-factor microarchitecture probes & 19-benchmark suite vs v5.6 baseline
make probes
make bench-full
```

### Reproduce Vivado 2025.2 XCKU5P Synthesis, P&R & Live Board Run

```bash
# Full standalone ATK-KU5 PC SoC (v6.4: 160.000 MHz, WNS +0.000 ns, 74.81% LUTs)
cd fpga && vivado -mode batch -nojournal -nolog -source build_ku5p_pc.tcl

# Bare-core OOC 8-Pblock build (v5.6: 192.20 MHz)
cd synth && vivado -mode batch -nojournal -nolog -source build_ku5p.tcl

# Flash ATK-KU5, serve Gigabit UDP disk/HID, and probe live JTAG USER4 Bank 5/6 PMU
openFPGALoader -c ft2232 --fpga-part xcku5p fpga/out_pc_soc/ku5p_pc_top.bit
python3 tools/ku5_udp_server.py --disk win98.img --cow win98.cow --fpga-ip 10.10.23.246 --hid-web
python3 tools/ku5_jtag_probe.py --set-rtc now && python3 tools/ku5_jtag_probe.py --fps 15
```

Pre-generated Vivado 2025.2 post-route reports are checked in under [`synth/reports/v6.4_pc_soc/`](../../synth/reports/v6.4_pc_soc/) (`v6.4` full PC SoC) and [`synth/reports/v5.6/`](../../synth/reports/v5.6/) (`v5.6` OOC bare core).

---

## Repository Structure

```text
ku5p-x86/
├── rtl/                       # 22 SystemVerilog CPU core modules (32,594 lines, 0 -Wall warnings)
├── soc/                       # 71 standalone PC SoC HDL files (S3 Trio64V+, HDMI, SB16/OPL3, PC/AT, GbE UDP, RTC)
├── fpga/                      # Vivado 2025.2 full PC SoC TCL (AreaOptimized_high), ATK-KU5 XDC & DDR4 MIG IP
├── tools/                     # Host Gigabit UDP disk/HID web console (ku5_udp_server.py) & JTAG PMU probe
├── sim/                       # Verilator testbenches + UT0..7, W1..26, PC/AT, 86Box, Unicorn fuzz & perf suites
├── benches/                   # Bare-metal C benchmarks, linker script, and self-contained .bin payloads
├── tests/                     # Scientific regression docs & v4.9 → v5.6 JSON baseline archive
├── synth/                     # Bare-core OOC TCL/Pblocks & archived Vivado 2025.2 STA reports (v5.6 & v6.4_pc_soc)
├── docs/                      # Bilingual interactive GitHub Pages site + standalone SVG diagrams & silicon captures
├── Makefile                   # One-command lint / ut / smoke / test / fuzz / test-soc / probes / bench
└── LICENSE                    # MIT License
```

## Roadmap & Next Optimization Targets
- [x] Complete 3-wide OoO x86-32 integer + dual-issue ext80 x87 core (`192.20 MHz` OOC on XCKU5P)
- [x] Full standard **`i686`** user/system ISA (`CMOVcc`, `FCOMI/FCOMIP/FUCOMI/FUCOMIP`, 8× `FCMOVcc`, `RDTSC`, `CPUID`, `CR4.PSE/PGE`, full x87 transcendentals)
- [x] Protected mode 16/32-bit, V86, GDT/LDT/IDT, 100% PIPT 2-level paging MMU (`CR4.PSE` 4M + `CR4.PGE` + **8,192-entry 32 MiB BRAM L2 S-TLB** + dual-pipe non-flushing speculative refill), precise exceptions
- [x] Full standalone ATK-KU5 PC SoC (**`v6.4 @ 160.000 MHz`**, **`WNS +0.000 ns`** `-2I 100 °C` closed, **`162,304` LUTs / `74.81%`**, L1D HUM + Store-HUM, 4-stream signed-stride L2 + 4-in-flight async-CDC DDR4, live Bank 5/6 Hardware PMU, S3 Trio64V+ 64-bit streaming 2D GPU, 720p60 HDMI A/V, SB16/OPL3, GbE UDP Disk/HID, PCF8563 RTC)
- [x] Live Windows 98 SE (`800×600` 16-bit), `I686W98 24/24`, `S3BENCH 10/10 PASS` (**`443.6–470.8 MB/s`** ColorFill / **`204.53 MB/s`** `3.67×` VRAM BitBLT / **`304.41 MB/s`** LFB), and 6 classic games (StarCraft **`24.87 fps` / `1.044 IPC` / `167.0 MIPS`** 336-entity `MASS200` & **`34.78 fps` `1×` / `0.851 IPC` `x16`** 10-base `LONG.REP`, WarCraft I & II, Red Alert, Diablo I, KKND, Chinese Paladin 1) verified on physical silicon
- [ ] **Future Exploration**: MMX integer SIMD (`64-bit MM0..MM7`) & multi-entry L1D MSHR for 170 MHz+ SoC closure

## License

Released under the [MIT License](../../LICENSE).
