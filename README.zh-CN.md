# ku5p-x86

**面向 AMD/Xilinx Kintex UltraScale+ (XCKU5P) 的从零重写高性能 3 发射乱序 x86-32 + 双发射真 80 位 x87 软核**

[![交互式主页](https://img.shields.io/badge/GitHub%20Pages-架构与性能交互主页-0ea5e9?style=flat-square)](https://apache2046.github.io/ku5p-x86/)
[![Vivado 2025.2](https://img.shields.io/badge/Vivado%202025.2%20后布线-192.20%20MHz%20(XCKU5P)-10b981?style=flat-square)](synth/reports/v5.6/route_timing.rpt)
[![Verilator -Wall](https://img.shields.io/badge/Verilator%20-Wall-0%20告警-22c55e?style=flat-square)](Makefile)
[![Unicorn Fuzz](https://img.shields.io/badge/Unicorn%202.1.4%20Fuzz-459%2F459%20逐位对齐-a855f7?style=flat-square)](tests/README.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=flat-square)](LICENSE)

[English](README.md) | **简体中文** | [交互式技术主页 (GitHub Pages)](https://apache2046.github.io/ku5p-x86/)

---

> **诚实验证边界声明**
> - **已实证**：Verilator 5.054 周期精确 RTL 仿真（**0 `-Wall` 告警**、5/5 核心单测、**33/33** 专项边界一致性、**459/459** Unicorn 2.1.4 随机 Fuzz 共 **419,114** 条动态 x86/x87 指令逐位对齐、19 项裸机 `-O2 -march=i386 -m80387` 编译型基准 `ddr_lat=25` 全部通过），以及 **Vivado 2025.2** 在目标器件 **`xcku5p-ffvb676-2-i`** 上的完整 OOC 综合 + 8-Pblock 布局 + 布线 + 双轮 `phys_opt_design` 静态时序签收（**`192.20 MHz`**，0 Hold / 0 PW / 0 Latch）。
> - **尚未实板验证**：尚未集成 DDR4 MIG / 分页 MMU / 传统 PC 外设，也**尚未烧录实体 KU5P 开发板上板实测**。下文全部 `nbench` / `C-Ray` / `Dhrystone` / `CoreMark-Algo` 跑分均为“Verilator 实测内核周期数 × Vivado 2025.2 OOC 真实后布线主频（`192.20 MHz`）”之仿真推算值，其中 `coremark_algo` 为洁净室算法实现（非 EEMBC 官方认证提交分）。

---

## 核心指标速览（`v5.6`）

| 维度 | `ku5p-x86 v5.6` 实测值 | 说明 |
| :--- | :--- | :--- |
| **XCKU5P 后布线主频** | **`192.20 MHz`** (`5.203 ns`) | Vivado 2025.2 OOC，`WNS -0.653 ns @ 4.550 ns`，0 Hold / 0 PW / 0 Latch |
| **后布线资源占用** | **`132,667` LUT (`61.15%`)** | `47,797` FF (`11.0%`)、`11,440` LUTRAM、`95` BRAM (`19.8%`)、`32` URAM (`50.0%`)、`53` DSP (`2.9%`) |
| **`nbench 2.2.3` INT 指数** | **`1.960`**（`10.20 / GHz`） | 几何平均 IPC `1.910` —— **同频达 AMD K6-2 的 `2.38×`** |
| **`nbench 2.2.3` MEM 指数** | **`1.778`**（`9.25 / GHz`） | `nb_strsort` 2.71 IPC、`nb_assign` 2.39 IPC —— **同频 `2.16×` K6-2** |
| **`nbench 2.2.3` FP 指数 (ext80)** | **`2.343`**（`12.19 / GHz`） | 双发射真 80 位 x87 FPU —— **同频达 AMD K6-2 的 `2.84×`** |
| **`Dhrystone 2.1`** | **`381.8 DMIPS`**（`1.986 DMIPS/MHz`） | 严格 `-fno-inline` 裸机 i386 |
| **`CoreMark-Algo`（洁净室）** | **`3,878 iter/s`**（`20.18 / MHz`） | 实测 **`2.014` IPC** |
| **`C-Ray 800×600` (ext80 x87)** | **`10.91 s`**（`ray96 = 430,318 cyc`） | 较 `v4.9` 提速 `1.86×`，超越 Pentium MMX 166 (`21.4 s`) 与 K6-2 400 (`~15 s`) |
| **比特精确功能验证** | **459/459 Fuzz + 33/33 一致性** | **419,114** 条动态指令与 Unicorn 2.1.4 逐位对齐 |

---

## 微架构全景

全部 RTL 拆分为 17 个独立编写的 SystemVerilog 模块（`rtl/*.sv`，共 **18,785 行**）：

![ku5p-x86 微架构全景](docs/assets/microarchitecture.svg)

* **高带宽前端**：1,024 项 4 宽 BRAM 微操作缓存（`21 RAMB36`，峰值 4 uop/拍、0 空闲重定向）+ 32 KiB 2 路 L1I + 2 路变长 x86/x87 译码器 + **宏融合（`CMP/TEST/ALU/INC/DEC + JCC`）**。
* **6 表 BRAM TAGE-SC-L 分支预测器**：6×`RAMB36` 几何历史表（最高 64-bit GHR）+ 统计修正器 SC + 16 项局部历史表 + 256-FTB + 16-RAS + 3 级 `RAM64M` ITTAGE 间接跳转预测（`emu3000` 误预测率降至 `3.70%`）。
* **3 发射乱序后端**：64 项 4-Bank `RAM32M16` ROB + 16 个单拍分支检查点 + 3 簇 5-Bank LVT `RAM64M8` 整数 PRF + **独立 Carry Flag (`CF`) 物理寄存器文件** + 零延迟 Move/Zero-Idiom 消除 + 7 个独立 8 项发射队列（含 **2 周期投机唤醒取消 `ld_s2_cancel_q`**，在保住背靠背 `Load→ALU→ALU` 1 拍唤醒的同时将 7 路 IQ 与 L1D 缺失解耦）。
* **访存与片上缓存层级**：双 Load/Store AGU + 16 LQ / 16 SQ（3 拍投机 Load-to-Use、2 级违例消歧、流水化 4×256b SMC Bloom Filter）+ 64 KiB 4 路 4-Bank L1D（单拍跨 32B 非对齐读 + 16×64B 写合并）+ 1 MiB 4 路 **URAM288 L2**（`32 URAM`、`230.8 MHz`）+ 硬件流式预取器。
* **双发射真 80 位 x87 浮点单元**：3 路滚动 x87 栈重命名（`0 拍 FXCH`）+ `FLDCW` 乱序重命名 + Pipe 0（`3c FADD/FSUB/FCOM/MISC`）+ Pipe 1（`3c FMUL`、`9c FDIV`、`12c FSQRT`，`49 DSP48E2 + 8 RAMB36` 初始近似表），完整 64 位尾数 ext80 精度与 4 种 IEEE-754 舍入模式。

---

## XCKU5P 芯片物理规划与 Vivado 2025.2 时序收敛

![XCKU5P 物理规划](docs/assets/ku5p_floorplan.svg)

![Vivado 时序收敛轨迹](docs/assets/timing_convergence.svg)

9 个顶层模块均匀铺满 XCKU5P 全部 16 个时钟区域（`X0Y0:X3Y3`），四大核心模块（`u_be` / `u_fe` / `u_lsu` / `u_l1d`）后布线时序误差收敛至 **`1 ps`** 以内（`192.20 MHz`），总构建耗时压缩至 **1 小时 01 分钟**。详见 [synth/build_ku5p.tcl](synth/build_ku5p.tcl) 与 [synth/reports/v5.6/](synth/reports/v5.6/)。

---

## 性能对比与同频历史定位

![性能跃迁与同频历史定位](docs/assets/benchmarks_comparison.svg)

完整 19 项基准测试明细（`v5.6 @ 192.20 MHz` vs `v4.9 @ 187.90 MHz`，`ddr_lat=25`，完整快照见 [tests/baselines/v5.6.json](tests/baselines/v5.6.json)）详见 [README.md](README.md) 与 [交互式网页](https://apache2046.github.io/ku5p-x86/)。

---

## 一键复现

```bash
git clone https://github.com/apache2046/ku5p-x86.git
cd ku5p-x86

# 1. Verilator -Wall 零告警编译 + 5 核心单测 + 33 专项一致性（~15 秒）
make smoke

# 2. 快速功能回归：增加 151 项 Unicorn 随机 Fuzz（~2 分钟）
make test

# 3. 全量功能签收：459 项 Unicorn Fuzz / 419,114 条动态指令（~7 分钟）
make fuzz

# 4. 14 项单因子微架构探针（<1 秒）与宏观基准回归
make probes
make bench
make bench-full

# 5. Vivado 2025.2 XCKU5P 完整 OOC 综合 + 8-Pblock 布局布线（~1 小时）
cd synth && vivado -mode batch -nojournal -nolog -source build_ku5p.tcl
```

更多测试集说明见 [tests/README.md](tests/README.md)。基于 MIT 协议开源（[LICENSE](LICENSE)）。
