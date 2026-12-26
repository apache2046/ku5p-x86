# 外部资料调研：哪些现成的东西能改进这台机器

2026-12-24。范围：大型乱序软核的时钟与 IPC、Vivado 2025.x、x86 FPGA 项目和测试程序、S3/DirectDraw 资料、Windows 9x 内部、别人的 FPGA PC。
已对照 `docs/WIN98-NOTES.md` 3.1～3.1z 与第 5 节，以及同目录的 `optimize.md`、`plan-dma-checkpoint.md`、`win2000-xp.md`；3.1g、3.1w 否定过的做法没有重提。

来源标记：
`[原文]` 打开过原文或源码；`[摘要]` 只看到搜索结果的摘要，网站从这里连不上；`[本机]` 在本仓库、磁盘镜像或构建目录里核实；`[推断]`、`[估]` 没有测过。
下载的程序一个都没有运行过，所以“我们能用什么”都还没有在我们的机器上试。

## 0. 先看这三条

1. **Windows 98 在板上一直通过 BIOS 读写 C: 和 D:，没有用自己的 32 位磁盘驱动** `[本机]`。同类项目 kr260-pc 上个月遇到同样的问题并在真板上解决了。
   第一步不用改硬件就能试。这也推翻了 `plan-dma-checkpoint.md` A.11 的一个前提，见第 1 条。
2. **s28 停在 −0.031 ns，它的检查点正好用来试“最后一里”配方**（第 2 条）：只是脚本，不用从头布局。
3. 两样别人做好的东西可以直接接过来：Tetrium 的**可启动处理器自检盘**（第 3 条），MiSTer 的**共享目录**，带 Windows 95 长文件名驱动（第 4 条）。

## 1. 一览（按“收益／工作量”排序）

| # | 名称 | 用来做什么 | 收益 | 工作量 | 把握 |
|---|---|---|---|---|---|
| 1 | kr260-pc 的 Win98 磁盘修复 | 启用 ESDI_506.PDR | 高 | 小（第一步不改硬件） | 高 |
| 2 | UG906 最后一里＋RouteAgents | 收掉最后几十皮秒 | 中 | 小（脚本） | 中 |
| 3 | Tetrium 自检盘 | 保护模式、V86、分页的独立测试 | 中到高 | 小 | 中到高 |
| 4 | MiSTerFS＋MFSLFN.VXD | 主机与 Win98 共享目录 | 高（使用方便） | 中 | 中 |
| 5 | VMware 后门鼠标（v86） | 指针直接跟随 Mac | 中到高 | 中 | 中 |
| 6 | MiSTer ao486 的 MIDI 与降速 | DOS 游戏音乐、老游戏速度 | 中 | 小到中 | 高 |
| 7 | velocity9x 的测试与真卡数据 | 核对 S3 与 DirectDraw | 中 | 小 | 中 |
| 8 | VGA3、FIRSTDOT | VGA 寄存器细节 | 小 | 很小 | 高 |
| 9 | PACT 的成组复制 | 布局后主动复制关键驱动 | 不确定 | 小（脚本） | 低到中 |
| 10 | Main_MiSTer 的 ATAPI 代码 | 光驱与 CD 音轨 | 中到高 | 中到大 | 中到高 |
| 11 | 真 386 单步测试＋test386.asm | 实模式指令的真芯片参考 | 小到中 | 小到中 | 高 |
| 12 | TestFloat＋QEMU x87 测试 | 80 位浮点 | 小 | 小到中 | 高 |
| 13 | 总线主控 DMA 的资料 | 以后做 DMA 时用 | 小到中 | 大 | 高 |
| 14 | RQS 建议、Intelligent Design Runs | 换一批策略 | 不确定 | 小 | 低 |
| 15 | 栈引擎、栈装载提前解析 | IPC 上限实验 | 未知 | 实验小，实现大 | 低 |
| 16 | SciTech SNAP 的 S3 驱动 | 第二份编程参考 | 小 | 很小（只读） | 高 |
| 17 | WINDISK | 自己写端口驱动时的起点 | 小 | 大 | 低 |
| 18 | 其他乱序软核的数字 | 对照 | 无直接收益 | – | – |

## 2. 逐条说明

### 1. 让 Windows 98 用上自己的 32 位磁盘驱动
- **地址**：kr260-pc 的两次提交 <https://github.com/the-parts-bin/kr260-pc/commit/7a7f2c4a34318368ddce64c4eaa4f6398b72ba39>、<https://github.com/the-parts-bin/kr260-pc/commit/0df7364c9dbd03eddbe390c4ac36f781ff5a1707>；
  微软 Q130179 <https://techshelps.github.io/MSDN/KB/Source/zMiscellaneous/Q130179.htm>；Windows 98 资源工具包第 26 章 <https://learn.microsoft.com/en-us/previous-versions/cc768196(v=technet.10)>。都是 `[原文]`。
- **许可证**：kr260-pc 为 GPL-3.0；微软文章只读。
- **现象** `[本机]`：`C:\WINDOWS\IOS.LOG` 在今天检查过的每次板上启动后（19:39～22:25）都被重写，都写着
  `Unit number 02 going through real mode drivers.` 和 `… 03 …`。编号按盘符，02 是 C:，03 是 D:。微软：只要有盘处于 MS-DOS 兼容模式，Windows 就写这个文件。
  2020 年的旧镜像 `base.img` 只有 00 和 01（软驱）。复查：`gfile.Guest(part=32256).read('WINDOWS/IOS.LOG')`。
- **原因** `[推断，几乎确定]`：Windows 不知道有硬盘控制器。注册表里只登记了 PCI 设备 `8086:7010`（0:1.1，QEMU 里装的；另有一个在 0:30.0），而 `soc/pc_s3_pci_bridge.sv` 只回答 0:0.0、0:1.0、0:2.0。
  没有禁用开关（`NOIDE`、`ForceRMIO` 都不存在）。Q130179 把“控制器没有被检测到”列为原因之一。
- **与 `plan-dma-checkpoint.md` 的出入**：A.11 说“板子现在用的是 `ROOT\*PNP0600`”。注册表的 `Enum\Root` 里没有 `*PNP0600`，这个名字只留在旧的磁盘、光驱节点和 ASD 记录里。
  所以 188 µs/4 KB（INT 13h）就是 Windows 现在走的路，还要加上 V86 的开销；A.15 的“关掉 PCI 功能就回到 `*PNP0600`”实际是回到 BIOS。
- **kr260-pc 在真板上得出的四个条件，和我们的现状** `[原文][本机]`：

| ESDI_506.PDR 需要 | 我们 |
|---|---|
| PCI IDE 功能 8086:7010，类别 010180h；40h、42h 的位 15 是通道开关 | **没有** |
| 总线主控寄存器（BMIBA 起 16 个端口）读出合理的值；读到 FFh 时驱动把主通道留给 BIOS | **没有** |
| IRQ14 与 DRQ 同时升起，并保持至少 255 拍（他们 100 MHz，约 2.5 µs；我们约 420 拍）。驱动不停读状态口，读一次就清中断，太窄的脉冲 8259 看不到 | **可能不满足**：读 1F7h 立刻清 `irq_q`；`pic.v` 第 233 行在线落下时把请求一起丢掉 |
| CMOS 12h 登记了硬盘 | 满足（12h＝F0h，19h＝47） |

- **我们拿什么用**：
  1. 不改硬件，用镜像副本：控制面板 → 添加新硬件 → 不自动检测 → 硬盘控制器 → “标准 IDE/ESDI 硬盘控制器”（1F0h～1F7h、3F6h、IRQ14）→ 重启，看 IOS.LOG 里 02、03 是否消失。这正是 Q130179 的办法；ESDI_506.PDR 和 MSHDC.INF 镜像里都有。
     驱动初始化失败时 Windows 会写 `NOIDE`，以后不再尝试 `[摘要]`，所以只用副本。
  2. 下一个位流加上 PCI 功能 0:1.1。配置空间照 `plan-dma-checkpoint.md` A.10 的表：子系统号 1AF4:1100、修订 00，正好对上镜像里装好的设备。总线主控寄存器先只存不做，不需要 DMA 引擎。
  3. IRQ14 加最短宽度，并加一条测试：连续读 1F7h 时 8259 仍要收到中断。
- **预期收益**：一定有，大小没有来源，要用前后对比来量。
  - 磁盘访问不再进出 V86 和 BIOS。扇区进 DDR4 以后，这一段就是磁盘的主要开销。
  - 微软：用实模式驱动换页时要锁住很多本可换出的代码，换页也会增多。
  - 它是另外两件事的前提：DMA（第 13 条）；光驱不用 DOS 驱动（第 10 条）。
- **工作量**：小。第 1 步是一次板上启动；第 2、3 步是配置空间、寄存器和一个计数器，随下一次位流。
- **把握**：现象确定；第 1 步一次就成的把握中等，最可能卡在 IRQ14 那一条。
- **旁证**：MiSTer 的 ao486 说明至今写着 Windows 因 “unknown source of issue” 只能通过 BIOS 访问 IDE `[原文]`。

### 2. 布线后只差几十皮秒时的配方
- **地址**：AMD UG906 <https://docs.amd.com/r/2024.1-English/ug906-vivado-design-analysis/Intelligent-Design-Runs-Next-Steps> `[摘要]`；
  RouteAgents（FPL'26 布局布线优化赛第二名）<https://github.com/Geochatz3/routeagents-fpl26>，`docs/PLAYBOOK.md` `[原文]`。
- **许可证**：RouteAgents 为 Apache-2.0；UG906 是 AMD 文档。
- **是什么**：比赛用 xcvu3p-2（同为 UltraScale+、−2 速度）和 Vivado 2025.1。RouteAgents 给每个步骤都记了实测增益和适用条件。
- **我们拿什么用**：在 `.build/s28/fpga/out_pc_soc/post_route.dcp` 上试。s28 是 164.4 MHz，收尾 5 轮为 −0.138 → −0.058 → −0.034 → −0.031 → −0.031，TNS −3.533，258 个端点 `[本机]`。从便宜到贵，每步都与当前最好的比较，变差就退回：

| 步骤 | 他们的数据 |
|---|---|
| a. 不拆线，再跑一次 `route_design -directive AggressiveExplore` | 先 Explore 后 AggressiveExplore 到 −0.543；反过来停在 −0.595 |
| b. 最差约 20 个端点放进一个 `group_path`，只对它跑 `critical_cell_opt`、`equ_drivers_opt`、`critical_pin_opt`、重定时（写法见 `optimizer/recipe_passes.py:1237`） | 一轮 +0.041 ns |
| c. LastMile（见下） | 两个停住的状态 +0.152、+0.059 ns |
| d. 只拆最差 200 条路径上的触发器、LUT、进位链，重新布局再布线 | 平均 +0.068 ns，134 胜 5 负；关键路径跨度不到 30 格时 26 次全部变差 |
| e. 全部拆线，用 AggressiveExplore 重布 | −0.31 时 +0.070；−0.59 时没用；−0.84 时变差 |

```tcl
# c. UG906 的 Last Mile。条件：已布完线，report_qor_assessment 至少 3 分，WNS >= -0.250
phys_opt_design -clock_opt -retime -lut_opt
place_design -directive LastMile
phys_opt_design -directive Explore
route_design -directive Explore
# 之后再做几轮布线后的 phys_opt_design -directive Explore
# RouteAgents：做完以后若还要完整布局，先重启 Vivado
```

- **和我们试过的区别**：`tiny.py` 是在差 1 皮秒时逐个试 phys_opt 子选项，并局部拆线（变差）。b、c、d 以及“不拆线、换更强策略”没有试过 `[本机]`。
- **预期收益**：救回 s28 这样的构建。换算到 6 ns 周期，0.06～0.15 ns 相当于 166.7 → 168～171 MHz `[估]`。
- **工作量**：小，只写脚本。s28 每轮 phys_opt＋布线用 6～12 分钟 `[本机]`，c 和 d 还要加一次增量布局。
- **把握**：中。他们的起点没有像我们这样调过；AMD 自己也说改善可能很小 `[摘要]`。我们的 CLB 占用 93%（LUT 只有 70%），c、d 能挪的空位少。
  与 `optimize.md` 第 3 节不冲突：那里建议多做几次布局、少做收尾，这里是收尾停住以后的另一类手段。

### 3. Tetrium 的可启动自检盘和 86Box 锁步参考
- **地址**：<https://github.com/ZbuntowanyKamulec/Tetrium>（2026-12-20）`[原文]`。**许可证**：GPL-3.0-or-later。
- **是什么**：486 级开源软核，自带测试：
  - `tests/hwcheck`：8 MB 启动盘，9 组测试：随机程序（32 位 ring 3、16 位保护模式、V86，每条指令后抽走页面、加中断）、访问保护、段与描述符、门、任务切换、分页、中断时机、机器部件、4 GB 段的实模式。失败写到屏幕、E9h 口和盘上 LBA 8320 起。
  - `tests/hwstress`：同一段随机程序在 V86、ring 3、ring 0、16 位保护、实模式下跑，加中断和抽页，结果必须逐位相同。
  - `tb/x86ref`：把 86Box 的解释器改成 C 库的补丁，可以逐条对照。
- **我们拿什么用**：先在整机仿真里启动 hwcheck，再上板。它给出独立参考；我们的 `sim/fuzz_seg.py` 比较的是两版自己的模拟器 `[本机]`，两版都错就看不出来。
- **预期收益**：在段界限、V86、任务切换、抽页这些 Win98 天天用、我们只有自比的地方找缺陷。
- **工作量**：启动盘小（Linux 工具链构建，先读构建脚本）；86Box 锁步要写接口，中等。
- **把握**：中到高。限制：按 i486 建模，没有 CMOV、FCOMI、MMX；不测 FPU、DMA、NMI。

### 4. MiSTer 的共享目录，带 Windows 95 长文件名驱动
- **地址**：<https://github.com/MiSTer-devel/ao486_MiSTer/tree/master/sw/MiSTerFS>；主机端 <https://github.com/MiSTer-devel/Main_MiSTer/blob/master/support/x86/x86_share.cpp> `[原文]`。
- **许可证**：`sw/MiSTerFS` 为 MIT；`x86_share.cpp` 文件头是 BSD 两条款，所在仓库是 GPL-3.0。
- **是什么**：`MISTERFS.EXE` 让 DOS 多一个盘符；`MFSLFN.VXD`（2026-12-21 新增）在 Windows 95 里接管这个盘符并支持长文件名。只用 gcc、ld、Python 构建，不需要微软的工具。
- **我们拿什么用**：物理地址 CE000h～CFFFFh 放 8 KB 双口内存作信箱（12 字节头：请求号、应答号、长度、代码；写入 A345h 打开），请求经现有链路发给 `tools/ku5_server.py`，主机端照 `x86_share.cpp` 移植。客户机两个程序原样使用。
- **预期收益**：给 Win98 放文件、取结果不用重做镜像、不用重启。
- **工作量**：中。约 2 块 RAMB36 和一种新消息；主机端参考实现 51 KB。
- **把握**：DOS 高；Win98 中，说明只写了 Windows 95。用 EMM386 时要排除 CE00～CFFF。

### 5. 绝对坐标鼠标（VMware 后门协议）
- **地址**：<https://github.com/copy/v86/blob/master/src/vmware.js>，用法在同仓库 `docs/windows-9x.md` 3.3 节 `[原文]`；驱动 VBADOS <https://git.javispedro.com/cgit/vbados.git/about/> `[摘要]`。
- **许可证**：v86 为 BSD 两条款；VBADOS 的许可证没有核实到。另一个驱动 vmwmouse（<https://github.com/NattyNarwhal/vmwmouse>）没有许可证文件，不要抄。
- **是什么**：端口 5658h、魔数 564D5868h。命令 41 打开或切换绝对／相对模式，40 查状态，39 取一条移动记录；中断仍来自 PS/2。同一协议还有剪贴板（6～9）和主机时间（23）。v86 的说明写明 VBMOUSE.DRV 可用于 Windows 9x。
- **我们拿什么用**：协议和“全屏游戏时退回相对模式”的做法，可以并入 `agent/vhid`。有个难点：这条 `IN EAX,DX` 还要改写 EBX、ECX、EDX，要动处理器。
  替代办法是自己写一个很小的 `MOUSE.DRV`，从我们自己的普通端口读坐标（事件标志 SF_ABSOLUTE，范围 0～FFFFh，与分辨率无关）。
- **预期收益**：KU5View 里不用 ⌘K 接管、⌃⌥ 释放，指针与 Mac 重合；自动测试可以直接点坐标。
- **工作量**：中。**把握**：中，取决于驱动这一头。

### 6. MiSTer ao486 的 MIDI 与降速
- **地址**：<https://github.com/MiSTer-devel/ao486_MiSTer>（README）`[原文]`。**许可证**：`rtl` 为 BSD；这两项只借鉴做法。
- **是什么**：MPU-401 的 MIDI 送到外部合成器；处理器可选 15/30/56/90 MHz、缓存可关，批处理里用 `sysctl.exe` 切换。
- **我们拿什么用**：330h、331h 的 UART 模式（SoC 里现在没有 `[本机]`），字节经网口送到 Mac 的合成器；降速用“每 N 拍只让派遣 M 拍”，由一个端口控制。
- **预期收益**：90 年代中期的很多 DOS 游戏支持 General MIDI，比 OPL3 好听；按处理器速度计时的老游戏能正常玩。
- **工作量**：端口和降速都小；主机合成中等。声音先从 Mac 出来，不在 HDMI 里。**把握**：高。

### 7. velocity9x 的测试程序和真卡数据
- **地址**：<https://github.com/michaeldale/velocity9x>（2026-12-23 发布 1.11.0）`[原文]`。**许可证**：GPL-3.0。
- **是什么**：从零写的 Windows 98 显示驱动，支持 Trio64 系列，带测试程序和大量真机记录。
- **我们拿什么用**：
  - `tools/diag/ddraw_probe_win32.c`：翻页、填充、复制、重叠复制、8 位调色板模式，记录每个返回值并核对像素。可与 DDPROBE、S3BENCH 对照。
  - `tools/diag/gdi_smoke_win32.c` 的 `/accel`：固定种子的随机 GDI 操作，屏幕与参考位图逐像素比较。思路与我们的 GDICHK 相同；GDICHK 没有的是多矩形裁剪区和拖动、滚动的长时间测试（`/soak`）。读计数器的部分要它自己的驱动，可用 `/noescape` 跳过。
  - 真 Trio64V+ PCI 卡在 DOS 文本模式下的寄存器表（SR、CR、GR、AR、PCI 配置）：`docs/probe/references/s3-trio64vplus-pci-vogons-vgasurv-2026-10-17-d746481.ini`。可以和我们的核逐个比较，参考来自真卡而不是 86Box。
  - 真芯片的一个行为：4AE8h 位 0 为 0 时，引擎照样接受命令，但丢弃所有写入，DOS 窗口会清掉这一位。我们的核不看位 0 `[本机]`，比真卡宽容，**不要去模仿**。
- **预期收益**：第二双眼睛，尤其是 DirectDraw。**工作量**：小；S3 安装包 1.2 MB，已存。
- **把握**：中。这些程序在 S3 原厂驱动下能跑多少还没有试。

### 8. VGA3 与 FIRSTDOT
- **地址**：<https://github.com/nand2mario/z486_MiSTer/tree/main/tests/programs> `[原文]`。**许可证**：仓库根目录没有许可证文件，只运行，不抄代码。
- **是什么**：DOS 小程序。VGA3 查 CRTC 序号回读、写模式 3 的逻辑运算、字库块选择；FIRSTDOT 查 102h、103h 模式每行第一个点。
- **我们拿什么用**：`VGA3 B > RESULT.TXT`，ERRORLEVEL 就是失败项数（批处理方式不判字库那一项），可以直接进板上回归；FIRSTDOT 用采集卡看左右两边各四条竖线。
- **预期收益**：小。**工作量**：很小。**把握**：高。

### 9. PACT：布局后成组复制关键驱动
- **地址**：<https://github.com/FudanLLMEDA/PACT>，论文 arXiv 2608.23602 `[原文]`。**许可证**：MIT，源自 AMD 示例的文件为 Apache-2.0。
- **是什么**：同一比赛的作品。与我们最像的例子是 `ispd16_example2`：xcvu3p 上 28.9 万 LUT（约 73%），107.6 → 160.7 MHz，几乎全部来自两轮成组复制（`FDAgents/knowledge/cases.yaml`）。
- **我们拿什么用**：`FDAgents/tcl_recipes.py:69` 的次序。布局后取最差 80 条路径的起止网线（最多 31 条，不含时钟），`phys_opt_design -force_replication_on_nets $nets`，再做 AggressiveFanoutOpt、AggressiveExplore，
  布线用 `AlternateCLBRouting` 或 `NoTimingRelaxation -tns_cleanup`。可以作为 `optimize.md` 第 3 节“多次布局”里的一个变体，只看 phys_opt 之后的 WNS。
- **预期收益**：不确定。不用大模型、只跑脚本时，35 个设计平均 +14.1%，其中 8 个没见过的设计 +5.5%；但起点都没有认真调过。论文说拥塞型设计常常保持原样。
- **工作量**：小。**把握**：低到中。

### 10. ATAPI 光驱与 CD 音轨
- **地址**：<https://github.com/MiSTer-devel/Main_MiSTer/blob/master/ide_cdrom.cpp>；kr260-pc 的 CD 音频 <https://github.com/the-parts-bin/kr260-pc/commit/c4dc96955> `[原文]`。**许可证**：都是 GPL-3.0。
- **是什么**：主机端的 ATAPI 命令：INQUIRY、READ TOC、READ(10/12)、MODE SENSE、READ SUB-CHANNEL、播放与暂停；镜像支持 ISO、CUE/BIN、CHD。kr260-pc 把 44.1 kHz 样本经 FIFO 送进 SB16 的 CD 输入。
- **我们拿什么用**：给 `agent/cdrom` 参考。FPGA 只传命令包和数据，命令都在 `ku5_server.py` 里处理，换盘、CUE/BIN 就不用改硬件。
- **前提**：第 1 条。否则 Windows 要靠 OAKCDROM.SYS 和 MSCDEX，换盘通知也不可用（MiSTer 就是这样）。光驱放副通道时，PCI 42h 的位 15 要打开。
- **kr260-pc 的教训**（提交 7a7f2c4a3）：两个通道共用一块缓冲时，从光盘复制到硬盘会互相等待而卡死。每个通道要有自己的缓冲，忙的时候也要接受 DEVICE RESET。
- **预期收益**：带光盘检查和 CD 音乐的游戏、从光盘安装。**工作量**：中到大。**把握**：中到高。

### 11. 真 386 的单步测试全集，和 test386.asm
- **地址**：<https://github.com/SingleStepTests/80386>、<https://github.com/barotto/test386.asm> `[原文]`。**许可证**：前者代码 MIT、数据公有领域；后者 GPL-3.0。
- **是什么**：前者在真 386EX 上录制，实模式 941 个文件、604 MB，本机只有 20 个。后者代替 BIOS 启动，2026 年 3、4 月新增 TSS 任务切换和 16 位保护模式中断测试。
- **我们拿什么用**：把向量（寄存器和内存的前后值）喂给单核测试台，按 `80386.csv` 屏蔽未定义标志；周期数据不用。
- **预期收益**：参考来自真芯片，与 Unicorn、86Box 都无关；实模式随机测试已经很多，新缺陷应该不多。
- **工作量**：小到中；下载要分批，超过这次 20 MB 的限制，没有取。**把握**：高。保护模式部分还没有发布。

### 12. TestFloat 与 QEMU 的 x87 测试
- **地址**：<https://github.com/ucb-bar/berkeley-testfloat-3>；<https://gitlab.com/qemu-project/qemu/-/tree/master/tests/tcg/i386> `[原文]`。**许可证**：BSD 三条款；GPL-2.0（部分“或更高版本”）。
- **是什么**：TestFloat 产生 80 位加、减、乘、除、开方、余数、转换的边角用例；QEMU 有 F2XM1、FPATAN、FYL2X、FYL2XP1、FPREM、FSCALE、FXTRACT、FBSTP、异常标志等测试，超越函数给出允许的上下界。没有 FSIN、FCOS。
- **我们拿什么用**：TestFloat 只在主机上运行，向量喂给浮点单元测试台；`test-i386-fp-exceptions.c` 留作“实现异常标志”（笔记第 5 节）的验收。
- **预期收益**：小。已知缺口（80 位非规格化数、异常标志）很少有程序用到。**工作量**：小到中。**把握**：高。

### 13. 总线主控 DMA 的资料
- **地址**：<https://github.com/the-parts-bin/kr260-pc/blob/main/docs/IDE-DMA.md>（只有设计，没有实现）；<https://gitlab.com/qemu-project/qemu/-/blob/master/hw/ide/piix.c>；资源工具包第 26 章（见第 1 条）`[原文]`。**许可证**：GPL-3.0；MIT；微软。
- **我们拿什么用**：
  - PCI 功能要提供的寄存器：与 `plan-dma-checkpoint.md` A.10 一致。
  - 怎样启用：设备管理器 → 磁盘驱动器 → 设置 → DMA。微软给的检查办法是用 DEBUG 写 `1F6=A0 1F2=22 1F1=03 1F7=EF` 再读 1F1，得 00 才算支持多字 DMA。
  - 验证办法：同一镜像在 QEMU 里跑，用 `bmdma_*` 跟踪事件得到驱动的真实访问次序，当作测试台的标准答案。
- **预期收益**：微软：DMA 减少处理器占用，传输本身几乎不变快。同意 `plan-dma-checkpoint.md` 的结论：先不做；但它依赖的 PCI 功能因为第 1 条应当先加。
- **工作量**：大。kr260-pc 估计他们自己要 3～5 个工作日。**把握**：高。

### 14. RQS 建议与 Intelligent Design Runs
- **地址**：UG906（同第 2 条）、UG904 `[摘要]`。**许可证**：Vivado 自带功能。
- **是什么**：`report_qor_suggestions` 给出建议；对布完线的设计，`write_qor_suggestions -strategy_dir` 写出 3 个预测较好的策略，再用 `-directive RQS` 跑。
- **我们拿什么用**：在 s26 或 s28 的检查点上生成一次，3 个策略加入“多次布局”的候选。
- **预期收益**：不确定。AMD 说 50 个 Virtex UltraScale+ 客户设计平均 +13%、编译时间 3～5 倍，但那是与默认策略比，我们早就不是默认策略。没有找到第三方测量。**工作量**：小。**把握**：低。

### 15. 栈引擎与栈装载提前解析（只建议做上限实验）
- **地址**：Bekerman 等，ISCA 2000 <https://doi.org/10.1145/342001.339705>；RENO，ISCA 2005 <https://repository.upenn.edu/cis_papers/217>；
  Pentium M 的栈管理器，Intel Technology Journal 7(2) <https://www.intel.com/content/dam/www/public/us/en/documents/research/2003-vol07-iss-2-intel-technology-journal.pdf>。都是 `[摘要]`。**许可证**：论文，只用想法。
- **是什么**：前端用一个小加法器跟踪 ESP，PUSH、POP、CALL、RET 不再为改 ESP 各发一条 ALU 微指令。Bekerman：IA-32 程序约 25% 的装载是栈装载，其中 95% 的地址在前端就能算出。
  RENO 在重命名级消去这类加法、搬移和一部分装载，平均快 8% 和 13%（两种程序集，RISC 指令集）。
- **为什么不算重提 3.1g**：3.1g 否定的是加第二个装载口和加大队列；这里是减少微指令和 ESP 依赖链。我们的 `PUSH r32`、`POP r32` 各是 2 条微指令（`rtl/x86_uop_dec.sv` 1236～1275 行）`[本机]`。
- **我们拿什么用**：先在模拟器里做理想化实验，让这类 ESP 加减不占派遣槽位也没有延迟。几何平均不到 3% 就放弃。
- **预期收益**：未知。只做栈引擎的收益没有找到公开数字。**工作量**：实验小；真做要改重命名和恢复，面积和时序都有风险。**把握**：低。

### 16. SciTech SNAP 的 S3 驱动源码
- **地址**：<https://github.com/kendallb/scitech-snap-graphics>，`private/src/snap/graphics/drivers/s3mm/` `[原文]`。
- **许可证**：根目录是 BSD 三条款，但文件头是旧的 SciTech 许可证，还附有 GPL 文本。**抄代码前要弄清楚**；阅读没有问题。
- **是什么**：商用驱动的 C 源码：Trio64V+ 的 2D 引擎（内存映射寄存器）、流处理器取数深度、各模式寄存器表（`data/trio64vp.c`），还有一百多项 2D 测试（`conform/2dconf.c`）。
- **我们拿什么用**：数据手册与 86Box 说法不一致时的第三个依据。
- **预期收益**：小。**工作量**：很小（查阅）。**把握**：高。

### 17. WINDISK：开源的 Windows 9x 磁盘端口驱动
- **地址**：<https://github.com/ages2001/WINDISK> `[原文]`。**许可证**：GPL-3.0。
- **是什么**：用 Open Watcom 和 NASM 写的 `.PDR` 驱动；`struct blkops {rw, flush, ready}` 是换后端的地方。
- **我们拿什么用**：以后若要“一次请求交一张缓冲区表、由硬件从 DDR4 搬”的专用驱动，从这里起步，不必模拟 IDE。
- **预期收益**：小，第 1 条和 DMA 都不够时才考虑。**工作量**：大。**把握**：低。它同步轮询，手册说只在 QEMU 里验证过。

### 18. 其他乱序软核的公开数字（对照用）
| 核 | 规模 | 时钟 |
|---|---|---|
| Henry Wong 的 2 发射 x86（博士论文，<https://www.eecg.utoronto.ca/~jayar/pubs/theses/HWong/HenryWong.pdf>）`[摘要]` | Stratix IV 28,700 ALM | 约为 Nios II/f 的 0.8 倍，每拍快 2.7 倍 |
| NaxRiscv（<https://github.com/SpinalHDL/NaxRiscv>，许可证没有核对）`[原文]` | Artix-7 13.3 千 LUT | 155 MHz（−3）；文档说 32 项发射队列是时序极限 |
| z86，3 宽 IA-32（本机副本）`[原文]` | 185 千 LUT | 最差 104.7 MHz |
| **本机 s27** | **KU5P 151 千 LUT** | **166.7 MHz**（时序收敛，笔记里还没有上板记录） |

没有可以搬来的结构。同等宽度里没有找到比我们更快的。

## 3. 查过，不建议做
- **开放布局器代替 Vivado**：AMF-Placer 2.0（Apache-2.0）的关键路径平均比 Vivado 2020.2 **差** 2.2% `[原文]`。
- **不用比较器阵列的装载／存储队列**（Wong，FPT 2013）：16～32 项以上才划算 `[摘要]`，我们是 16 和 8 项。
- **Constable**（ISCA 2024）：去掉结果不变的装载，+5.1%，要 12.4 KB 表和一致性探测 `[原文]`。只在装载口卡住时有用，太贵。
- **BOOM、香山**：主要为 ASIC 设计，没有找到对 FPGA 时钟有用的做法。
- **Voodoo（zSST）**：29,538 LUT `[本机]`。当时以为剩下的面积放不下；12 月 26 日试过，放得下（笔记 3.9）。
- **Wine 的 ddraw 测试**（LGPL）：2025 年 10 月起为 Win98 修正了一部分 `[原文]`，但主要测微软的 `ddraw.dll`，要自己编译，对硬件意义小。
- **vmdisp9x**（MIT）：S3 原厂驱动已有加速，换它没有好处。
- **kvm-unit-tests**（GPL-2.0）：`realmode`、`taskswitch` 与 Tetrium 重复，还要 multiboot 环境。
- **sandsifter、baresifter、Fast PokeEMU**：没有参考值，或只支持 64 位，或工具链太旧。

## 4. 找过，没找到
- UltraScale+ 上 3 宽以上、时钟收敛得比我们高的乱序软核。
- 第三方对 RQS、Intelligent Design Runs 在拥塞 UltraScale+ 设计上的测量。
- 真 387 的测试向量：SingleStepTests/80387 在 2026-12-14 建库，还是空的，值得过一阵再看。
- 微软说明 ESDI_506.PDR 内部条件的文件。现有依据是 kr260-pc 的真板结果和 `plan-dma-checkpoint.md` 的反汇编。
- VBADOS 的许可证和 GitHub 镜像。
- Windows 95 DDK 的 S3 示例驱动、微软的 Win98 DirectDraw 测试包、专测流处理器的开放程序。
- **网络限制**：docs.amd.com、arxiv.org、archive.org、bitsavers、VOGONS、os2museum、多伦多大学、gitlab.winehq.org 从这里连不上，相关内容都标了 `[摘要]`。

## 5. 本机副本
在 `.build/lab/dl_ref/`，每个目录有 `SOURCE.txt`（地址、提交、许可证）。只存了要用的部分，没有构建、没有运行。

| 目录 | 内容 | 对应条目 |
|---|---|---|
| `kr260_win98_commits` | 四次提交的补丁 | 1、10 |
| `routeagents`、`pact` | 配方、说明、论文 | 2、9 |
| `tetrium` | `tests/`、`tb/x86ref/`（86Box 源码另有本机副本） | 3 |
| `misterfs`、`misterfs_host` | 客户机程序与主机端 | 4 |
| `v86_vmware` | `vmware.js`、Win9x 说明 | 5 |
| `velocity9x`、`snap_s3`、`z486_vgatests` | S3 与 VGA | 7、8、16 |
| `test386`、`testfloat`、`softfloat`、`qemu_parts` | 处理器与浮点测试，PIIX3 模型 | 11、12、13 |
| `windisk` | 驱动源码 | 17 |
