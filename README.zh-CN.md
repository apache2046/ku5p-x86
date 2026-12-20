# ku5p-x86

**面向 AMD/Xilinx Kintex UltraScale+ (XCKU5P) 的从零重写 3 发射乱序标准 i686 + 双发射真 80 位 x87 独立 PC SoC（已在实体 KU5P 开发板实板运行 Windows 98 SE 与六款经典游戏）**

[![交互式主页](https://img.shields.io/badge/GitHub%20Pages-架构与性能交互主页-0ea5e9?style=flat-square)](https://apache2046.github.io/ku5p-x86/)
[![实体板实测](https://img.shields.io/badge/ATK--KU5%20实体板-Win98%20SE%20%40%20160.00%20MHz-10b981?style=flat-square)](#实体板独立-pc-socwindows-98-se--经典游戏实测)
[![裸核 OOC 主频](https://img.shields.io/badge/Vivado%202025.2%20裸核-192.20%20MHz%20(XCKU5P)-0284c7?style=flat-square)](synth/reports/v5.6/route_timing.rpt)
[![Verilator -Wall](https://img.shields.io/badge/Verilator%20-Wall-0%20告警-22c55e?style=flat-square)](Makefile)
[![Win98 与 i686 回归](https://img.shields.io/badge/标准回归-UT0..7%20%2B%20W1..25%20%2B%209%2F9%20芯片组全过-a855f7?style=flat-square)](sim/run_ut_suite.py)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=flat-square)](LICENSE)

[English](README.md) | **简体中文** | [交互式技术主页 (GitHub Pages)](https://apache2046.github.io/ku5p-x86/)

---

> **诚实验证边界声明**
> - **已在实体 ATK-KU5 (`xcku5p-ffvb676-2-i`) 开发板实板验证 — `v6.3` (`160.000 MHz`)**：完整独立 PC SoC 运行于 **`160.000 MHz`**（整数低抖动 `1500.0 MHz` VCO，Vivado 2025.2，`193,107` LUT / `89.01%`、`85,585` FF、`408.5` BRAM / `85.10%`、`64/64` URAM、`69` DSP；室温实板连续运行 Win98 SE 与 37 分钟完整星际录像零报错；`-2I 100 °C / 0.825V` 最差慢角 `WNS = -0.658 ns` / **`144.76 MHz`**、`WHS = +0.002 ns`、0 Hold/PW/DRC；全部 555 条 DDR4 异步跨时钟端点裕量 `+1.230/+1.371 ns`、6 组格雷码 `set_bus_skew` 严格签收 `≤ 0.701 ns`，报告归档于 [`synth/reports/v6.3_pc_soc/`](synth/reports/v6.3_pc_soc/)）。新增 **2 拍无刷新推测性 L2 S-TLB → L1 D-TLB 回填** + Tree-PLRU、**64 KiB 4 路 L1I** + **32K×1 BRAM 精确驱逐代码页位图** + 平坦 Ring-3↔Ring-0 保留 UC/FTB/RAS、**3×RAMB36 ITTAGE**（剔除 `RET` 污染）+ 非分支 `bpu_arch_restore`、**L1D Store-HUM + 4 项存储行微缓存 + 0 气泡脏替换行直采**、**L2 非阻塞 1 拍 `S_PF_SEND` 预取 + BRAM PLRU**、**S3 Trio64V+ 8 项 64-bit 写合并 LFB FIFO**、**零刷新 `IN/OUT/FWAIT` + 4-uop 内联退休**，以及 JTAG `USER4` **Bank 6 7 类互斥 Flush 硬件 PMU**。约 **17 秒**冷启 **Windows 98 SE**（`800×600` 16-bit 高彩桌面），实板通过 **`I686W98.EXE` (`24/24`)** 与 **`S3BENCH.EXE` (`10/10`)**（DDRAW ColorFill **`319.82 MB/s`**、DDRAW `Lock()` LFB 写 **`299.37 MB/s`** = **`2.13×` vs v6.2 / `6.50×` vs v6.0**、文字 **`211,800 ch/s`**、矢量 **`18,840 ln/s`**），**星际争霸** 336 实体大决战 (`MASS200`) 飙至 **`21.49 fps` 均值（峰 `31 fps` / `IPC 0.992` / `158.72 MIPS`，`+32.9%` FPS，`TLB_walk` 降 `89%` 至 `1.1%`，`UC_hit 55.9%`，`Flush 1.8%`）**，10 矿大后期 `LONG.REP` **`1×` 稳跑 `34.99 fps`**、**`x16` 达 `27.85–35.19 fps`**（`HUM 386–400 万次/秒`）！
> - **仿真签收边界**：下文 `v5.6` 裸核 `192.20 MHz` OOC 跑分（`nbench` / `C-Ray` / `Dhrystone` / `CoreMark-Algo`）为 Verilator 5.054 周期数 × OOC 后布线主频之裸核指标；全部 `v6.3` Win98/i686/芯片组与异步存储回归套件（Verilator `-Wall` 0 告警、`UT0..UT7` 含 `[UT2b]` 与 **`W1..W25`** 25/25、`[W24] 6MiB_TLB` 提速 `2.32×` / `MLP 2.09×`、**`9/9`** PC 芯片组含 `[C9]` S3 64-bit 写合并 FIFO、122 组 `6,100/6,100` 86Box 保护模式、Unicorn Fuzz）100% 通过。

---

## 实体板独立 PC SoC（Windows 98 SE & 经典游戏实测 — `v6.3 @ 160.00 MHz`）

以下画面与数据均直接采自 **160.000 MHz ATK-KU5 实体板**实时帧缓冲与 JTAG `USER4` Bank 5 + Bank 6 硬件 PMU 遥测：

| Win98 SE `800×600` 16-bit（`~17s` 冷启 / HDMI 720p60） | 原生 Win32 `-march=i686` (`24/24 PASS` + `CR4.PGE`) |
| :---: | :---: |
| ![Win98 800x600 16-bit 桌面](docs/assets/silicon/win98_800x600_16bit.png) | ![i686 实板验证](docs/assets/silicon/i686_fcomi_fcmov_pass.png) |

| 星际争霸：同屏 336 实体 `MASS200`（**`21.49 fps` / `IPC 0.992` / `158.7 MIPS`**） | 星际争霸：10 矿后期 `LONG.REP`（**`1×` 稳 `34.99 fps` / `x16` 达 `27.85 fps`**） |
| :---: | :---: |
| ![星际 336 单位决战](docs/assets/silicon/starcraft_mass336.png) | ![星际 10 矿后期实战](docs/assets/silicon/starcraft_long_late.png) |

| 1995 SciTech `PROFILE.EXE`（`RAM STOSD 104.41 MB/s` / `5,753 ln/s`） | Win98 `S3BENCH.EXE` **`10/10 PASS`**（ColorFill **`319.82 MB/s`** / **64b WC LFB `299.37 MB/s`**） |
| :---: | :---: |
| ![SciTech PROFILE 640x480 16bpp](docs/assets/silicon/scitech_profile_640x480_16bit.png) | ![S3BENCH DirectDraw 16-bit](docs/assets/silicon/s3bench_ddraw_16bit.png) |

### 实体板 PC SoC 迭代对比（`v6.0` → `v6.1` → `v6.2` → **`v6.3 @ 160.00 MHz`**，Vivado 2025.2）

| 评测维度 | `v6.0` (`122.92 MHz`) | `v6.1` (`138.28 MHz`) | `v6.2` (`147.50 MHz`) | **`v6.3` (`160.00 MHz`)** | 实测增益与架构说明 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **整机资源与时序** | `202,910` LUT (`93.5%`)、`371` BRAM<br>慢角 `119.12 MHz` | `191,848` LUT (`88.4%`)、`392.5` BRAM<br>慢角 `133.58 MHz` | `193,233` LUT (`89.1%`)、`389.5` BRAM<br>`WNS -0.269 ns`（慢角 `141.86 MHz`） | **`193,107` LUT (`89.01%`)**、`85,585` FF、**`408.5` BRAM (`85.10%`)**、`64` URAM、`69` DSP<br>`WNS -0.658 ns`（`-2I 100 °C` 慢角 **`144.76 MHz`**；室温 `160.00 MHz` 实板稳跑）、**`WHS +0.002 ns`**、0 DRC | 较 v6.0 主频 **`+30.2%`**（慢角 `+25.64 MHz`）且少用 `-9,803` LUT；整数 `1500 MHz` VCO 时钟不确定性降至 `0.062 ns`；全部 555 条 DDR4 CDC 与 6 组 `set_bus_skew`（`≤0.701 ns`）达标 |
| **标准 `i686` 实板验证** | `24/24 PASS` | `24/24 PASS` | `24/24 PASS` | **`24/24 PASS`** (`CPUID.01 EAX=0x0000058C`、`EDX=0x0000A119`) | 2 拍推测性 L2 S-TLB→L1 D-TLB 回填 + Tree-PLRU + `CR4.PGE` |
| **Win98 `S3BENCH.EXE` (`800×600×16`)** | `8/10 PASS`<br>ColorFill `177.21 MB/s`<br>LFB 写 `46.08 MB/s`<br>`7,942 ln/s` / `76,067 ch/s` | `10/10 PASS`<br>ColorFill `278.13 MB/s`<br>LFB 写 `130.98 MB/s`<br>`15,099 ln/s` / `178,533 ch/s` | `10/10 PASS`<br>ColorFill `294.13 MB/s`<br>LFB 写 `140.25 MB/s`<br>`16,058 ln/s` / `190,133 ch/s` | **`10/10 PASS`**<br>DDRAW ColorFill **`319.82 MB/s`**（`159.9 Mpix/s`）<br>**DDRAW LFB 写 `299.37 MB/s`**（`149.7 Mpix/s`）<br>DIB Blit **`146.50 MB/s`**、VRAM Blt **`55.80 MB/s`**<br>**`18,840 lines/s`** / **`211,800 chars/s`** | **64-bit 写合并 LFB FIFO 让 DDRAW LFB 写带宽暴涨至 `299.37 MB/s`（`2.13×` vs v6.2 / `6.50×` vs v6.0）！**ColorFill `+80.5%`、文字 `2.78×`、矢量 `2.37×` |
| **星际 `MASS200`（336 实体同屏大决战）** | `2.22–2.72 fps`<br>(`~24.5 MIPS`) | `11.48 fps`<br>(`124.2 MIPS`) | `16.17 fps` 均值（峰 `26`）<br>`122.9 MIPS` (`IPC 0.833`)<br>`TLB 10.3%`, `UC 38.6%`, `Flush 4.0%` | **`21.49 fps` 均值**（单秒峰 **`31 fps`**）<br>**`158.72 MIPS`**（**`IPC 0.992`**，峰 **`1.00`**）<br>`L1Dm 7.9%`, `L2m 3.9%`, **`TLB_walk 1.1%`**, **`UC_hit 55.9%`**, **`Flush 1.8%`**, `HUM 160 万/秒` | **较 v6.2 帧率再涨 `+32.9%`、IPC 涨 `+19.1%`（较 v6.0 暴涨 `~8.7×`）！** `TLB_walk` 降 **`89%`**、`Flush` 砍半 **`-55%`**、`UC_hit` 涨 **`+17.3 pp`**；Bank-6 7 类 Flush：`cond 73.6% / mmu 13.0% / sys 5.1% / rep 4.9% / ret 1.9% / ind 1.1% / viol 0.4%` |
| **星际 `LONG.REP`（10 矿后期实战）** | `11.0–20.6 fps` (`1×`) | `32.04 fps` @ `1×`<br>`23.32 fps` @ `x16` (`89.2 MIPS`) | `40.41 fps` @ `1×`<br>`21.27 fps` @ `x16` (`95.3 MIPS`, `IPC 0.646`, `TLB 13.7%`, `L1Dm 21.1%`) | **`34.99 fps` @ `1×`**（峰 `37 fps`，主基地 `20:31`，`105.1 MIPS`）<br>**`27.85 fps` @ `x16`** 主基地（分矿视角 `35.19 fps`/峰 `45`；**`125.04 MIPS`**、**`IPC 0.781`**、`TLB 1.6%`、`L1Dm 14.5%`、**`HUM 386–400 万/秒`**） | **`x16` 大后期较 v6.2 帧率涨 `+30.9%`（IPC `+20.9%`、MIPS `+31.2%`）**、`TLB_walk` 降 **`88%`**、`L1D_miss` 降 **`31%`**、`HUM` 高达 **`400 万次/秒`**，37:15 全程零错 |

#### `v6.3` 核心架构升级（复杂场景星际瓶颈攻坚、64-bit 写合并 LFB 与 `160.00 MHz`）
- **2 拍无刷新推测性 L2 S-TLB → L1 D-TLB 回填与 Tree-PLRU**：在 `ooo_backend.sv` + `mmu_tlb.sv` 新增防活锁 1 项重放缓冲与 15-bit Tree-PLRU + 2 级 4×4 平衡 OR 树（D-TLB 查表省 `-1.2 ns`），消除 L1 D-TLB 缺失但命中 2K S-TLB 时的整条 ROB 流水线冲刷 —— 星际 `TLB_walk` 停顿由 `10.3%–13.7%` 断崖降至 **`1.1%–1.8%`（`-89%`）**，`[W24] 6MiB_TLB` 提速 **`2.32×`**。
- **前端 64 KiB 4 路 L1I、32K×1 驱逐代码页位图与 BPU 架构态回滚**：L1I 扩至 **64 KiB 4 路**（`16+2 RAMB36`）；以 **3×`32,768×1` BRAM 精确 4 KiB 驱逐代码页位图**取代 16 项 CAM（彻底杜绝假 SMC 误杀）；平坦 32 位 Ring-3↔Ring-0 中断保留 UC/FTB/RAS；ITTAGE 剔除 `RET` 污染并升至 **3×`RAMB36E2`** + 非分支刷新 `bpu_arch_restore` —— `MASS200` `UC_hit` 由 `38.6% → 55.9%`，`Flush` 由 `4.0% → 1.8%`（`ret=1.9%`、`ind=1.1%`、`viol=0.4%`）。
- **L1D Store-HUM、L2 非阻塞预取与 S3 64-bit 写合并 LFB FIFO**：`l1d_cache.sv` 新增 **Store Hit-Under-Miss** + **4 项存储行微缓存** + **0 气泡脏替换行直采** + `refill_buf/CE` 解耦 (`C1a`)；`l2_uram_cache.sv` 新增 1 拍非阻塞 `S_PF_SEND` 预取、干净路优先替换与 `1×RAMB36` PLRU（`[W24]` 双并发 MLP 升至 **`2.09×`**）；`pc_s3_pci_bridge.sv` / `s3_trio64.sv` 新增 **8 项 64-bit 写合并 Posted LFB FIFO**（读/2D 引擎/VGA 前严格排空屏障），实板 DirectDraw `Lock()` LFB 写带宽飙升 **`2.13×`**（`140.25 → 299.37 MB/s`）！
- **后端 IPC、Bank-6 7 类 Flush PMU 与 `160.000 MHz` 整数 VCO**：`IN/OUT`（除 A20/8042/PCI 配置口）与 `SYS_FWAIT` 零冲刷、4-uop 内联退休（消除 `CALL`/4×`REP` 25% 退休气泡）、延迟 `mem_viol` 冲刷、`x87_trans` `C6` + `x87_expand` `C10` 切分，并新增 **JTAG `USER4` Bank 6 (`0x55A6`) 7 类互斥 Flush 硬件计数器**（`cond / ret / ind / rep / mmu / viol / sys`）。

#### 前代 `v6.2` 里程碑（真访存级并行 MLP、2K S-TLB 与 Bank-5 PMU）
- 引入非阻塞 L1D Hit-Under-Miss (HUM)、L2 双并发 DDR4 流水读、4 项全双工异步 DDR4 桥 (`[UT2b]`)、2,048 项 4 路 BRAM L2 S-TLB + 16 项 I-TLB 及 JTAG `USER4` Bank 5 硬件 PMU（`147.500 MHz`）。

#### 前代 `v6.1` 里程碑（Waves A–D 实机优化）
- **精确 SMC 镜像与分页 4× `REP`**：以 **4×`512×19` BRAM 精确 L1I 影子标签 + 16 项逐出 CAM** 替代易饱和布隆过滤器；分页模式启用 **4× `REP STOS/MOVS`**（缺页精确降级 1×）与 2/3-uop 原子内联退休；`CLD/STD/CLI/STI/FNCLEX` 零冲刷、`FWAIT` 单微操作（`W1..W23` 全过）。
- **面积压缩 (`-11,062` LUT) 与 S3 `60.73 Hz` 直通 LFB**：L2 非阻塞写回缓冲 + 链式双流预取；S3 16-bit 刷新翻倍至 `60.73 Hz` 并打通 32-bit LFB 直通 URAM；L1D 元数据迁至 `4× sdp_bram_18`、`x87_trans.sv` 移位器 26→3（`-3,911` LUT）、INT/FP 读口共享与冷路径门控。

---

## 裸核 OOC 指标速览（`v5.6` 基线）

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
