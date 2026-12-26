> 这是原版 v6.4 的说明（Gemini 的 `ku5p-x86`），原样保留；当前版本见 [../README.md](../../README.md)。

# ku5p-x86

**面向 AMD/Xilinx Kintex UltraScale+ (XCKU5P) 的从零重写 3 发射乱序标准 i686 + 双发射真 80 位 x87 独立 PC SoC（已在实体 KU5P 开发板实板运行 Windows 98 SE 与六款经典游戏）**

[![交互式主页](https://img.shields.io/badge/GitHub%20Pages-架构与性能交互主页-0ea5e9?style=flat-square)](https://apache2046.github.io/ku5p-x86/)
[![实体板实测](https://img.shields.io/badge/ATK--KU5%20实体板-Win98%20SE%20%40%20160.00%20MHz%20(WNS%20%2B0.000ns)-10b981?style=flat-square)](#实体板独立-pc-socwindows-98-se--经典游戏实测)
[![裸核 OOC 主频](https://img.shields.io/badge/Vivado%202025.2%20裸核-192.20%20MHz%20(XCKU5P)-0284c7?style=flat-square)](../../synth/reports/v5.6/route_timing.rpt)
[![Verilator -Wall](https://img.shields.io/badge/Verilator%20-Wall-0%20告警-22c55e?style=flat-square)](../../Makefile)
[![Win98 与 i686 回归](https://img.shields.io/badge/标准回归-UT0..7%20%2B%20W1..26%20%2B%209%2F9%20芯片组全过-a855f7?style=flat-square)](../../sim/run_ut_suite.py)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=flat-square)](../../LICENSE)

[English](README-v6.4.md) | **简体中文** | [交互式技术主页 (GitHub Pages)](https://apache2046.github.io/ku5p-x86/)

---

> **诚实验证边界声明**
> - **已在实体 ATK-KU5 (`xcku5p-ffvb676-2-i`) 开发板实板验证 — `v6.4`（`160.000 MHz` 工业慢角零违例闭合！）**：完整独立 PC SoC 在 Vivado 2025.2 **`-2I 100 °C / 0.825V` 工业最差慢角下零违例签收 `160.000 MHz` (`6.250 ns`)**（**`WNS = +0.000 ns`**、**`TNS = 0.000 ns`** 覆盖 `301,008` 条终点、**`WHS = +0.004 ns`**、**`THS = 0.000 ns`**、**`WPWS = 0.000 ns`**、`0` DRC，较 `v6.3` 慢角 Fmax `144.76 MHz` 跃升 **`+15.24 MHz`**；全部 `555` 条 DDR4 异步跨时钟端点裕量 `+1.367/+1.359 ns`、6 组格雷码 `set_bus_skew ≤ 0.886 ns` 全达标；整机仅占 **`162,304` LUT (`74.81%`，较 `v6.3` 猛砍 `-30,803` LUT / 较 `v6.0` 减 `-40,606` LUT！)**、`76,136` FF (`17.55%`)、`418` BRAM (`87.08%`)、`64/64` URAM、`71` DSP，报告归档于 [`synth/reports/v6.4_pc_soc/`](../../synth/reports/v6.4_pc_soc/)）。新增 **8,192 项（32 MiB 覆盖）4 路 BRAM L2 S-TLB + 双通道无冲刷推测性 `spec_ld`/`spec_st` D-TLB 回填**、**4 流有符号步长 L2 预取器 + 4 路并发 DDR4 流水读**、**零刷新 `PUSHFD/POPFD/MOV Sreg/RDTSC` + `PUSH imm` 融合 + 16 项防活锁 REP 行程预测器**、**S3 Trio64V+ 64-bit 流式纯色填充与桶形移位 VRAM→VRAM BitBLT**，以及 **`-30.8K` LUT 物理瘦身**（4-Bank `RAM32M16` LUTRAM Uop Queue + `AreaOptimized_high`）。约 **12–15 秒**冷启 **Windows 98 SE**（`800×600` 16-bit 高彩桌面 + 板载 PCF8563 实时时钟），实板通过 **`I686W98.EXE` (`24/24`)** 与 **`S3BENCH.EXE` (`10/10`)**（DDRAW ColorFill **`443.55–470.81 MB/s`** `+38.7%–+47.2%`、**DDRAW VRAM→VRAM Blt `204.53 MB/s` = `v6.3` 的 `3.67×`！**、DDRAW `Lock()` LFB 写 **`304.41 MB/s`** = **`6.61×` vs `v6.0`**、DIB **`157.86 MB/s`**、文字 **`216,967 ch/s`**、矢量 **`20,904 ln/s`**），**星际争霸** 336 实体大决战 (`MASS200`) 飙至 **`24.87 fps` 均值（单秒峰 `34 fps` / 持续 `IPC 1.044` / `166.97 MIPS`，较 `v6.3` 同频再涨 `+15.7%` FPS、较 `v6.0` 暴涨 `~10×`，`TLB_walk 0.8%`、`L2_DDR4 3.0%`、`UC_hit 57.2%`、`Flush 1.58%`）**，10 矿大后期 `LONG.REP` **`1×` 稳跑 `34.78 fps`（峰 `41 fps`）**、**`x16` IPC 跃升至 `0.851` / `136.23 MIPS`（`+9.0%` vs `v6.3`，`L2_DDR4 2.6%`，峰 `39 fps`，`HUM 365 万/秒`）**！
> - **仿真签收边界**：下文 `v5.6` 裸核 `192.20 MHz` OOC 跑分（`nbench` / `C-Ray` / `Dhrystone` / `CoreMark-Algo`）为 Verilator 5.054 周期数 × OOC 后布线主频之裸核指标；全部 `v6.4` Win98/i686/芯片组与异步存储回归套件（Verilator `-Wall` 0 告警、`UT0..UT7` 含 `[UT2b]` 与 **`W1..W26`** 26/26、`[W24] MLP 2.68×` / `6MiB_TLB=24,839c`、`[W26]` 含 ScanDisk `D5`、**`9/9`** PC 芯片组、**4 项 nbench INT Geomean IPC = `1.9264` (`3.71×` / 周期 `3.72×`)**、42/42 一致性、122 组 `6,100/6,100` 86Box 保护模式、151/151 `137,547` 指令 Unicorn Fuzz）100% 通过。

---

## 实体板独立 PC SoC（Windows 98 SE & 经典游戏实测 — `v6.4 @ 160.00 MHz`, `WNS = +0.000 ns`）

以下画面与数据均直接采自 **160.000 MHz ATK-KU5 实体板**（`v6.4` 工业慢角零违例比特流）实时帧缓冲与 JTAG `USER4` Bank 5 + Bank 6 硬件 PMU 遥测：

| Win98 SE `800×600` 16-bit（`~12–15s` 冷启 / HDMI 720p60） | 原生 Win32 `-march=i686` (`24/24 PASS` + `CR4.PGE`) |
| :---: | :---: |
| ![Win98 800x600 16-bit 桌面](assets/silicon/win98_800x600_16bit.png) | ![i686 实板验证](assets/silicon/i686_fcomi_fcmov_pass.png) |

| 星际争霸：同屏 336 实体 `MASS200`（**`24.87 fps` / `IPC 1.044` / `167.0 MIPS`**） | 星际争霸：10 矿后期 `LONG.REP`（**`1×` 稳 `34.78 fps` / `x16` `IPC 0.851`**） |
| :---: | :---: |
| ![星际 336 单位决战](assets/silicon/starcraft_mass336.png) | ![星际 10 矿后期实战](assets/silicon/starcraft_long_late.png) |

| 1995 SciTech `PROFILE.EXE`（`RAM STOSD 104.41 MB/s` / `5,753 ln/s`） | Win98 `S3BENCH.EXE` **`10/10 PASS`**（ColorFill **`443.6–470.8 MB/s`** / **VRAM Blt `204.5 MB/s` `3.67×`**） |
| :---: | :---: |
| ![SciTech PROFILE 640x480 16bpp](assets/silicon/scitech_profile_640x480_16bit.png) | ![S3BENCH DirectDraw 16-bit](assets/silicon/s3bench_ddraw_16bit.png) |

### 实体板 PC SoC 迭代对比（`v6.0` → `v6.1` → `v6.2` → `v6.3` → **`v6.4 @ 160.00 MHz`**，Vivado 2025.2）

![ku5p-x86 实板性能与资源演进 v6.0-v6.4](assets/silicon_evolution_v64.svg)

| 评测维度 | `v6.0` (`122.92 MHz`) | `v6.1` (`138.28 MHz`) | `v6.2` (`147.50 MHz`) | `v6.3` (`160.00 MHz`) | **`v6.4` (`160.00 MHz`)** | 实测增益与架构说明 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **整机资源与时序** | `202,910` LUT (`93.5%`)<br>慢角 `119.12 MHz` | `191,848` LUT (`88.4%`)<br>慢角 `133.58 MHz` | `193,233` LUT (`89.1%`)<br>慢角 `141.86 MHz` | `193,107` LUT (`89.01%`)、`408.5` BRAM<br>`WNS -0.658 ns`（慢角 `144.76 MHz`） | **`162,304` LUT (`74.81%`)**、`76,136` FF、**`418` BRAM**、`64` URAM、`71` DSP<br>**`WNS +0.000 ns` (`TNS 0.000 ns`)、`WHS +0.004 ns`**、**`-2I 100 °C` 慢角全闭合 `160.00 MHz`**、0 DRC | **较 `v6.3` 猛减 `-30,803` LUT（`-14.2%` 全片）且慢角 Fmax 跃升 `+15.24 MHz`**（较 `v6.0` 减 `-40,606` LUT）；全部 555 条 DDR4 CDC (`+1.367/+1.359 ns`) 与 6 组 `set_bus_skew` (`≤0.886 ns`) 全达标 |
| **标准 `i686` 实板验证** | `24/24 PASS` | `24/24 PASS` | `24/24 PASS` | `24/24 PASS` | **`24/24 PASS`** (`CPUID.01 EAX=0x0000058C`、`EDX=0x0000A119`) | 8,192 项 32 MiB L2 S-TLB + 双通道 `spec_ld`/`spec_st` 回填 + `CR4.PGE` |
| **Win98 `S3BENCH.EXE` (`800×600×16`)** | `8/10 PASS`<br>ColorFill `177.21 MB/s`<br>LFB 写 `46.08 MB/s` | `10/10 PASS`<br>ColorFill `278.13 MB/s`<br>LFB 写 `130.98 MB/s`<br>`15.1k ln/s` / `178.5k ch/s` | `10/10 PASS`<br>ColorFill `294.13 MB/s`<br>LFB 写 `140.25 MB/s`<br>`16.1k ln/s` / `190.1k ch/s` | `10/10 PASS`<br>ColorFill `319.82 MB/s`<br>VRAM Blt `55.80 MB/s`<br>LFB 写 `299.37 MB/s`<br>DIB `146.50 MB/s` | **`10/10 PASS`**<br>**DDRAW ColorFill `443.55–470.81 MB/s`**<br>**DDRAW VRAM→VRAM Blt `204.53 MB/s`**<br>**DDRAW LFB 写 `304.41 MB/s`**<br>DIB **`157.86 MB/s`**、GDI Blt **`86.99 MB/s`**<br>**`20,904 ln/s`** / **`216,967 ch/s`** | **64-bit 流式 ColorFill (`+38.7%–+47.2%`) 与桶形移位 VRAM→VRAM BitBLT (`3.67×` vs `v6.3`！)**；LFB 写 **`6.61×`**、文字 **`2.85×`**、矢量 **`2.63×`** vs `v6.0` |
| **星际 `MASS200`（336 实体同屏大决战）** | `2.22–2.72 fps`<br>(`~24.5 MIPS`) | `11.48 fps`<br>(`124.2 MIPS`) | `16.17 fps` 均值（峰 `26`）<br>`122.9 MIPS` (`IPC 0.833`)<br>`TLB 10.3%`, `Flush 4.0%` | `21.49 fps` 均值（峰 `31`）<br>`158.72 MIPS` (`IPC 0.992`)<br>`L1Dm 7.9%`, `L2m 3.9%`<br>`TLB 1.1%`, `Flush 1.8%` | **`24.87 fps` 均值**（单秒峰 **`34 fps`**；清场后期 `34.85 fps`/峰 `37`）<br>**`166.97 MIPS`**（**`IPC 1.044`**，实板突破并稳超 **`1.0` IPC**！）<br>`L1Dm 6.1%`, `L2_DDR4 3.0%`, **`TLB_walk 0.8%`**, **`UC_hit 57.2%`**, **`Flush 1.58%`** | **同频 160 MHz 下较 `v6.3` 帧率再涨 `+15.7%`、IPC 涨 `+5.2%`（较 `v6.0` 暴涨 `~10×`！）** `L1Dm -23%`、`L2_DDR4 -23%`、`TLB_walk -27%`；Bank-6 7 类 Flush：`cond 80.2% / mmu 11.9% / sys 3.2% / rep 2.4% / ret 1.3% / ind 0.6% / viol 0.4%` |
| **星际 `LONG.REP`（10 矿后期实战）** | `11.0–20.6 fps` (`1×`) | `32.04 fps` @ `1×`<br>`23.32 fps` @ `x16` (`89.2 MIPS`) | `40.41 fps` @ `1×`<br>`21.27 fps` @ `x16` (`95.3 MIPS`, `IPC 0.646`) | `34.99 fps` @ `1×`<br>`27.85 fps` @ `x16` (`125.04 MIPS`, `IPC 0.781`, `L1Dm 14.5%`) | **`34.78 fps` @ `1×`**（峰 **`41 fps`**，`29:35` 主基地，`89.54 MIPS`，`Flush 1.25%`）<br>**`x16`：`136.23 MIPS`（`IPC 0.851`！）**、`24.93–25.69 fps` 均帧（峰 **`39 fps`**）、`L1Dm 11.3%`、**`L2_DDR4 2.6%`**、`TLB 1.5%`、`Flush 1.35%`、**`HUM 365 万/秒`** | **同频 `x16` 大后期 IPC/MIPS 较 `v6.3` 再涨 `+9.0%`**（较 `v6.2` IPC `+31.7%`）；`L1D_miss -22%`、`rep` 刷新降至 **`1.4%`**、`sys` 刷新 **`2.5%`**，`1×` 满跑引擎上限（`35–41 fps`） |

#### `v6.4` 核心架构升级（三波次吞吐优化、`-30.8K` LUT 物理瘦身与 `-2I 100 °C` `160.000 MHz` 零违例闭合）
- **8,192 项（32 MiB 覆盖）4 路 BRAM L2 S-TLB 与双通道推测性 D-TLB 回填**：将 L2 S-TLB 扩容 4 倍至 `2,048×4`（`8 RAMB36 + 4 RAMB18` + `1 RAMB18` BRAM PLRU），在 `ooo_backend.sv` 引入无冲突双通道 `spec_ld_q` + `spec_st_q` 推测回填（0-CE 载荷锁存 + 纯 FF 重放选择）、预寄存跨页 `p1_vpn_q` 并以显式 2 级标量 LUT6 OR 树重构 16 项 L1 I-TLB/D-TLB 查表 —— `MASS200` `TLB_walk` 进一步压低至 **`0.8%`**。
- **零刷新 `PUSHFD/POPFD/MOV Sreg/RDTSC`、`PUSH imm` 融合与 16 项 REP 行程预测器**：消除算术标志 `POPFD`、`PUSHFD`、`MOV reg, Sreg` 与 `RDTSC` 的整流水线刷新；将 `PUSH imm` 融合为单条立即数存储微操作；新增 16 项 PC 索引 **REP 行程预测器**（零刷新循环退出 + 零刷新 4×→1× 尾部切换 + 经 Win98 ScanDisk 与 `[W26] D5` 验证的防活锁 `redirect_rep_bypass` 置信度即时清零）—— 整机 `Flush` 降至 **`1.25%–1.58%`**（`rep 1.4%–2.4%`、`sys 2.0%–3.2%`）。
- **4 流有符号步长 L2 预取器与 4 路并发 DDR4 读流水**：`l2_uram_cache.sv` 升级 4 流有符号步长（`±1..±8` 缓存行）预取器（步长匹配流水化进 `S_TAG_WAIT` 空闲拍）+ 4 路并发 DDR4 流水读，`[W24]` 访存级并行升至 **`2.68×`**（`v6.3` `2.09×`），实板星际 `L2_DDR4` 停顿压低至 **`2.6%–3.0%`**。
- **S3 Trio64V+ 64-bit 流式纯色填充与桶形移位 VRAM→VRAM BitBLT**：`s3_accel.sv` 新增 8 字节/拍流式 `E_BLT_WR` 纯色矩形填充、64-bit 非对齐桶形移位 `E_BLT_RD0/RD1/WR` 显存间 SRCCOPY BitBLT，并本地寄存准静态 `px16`/`pitch` —— 实板 **DDRAW HW VRAM→VRAM Blt 暴涨 `3.67×`**（`55.80 → 204.53 MB/s`）、**DDRAW ColorFill 飙升 `+38.7%–+47.2%`**（`319.82 → 443.55–470.81 MB/s`）！
- **`-30,803` LUT 物理瘦身与 `-2I 100 °C` `160.000 MHz` 零违例签收**：Uop Queue 迁入 4-Bank `RAM32M16` LUTRAM (`uq_b0..b3`) + 预寄存读址 `uq_ra0..3_q`、`aux_q` 精简为 8 项、`sq[sq_h]` 退休时移位、纯 FF `lq_hum_same_q`/`sq_xpage`/`alloc`、`seg_base +3/+16` 预计算、`l1i` `hw_rep` 复制，并配合 Vivado 2025.2 `AreaOptimized_high` + `ExploreArea` + `AltSpreadLogic_high` —— 整机 LUT 从 **`193,107 (89.01%)` 直降至 `162,304 (74.81%)`**，在 **`-2I 100 °C` 工业慢角下零违例闭合 `160.000 MHz` (`WNS = +0.000 ns`, `TNS = 0.000 ns`, `WHS = +0.004 ns`)**！

#### 前代 `v6.3` 里程碑（推测性 S-TLB 回填、64 KiB L1I、ITTAGE、Store-HUM 与 64-bit 写合并 LFB）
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

## 整机 PC SoC 与核心微架构全景（`v6.4`）

**22 个独立编写的核心 SystemVerilog 模块**（`rtl/*.sv`，**32,594 行**）+ **71 个独立 PC SoC HDL 文件**（`soc/`，**21,853 行** —— 总计 **93 文件 / 54,447 行**）：

![ku5p-x86 v6.4 整机 PC SoC 与核心微架构](assets/soc_architecture_v64.svg)

* **高带宽前端与精确 SMC**：1,024 项 4 宽 BRAM 微操作缓存（`15 RAMB36`，峰值 4 uop/拍、实板星际命中率 `57.2%`、平坦 32 位中断保留）+ **64 KiB 4 路 L1I**（`16+4 BRAM`）配 **3×`32,768×1` BRAM 精确驱逐代码页位图**（零假误杀）+ 4-Bank `RAM32M16` LUTRAM 微操作队列 + **宏融合（`CMP/TEST/ALU/INC/DEC + JCC`、`PUSH imm`）** + **16 项防活锁 REP 行程预测器**。
* **6 表 BRAM TAGE-SC-L + `3×RAMB36` ITTAGE**：6 几何历史表（高达 64-bit GHR）+ 统计修正器 SC + 16 项 LHT + 256-FTB + 16-RAS + 剔除 RET 污染的 `3×RAMB36E2` ITTAGE + 非分支刷新架构态回滚 `bpu_arch_restore`（`MASS200` `ret=1.3%`、`ind=0.6%`）。
* **3 发射乱序后端与零刷新系统控制**：64 项 4-Bank `RAM32M16` ROB（**4-uop 内联退休**）+ 16 单拍检查点 + 3 簇 5-Bank LVT `RAM64M8` 整数 PRF + **独立 Carry Flag (`CF`)** + 零延迟 Move/清零消除 + 7 个 8 项发射队列（含 **2 周期投机唤醒取消 `ld_s2_cancel_q`**）+ 零刷新 `PUSHFD/POPFD/MOV Sreg/RDTSC/IN/OUT/FWAIT`（整机 `Flush 1.25–1.58%`）。
* **8,192 项（32 MiB 覆盖）L2 S-TLB 分页 MMU**：100% PIPT 二级分页（`CR4.PSE` 4M + `CR4.PGE`）、2 级标量 LUT6 OR 树 16 项 I/D-TLB 与无冲突双通道 `spec_ld_q`/`spec_st_q` 2 拍无刷新回填（`TLB_walk` 降至 **`0.8%`**）。
* **非阻塞访存层级（LSU / 4-Bank L1D / 1 MiB URAM L2 / 4 路并发 DDR4）**：双 AGU + 16 LQ / 16 SQ（纯 FF `viol_chk_*_q`、1-LUT `dep_zero`）+ 64 KiB 4 路 4-Bank L1D（**Load HUM + Store-HUM + 4 项存储微缓存**，实板 `365 万/秒` HUM）+ 1 MiB 4 路 **URAM288 L2**（`32 URAM`）配 **4 流有符号步长预取器** 与 **4 路并发 DDR4 读流水**（`[W24] MLP = 2.68×`、`L2_DDR4 2.6–3.0%`）。
* **双发射真 80 位标准 i686 x87 + 独立 PC SoC**：Pipe 0（`3c FADD/FCOMI/FCMOVcc`）+ Pipe 1（`3c FMUL`、`9c FDIV`、`12c FSQRT`，`49 DSP48E2` + 硬件超越函数）；搭配 S3 Trio64V+ 64-bit 流式 2D 显卡（`32 URAM`、`470.8 MB/s` ColorFill、`204.5 MB/s` VRAM BitBLT、`304.4 MB/s` LFB）、720p60 HDMI + 48 kHz SB16/OPL3、完整 PC/AT 芯片组、千兆 RGMII UDP 虚拟盘/键鼠、硬件 PCF8563 RTC 与 JTAG `USER4` Bank 5/6 PMU。

---

## XCKU5P 芯片物理规划与 Vivado 2025.2 时序收敛

![XCKU5P 物理规划](assets/ku5p_floorplan.svg)

![Vivado 时序收敛轨迹](assets/timing_convergence.svg)

9 个顶层模块均匀铺满 XCKU5P 全部 16 个时钟区域（`X0Y0:X3Y3`），四大核心模块（`u_be` / `u_fe` / `u_lsu` / `u_l1d`）后布线时序误差收敛至 **`1 ps`** 以内（`192.20 MHz`），总构建耗时压缩至 **1 小时 01 分钟**。详见 [synth/build_ku5p.tcl](../../synth/build_ku5p.tcl) 与 [synth/reports/v5.6/](../../synth/reports/v5.6/)。

---

## 性能对比与同频历史定位

![性能跃迁与同频历史定位](assets/benchmarks_comparison.svg)

完整 19 项基准测试明细（`v5.6 @ 192.20 MHz` vs `v4.9 @ 187.90 MHz`，`ddr_lat=25`，完整快照见 [tests/baselines/v5.6.json](../../tests/baselines/v5.6.json)）详见 [README.md](README-v6.4.md) 与 [交互式网页](https://apache2046.github.io/ku5p-x86/)。

---

## 一键复现

```bash
git clone https://github.com/apache2046/ku5p-x86.git
cd ku5p-x86

# 1. Verilator -Wall 零告警编译 + 模块级单测 (UT0..UT7 含 CDC 与 L2+DDR4)
make lint
make ut

# 2. 标准 Win98/i686 兼容套件 (W1..W26) 与 PC/AT + S3 芯片组单测 (9/9)
python3 sim/test_win98_std.py
make test-soc

# 3. 核心一致性 + Unicorn 2.1.4 逐位随机 Fuzz（151 快速 / 459 全量）
make test
make fuzz

# 4. 14 项单因子微架构探针与 19 项宏观基准回归
make probes
make bench-full

# 5. Vivado 2025.2 XCKU5P 整机 PC SoC (v6.4: 160 MHz WNS +0.000 ns) 或裸核 OOC 构建
cd fpga && vivado -mode batch -nojournal -nolog -source build_ku5p_pc.tcl
# 或裸核 OOC: cd synth && vivado -mode batch -nojournal -nolog -source build_ku5p.tcl

# 6. 烧录 ATK-KU5、启动千兆 UDP 盘/网页键鼠、同步 RTC 与采集实时 JTAG PMU
openFPGALoader -c ft2232 --fpga-part xcku5p fpga/out_pc_soc/ku5p_pc_top.bit
python3 tools/ku5_udp_server.py --disk win98.img --cow win98.cow --fpga-ip 10.10.23.246 --hid-web
python3 tools/ku5_jtag_probe.py --set-rtc now && python3 tools/ku5_jtag_probe.py --fps 15
```

更多测试集说明见 [tests/README.md](../../tests/README.md)。基于 MIT 协议开源（[LICENSE](../../LICENSE)）。
