# ku5p-x86

**Clean-Slate 3-Wide Superscalar Out-of-Order i686 + Dual-Issue 80-Bit x87 Standalone PC SoC Running Windows 98 SE on Physical AMD/Xilinx Kintex UltraScale+ (XCKU5P)**

[![Interactive Docs](https://img.shields.io/badge/GitHub%20Pages-Architecture%20%26%20Benchmarks-0ea5e9?style=flat-square)](https://apache2046.github.io/ku5p-x86/)
[![Physical Silicon](https://img.shields.io/badge/ATK--KU5%20Silicon-Win98%20SE%20%40%20160.00%20MHz-10b981?style=flat-square)](#physical-silicon-pc-soc-windows-98-se--classic-games)
[![OOC Core Fmax](https://img.shields.io/badge/Vivado%202025.2%20Core%20OOC-192.20%20MHz%20(XCKU5P)-0284c7?style=flat-square)](synth/reports/v5.6/route_timing.rpt)
[![Verilator -Wall](https://img.shields.io/badge/Verilator%20-Wall-0%20Warnings-22c55e?style=flat-square)](Makefile)
[![Win98 & i686 UTs](https://img.shields.io/badge/Standard%20UTs-UT0..7%20%2B%20W1..25%20%2B%209%2F9%20Chipset%20PASS-a855f7?style=flat-square)](sim/run_ut_suite.py)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=flat-square)](LICENSE)

**English** | [简体中文](README.zh-CN.md) | [Interactive Web Page (GitHub Pages)](https://apache2046.github.io/ku5p-x86/)

---

> **Verification Scope & Engineering Honesty Notice**
> - **Verified Live on Physical XCKU5P Silicon (ALIENTEK ATK-KU5, `xcku5p-ffvb676-2-i`) — `v6.3` (`160.000 MHz`)**: Full standalone PC SoC at **`160.000 MHz`** (low-jitter integer `1500.0 MHz` VCO, `193,107` LUTs / `89.01%`, `85,585` FFs, `408.5` BRAM / `85.10%`, `64/64` URAM, `69` DSP; room-temperature ATK-KU5 silicon verified rock-solid across full Win98 SE + 37-min StarCraft replays with `0` errors; Vivado 2025.2 `-2I 100 °C / 0.825V` slow-corner `WNS = -0.658 ns` / `144.76 MHz` worst-case Fmax, `WHS = +0.002 ns`, `0` hold / `0` PW / `0` DRC, all 555 `clk_soc_raw ↔ mmcm_clkout0` DDR4 CDC endpoints `+1.230/+1.371 ns` & 6 Gray-pointer `set_bus_skew` checks `≤ 0.701 ns` met; STA reports in [`synth/reports/v6.3_pc_soc/`](synth/reports/v6.3_pc_soc/)). Adds **2-cycle non-flushing speculative L2 S-TLB → L1 D-TLB refill** + Tree-PLRU, **64 KiB 4-way L1I** + **32K×1 BRAM exact evicted-code page bitmap** + flat-mode Ring-3↔Ring-0 UC/FTB/RAS preservation, **3×RAMB36 ITTAGE** (RET-excluded) + `bpu_arch_restore`, **Store-HUM + 4-entry store-line micro-cache + 0-bubble dirty victim capture**, **L2 non-blocking `S_PF_SEND` prefetch + BRAM PLRU**, **S3 Trio64V+ 8-entry 64-bit Write-Combining Posted LFB FIFO**, **zero-flush `IN`/`OUT`/`FWAIT`** + **4-uop inline retire**, and live **JTAG `USER4` Bank 6 7-way flush breakdown PMU**. Cold-boots **Microsoft Windows 98 SE** (`800×600` 16-bit High Color inside `1280×720p60` HDMI) in **~17s**, passes **`I686W98.EXE` (`24/24`)**, passes **`S3BENCH.EXE` `10/10`** (**`319.82 MB/s`** DDRAW ColorFill, **`299.37 MB/s`** DDRAW `Lock()` LFB Write = **`2.13×` vs v6.2 / `6.50×` vs v6.0**, **`211,800 chars/s`**, **`18,840 lines/s`**), and runs **StarCraft: Brood War** at **`21.49 fps` avg / peak `31 fps` / `0.992 IPC` / `158.72 MIPS`** (`+32.9%` FPS, `TLB_walk` `-89%` to `1.1%`, `UC_hit` `55.9%`, `Flush` `1.8%`) in 336-entity `MASS200` combat and **`34.99 fps` @ `1×` / `27.85–35.19 fps` @ `x16`** (`3.86M–4.00M` L1D HUM hits/s) in 10-base late-game `LONG.REP`!
> - **Verified in Cycle-Exact Simulation (`v6.3` Full SoC UT Suite + `v5.6` OOC Core Baseline)**: Verilator 5.054 (`0` `-Wall` warnings), `UT0..UT7` incl. coupled async L2+DDR4 pipeline stress `[UT2b]` & **`W1..W25`** (`25/25`) Windows 98 / i686 compatibility UTs (`[W24]` `6MiB_TLB` `2.32×` faster & `MLP = 2.09×`), **`9/9`** PC/AT chipset UTs (incl. `[C9]` S3 64-bit WC FIFO + 2D BitBlt barrier), `42/42` conformance runs, `122/122` files (`6,100/6,100` cases) 86Box PM/V86/paging suite, `151/151` fast / `459/459` full randomized Unicorn 2.1.4 fuzz tests, and `192.20 MHz` OOC bare-core sign-off (`nbench`, `C-Ray`, `Dhrystone`, `CoreMark-Algo` below are computed from Verilator cycles × `192.20 MHz` OOC Fmax).

---

## Physical Silicon PC SoC (Windows 98 SE & Classic Games — `v6.3 @ 160.00 MHz`)

All screenshots and metrics below were captured directly from the live **160.000 MHz ATK-KU5 FPGA** framebuffer and JTAG `USER4` Bank 5 + Bank 6 hardware PMU telemetry:

| Win98 SE `800×600` 16-bit (`~17s` cold boot / `HDMI 1280×720p60`) | Native Win32 `-march=i686` (`FCOMI/FCMOVcc` 24/24 PASS + `PGE`) |
| :---: | :---: |
| ![Win98 800x600 16-bit Desktop](docs/assets/silicon/win98_800x600_16bit.png) | ![i686 Hardware Verification](docs/assets/silicon/i686_fcomi_fcmov_pass.png) |

| StarCraft: Brood War (`MASS200` 336-Entity: **`21.49 fps` / `0.992 IPC` / `158.7 MIPS`**) | StarCraft: Brood War (`LONG.REP` 10-Base Late: **`34.99 fps` @ `1×` / `27.85 fps` @ `x16`**) |
| :---: | :---: |
| ![StarCraft 336-entity battle](docs/assets/silicon/starcraft_mass336.png) | ![StarCraft 10-base late game](docs/assets/silicon/starcraft_long_late.png) |

| 1995 SciTech `PROFILE.EXE` (`104.41 MB/s` RAM `STOSD` / `5,753 ln/s`) | Win98 `S3BENCH.EXE` **`10/10 PASS`** (**`319.82 MB/s`** ColorFill / **`299.37 MB/s`** 64b WC LFB!) |
| :---: | :---: |
| ![SciTech PROFILE 640x480 16bpp](docs/assets/silicon/scitech_profile_640x480_16bit.png) | ![S3BENCH DirectDraw 16-bit](docs/assets/silicon/s3bench_ddraw_16bit.png) |

### Full PC SoC Silicon Progression (`v6.0` → `v6.1` → `v6.2` → **`v6.3 @ 160.00 MHz`**, Vivado 2025.2)

| Subsystem / Benchmark | `v6.0` (`122.92 MHz`) | `v6.1` (`138.28 MHz`) | `v6.2` (`147.50 MHz`) | **`v6.3` (`160.00 MHz`)** | Gain / Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Full PC SoC Resources & Timing** | `202,910` LUT (`93.5%`), `371` BRAM<br>slow-corner `119.12 MHz` | `191,848` LUT (`88.4%`), `392.5` BRAM<br>slow-corner `133.58 MHz` | `193,233` LUT (`89.1%`), `389.5` BRAM<br>`WNS -0.269 ns` (`141.86 MHz` slow-corner) | **`193,107` LUT (`89.01%`)**, `85,585` FF, **`408.5` BRAM (`85.10%`)**, `64` URAM, `69` DSP<br>`WNS -0.658 ns` (**`144.76 MHz`** `-2I 100 °C` slow-corner; room-temp `160.00 MHz` silicon verified), **`WHS +0.002 ns`**, `0` DRC | **`+30.2%` clock** (`+25.64 MHz` slow-corner) & **`-9,803` LUTs** vs v6.0; integer `1500 MHz` VCO cuts jitter to `0.062 ns`; all 555 DDR4 CDC & 6 `set_bus_skew` (`≤0.701 ns`) met |
| **Standard `i686` Silicon Proof** | `24/24 PASS` | `24/24 PASS` | `24/24 PASS` | **`24/24 PASS`** (`CPUID.01 EAX=0x0000058C`, `EDX=0x0000A119`) | Speculative 2-cyc L2 S-TLB→L1 D-TLB refill + Tree-PLRU + `CR4.PGE` |
| **Win98 `S3BENCH.EXE` (`800×600×16`)** | `8/10 PASS`<br>ColorFill `177.21 MB/s`<br>LFB Write `46.08 MB/s`<br>`7,942 ln/s` / `76,067 ch/s` | `10/10 PASS`<br>ColorFill `278.13 MB/s`<br>LFB Write `130.98 MB/s`<br>`15,099 ln/s` / `178,533 ch/s` | `10/10 PASS`<br>ColorFill `294.13 MB/s`<br>LFB Write `140.25 MB/s`<br>`16,058 ln/s` / `190,133 ch/s` | **`10/10 PASS`**<br>DDRAW ColorFill **`319.82 MB/s`** (`159.9 Mpix/s`)<br>**DDRAW LFB Write `299.37 MB/s`** (`149.7 Mpix/s`)<br>DIB Blit **`146.50 MB/s`**, VRAM Blt **`55.80 MB/s`**<br>**`18,840 lines/s`** / **`211,800 chars/s`** | **64-bit WC Posted LFB FIFO pushes DDRAW LFB Write `2.13×` vs v6.2 (`6.50×` vs v6.0!)**; ColorFill **`+80.5%`**, TextOut **`2.78×`**, Vectors **`2.37×`** vs v6.0 |
| **StarCraft `MASS200` (336-Entity Battle)** | `2.22–2.72 fps`<br>(`~24.5 MIPS`) | `11.48 fps`<br>(`124.2 MIPS`) | `16.17 fps` avg (peak `26`)<br>`122.9 MIPS` (`IPC 0.833`)<br>`TLB_walk 10.3%`, `UC 38.6%`, `Flush 4.0%` | **`21.49 fps` avg** (peak **`31 fps`**)<br>**`158.72 MIPS`** (**`IPC 0.992`**, peak `1.00`!)<br>`L1D_miss 7.9%`, `L2_DDR4 3.9%`, **`TLB_walk 1.1%`**, **`UC_hit 55.9%`**, **`Flush 1.8%`**, `HUM 1.60M/s` | **`+32.9%` FPS & `+19.1%` IPC vs v6.2 (`~8.7×` FPS vs v6.0!)**; `TLB_walk` **`-89%`**, `Flush` **`-55%`**, `UC_hit` **`+17.3 pp`**; Bank-6 7-way flush: `cond 73.6% / mmu 13.0% / sys 5.1% / rep 4.9% / ret 1.9% / ind 1.1% / viol 0.4%` |
| **StarCraft `LONG.REP` (10-Base Late Game)** | `11.0–20.6 fps` (`1×`) | `32.04 fps` @ `1×`<br>`23.32 fps` @ `x16` (`89.2 MIPS`) | `40.41 fps` @ `1×`<br>`21.27 fps` @ `x16` (`95.3 MIPS`, `IPC 0.646`, `TLB 13.7%`, `L1Dm 21.1%`) | **`34.99 fps` @ `1×`** (peak `37 fps`, main base `20:31`, `105.1 MIPS`)<br>**`27.85 fps` @ `x16`** main base (`35.19 fps` / peak `45` expansion; **`125.04 MIPS`**, **`IPC 0.781`**, `TLB 1.6%`, `L1Dm 14.5%`, **`HUM 3.86M–4.00M/s`**) | **`x16` late combat `+30.9%` FPS (`+20.9%` IPC, `+31.2%` MIPS) vs v6.2**; `TLB_walk` **`-88%`**, `L1D_miss` **`-31%`**, `HUM` up to **`4.00M hits/s`**; full 37:15 replay completes with `0` errors |

#### What Changed in `v6.3` (Complex-Scene StarCraft Bottleneck Overhaul, 64-Bit WC LFB & `160.00 MHz`)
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

## Microarchitecture

17 clean-slate SystemVerilog modules (`rtl/*.sv`, **18,785 lines**):

![ku5p-x86 Microarchitecture](docs/assets/microarchitecture.svg)

### Key Microarchitectural Features
- **High-Bandwidth Frontend**: 1,024-entry 4-wide BRAM Micro-Op Cache (`21 RAMB36`, up to 4 uops/cyc, zero-idle redirect) paired with a 32 KiB 2-way L1I cache, 2-wide variable-length x86/x87 decoder (`gen_len1` pruned 7→4), and **Macro-Fusion** (`CMP/TEST/ALU/INC/DEC + JCC` with 9-bit fused immediate).
- **6-Table BRAM TAGE-SC-L Branch Predictor**: 6 `RAMB36` geometric-history TAGE tables (up to 64-bit GHR), Statistical Corrector (SC), 16-entry Local History Table, 256-entry FTB, 16-entry RAS, and 3-level `RAM64M` ITTAGE indirect branch predictor (`emu3000` misprediction `3.70%`, `huff5000` `4.57%`).
- **3-Wide Out-of-Order Backend**: 64-entry 4-bank `RAM32M16` ROB, 16 single-cycle branch checkpoints, 3-cluster 5-bank LVT `RAM64M8` integer PRF (`64×32b`), **split Carry-Flag (CF) physical register file** (zero false dependencies on `INC`/`DEC`), zero-latency Move & Zero-Idiom elimination, and 7 split 8-entry issue queues with **2-cycle speculative wakeup cancel (`ld_s2_cancel_q` + `g2_*`)**.
- **3× Parallel Integer ALUs + DSP48E2 Mul/Div**: 1-cycle EX→EX bypass, Win32 user-mode ISA extensions (`CMOVcc`, `BSF`/`BSR`, `BSWAP`, `BT`/`BTS`/`BTR`/`BTC`, `SHLD`/`SHRD`, `XADD`/`CMPXCHG`), 3-cycle 4×DSP48E2 multiplier, Radix-4 integer divider.
- **Out-of-Order LSU + 4-Bank L1D + 1 MiB URAM L2**: Dual Load/Store AGUs, 16-entry LQ / 16-entry SQ, 3-cycle speculative Load-to-Use, 2-stage load-store violation detection, pipelined 4×256-bit SMC Bloom filter, 64 KiB 4-way 4-bank L1D (`32 RAMB36 + 4 RAMB18`, single-cycle unaligned cross-32B loads, 16×64B write-combining), and a 1 MiB 4-way **URAM288 L2** (`32 URAM`, `230.8 MHz`) with hardware stream prefetcher.
- **Dual-Issue True 80-Bit x87 FPU**: Rolling 3-wide x87 stack rename (`0-cyc FXCH`), out-of-order `FLDCW` control-word renaming, Pipe 0 (`3c FADD/FSUB/FCOM/MISC`) + Pipe 1 (`3c FMUL`, `9c FDIV`, `12c FSQRT` via 49 `DSP48E2` + 8 `RAMB36` initial-approximation ROM), full 64-bit significand ext80 arithmetic with all 4 IEEE-754 rounding modes.

---

## XCKU5P Physical Floorplan & Vivado 2025.2 Timing Closure

![XCKU5P Floorplan](docs/assets/ku5p_floorplan.svg)

![Timing Convergence](docs/assets/timing_convergence.svg)

All 9 top-level modules converge tightly across all 16 clock regions (`X0Y0:X3Y3`), with the 4 dominant units (`u_be`, `u_fe`, `u_lsu`, `u_l1d`) balanced within **1 ps** (`192.20 MHz`). Key physical synthesis techniques in [build_ku5p.tcl](synth/build_ku5p.tcl) & [k62_ku5p_pblocks.xdc](synth/k62_ku5p_pblocks.xdc):
1. **8-Pblock Die Mapping + Top-Level `(* keep_hierarchy = "yes" *)`**: Keeps LUT utilization under 65% in every clock region, pins `u_l2` squarely on the `X2Y0:X2Y1` URAM288 column, and places a nested `pblock_alu0` in `X1Y2` directly abutting `u_bpu` (`X1Y1`) & `u_fe` to eliminate cross-die branch redirect wires.
2. **Fast, Deterministic 1h01m Vivado 2025.2 Flow**: Pairs `synth_design -no_timing_driven` (`8m45s`, avoiding Vivado's single-threaded zero-wireload hill-climbing cliff) with explicit balanced `(* keep = "true" *)` dispatch trees, single-subtractor `rob_free`/`lq_free_cnt`/`sq_free_cnt`, decoupled static IQ slot matching, and 4-thread placement-aware `opt_design (ExploreWithRemap)` → `place_design (AltSpreadLogic_medium)` → double `phys_opt_design (AggressiveExplore)` → `route_design (Explore)` → `route_design -tns_cleanup`.

---

## Benchmarks & Iso-Frequency Positioning

![Benchmarks and Era Comparison](docs/assets/benchmarks_comparison.svg)

Complete 19-benchmark breakdown (`v5.6 @ 192.20 MHz` vs `v4.9 @ 187.90 MHz`, `ddr_lat=25`, archived in [tests/baselines/v5.6.json](tests/baselines/v5.6.json)):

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

# 1. Zero-warning Verilator -Wall build + 5 unit tests + 33 conformance runs (~15s)
make smoke

# 2. Fast functional gate: adds 151 randomized Unicorn fuzz tests (~2m)
make test

# 3. Full functional sign-off: 459 Unicorn fuzz tests / 419,114 dynamic insns (~7m)
make fuzz

# 4. 14 single-factor microarchitecture probes vs v5.6 baseline (<1s)
make probes

# 5. Fast (12 workloads, ~2m) or Full (all 19 workloads, ~20m) benchmark suite
make bench
make bench-full
```

### Reproduce Vivado 2025.2 XCKU5P Synthesis & P&R

```bash
cd synth
vivado -mode batch -nojournal -nolog -source build_ku5p.tcl
```

Pre-generated Vivado 2025.2 post-route reports for `v5.6` are checked in under [`synth/reports/v5.6/`](synth/reports/v5.6/).

---

## Repository Structure

```text
ku5p-x86/
├── rtl/                       # 17 SystemVerilog RTL modules (18,785 lines, 0 -Wall warnings)
├── sim/                       # Verilator testbench + scientific func/fuzz/perf regression suites
├── benches/                   # Bare-metal C benchmarks, linker script, and self-contained .bin payloads
├── tests/                     # Scientific regression docs & v4.9 → v5.6 JSON baseline archive
├── synth/                     # Vivado 2025.2 TCL, timing XDC, 8-Pblock floorplan & v5.6 STA reports
├── docs/                      # Bilingual interactive GitHub Pages site + standalone SVG diagrams
├── Makefile                   # One-command lint / build / smoke / test / fuzz / probes / bench
└── LICENSE                    # MIT License
```

## Roadmap & Next Optimization Targets
- [x] Complete 3-wide OoO x86-32 integer + dual-issue ext80 x87 core (`192.20 MHz` OOC on XCKU5P)
- [x] Full standard **`i686`** user/system ISA (`CMOVcc`, `FCOMI/FCOMIP/FUCOMI/FUCOMIP`, 8× `FCMOVcc`, `RDTSC`, `CPUID`, `CR4.PSE/PGE`, full x87 transcendentals)
- [x] Protected mode 16/32-bit, V86, GDT/LDT/IDT, 100% PIPT 2-level paging MMU (`CR4.PSE` 4M + `CR4.PGE` + 2,048-entry 4-way BRAM L2 S-TLB + 16-entry I-TLB), precise exceptions
- [x] Full standalone ATK-KU5 PC SoC (**`v6.2 @ 147.500 MHz`**, `89.06%` LUTs, non-blocking L1D HUM + 2-in-flight L2→DDR4 + 4-entry full-duplex async DDR4 bridge with UG903 CDC/bus-skew closure, live Hardware PMU, S3 Trio64V+ `60.73 Hz` 16-bit 2D SVGA, 720p60 HDMI A/V, SB16/OPL3, GbE UDP Disk/HID, PCF8563 RTC)
- [x] Live Windows 98 SE (`800×600` 16-bit), `S3BENCH 10/10 PASS` (`294.13 MB/s` ColorFill / `140.25 MB/s` LFB), **`168.15 MB/s` `REP MOVSD`**, and 6 classic games (StarCraft **`40.41 fps`** 10-base late combat @ 1× / **`16.17 fps` & peak `136.5 MIPS`** 336-entity combat, Warcraft II, Red Alert, Diablo, KKND, Chinese Paladin 1) verified on physical silicon
- [ ] **Future Exploration**: MMX integer SIMD (`64-bit MM0..MM7`) & multi-entry L1D MSHR for 155 MHz+ SoC closure

## License

Released under the [MIT License](LICENSE).
