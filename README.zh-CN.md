# ku5p-x86

**面向 AMD/Xilinx Kintex UltraScale+ (XCKU5P) 的从零重写 3 发射乱序标准 i686 + 双发射真 80 位 x87 独立 PC SoC（已在实体 KU5P 开发板实板运行 Windows 98 SE 与六款经典游戏）**

[![交互式主页](https://img.shields.io/badge/GitHub%20Pages-架构与性能交互主页-0ea5e9?style=flat-square)](https://apache2046.github.io/ku5p-x86/)
[![实体板实测](https://img.shields.io/badge/ATK--KU5%20实体板-Win98%20SE%20%40%20138.28%20MHz-10b981?style=flat-square)](#实体板独立-pc-socwindows-98-se--经典游戏实测)
[![裸核 OOC 主频](https://img.shields.io/badge/Vivado%202025.2%20裸核-192.20%20MHz%20(XCKU5P)-0284c7?style=flat-square)](synth/reports/v5.6/route_timing.rpt)
[![Verilator -Wall](https://img.shields.io/badge/Verilator%20-Wall-0%20告警-22c55e?style=flat-square)](Makefile)
[![Win98 与 i686 回归](https://img.shields.io/badge/标准回归-W1..W23%20%2B%20459%20Fuzz%20全过-a855f7?style=flat-square)](sim/run_ut_suite.py)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=flat-square)](LICENSE)

[English](README.md) | **简体中文** | [交互式技术主页 (GitHub Pages)](https://apache2046.github.io/ku5p-x86/)

---

> **诚实验证边界声明**
> - **已在实体 ATK-KU5 (`xcku5p-ffvb676-2-i`) 开发板实板验证 — `v6.1` (`138.281 MHz`)**：完整独立 PC SoC 运行于 **`138.281 MHz`**（Vivado 2025.2，`191,848` LUT / `88.43%`，较 v6.0 净减 **`-11,062` LUT**，最差慢角 `133.58 MHz` / `WNS = -0.254 ns`、`WHS = +0.006 ns`、0 DRC，报告归档于 [`synth/reports/v6.1_pc_soc/`](synth/reports/v6.1_pc_soc/)），集成 128 MiB DDR4（4 项格雷码 Posted-Write 异步桥）、512 项 BRAM L2 S-TLB + `CR4.PGE`、BRAM 精确 L1I 影子标签 SMC 镜像、非阻塞 URAM L2 写回缓冲 + 链式双流预取器、S3 Trio64V+ PCI 2D SVGA（`60.73 Hz` 16-bit 刷新 + 32-bit LFB 直通 URAM）、CEA-861 `1280×720p60` HDMI 音视频（SB16 + OPL3 48 kHz 立体声）、纯 RTL 千兆以太网 UDP 虚拟磁盘/键鼠/实时抓帧以及板载 PCF8563 电池供电 I2C 硬件 RTC。约 25 秒冷启动 **Windows 98 SE**（`800×600` 16-bit 高彩桌面），实板通过 **`I686W98.EXE` (`24/24 PASS`)** 与 **`S3BENCH.EXE` (`10/10 PASS`)**，系统内存 `REP MOVSD` 飙至 **`111.68 MB/s` (`6.88×`)**、`REP STOSD` 达 **`100.30 MB/s` (`4.47×`)**，**星际争霸** 10 矿后期实战稳超 30 fps（**`32.04 fps`**），极端 336 实体同屏大决战达 **`11.48 fps / 124.17 MIPS`**（持续真实 Win98 IPC **`0.92`**，较 v6.0 提速 **~5 倍**），并实板跑通 **魔兽争霸 2、红色警戒、暗黑破坏神 1、KKND、仙剑奇侠传 1**。
> - **仿真签收边界**：下文 `v5.6` 裸核 `192.20 MHz` OOC 跑分（`nbench` / `C-Ray` / `Dhrystone` / `CoreMark-Algo`）为 Verilator 5.054 周期数 × OOC 后布线主频之裸核指标；全部 Win98/i686 兼容测试（`W1..W23`、`UT0..UT7`、`8/8` 芯片组、`122` 组 86Box 保护模式、459 项 Unicorn Fuzz）100% 通过。

---

## 实体板独立 PC SoC（Windows 98 SE & 经典游戏实测 — `v6.1 @ 138.28 MHz`）

以下画面与数据均直接采自 **138.281 MHz ATK-KU5 实体板**实时帧缓冲与 JTAG `USER4` 硬件遥测：

| Win98 SE `800×600` 16-bit（`60.73 Hz` S3 / HDMI 居中） | 原生 Win32 `-march=i686` (`24/24 PASS` + `CR4.PGE`) |
| :---: | :---: |
| ![Win98 800x600 16-bit 桌面](docs/assets/silicon/win98_800x600_16bit.png) | ![i686 实板验证](docs/assets/silicon/i686_fcomi_fcmov_pass.png) |

| 星际争霸：同屏 336 实体 `MASS200`（`11.48 fps` / `124.17 MIPS`） | 星际争霸：10 矿后期 PvZ `LONG.REP`（`1×` 达 **`32.04 fps`**） |
| :---: | :---: |
| ![星际 336 单位决战](docs/assets/silicon/starcraft_mass336.png) | ![星际 10 矿后期实战](docs/assets/silicon/starcraft_long_late.png) |

| 1995 SciTech `PROFILE.EXE`（`REP MOVSD 111.68 MB/s` / 显存 `54.79 MB/s`） | Win98 `S3BENCH.EXE` **`10/10 PASS`**（ColorFill `278.13 MB/s` / LFB `130.98 MB/s`） |
| :---: | :---: |
| ![SciTech PROFILE 640x480](docs/assets/silicon/scitech_profile_640x480.png) | ![S3BENCH DirectDraw 16-bit](docs/assets/silicon/s3bench_ddraw_16bit.png) |

### 实体板 PC SoC 迭代对比（`v6.0 @ 122.92 MHz` → **`v6.1 @ 138.28 MHz`**，Vivado 2025.2）

| 评测维度 | `v6.0` (`122.92 MHz`) | **`v6.1` (`138.28 MHz`)** | 实测增益与架构说明 |
| :--- | :--- | :--- | :--- |
| **整机资源与时序** | `202,910` LUT (`93.52%`)、`85,467` FF、`371` BRAM、`64` URAM、`69` DSP<br>`WNS = -0.259 ns`（慢角 `119.12 MHz`） | **`191,848` LUT (`88.43%`)**、`83,516` FF (`19.25%`)、`392.5` BRAM (`81.8%`)、`64` URAM (`100%`)、`69` DSP<br>**`WNS = -0.254 ns`**（慢角 `133.58 MHz`）、`WHS = +0.006 ns`、0 DRC | 在净降 **`-11,062` LUT (`-5.09%`)** 的同时主频再提 **`+12.5%`**（慢角净涨 `+14.46 MHz`）！ |
| **标准 `i686` 实板验证** | `24/24 PASS` (`EDX=0x00008119`) | **`24/24 PASS`** (`CPUID.01 EAX=0x0000058C`、**`EDX=0x0000A119`**) | 新增硬件 **`CR4.PGE`** 全局页 + 512 项 2 路 BRAM L2 S-TLB + 4 项取指 uTLB |
| **1995 SciTech `PROFILE.EXE` (`640×480×8`)** | `143.54 clears/s (42.05 MB/s)`<br>`142.48 bitBlt/s (41.74 MB/s)`<br>`REP MOVSD = 16.24 MB/s` | **`187.01 clears/s (54.79 MB/s)`**<br>**`180.46 bitBlt/s (52.87 MB/s)`**<br>**`REP MOVSD = 111.68 MB/s`**（`REP STOSD = 70.53 MB/s`） | 系统内存 `REP MOVSD` 暴涨 **`6.88×`**！显存清屏/拷贝再提 **`+30.3%`**（分页 4×`REP` + Posted-Write DDR4 + 非阻塞 L2 WB + 双流预取） |
| **1995 SciTech `PROFILE.EXE` (`640×480×16`)** | `72.17 clears/s (42.28 MB/s)`<br>`68.09 bitBlt/s (39.90 MB/s)`<br>`REP STOSD = 22.42 MB/s` | **`92.92 clears/s (54.44 MB/s)`**<br>**`89.08 bitBlt/s (52.20 MB/s)`**<br>**`REP STOSD = 100.30 MB/s`**（`REP MOVSD = 62.84 MB/s`） | 系统内存 `REP STOSD` 提速 **`4.47×`**、`REP MOVSD` 提速 **`3.87×`**！ |
| **Win98 `S3BENCH.EXE` (`800×600×16`)** | `8/10 PASS`（测试程序 RGB 量化笔误）<br>DDRAW ColorFill `177.21 MB/s`<br>DDRAW LFB 写 `46.08 MB/s`<br>`7,942 lines/s` / `76,067 chars/s`<br>S3 刷新率 `30.34 Hz` | **`10/10 PASS`**（全部像素回读校验 100% 通过）<br>DDRAW ColorFill **`278.13 MB/s`**（`139.07 Mpix/s`）<br>DDRAW LFB 写 **`130.98 MB/s`**（`65.49 Mpix/s`）<br>DIB Blit **`116.11 MB/s`**、PatBlt `76.76 MB/s`、BitBlt `48.06 MB/s` (`96.12 MB/s` 读写)<br>**`15,099 lines/s`** / **`178,533 chars/s`**<br>S3 源刷新率 **`60.73 Hz`** | **DDRAW LFB 暴涨 `2.84×`**、**ColorFill `+57.0%`**、**文字加速 `2.35×`**、**矢量画线 `1.90×`**、**16-bit 刷新率翻倍至真 `60.73 Hz`！** |
| **星际争霸硬件真帧率** *(JTAG 像素哈希 `uniq_fps` 与 `MIPS`)* | 开局 (`Fastest 1×`): `23.77 fps`<br>职业 10 矿后期 (`LONG.REP` 13:36): `11.0–20.6 fps`<br>极端 336 实体 (`MASS200.REP`): `2.22–2.72 fps`（`~24.5 MIPS`） | 开局 (`LONG.REP` `Fastest 1×`): **`33.65 fps`**（峰 `38 fps`、`56.91 MIPS`）<br>开局 (`Fastest x16`): **`43.43 fps`**（峰 `53 fps`、`99.32 MIPS`）<br>职业 10 矿后期 (`LONG.REP` `28:13`): **`32.04 fps` @ `1×`**（`58.83 MIPS`）、**`23.32 fps` @ `x16`**（`89.24 MIPS`）<br>极端 336 实体 (`MASS200.REP`): **`11.48 fps 均值`**（峰 `17–25 fps`、**`124.17 MIPS`**、峰 `127.84 MIPS`） | **正常 `1×` 对局即使打到 28 分钟 10 矿大后期仍稳超 30 fps（`32.04 fps`）！** 极端 336 单位大混战帧率暴涨 **`~4.7×`**、真实 MIPS 飙涨 **`5.1×`**（Win98 实机持续 IPC 达 **`0.92`**！） |

#### `v6.1` 核心优化清单（Waves A–D）
- **Wave A（Win98 / 游戏 IPC 与精确 SMC / REP）**：用 **4×`512×19` BRAM 精确 L1I 影子标签镜像 + 16 项逐出 CAM** 与全通道 L1D 监听 + FTB 单行作废彻底替代易饱和布隆过滤器；在 `sys_mode=1` + `CR0.PG=1` 分页模式下启用 **4× `REP STOS/MOVS`**（缺页精确降级 1×）；在 `sys_mode=1` 启用 2/3-uop 原子内联退休；`CLD/STD/CLI/STI/FNCLEX` 零冲刷、`FWAIT` 单微操作；新增 `[W23]` 回归测试（`W1..W23` 全过）。
- **Wave B（存储 / TLB / DDR4 / S3 带宽）**：新增 **512 项 2 路 BRAM L2 S-TLB + 4 项取指 uTLB + `CR4.PGE`**；L2 URAM 新增 **1 项非阻塞脏行写回缓冲 + 链式双流预取器**；DDR4 异步桥升级为 **4 项格雷码 Posted-Write CDC 桥**；S3 16-bit 刷新翻倍至 **`60.73 Hz`** 并打通 **32-bit LFB 直通 64-bit URAM** 通路。
- **Wave C（面积压缩 `-11,062` LUT 与主频 `+12.5%`）**：L1D 元数据迁移至 **4× `sdp_bram_18` + 单项顺序写缓存**（`-1,887` LUT）；后端寄存 `mmio_rob_head_q`、拆分 `rob_mmu_vaddr`、共享 INT/FP 读口（`-3,279` LUT）；`x87_trans.sv` 桶形移位器 26→3（`-3,911` LUT，0.5-ULP64 比特精确）；冷路径 Slot-1 译码门控（`u_fe -3,696` LUT）；寄存 `SM_LD_DONE`；`vid_sec_cyc_q` 扩至 28 位；Vivado 2025.2 采用 `ExploreArea` + `AltSpreadLogic_high` + 两阶段后布线 `phys_opt_design` 完美收敛 **`138.281 MHz @ 88.43%` LUT**。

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
