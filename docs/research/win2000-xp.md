# Windows 2000 / Windows XP（32 位）还差什么

**2026-12-27：Windows 2000 Professional SP4 在板上到了桌面** `[板]`，做法、找到的缺陷和测试结果在第 10 节；XP SP3 的安装程序在板上能进图形阶段。第 0～9 节是之前的分析，留作记录。

2026-12-24 的只读分析，没有上板，没有跑 Vivado，没有运行过微软的代码。**2026-12-25 的进展在第 9 节**：第 1 项的 B 和第 3 项的 TLB 已经做完，
**2026-12-25：ReactOS 0.4.16 在板上（s33 位流）11 秒启动到桌面** `[板]`，18 个阶段全部走到（笔记 3.6c；`tools/lab/board/rosstage.py`）。所以下面第 6 条建议顺序里的前几步都已完成，下一步是用户自己的 Windows 2000 光盘。
ReactOS 用本项目的 BIOS 在 QEMU 里能启动到桌面。下文改动过的地方标“已做”，其余仍是 24 日的状态。
自己写的几个短程序在 `sim/tb_k62`、一个小模块仿真和 QEMU 里跑过（第 3 节）。RTL 行号对应提交 5fa0585。

**证据标记**

| 标记 | 意思 |
|---|---|
| `[码]` | 本仓库的 RTL、固件、测试 |
| `[仿]` | 本次做的短仿真，数字见第 3 节 |
| `[文]` | 公开文档原文，我打开读过 |
| `[摘]` | 只看到搜索结果里的摘录，原页从这里打不开；可信度低一级 |
| `[源]` | ReactOS 等开源代码的做法。它模仿 NT，但不能证明微软的代码也这样 |
| `[推]` | 我的推断，没有证据直接支持 |

**工作量**：S＝改固件、常数或几十行 RTL；M＝一个小模块或一条新路径，加测试；L＝跨几个单元，或碰时序关键路径。

---

## 0. 结论

1. **处理器这边没有找到会让 NT 5.x 拒绝启动的缺口。** 内核必查的是 CPUID、FPU、TSC、CMPXCHG8B `[源][摘]`，都有；SYSENTER、FXSR、APIC、PAT、MTRR 没有报告，NT 会走旧路。
2. **最可能卡住的是硬盘控制器“看不见”。** 它不在 PCI 上，PnP BIOS 里也没有节点。别人在没有 PCI IDE 的虚拟机上试过，Win2000 到 XP SP3 全部停在 0x7B `[文]`[R1]。我们的机器会不会这样，没有微软介质验证不了。
3. **以前没测过、现在测了没问题的**：CR4.PGE（CPUID 报告了，但没有任何测试用过）、开着分页切到 4 MB 页、只读页里的 IDT、HAL 启动时用的 8 Hz 时钟中断 `[仿]`。
4. **新发现的性能问题**：有 4 MB 页在用时，每条 INVLPG 贵 4～5 倍；再加上全局页，某些访问组合下二级 TLB 一直不可用，每次访问从 6 拍变成 30 拍，不会自己恢复 `[仿]`。128 MB 内存的 Win2000 会用 4 MB 页，XP 不会。
5. 双重故障会让机器无声停住，不出蓝屏；串口只有发送。两者都不妨碍启动，但出了问题就很难查。
6. 建议顺序：先做不用 FPGA 的两步（用户自己的 Win2000 光盘在 86Box 里试 ISA IDE；ReactOS 在 QEMU 里试本项目的 BIOS），再整机仿真，再上板。系统的次序是 ReactOS、Win2000、XP。微软介质必须由用户自己提供（第 6 节）。

---

## 1. 差距排序

| # | 差距 | 后果 | 改法 | 工作量 |
|---|---|---|---|---|
| 1 | （**已做**：B，54b67a3）IDE 不在 PCI 上，也没有 PnP BIOS 节点 | 很可能装不了、启动不了（0x7B） | A：PnP BIOS 加一个 `*PNP0600` 节点，只改固件；B：加 PIIX3 的 IDE 功能 8086:7010。见 1.1 | A＝S，B＝M |
| 2 | 没有光驱（**已做**：c284ce7，主通道从盘的 ATAPI 光驱）；镜像 2 GB | 不能从光盘启动；XP 空间太紧 | 把用户自己的 `i386` 目录放进镜像，用 `winnt32`/`winnt` 安装；XP 用 4 GB 以上的镜像 | S |
| 3 | 4 MB 页＋全局页时 TLB 失效（**已做**，见 1.2 末尾）；每次写 CR0 清空全部 TLB 和分支预测（没动） | 只是慢；结果正确 | CR0：只在 PG/WP/PE 改变时才清空 | S |
| 4 | 串口 COM1 是桩：没有接收、没有 IRQ4、没有环回 | 用不了微软内核调试器 | 完整 16550 | M |
| 5 | 没有任务门 | #DF 本该是蓝屏，现在是无声停机 | 中断经任务门的切换；只做 #DF 需要的部分就够 | M |
| 6 | x87 异常标志恒 0，没有 #MF | 打开浮点异常的程序行为不对；启动不受影响 | 标志和 FSW/指针，再加退休时的 #MF | M～L |
| 7 | 硬件断点只有寄存器；`F1` 当空操作 | 调试器、某些加密壳不对 | `F1` 单独做是 S；地址比较是 M～L | S / M～L |
| 8 | VME 没有实现，但 CR4.VME 能写进去 | 可能影响 Win2000 的 DOS/16 位程序，见 2.3 | 先测；要做的话是 M | 不确定 |
| 9 | 只有 PIO，没有 DMA | 慢，读盘时占 CPU | 总线主控 DMA，依赖 1 的 B | M～L |
| 10 | SB16 不即插即用 | 要手工添加声卡 | 手工，或再加一个 PnP BIOS 节点 | S |
| 11 | 没有 APM/ACPI | 关机后要手工断电 | 不必做 | — |

### 1.1 第 1 项的两种做法

已知的事实：
- PCI 上只有 0:0.0 主桥、0:1.0 ISA 桥、0:2.0 S3，其余（包括 0:1.1）读出 FFh（`soc/pc_s3_pci_bridge.sv:109-111`、`:410`）。PnP BIOS 只有一个节点 PNP0A03（`soc/firmware/patch_bios_pci.py:277`、`:326`）。
- 微软文档：Win2000/XP 的 IDE 驱动栈“建立在 PCI 总线驱动之上” `[文]`[R2]。
- 但微软自己修 0x7B 的注册表文件（KB 314082）也把 `*pnp0600`（非 PCI 的 IDE）绑到 `atapi`，把 `pci#ven_8086&dev_7010` 绑到 `intelide` `[摘]`[R3]。
  所以非 PCI 的 IDE 不是不支持，而是**得有东西把这个设备报告给系统** `[推]`。

**A. PnP BIOS 节点**（1F0h–1F7h、3F6h、IRQ14）。只改固件，最快。NT 会不会在文本安装阶段就用它，是推断。

**B. PCI IDE 功能**：0:1.1，8086:7010，类 0101h，兼容模式，寄存器 40h–43h 的通道使能位（第二通道关）、BAR4。**长期应该做这个**：
- 与 QEMU 的 `pc` 机型编号相同（1237 / 7000 / 7010），在 QEMU 里装好的镜像可以直接搬过来，不必在板上跑安装程序 `[推]`；
- 以后加 DMA 就在这里。
- 只加编号不一定够：有个模拟器的作者做了 PIIX3 IDE，Win2000 仍停在 0x7B `[摘]`[R17]。SRST 复位后的寄存器值、通道使能位、空的从盘都要和真芯片一致。
- **风险**：现有的 Win98 镜像会发现新硬件、要装驱动 `[推]`。要做成可关闭的，先用镜像副本试。

### 1.2 第 3 项的细节

- Win2000 在物理内存超过 127 MB 时用 4 MB 页映射内核和 HAL；XP 的门槛是 255 MB `[文]`[R4]。本机可用内存是 127.6 MB `[仿]`，刚好超过前者。所以以后把内存加到 256 MB，XP 也会碰到。
- Win2000 在 Intel 家族 5 上会不会同时用全局页，没有查到。不用的话只剩“每条 INVLPG 清空全部 TLB”这一半。
- 原因 `[码]`：
  - 只要 4 MB 页在用，任何 INVLPG 都清空全部 TLB（`rtl/mmu_tlb.sv:612`）。
  - 有全局页时，清空要花 2048 拍逐行擦除，期间二级 TLB 不可用（`:741-745`）；擦完把“有 4 MB 页”清 0（`:718`），下一次查到 4 MB 页时如果已经装过全局页，就再擦一遍（`:995-1004`）。于是可能一直在擦。
- 做法，从便宜到贵：
  1. CPUID 去掉 PSE（`rtl/sys_unit.sv:2464`，EDX 位 3）。Win98 的 CR4 是 0，从不用它（笔记 1.1）；NT 不要求它 `[源]`。去掉以后 ReactOS 也不再走“切到 4 MB 页”那一段。
  2. 不动硬件：注册表 `LargePageMinimum` 设成很大的值，微软写明这样会停用 4 MB 页 `[文]`[R4]。
  3. 擦除如果是 4 MB 页自己引起的，擦完保持标志为 1；再给每项加一位“来自 4 MB 页”，INVLPG 只清这些。
- 另外，MOV CR0 不管改了哪一位都清空所有 TLB、微指令缓存和分支预测（`rtl/sys_unit.sv:1164`），实测每次约 580 拍，CLTS 只要约 20 拍。
  ReactOS 在线程切换和 #NM 里都写 CR0（`thrdini.c:490`、`traphdlr.c:722`）`[源]`。只在 PG/WP/PE 改变时才清空即可（S）。
- **已做（分支 agent/nt，`rtl/mmu_tlb.sv`；没有综合过）**：上面的行号是修改前的。整个 TLB 共用的一个标志换成每 4 MB 线性地址一位（1024×1 的分布式 RAM）：
  - INVLPG 只在自己那 4 MB 来自大页时才清空全部，晚一拍（流水线此时是空的）；别处只清一组。
  - 一段 4 MB 第一次查到大页时，才把以前的 4 KB 项作废一次；擦除不再清标志，所以不会一次接一次。多留的 1 没有坏处，清空时不用管它。
  - 匹配通路上没有加逻辑；清空条件少了一个输入。数字见第 3 节的“→”。
  - 所以不必去掉 PSE。真去掉的话 Win98 没有任何损失：它的 CR4 一直是 0。

---

## 2. 逐项对照

“状态”是对 NT 5.x 的需要而言：**好**、**缺**、**不确定**；“不需要”＝没有也能启动和使用。只写 `:行号` 的，文件与同一格里前一个相同。

### 2.1 引导和安装

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| INT 13h 扩展（41h/42h/48h） | 好 | `[仿]` 本项目 BIOS：EDD 3.0，42h 读出正确扇区 | — | 探测引导扇区放进 `tb_pc_soc` 再跑一次 |
| INT 15h E820、E801、88h | 好 | `[仿]` E820 报 0–9F000 和 1 MB–128 MB | — | 同上 |
| A20 | 好 | `[码]` `sim/test_sys_m12.py:542`；`[仿]` INT 15h 2403h 正常 | — | 已有 T7 |
| 实模式和保护模式来回切换 | 好 | `[码]` `sim/test_sys_m12.py:134`；Win98 天天在用 | — | 已有 |
| 没有 ACPI、MPS 表时选“标准 PC” | 好 | `[码]` ROM 里没有 RSD PTR、_MP_、$PIR、_SM_；`[文]` ACPI 不可用时 2000 及以后装“Standard PC” HAL[R5] | — | 安装时按 F5 可手选，F7 关掉 ACPI |
| 光驱 | 有了（c284ce7，24 日还没有） | `[码]` 24 日的状态：只认主通道（`soc/pc_soc_top.sv:569`），A1h 报错（`soc/pc_ata_ide.sv:562`）；`[文]` `winnt32` 可在 Win98 里运行，`winnt` 可在 DOS 里运行[R6] | S | 用镜像副本 |
| 硬盘容量 | 2000 好，XP 紧 | `[文]` 2000 专业版：2 GB 盘、650 MB 空闲；Server 版：850 MB＋每 MB 内存 2 MB，即约 1.1 GB[R7]；`[摘]` XP：1.5 GB。RTL 是 28 位扇区号（`soc/pc_soc_top.sv:36`），2 GB 只是镜像大小 | S | 换大镜像；新网络链路没有核实 |
| 内存 128 MB | 好 | `[文]` 2000 最低 32 MB；XP 最低 64 MB，建议 128 MB[R7]。容量写死在 `soc/pc_soc_top.sv:502` | — | — |
| 软驱（F6 装驱动） | 缺，不需要 | `[码]` CMOS 10h＝0（`soc/pc_soc_top.sv:239`），控制器是无盘的桩 | — | — |

### 2.2 处理器：启动必需

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| CPUID、FPU、TSC、CMPXCHG8B | 好 | `[码]` 58Ch、EDX＝0080A119（`rtl/sys_unit.sv:2446-2475`）；T4、T13。`[摘]` XP 是第一个要求 CMPXCHG8B 的版本，缺了报 0x5D；`[源]` `kiinit.c:346-407` | — | 已有 |
| SYSENTER | 不需要 | 没报告，执行是 #UD；走 INT 2Eh。`[仿]` 从 ring 3 来回 91 拍，不慢 | — | — |
| FXSR/SSE | 不需要 | 没报告，用 FNSAVE/FRSTOR；`sim/test_sys_m12.py:279`。2005 年以后的不少软件要 SSE/SSE2，那些跑不了 `[推]` | — | — |
| PAT、MTRR、MCE、APIC、PAE | 不需要 | 没报告。不认识的 MSR 读 0、写忽略，不报 #GP（`rtl/sys_unit.sv:1783-1806`） | — | — |
| F00F 补丁（Intel 家族 5） | 好 | NT 见到家族 5 会把 IDT 放进只读页 `[源]` `cpu.c:154`、`kiinit.c:220`；`[仿]` WP＝1 时只读 IDT 正常 | — | 并入回归 |
| CR0.WP（写时复制） | 好 | `[码]` `rtl/mmu_tlb.sv:299`、`:960`；P3、W17。Win98 从不打开它（笔记 1.1），**没有真实系统用过** | — | ReactOS 会用到 |
| CR4.PSE | 好 | `[码]` P5、W18；`[仿]` 按 NT 的次序切换（恒等映射 → 关分页 → 开 PSE → 开分页）正确 | — | 并入回归 |
| CR4.PGE | 好 | 以前没有任何测试写过这一位；`[仿]` CR3 重载、INVLPG、关再开 PGE，4 KB 和 4 MB 页都正确 | S | 并入回归 |
| 上面两个同时用时的速度 | 好，但慢 | 见 1.2 | S | `w2k_mix.py`、`steady_probe.py` |
| INVLPG、WBINVD、段界限 | 好 | `[码]` `rtl/sys_unit.sv:1736-1748`；W11、W18、`sim/fuzz_seg.py` | — | 已有 |
| #AC（CR0.AM） | 不需要 | 核里从不产生；`[摘]` ReactOS 运行时 CR0＝8001003B，AM＝0，WP 和 NE＝1 | — | — |

### 2.3 异常、调试、V86

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| INT3、INT 2A–2Eh | 好 | `[码]` 门类型和 DPL 检查 `rtl/sys_unit.sv:3408-3425`；`[仿]` 3000 次 INT 2Eh | — | 已有 |
| 单步（TF、DR6.BS） | 好 | `[码]` W38、W39 | — | 已有 |
| 硬件断点 DR0–DR3 | 缺 | `[码]` DR 只能读写（`rtl/sys_unit.sv:1201`、`:1214`），没有比较 | M～L | 新的定向测试 |
| `F1`（ICEBP）→ #DB | 好（写这份调查时还缺） | 0f1c0b9，s30 起的位流都有 | — | 已有 |
| 任务门（#DF、NMI） | 缺 | `[码]` 只收类型 6/7/E/F（`rtl/sys_unit.sv:3408`），于是 #GP → 三重故障 → 停机（`:3327-3330`）；`[仿]` 确认无声停住。`[摘]` 32 位 Windows 只在 NMI 和 #DF 用硬件任务切换。NMI 引脚接 0（`soc/pc_soc_top.sv:370`），不会来 | M | `nt_probe.py df_task_gate`；kvm-unit-tests 的 `taskswitch`[R8] |
| V86 里调显卡 BIOS（INT 10h） | 好 | `[码]` W1、T8；`[仿]` 退出用的 `C4 C4` 报 #UD。`[源]` HAL 用 IOPL 3 进 V86（`bios.c`、`v86.S:29-32`） | — | ReactOS 启动时就会用 |
| VME（NTVDM） | 不确定 | CPUID 没报。`[摘]` 但有网友说 Win2000 认为 586 以上都有 VME。本核 CR4.VME 写得进去但不起作用（`rtl/sys_unit.sv:1167`），V86 下 IOPL＜3 的 CLI/STI/PUSHF 总是 #GP，VIF/VIP 从不改变（`:744-782`） | 测 S，做 M | 装好后开 `command.com`；`[摘]` 注册表 `DisableVme` 可关 |

### 2.4 x87

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| TS/#NM 惰性切换 | 好 | `[码]` `rtl/x86_k62_top.sv:1142`；T3 | — | 已有 |
| 异常标志、#MF、错误地址 | 缺 | 笔记 2.3；`EXC_MF` 只有定义（`rtl/x86_k62_pkg.sv:165`）。`[文]` 微软 C 运行库默认屏蔽全部浮点异常[R9]，所以大多数程序不受影响；Delphi 之类默认打开几种的会漏报 `[推]`。`[源]` 处理程序读 FSW 和错误地址（`traphdlr.c:244`），所以指针也要有 | M～L | 打开除零异常的小程序，与 QEMU 比 |
| IRQ13 | 不需要 | 接 0（`soc/pc_soc_top.sv:869-887`）。NT 用 CR0.NE＝1，走 #MF `[摘]` | — | — |

### 2.5 中断、定时器、其他芯片组

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| 8259（向量 30h/38h、指定 EOI） | 好 | `[仿]` 按 HAL 的次序编程，ISR 清零正确 | — | 已有 C1、C6 |
| PIT 通道 0 模式 2、锁存 | 好 | `[码]` `sim/test_pc_chipset_std.py` C1 | — | 已有 |
| RTC 8 Hz 中断（IRQ8） | 好 | HAL 启动时用它校准延时循环，**中断不来就卡死** `[源]` `systimer.S:104`、`:169`、`:254`。`[仿]` 125.00 ms，向量 38h，寄存器 C＝C0h。整机里没有跑过 | — | 并入 `pc-chipset` |
| RTC 时间、UIP、世纪 | 好 | `[码]` `soc/vendor/pc_chipset/rtc.v:162`、`:169` | — | — |
| ELCR（4D0h/4D1h） | 不确定 | 只存不起作用（`soc/pc_soc_top.sv:714`、`:787`）。`[源]` HAL 会读它（`pic.c:235`）。PCI 中断只有 S3 一个，影响小 | S | 看 S3 驱动装好后的 IRQ11 |
| 重启（8042 的 FEh） | 好 | 与 Win98 同一条路：只复位处理器和键盘（`soc/pc_soc_top.sv:173-189`） | — | — |

### 2.6 PCI 与硬盘

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| PCI 枚举 | 好 | `[仿]` B101h 报 2.10、机制 1；B10Eh 不支持，没有 $PIR，S3 的中断线由固定值给出 | — | — |
| **系统能找到 IDE 控制器** | **不确定，风险最大** | 见 1.1 | S / M | 86Box：440FX 主板，关掉板载 IDE，换 ISA IDE 卡，用户自己的 2000 光盘。不用 FPGA 就有答案 |
| `atapi.sys` 用的命令 | 好 | `[码]` EC、20/30、C4/C5、C6、EF、40、E7；其余报 ABRT（`soc/pc_ata_ide.sv:562`）；从盘读 0（`:61`、`:420`）。`[源]` 与 ReactOS `legide.c` 的检测步骤相容 | — | — |
| 只用 PIO | 好，慢 | `[码]` IDENTIFY 字 49＝0200h、53＝1，没有 DMA（`:194-207`），驱动会留在 PIO `[推]` | M～L | — |

### 2.7 键盘、鼠标、串口

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| `i8042prt` | 好（暂时） | `[源]` 用到 20h/60h/AAh/AEh/D4h 和 EDh、FFh，都有。`ps2.v`、`ku5_vhid.sv` 正在改，定稿后再看一遍 | — | ReactOS |
| COM1 输出 | 好 | 写 3F8h 会送到调试控制台（`soc/pc_soc_top.sv:783`），够 ReactOS 打印调试信息 | — | — |
| COM1 双向（KD） | 缺 | 接收恒 0、IIR 恒 01h、没有 IRQ4（`soc/pc_soc_top.sv:721-731`）。BIOS 检测时要求 IIR＝02h（`boot0_pci.rom` 偏移 8A66h），所以**连 BIOS 数据区里都没有 COM1**。`[源]` Server 2003 用环回和 MSR 判断串口，桩通不过（`ns16550.c:46`） | M | 自写环回测试，再接 `windbg`/`kgdb` |

### 2.8 显示与声音

| 需要 | 状态 | 依据 | 工作量 | 怎么测 |
|---|---|---|---|---|
| 启动画面（VGA 640×480×16） | 好 | `[源]` 用写模式 1、2 和读模式 1；`[码]` 都有（`soc/vendor/s3/ega.sv:627-631`、`:801`） | — | ReactOS |
| 没有专用驱动时的后备 | 不确定 | 显卡 BIOS 是 VBE 1.2，没有线性窗口（笔记 1.5）。16 色 VGA 应该可用；`[源]` ReactOS 的 VBE 驱动要求 2.0（`vbemp.c:282`） | — | 86Box，再上板 |
| 自带 S3 驱动 | 不确定 | `[摘]` XP 的 DISPLAY.INF 把 5333:8811 交给 `s3legacy`；2000 是否自带没有查到，S3 出过 2000 驱动 5.30.05。有人在真机上用 Trio64V+ 跑 2000 和 XP 正常；同一帖里另一人在 440FX 上死机，后来解决了 | — | 86Box（有 Trio64V+），再上板 |
| SB16 | 不确定 | `[文]` v86 的说明：手工添加“Sound Blaster 16 or AWE32 or compatible (WDM)”[R10]；`[摘]` XP 不会自己找到 ISA 声卡 | S | 装好后手工添加 |

---

## 3. 本次短仿真的数据

脚本在 `.build/lab/nt_probe/`（不在 git 里）。**已做**：除 `df_task_gate` 外都在快速回归里（`sim/test_nt5.py`，任务名 `nt5_*`），另加随机的 4 KB/4 MB 页表与模型对照，以及有大页时的拍数上限。

**功能**（`nt_probe.py`，`tb_k62`）

| 程序 | 做什么 | 结果 |
|---|---|---|
| `pse_switch` | 高地址内核、WP＋NE＝1，按 NT 的次序切到 4 MB 页，再从 4 MB 页取指和写 | 对 |
| `pge_4k`、`pge_4m` | 全局页遇到 CR3 重载、INVLPG、CR4.PGE 开关 | 对 |
| `ro_idt_ring3` | IDT 在只读页；ring 3 的 INT 2Eh、`C4 C4`、SYSENTER、`F0 0F C7 C8`、FXSAVE | 对，后四个都是 #UD |
| `df_task_gate` | 内核栈缺页 → #DF → 任务门 | **停机**，处理程序没有运行 |
| `hal_rtc` | `pic.v`＋`rtc.v`，按 HAL 的次序校准 | 125.12、125.00、125.00 ms |

**一次操作后再读 18 页的拍数**（`perf_probe.py`；不做操作是 18）

| 配置 | INVLPG | MOV CR0 | MOV CR3 | CLTS |
|---|---|---|---|---|
| 只有 4 KB 页 | 141 | 602 | 602 | 37 |
| 有 4 MB 页 | 594 → **141** | 611 | 611 | 37 |
| 只有 4 KB 页，PGE | 141 | 597 | **324** | 37 |
| 有 4 MB 页，PGE | 581 → **141** | 591 | 597 → **256** | 37 |

“→”后面是修好以后的数。以前：有 4 MB 页时 INVLPG 贵 4～5 倍，全局页在切换 CR3 时的好处也没了。

**不做任何 TLB 操作时，每次访问的拍数**（`steady_probe.py`；每轮把所有页各读一次，表中是第 31～60 轮的平均）

| 4 KB 页数＋4 MB 页内的位置数 | PGE 关 | PGE 开 |
|---|---|---|
| 200＋0、0＋200、300＋100 | 6.0 | 6.0 |
| 150＋50 | 5.3 | 30.5 → **5.3** |
| 190＋10 | 6.0 | 31.1 → **6.0** |
| 30＋5（一级 TLB 装得下） | 1.3 | 1.2 |

是否掉进“一直在擦”取决于访问次序，六种组合里有两种出现，60 轮内没有恢复。在模仿 Win2000 的混合（60＋60＋80 页，`w2k_mix.py`）里没有自己出现；
那里每轮一次 INVLPG 时从 30.6 降到 6.3 拍，每轮换一次 CR3 时从 30.7 降到 18.2 拍。

**BIOS**：QEMU 11.1.4（`-M pc-i440fx-9.0,acpi=off -m 128`）＋本项目 ROM＋自写引导扇区。这只检查 ROM，不检查 RTL。

---

## 4. 建议的顺序（从便宜到贵）

1. **把第 3 节的四个程序和 RTC 校准并入快速回归。** 几秒钟，以后改 TLB 时有保护。
2. **86Box，用户自己的 Win2000 光盘。** 440FX、Trio64V+、SB16、ISA IDE 卡、关掉板载 IDE。一次回答第 1 项（0x7B）和自带 S3 驱动两个问题。86Box 目前没有安装。
3. **QEMU＋本项目 BIOS＋ReactOS**，把 BIOS 的问题和 RTL 的问题分开。
   `qemu-system-i386 -M pc-i440fx-9.0,acpi=off -cpu pentium2 -m 128 -bios soc/firmware/boot0_pci.rom -drive file=<iso>,format=raw,if=ide,snapshot=on -serial file:com1.txt`（没有运行过）
4. **`tb_pc_soc`＋同一个 ReactOS 镜像**，先只到 FreeLdr 菜单，再到内核的第一批 COM1 输出。
   - 光盘镜像可以直接当硬盘：带 MBR，是为此做的（第 5 节）。`--disk` 只读并写时复制，不会改坏它。
   - 在副本里把 `freeldr.ini` 的默认项改成 `Setup_Debug`，就不必模拟按键。
   - 内核校准要等两次 125 ms，在约 90 kHz 的仿真里约 5 分钟；编译时把 `CLOCK_RATE_HZ` 调小可以按比例缩短（没有试过）。
5. **按 2、3 的结果做第 1 项的 A 或 B**，以及 CPUID 去掉 PSE。B 之后，在 QEMU 里装好的镜像可以搬到板上。
6. **QEMU 检查点跑 NT 代码**（`qemu_ckpt.py`＋`tb_ckpt`）。要先补：`tb_ckpt.cpp` 不恢复 CR4（`qemu_ckpt.py:104` 已保存），没有它 4 MB 页会解错；检查点只停在 ring 3（`qemu_ckpt.py:91`）。S。
7. **上板**：ReactOS（`Setup_Debug`）→ Win2000 → XP。2000 先于 XP：更小，不需要激活 `[摘]`，2 GB 够用。每次用镜像副本。

---

## 5. 不用微软介质的测试

**ReactOS 是合适的第一个测试**，但通过了不等于 Windows 能行。

- 0.4.16，2026-08-29 发布，GPL；一张盘同时是安装盘和 Live 盘[R11]。已下载到 `.build/lab/dl_nt/ros0416/`，SHA-256 与 GitHub 公布的一致。12-25 在 QEMU 里装好并启动过（第 9 节）。
- 自带脚本说明镜像可“作为光盘或硬盘启动”（`loader/remaster.sh:201-202`），首扇区有 MBR。
- 按 `pentium` 编译（`sdk/cmake/config.cmake:22`）。静态扫描：内核、HAL、加载器里没有 CMOV 和 SSE；FXSAVE、SYSEXIT 由特征位决定用不用。
- 安装需要系统分区 450 MB 空闲（`txtsetup.sif:44`）；`[摘]` 内存最低 64 MB，建议 256 MB。
- **能测到**：标准 PC 的 HAL、8 Hz 校准、V86 调 BIOS、F00F 补丁、WP、切到 PSE、任务门的设置、非 PCI 的 IDE（`legide.sys`）、键盘鼠标。
- **测不到**：全局页（报告了 `KF_GLOBAL_PAGE`，但在 QEMU 里到桌面时 CR4＝18h，PGE 没有打开；页表项也不设 G，`mm/ARM3/i386/init.c:252`）；微软的 `atapi.sys`、S3、SB16 驱动。它的 `legide.sys` 找得到硬盘，**不能**说明 Windows 找得到。
- 仍是 alpha 质量，出错先与同一镜像在 QEMU 里的结果比。

其他：
- **kvm-unit-tests** 的 32 位部分：`taskswitch`、`taskswitch2`（任务门）、`access`（分页权限）。要自己写加载器[R8]。
- **test386.asm**（GPL-3.0）：当 BIOS 用的 80386 测试，结果从 POST 口输出[R12]。便宜，但只到 386 的功能。
- **小的 32 位 Linux**：启动时自检 WP，用 PSE、PGE 和 #DF 任务门，串口输出 `[推]`。适合做 PGE 的真实系统测试，正好补 ReactOS 的缺口。

---

## 6. 介质与授权

**必须由用户提供自己合法拥有的安装盘和密钥。** 我没有找到任何官方的公开下载。

| 来源 | 情况 |
|---|---|
| 自己的零售、OEM、MSDN 旧光盘 | 可以；OEM 版通常只授权给原来那台机器，看许可条款 `[推]` |
| Visual Studio 订阅 | Win2000 已在 2005 年 12 月撤下，并写明以后不再提供 `[文]`[R13]。XP 是否还在列表里要登录才看得到，没有核实 |
| 批量许可的降级权 | 有权使用旧版本，但微软**不提供**旧版的介质和密钥 `[文]`[R14] |
| Windows 7 的“XP 模式” | 随 Windows 7 专业版及以上授权 `[摘]`，不要用在这里 |

**激活**：批量许可介质不需要激活 `[文]`[R15]。零售和 OEM 版 XP 需要，而现在能否激活说法矛盾：
微软问答网站上，2026 年 2 月的一个回答说服务器已停用、电话也不行；4 月的一个自动生成的回答说自动电话仍可用，但同一帖的提问者说号码打不通[R16]。手里只有零售版的话，先确认这一点再投入时间。
硬件变化大时 XP 会要求重新激活，所以装好后不要改硬盘序列号、CPUID 和 PCI 编号 `[推]`。不使用、不讨论绕过激活的办法。

---

## 7. 没有核实的事

1. 微软的 `atapi.sys` 在没有 PCI IDE、也没有 PnP 节点时到底怎么做。最接近的证据是 QEMU `isapc` 的一份报告，那台机器连 PCI 总线都没有，和我们不同。
2. `*PNP0600` 节点能否解决它。
3. Win2000 是否自带 Trio64V+ 驱动；`s3legacy` 用到的绘图命令本核是否都有。
4. Win2000 是否不看 CPUID 就用 VME。来源只是博客评论的摘录。
5. `setupldr`、`ntdetect` 实际调用哪些 BIOS 功能。我只逐项试了 BIOS，没有运行它们。
6. XP 现在能否激活。
7. 超过 2 GB 的镜像在新的网络链路（`soc/net`，正在改）上能否工作。
8. 打不开、只看到摘录的网站：geoffchappell.com、vogons.org、os2museum.com、reactos.org、wikipedia.org。

---

## 8. 来源

- [R1] QEMU 问题 3232，ISA 机型启动不了 NT 4 之后的 Windows：<https://gitlab.com/qemu-project/qemu/-/issues/3232>
- [R2] 微软，IDE 端口驱动：<https://learn.microsoft.com/en-us/windows-hardware/drivers/storage/ide-port-driver>；0x7B：<https://learn.microsoft.com/en-us/windows-hardware/drivers/debugger/bug-check-0x7b--inaccessible-boot-device>
- [R3] KB 314082 `[摘]`：<https://mskb.pkisolutions.com/kb/314082>；其中注册表文件的转存（读过）：<https://gist.github.com/paulczar/4247499>
- [R4] MSDN Magazine 2001-12，XP 内核改进：<https://learn.microsoft.com/en-us/archive/msdn-magazine/2001/december/windows-xp-kernel-improvements-create-a-more-robust-powerful-and-scalable-os>
- [R5] 86Box 文档：<https://github.com/86Box/docs/blob/v3.5/hardware/machinespecific.rst>
- [R6] `winnt32`：<https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-xp/bb491032(v=technet.10)>；`winnt`：<https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-xp/bb491033(v=technet.10)>
- [R7] 2000 的要求：<https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-2000-server/cc977140(v=technet.10)>、<https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-2000-server/cc977859(v=technet.10)>；XP：<https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-xp/bb457057(v=technet.10)>；XP 磁盘 `[摘]`：<https://kb.iu.edu/d/akma>
- [R8] kvm-unit-tests：<https://android-kvm.googlesource.com/kvm-unit-tests/+/refs/heads/svm/x86/taskswitch2.c>
- [R9] `_control87`：<https://learn.microsoft.com/en-us/cpp/c-runtime-library/reference/control87-controlfp-control87-2>
- [R10] v86 的 NT 说明（QEMU 安装、改成 Standard PC、SB16）：<https://github.com/copy/v86/blob/master/docs/windows-nt.md>
- [R11] ReactOS 0.4.16：<https://github.com/reactos/reactos/releases/tag/0.4.16-release>。文中的 ReactOS 源码行号对应提交 b690ee487659347890ad04b89ce55c7149f20ccd。内存要求 `[摘]`：<https://betanews.com/article/reactos-free-open-source-windows-alternative/>
- [R12] test386.asm：<https://github.com/barotto/test386.asm>
- [R13] MSDN 订阅撤下含 MSJVM 的产品：<https://learn.microsoft.com/en-us/archive/blogs/msdnsubscriptions/upcoming-content-changes-updated-12162005>；现行说明：<https://learn.microsoft.com/en-us/visualstudio/subscriptions/product-availability>
- [R14] 降级权：<https://www.microsoft.com/licensing/guidance/Downgrade-rights>
- [R15] XP 激活说明：<https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-xp/bb457054(v=technet.10)>
- [R16] 互相矛盾的两个回答：<https://learn.microsoft.com/en-us/answers/questions/5768608/activate-windows-xp-from-installation-id>、<https://learn.microsoft.com/en-us/answers/questions/5855930/how-to-activate-windows-xp-after-exchange-hardware>
- [R17] UniPCemu 作者，“Windows 2000 setup i440fx boot issues?” `[摘]`：<https://www.vogons.org/viewtopic.php?t=89508>
- 其余 `[摘]`：
  0x5D 与 CMPXCHG8B <https://geoffchappell.com/studies/windows/km/cpu/cx8.htm>；任务门 <https://www.geoffchappell.com/studies/windows/km/ntoskrnl/structs/ktss.htm>；VME 与 `DisableVme` <https://geoffchappell.com/studies/windows/km/ntoskrnl/structs/kprcb/featurebits.htm>、<https://www.os2museum.com/wp/?p=3777>；CR0 的值 <https://www.reactos.org/wiki/Kdbg>；
  S3：<https://forums.tomshardware.com/threads/trio64-xp-driver-for-windows-7.1603573>、<https://www.dosdays.co.uk/topics/Manufacturers/s3_downloads.php>、<https://www.vogons.org/viewtopic.php?t=78498>；SB16：<https://www.vogons.org/viewtopic.php?p=593820>；XP 模式：<https://learn.microsoft.com/en-us/archive/blogs/jimoneil/7-on-7-windows-xp-mode>

---

## 9. 进展（2026-12-25，分支 agent/nt）

### 9.1 做完的

- 第 1 项的 B：54b67a3（PIIX3 的 IDE 功能）。第 2 项的光驱：c284ce7（ATAPI，主通道从盘）；从光盘安装 ReactOS 还没有试过。
- 第 3 项的 TLB 部分：见 1.2 末尾。s32（bfc4ee4）里有；写这一行时还在综合，时序没有结果。
- 第 3 节的程序：`sim/test_nt5.py`。对应的四个已知缺陷在 `tests/mutants.json`（`large_page_*`）。
- ReactOS 0.4.16 的硬盘镜像，见下。

### 9.2 ReactOS 镜像

`.build/lab/board/img/reactos.img`：2 GB 稀疏文件，一个 FAT32 分区，HAL 是“Standard PC Uniprocessor”，管理员没有口令，自动登录。
启动菜单等 2 秒，默认项把信息送到 COM1，用普通 VGA（`/DEBUG /DEBUGPORT=COM1 /BAUDRATE=115200 /SOS /BASEVIDEO`）；另有 800×600 的一项和不带信息的一项。
板上用默认项：800×600 要 VBE 2.0 的线性窗口，我们的 S3 BIOS 是 1.2，驱动只会得到 A0000h 的 64 KB `[源]`（`vga_new/vbemodes.c`）。

在 QEMU 里安装：`pc-i440fx-9.0`，关掉 ACPI 和 HPET，128 MB，没有网络，CPUID 与本核相同（58Ch，家族 **5**）。脚本在 `.build/lab/t/nt/`，不在 git 里。

`[仿]` 用本项目的 BIOS（`boot0_pci.rom`，包括 fbbd2bb 的新版）在 QEMU 里能到桌面，键盘和鼠标可用，能正常关机；换一块安装时没见过的显卡也一样。遇到两个问题：

1. **键盘和鼠标没有反应**（装好后的下一次启动起，与 BIOS 无关）。这是 ReactOS 的问题 `[源]`：没有 ACPI 时，它先枚举 `Root\*PNP030b` 和 `*PNP0F03`（`pnpinit.c:452`），
   后写它们的资源（`:455`），而那个键是易失的。镜像里已把两份资源写进 SYSTEM 注册表文件（`LogConf\BootConfig`：IRQ1、60h、64h；IRQ12）。
2. **0x7B**。QEMU 的 PCI 寄存器复位后是空的，而本项目的 BIOS 不分配它们。于是 BAR4＝0，与 DMA 控制器的端口冲突，磁盘驱动不启动。
   先写入本芯片组的复位值（功能 0:1.1：BAR4＝C001h、40h＝80008000h、命令＝5）就正常。**板上靠的就是这些复位值，改 `pc_piix_ide.sv` 时要保留。**

### 9.3 上板

**结果 `[板]`（2026-12-25 15:39，s33）：从加电到桌面 11 秒，18 个阶段全部走到。** s31 停在引导程序：IDENTIFY 数据的第 5 字（每扇区字节数）为 0，BIOS 原样交给 INT 13h AH＝48h，引导程序以为扇区长度是 0；s33 起已改（笔记 3.6c）。

需要 s33 以后的位流。Windows 要先关机。

```
python3 -B tools/lab/setup.py                 # 只要一次：给新脚本建链接
cd .build/lab/board
python3 -B start.py <位流> --image img/reactos.img --fresh --no-desktop
python3 -B rosstage.py server_run.log --wait 180
```

- `--no-desktop` 是新加的：否则 `start.py` 等不到 Windows 的桌面，60 秒后会重新烧写。
- `rosstage.py` 不带参数时列出 18 个阶段、每个阶段的信息和它说明什么；QEMU 里从加载器到桌面约 36 秒，板上 11 秒。
- COM1 只能发送，对 ReactOS 够用：它的环回检测通不过，但接着检测 scratch 寄存器，能通过（`ns16550.c` 的 `ComPortTest2`）`[源]`。微软的内核只做环回检测，见 2.7。
- 参考图在 `.build/lab/ros/ref/`。普通 VGA 的桌面上，任务栏右端的黑白竖条在 QEMU 里也有，不是我们的错。
- s33 上用过一遍 `[板]`（`tools/lab/board/rosshot.py`，图 `.build/lab/board/ros_1.png`～`ros_5.png`）：桌面、开始菜单、`winver`（NT 5.2，127 MB 内存）、命令行 `ver` 和 `dir c:\` 都正常，虚拟键盘可用。没有长时间跑，也没有装别的程序。
- 关机：Win+R，`shutdown /s /t 0`，等到“It is now safe to turn off your computer”。

### 9.4 整机仿真（已被 9.3 的板上结果取代，留作记录）

**没有到 ReactOS。** `[仿]` `tb_pc_soc`（合并后的 e37c49a）编译好了，从 `reactos_sim.img`（菜单不等待）启动，两个多小时只走了约 500 万拍，还在 BIOS 自检，没有停住，也没有读盘。
原因是主机：夜里负载 100 以上，本任务的进程限在 4 个能效核上，只有 0.7 kHz。到启动驱动程序估计要几亿拍，主机空闲时（50～90 kHz）是一两个小时：

```
python3 -B .build/lab/t/nt/socrun.py soc2 600        # 最多 6 亿拍；控制台写到 .build/lab/ros/soc2.con.txt
python3 -B .build/wt/nt/tools/lab/board/rosstage.py .build/lab/ros/soc2.con.txt
```

所以本核、S3 和 `pc_piix_ide.sv` 上还没有跑过 ReactOS。只看过源码 `[源]`：它的磁盘驱动只用我们的盘认识的命令，键盘和鼠标的检测步骤 `ps2.v` 都能应答。有 s31 位流时，直接上板比仿真快。

### 9.5 Windows 2000 的下一步

1. 用户自己的安装光盘做成 ISO：`./ku5 start --cd win2000.iso`（光驱已在 Windows 98 里核对过，见笔记 3.7）。
2. 从光盘引导没有试过；稳妥的办法：在 Windows 98 里先把光盘的 `I386` 目录拷到 D:，重新启动到 DOS 方式，运行 `SMARTDRV` 和 `D:\I386\WINNT.EXE`。没有 ACPI，HAL 应选“Standard PC”。（都没有试过。）
3. 预计会遇到的：显卡先是普通 VGA（安装光盘应带有 S3 老卡的驱动，没有核实）；没有任务门，#DF 会无声停住（2.3）；COM1 不能双向，不能用内核调试器（2.7）。
4. 出问题时先看 ReactOS 能不能过同一步：同样的引导方式、同样的磁盘和键鼠驱动结构。

---

## 10. Windows 2000 与 XP 上板（2026-12-27，vd9）

光盘是用户自己的（`ms-media.md`）。工具在 `tools/lab/nt5/`，镜像在 `.build/lab/nt5/` 和 `.build/lab/board/img/w2k*.img`、`xp.img`。

### 10.1 做法

1. **在 QEMU 里安装**（`nt5.py make NAME w2k|xp MB`，`nt5.py start NAME w2k`）：`pc-i440fx-9.0,acpi=off,hpet=off`，CPUID 与本核相同（家族 5、型号 8、步进 12），128 MB，从光盘启动，软盘上有应答文件 `WINNT.SIF`（不含密钥）。没有 ACPI，HAL 自动选“标准 PC”。整个 Win2000 约 15 分钟。
2. **引导扇区里的磁头数必须等于 BIOS 换算出的数**：板上的 BIOS 和 SeaBIOS 都用 LBA 换算，1792 MB 的盘是 64 个磁头，2 GB 是 128。`mformat -h 255` 做的盘第一次从硬盘启动就停在 “Disk error”；`nt5.py heads NAME` 改正，之后安装程序自己写的引导扇区沿用这个数。
3. `toboard.py NAME [IMAGE] [vga] [int10]`：克隆成板上的盘，启动菜单 3 秒、`/sos`。`regdw.py … AutoReboot=0`：让蓝屏停住。
4. 上板：`start.py <bit> --image img/w2k.img --fresh --no-desktop`。

安装时第一遍图形阶段在“安装组件”途中自己重启过一次，第二遍通过；发生在 QEMU 里，原因没有查。

### 10.2 找到的处理器缺陷：IRETD 进 V86 模式时 EIP 高 16 位不为 0

- **现象** `[板]`：登录画面出现约 5 秒后蓝屏，默认设置下立刻重启，看不清；`STOP 0x7F (0xD, 0, 0, 0)`，每次相同，`/basevideo` 也一样。
- **定位**：小型转储写在 `pagefile.sys` 开头（下次正常启动才变成 `Minidump/*.dmp`）。`minidump.py` 从镜像和 `.cow` 里取出来：内核里一条 `IRETD` 报 #GP(0)，要弹出的帧是
  `EIP=C00056C6 CS=C000 EFLAGS=00020202 SS:ESP=1000:1FF6`。NT 调显卡 BIOS 时把 INT 10h 的整个向量（`C000:56C6`）当成 EIP 放进帧里。
- **原因**：我们照手册的伪代码检查 EIP 是否超出 64 KB 段限（`rtl/sys_unit.sv`，v6.4 起就有，还有一个测试把它当成正确行为）。Bochs 的源码里同样的检查被注释掉，只取低 16 位；同一个系统在 QEMU 里正常。
- **改正**：只取低 16 位，不报异常。测试：`test_isa_sys`（gates IRETD to V86, the upper half of EIP is dropped）、`test_w20` 的 (B) 改正；植入缺陷 `v86_iret_eip_limit`、`v86_iret_eip_kept`；快速回归 205/205。**vd13 起的位流含这个改正（2026-12-27 18:10 板上验证：不用 `mbr10`，直接启动到桌面）。**
- **第二个后果** `[板]`：DOS 窗口（NTVDM，`command.com`、`mem`）一启动就无声退出，最后一次异常是同一条指令的 #GP(0)。QEMU 里正常。
- **不换位流的绕法**（只解决第一个后果）：`mbr10.asm` 主引导记录在启动时把 INT 10h 向量改成 `0000:03C0`，那里放一条到原 BIOS 的远跳转，EIP 的高半就是 0。

教训：手册的伪代码和真实系统依赖的行为不一致时，看 Bochs/QEMU 怎么做，特别是被注释掉的检查。Windows 98、ReactOS 和 Linux 都没有碰到这一点。

### 10.3 Windows 2000 的结果 `[板]`（vd9＋`mbr10`）

| 项目 | 结果 |
|---|---|
| 启动、登录、重新启动、关机 | 正常；关机停在“现在可以安全地关机了”（没有 APM/ACPI） |
| 显示 | 自带的 `s3legacy` 驱动认出 “S3 Trio32/64”；640×480×8、800×600×16 画面核对过 |
| 磁盘 | 自带的 Intel 82371SB 驱动（PIO）；50 MB 文件复制后逐字节比较无差异 |
| 应用（Winamp、MPlayer、mpeg2dec、LAME、Xvid、Prime95、VirtualDub） | 33 个校验和 31 个等于参考；另外两个（Xvid 的 XB7、XB8）在 Windows 98 上也同样不等 |
| GDI 与软件参考逐像素比较（GDICHK） | 1024×768×16：1,500 次全对；800×600×16：3,000 次错 2 次、20,000 次错 3 次，见表后 |
| DirectDraw 翻页（FLIPRUN） | 640×480、800×600 的 8/16 位和 640×480×32：60.5～61.9 次/秒；驱动不提供 512×384 和 320×240×16 |
| 暗黑演示版（DevilutionX） | 主菜单画面、调色板正确；没有进关卡 |
| Quake II 演示版，软件渲染 640×480 | 23.4、23.5 帧/秒（Win98 下 s34i 是 23.3），画面正确 |
| DOS 窗口 | vd9 不能用（10.2）；**vd13 能用**：`command.com`、`mem`、自己的 x87 校验和程序 |
| Voodoo | “多媒体视频控制器”，没有驱动，已在设备管理器里跳过 |
| SB16 | 没有自动找到，还没有手工添加 |
| 鼠标 | 默认开着指针加速，测试工具的点击会落错位置；`addtests.py` 的 `T0.BAT` 关掉它 |

`addtests.py` 做带测试程序的盘并取回结果；`guestfile.py` 从正在运行的盘里取文件；`./ku5 start --image w2k`、`./ku5 stop` 已支持。GDICHK 原来直接读 S3 的端口，NT 不允许，现在在 NT 上跳过读寄存器。

**GDICHK 的错**：每次运行错在同样的操作上，全部是屏幕到屏幕的 SRCINVERT，宽度大于 126 像素、源与目标重叠。错的像素都从第 126 列开始，值等于“前一条 126 像素宽的竖条已经写完、后一条才读源”的结果。
一条引擎命令是逐行执行的，给不出这种图案，所以是 NT 自带的 S3 驱动把搬运切成竖条、固定从左到右下发 `[推导]`，没有在真的 S3 卡上对照过。Win98 的驱动在同一引擎上 5,100 次全对。
640×480×8 的一次结果全错，是检查方法不适用（参考图是 16 位色），不算。

### 10.4 Windows XP SP3

文本阶段在 QEMU 里完成（2 GB FAT32），然后把这个状态（`nt5/xp_stage1.img`）放到板上继续，光驱里是 XP 光盘（`--cd`）。

- `[板]` 内核、标准 PC 的 HAL、设备检测、编目（SP3 的散列和数据库，用户态占七成，约 12 分钟）都通过，**走到“您的产品密钥”页**（从开机约 15 分钟；QEMU 在这台 Mac 上约 3 分钟）。没有蓝屏。用了 `mbr10` 引导记录；不用它会怎样没有试。
- 这张批量许可版光盘必须输入密钥才能继续（2026-12-27 21:40 在 QEMU 里试过密钥页留空直接下一步：“输入的产品 ID 无效”，退回同一页），**要由用户自己输入**：板上可以直接在 KU5View 窗口里键入；或者 `nt5.py start xp xp hd window` 在 QEMU 的窗口里键入，装完后用 `toboard.py xp` 上板。
- **2026-12-27 21:42～22:11 `[板]`（vd14，普通引导扇区，不用 `mbr10`）：装完，进桌面，没有蓝屏。** 图形阶段开始到密钥页 8 分钟，密钥由用户在 KU5View 里输入，之后 15 分钟复制和登记组件，重启后 2 分钟到桌面。
  装好的盘是 `img/xp.img`（自动登录 Administrator）；`./ku5 start --image xp`、`./ku5 stop` 已支持。`xp_lab.img`＝加上 `addtests.py` 的测试程序，`xp_games.img`＝加上 DirectDraw、Quake II、暗黑演示。
- 第一次在 KU5View 里不能输入：不是 XP 的问题，是 `ku5_server.py` 的 `view_port` 线程里变量 `t`（时间）被状态字典覆盖，窗口问过一次状态以后再按键，线程就退出。已改正，`sim/test_ku5_server.py` 的 `sticks` 里加了“问状态和按键交替”的测试（旧版不通过）。

| 项目（XP SP3，vd14）`[板]` | 结果 |
|---|---|
| 启动 | 启动菜单到桌面约 30 秒；重新启动、关机正常，关机停在“您可以安全地关机了” |
| 设备 | S3 用自带的 `s3legacy` 驱动（设备名 S3 Trio32/64 或 Trio64V+）；IDE、光驱、软驱、串并口都认出；只有 Voodoo（“多媒体视频控制器”，121A:0001）没有驱动 |
| 显示 | 800×600×16 桌面（Luna 主题）、640×480×16、1024×768×16 |
| DOS 窗口 | 能用：`mem`；x87 校验和 21 个全部等于 RTL 参考（`x87sum_3000.txt`） |
| 磁盘 | 62.9 MB 的 driver.cab 复制后逐字节比较无差异 |
| GDI 逐像素（GDICHK） | 1024×768×16：1,500 次全对；800×600×16：3,000 次错 2 次，**与 Windows 2000 错在同样的两次操作（第 45、688 号），像素位置和值都相同**；640×480×16：1,500 次错 1 次，同一类 |
| 应用（Winamp、MPlayer、mpeg2dec、LAME、Xvid、Prime95、VirtualDub） | 33 个校验和 28 个等于 Windows 98 的参考；XB7、XB8 在每个系统上都不等；**VirtualDub 的 3 个在 XP 上不等，但同一张盘在 QEMU 里的 XP 算出的三个值与板子完全相同**，所以是系统的差别，不是处理器。Prime95 自检 17 项全过，DOS/4GW 程序能在 DOS 窗口里跑 |
| DirectDraw 翻页（FLIPRUN） | 640×480 的 8/16 位 57.5～60.8 次/秒，800×600 的 8/16 位 51.9～61.5，640×480×32 55.9～57.9（Win2000 都是 60.5～61.9）；不提供 512×384、320×240×16；FLIPCHK 直接读端口，在 NT 上不能用 |
| Quake II 演示版，软件渲染 640×480 | 21.2、20.8 帧/秒（Win2000 23.4、23.5），画面正确；输入法语言栏画在游戏上面；慢约一成的原因没有查 |
| 省电 | 10 分钟屏幕保护、20 分钟关显示器，按键后画面完整恢复 |

- 零售版的 SP3 整合光盘据记忆可以留空、装完再输入（激活期 30 天）`[推]`：没有找到能读到的出处，手里也没有这种光盘，没有试过。网上流传的批量密钥不用。
