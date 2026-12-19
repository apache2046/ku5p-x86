# ku5p-x86

**Clean-Slate 3-Wide Superscalar Out-of-Order i686 + Dual-Issue 80-Bit x87 Standalone PC SoC Running Windows 98 SE on Physical AMD/Xilinx Kintex UltraScale+ (XCKU5P)**

[![Interactive Docs](https://img.shields.io/badge/GitHub%20Pages-Architecture%20%26%20Benchmarks-0ea5e9?style=flat-square)](https://apache2046.github.io/ku5p-x86/)
[![Physical Silicon](https://img.shields.io/badge/ATK--KU5%20Silicon-Win98%20SE%20%40%20122.92%20MHz-10b981?style=flat-square)](#physical-silicon-pc-soc-windows-98-se--classic-games)
[![OOC Core Fmax](https://img.shields.io/badge/Vivado%202025.2%20Core%20OOC-192.20%20MHz%20(XCKU5P)-0284c7?style=flat-square)](synth/reports/v5.6/route_timing.rpt)
[![Verilator -Wall](https://img.shields.io/badge/Verilator%20-Wall-0%20Warnings-22c55e?style=flat-square)](Makefile)
[![Win98 & i686 UTs](https://img.shields.io/badge/Standard%20UTs-W1..W22%20%2B%20459%20Fuzz%20PASS-a855f7?style=flat-square)](sim/run_ut_suite.py)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=flat-square)](LICENSE)

**English** | [简体中文](README.zh-CN.md) | [Interactive Web Page (GitHub Pages)](https://apache2046.github.io/ku5p-x86/)

---

> **Verification Scope & Engineering Honesty Notice**
> - **Verified Live on Physical XCKU5P Silicon (ALIENTEK ATK-KU5, `xcku5p-ffvb676-2-i`)**: Full standalone PC SoC at **`122.92 MHz`** (`202,910` LUTs / `93.52%`, Vivado 2025.2) with 128 MiB DDR4, S3 Trio64V+ PCI 2D SVGA (`32` URAM288), CEA-861 `1280×720p60` HDMI video + 48 kHz stereo PCM audio (SB16 + OPL3), Gigabit Ethernet pure-RTL UDP disk/HID/framebuffer bridge, and battery-backed PCF8563 hardware I2C RTC. Cold-boots **Microsoft Windows 98 SE** (`800×600` 16-bit High Color inside `1280×720p60` HDMI), passes **`I686W98.EXE`** (`24/24` native GCC `-march=i686 -O2` `FCOMI`/`FCMOVcc`), and runs **StarCraft: Brood War**, **Warcraft II: Tides of Darkness**, **Command & Conquer: Red Alert**, **Diablo**, **KKND**, and **Chinese Paladin (仙剑奇侠传 1)** live on silicon.
> - **Verified in Cycle-Exact Simulation (`v5.6` OOC Core + Full SoC UT Suite)**: Verilator 5.054 (`0` `-Wall` warnings), `UT0..UT7` incl. **`W1..W22`** Windows 98 / i686 compatibility UTs, `8/8` PC/AT chipset UTs, `33/33` conformance runs, **`459/459`** randomized Unicorn 2.1.4 fuzz tests (`419,114` dynamic instructions), and `192.20 MHz` OOC bare-core sign-off (`nbench`, `C-Ray`, `Dhrystone`, `CoreMark-Algo` are computed from Verilator cycles × `192.20 MHz` OOC Fmax).

---

## Physical Silicon PC SoC (Windows 98 SE & Classic Games)

All screenshots and metrics below were captured directly from the live **122.92 MHz ATK-KU5 FPGA** framebuffer and JTAG `USER4` hardware telemetry:

| Win98 SE `800×600` 16-bit (`HDMI 800×600@1x+(240,60)`) | Native Win32 `-march=i686` (`FCOMI/FCMOVcc` 24/24 PASS) |
| :---: | :---: |
| ![Win98 800x600 16-bit Desktop](docs/assets/silicon/win98_800x600_16bit.png) | ![i686 Hardware Verification](docs/assets/silicon/i686_fcomi_fcmov_pass.png) |

| StarCraft: Brood War (`MASS200` 336-Entity Combat) | Warcraft II: Tides of Darkness (`640×480` SVGA + SB16/OPL3) |
| :---: | :---: |
| ![StarCraft 336-entity battle](docs/assets/silicon/starcraft_mass336.png) | ![Warcraft II Hillsbrad live](docs/assets/silicon/warcraft2_hillsbrad.png) |

| 1995 SciTech `PROFILE.EXE` (`640×480×8`: `42.05 MB/s`) | Win98 `S3BENCH.EXE` DirectDraw HAL (`177.21 MB/s` ColorFill) |
| :---: | :---: |
| ![SciTech PROFILE 640x480](docs/assets/silicon/scitech_profile_640x480.png) | ![S3BENCH DirectDraw 16-bit](docs/assets/silicon/s3bench_ddraw_16bit.png) |

### Full PC SoC Silicon Summary (`122.92 MHz`, Vivado 2025.2)

| Subsystem / Benchmark | Physical ATK-KU5 Measurement | Notes |
| :--- | :--- | :--- |
| **Full PC SoC Resources** | **`202,910` LUTs (`93.52%`)**, `85,467` FFs (`19.7%`), `371` BRAM, `64` URAM (`100%`), `69` DSP | `i686` (`FCOMI*` + 8× `FCMOVcc`) delta = **`+656 LUTs (+0.30%)`**; `WHS = +0.008 ns`, `0` DRC |
| **Standard `i686` Silicon Proof** | **`24/24 PASS`** (`I686W98.EXE`) | Native Win32 `-march=i686 -O2` (`CPUID.01 EDX=0x00008119`) |
| **1995 SciTech `PROFILE.EXE`** | `640×480×8`: **`143.54 clears/s (42.05 MB/s)`**, **`142.48 bitBlt/s (41.74 MB/s)`**<br>`640×480×16`: **`72.17 clears/s (42.28 MB/s)`**, **`68.09 bitBlt/s (39.90 MB/s)`** | Beats 1995 Pentium 90 + **#9 GXE64-Pro PCI 2MB VRAM (S3 Vision964)** by **+13.4% / +25.9%**; RAM baseline `REP MOVSD = 16.24 MB/s`, `REP STOSD = 22.42 MB/s` |
| **Win98 `S3BENCH.EXE` (`800×600×16`)** | DirectDraw HW ColorFill **`88.60 Mpix/s (177.21 MB/s)`** (`3.85×` CPU Lock `46.08 MB/s`); GDI PatBlt `72.37 MB/s`; BitBlt `42.79 MB/s` (`85.57 MB/s` R+W); `7,942 lines/s`; `76,067 chars/s` | `8/10` Win98 GDI/DDRAW pixel-readback checks PASS (all 4-dir overlapping scroll, pattern, scissor, Bresenham+XOR, TextOut, DDRAW PASS; `[T1]`/`[T5]` 16bpp `S3MM.DRV` ROPs under investigation — `s3_accel.sv` itself is 100% bit-exact in Verilator) |
| **1991 `3DBENCH.EXE` (Win98 V86)** | **`41.6 FPS`** | Full VGA 320×200 software 3D benchmark inside Win98 |
| **StarCraft: Brood War Hardware FPS** *(JTAG pixel-hash `uniq_fps`)* | Early game (`Fastest 1×`): **`23.77 fps`** (100% locked to `23.81` cap)<br>Early game (`Fastest x2`): **`24.98 fps`** (peak `27 fps`)<br>Pro 10-base PvZ late game (`LONG.REP` 13:36–14:13): **`11.0–20.6 fps`**<br>Synthetic 336-entity single-screen battle (`MASS200.REP`): **`2.22–2.72 fps`** (`2.47 fps` offscreen control) | Does **not** exceed `30 fps` in heavy combat; offscreen control proves >90% bottleneck is CPU `O(N²)` unit AI + DDR4 cache-miss / `16.24 MB/s` system RAM bandwidth (`~25 MIPS`), not S3 VRAM |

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
- [x] Full standard **`i686`** user/system ISA (`CMOVcc`, `FCOMI/FCOMIP/FUCOMI/FUCOMIP`, 8× `FCMOVcc`, `RDTSC`, `CPUID`, full x87 transcendentals)
- [x] Protected mode 16/32-bit, V86, GDT/LDT/IDT, 100% PIPT 2-level paging MMU (`CR4.PSE` 4M + hardware A/D), precise exceptions
- [x] Full standalone ATK-KU5 PC SoC (`122.92 MHz` DDR4, S3 Trio64V+ 2D SVGA, 720p60 HDMI A/V, SB16/OPL3, GbE UDP Disk/HID, PCF8563 RTC)
- [x] Live Windows 98 SE (`800×600` 16-bit) + 6 classic games (StarCraft, Warcraft II, Red Alert, Diablo, KKND, Chinese Paladin 1) verified on physical silicon
- [ ] **Next Wave — Memory & Real-World Win98/Game IPC Optimization**: Break the `16.24 MB/s` `REP MOVSD` / DDR4 miss-bandwidth ceiling and boost real Win98/StarCraft gameplay IPC & FPS without exceeding XCKU5P LUT/timing budgets

## License

Released under the [MIT License](LICENSE).
