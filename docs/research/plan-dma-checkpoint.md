# 两份实施方案：A 总线主控 IDE DMA，B 实机检查点

2026-12-24，基于 `claude-perf` cdbe70e（网口链路 `soc/net/ku5_*.sv` 当时正由别人修改，按当日工作区的内容写）。只做了规划：没有改任何源文件，没有上板，没有综合。

来源标记，与 `docs/WIN98-NOTES.md` 一致，另加三种：
`[板]` 实板测量（以前的数据）；`[仿]` RTL 仿真；`[时序]` Vivado 报告；`[状态]` 旧检查点里读出的机器状态；
`[码]` 读 RTL 或反汇编我们自己镜像里的 Win98 SE 文件得到；`[文]` 有网址的文档（见 C.1）；`[估]` 估计或假设，动手前要核实。

---

## 0. 结论

| | 建议 | 决定性的数字 |
|---|---|---|
| **A. IDE DMA** | **现在不做**。先做 PIO 提速（`agent/pio`），等 A.12 的触发条件出现再做。做的时候用“现有一致性端口＋成组占用”的最小方案：Windows 只需要处理器核改一行（轮询状态的程序另需约 5 行，A.7 第 3 条） | 新链路已经拿走大头：启动 StarCraft 的磁盘时间 2.38 → 约 0.84 s。PIO 快一倍再省约 0.40 s，DMA 比它只多省约 **0.35 s**（26.5 s 的场景；算法见 A.12）；游戏运行中 PIO 只占 0.1%～1.3% |
| **B. 实机检查点** | **做，用便宜的变体**：常驻小程序 `SNAP.EXE`，0 LUT，约 680 行软件 | 寄存器由客户机自己存进内存，隐藏的描述符部分靠重新装载恢复，不需要扫描链（扫描约 2,400 位、约 800 LUT `[估]`） |
| B 第二步 | 把一根调试线接到 `ext_nmi`，约 5 行 RTL、约 20 LUT `[估]`，随下一次位流带上 | 任何指令边界都能停，包括 IF=0 和软件死机的现场（流水线本身卡死除外） |
| B 第三步 | 硬件保持＋扫描，只有前两步不够时才做 | 约 800 LUT，要动后端两个条件 |

B 的前提：带新链路（`42h` 读内存）的位流已经上板。目前它还没有综合过。

---

## A. 总线主控 IDE DMA

### A.1 现在的代价

- 4 KB 要处理器 188 µs `[板]`（`DSK.COM`，INT 13h），即 30,900 拍，**每个双字 30 拍**。BIOS 有 `rep insw` 与 `rep insd` 两条路（`boot0_pci.rom` 25A7h / 25ABh）；我们的 IDENTIFY 字 48＝1，应走 32 位 `[估]`。
- Win98 的驱动跟着 BIOS 走：它截获 INT 13h 期间的端口访问，看到双字 `IN` 且数据核对一致，就用 `rep insd`（ESDI_506.PDR 41E65h、4087Ch、119A4h）`[码]`。所以 188 µs 对 Windows 大致适用，但**没有在 Windows 里直接量过**。
- 等网络另有 375 µs/4 KB `[板]`（s26，旧链路）。扇区进 DDR4 之后约 10 µs/4 KB `[估]`（每扇区约 1.2 µs）。

### A.2 一致性：一行数据可能在哪里 `[码]`

| 位置 | 可能是脏的 | 从 L1D 存储口写入时怎样处理 |
|---|---|---|
| 存储队列（已提交） | 是 | 授权条件 `sq_empty`＝没有已提交的存储，先排空 |
| L1D 128 KB 4 路 | 是 | 命中就地改写 |
| 存储合并缓冲（3 行） | 是 | 命中就合并；未命中占一行，写满后整行去 L2，**不读 DDR4** |
| L1D 写回缓冲（1 行）、L2 1 MiB 4 路、L2 写回缓冲 | 是 | 后写的整行盖过旧行，由现有次序逻辑保证 |
| L1I、微指令缓存、LSU 里的 L1I 标签镜像 | 否（副本） | 每次存储都有 `snoop_valid`，与处理器自改代码同一条路 |
| 描述符缓存（系统单元与段装载流水线） | 否（副本） | 同一个 `snoop` |
| TLB | 否（副本） | 不处理；真机也由软件负责 |
| 未提交的存储、已推测执行的装载 | — | 存储按程序次序在后面提交，正确；装载见 A.7 第 3 条 |

结论：**DMA 只要走 L1D 的存储／装载口就已经一致**，声霸卡的 `dma_*` 口一直在这样用。缺的只是速度：它每次只写一个双字，写完就放开端口。

### A.3 四种做法

数字来自只含 L1I＋L1D＋L2 的小测试台（C.3），4 KB，处理器不访问内存 `[仿]`；括号里加上处理器在跑时每次授权约 20 拍 `[估]`。数据全部核对，0 错。

| 做法 | 磁盘→内存 | 内存→磁盘 | 核的改动 | 评价 |
|---|---|---|---|---|
| 0. 现有端口，每个双字一次授权 | 5,248 拍，31.9 µs（授权 1,024 次，每次 10～20 拍：**94～157 µs**） | 6,900～7,004 拍 | 无 | 处理器忙时不比“PIO 快一倍”好，不值得 |
| **1. 32 位，4 行（128 字节）一次授权** | **2,180 拍，13.3 µs**（17 µs） | 3,830～3,950 拍（28 µs） | **1 行，1 个输入** | **推荐** |
| 2. 64 位拍 | 1,157 拍，7.0 µs（11 µs） | 2,290～2,430 拍（19 µs） | 约 20 行，多一组 32 位数据选择 | 启动 StarCraft 只再省 0.03 s，以后需要时再加 |
| 3. DDR4 → DDR4 直接复制（ui_clk） | 复制本身更快 | — | L1D、合并缓冲、写回缓冲、L2 都要新增“写回并作废”口 | 不做，见下 |

做法 3 的问题：写进内存前后各要作废一次（中间可能有推测装载把旧行读回来），128 行 × 2 次 × 每次 4～6 拍，约 1,000～1,500 拍 `[估]`，**光作废就和做法 1、2 写数据一样贵**；不满一行的头尾还得另走双字路径。直接写进 L2 的整行口（`pw_new`）同样要先清 L1D 与合并缓冲。

### A.4 框图

```
        ui_clk 250 MHz            |                      soc_clk 164.4 MHz
                                  |
 DDR4 ── ku5p_ddr4_bridge ── ku5_store ── rb[16×256] ─┐      ┌── IN/OUT F000h..F007h ──┐
                                  |       wb[16×256] ─┤      │                         │
                                  |                   ▼      ▼                         │
                                  |              pc_ide_dma（新）◄── 命令/完成 ── pc_ata_ide（C8/CA）
                                  |                   │                                │ IRQ14（最后一拍＋32 拍）
                                  |      8237 ──► 仲裁（pc_soc_top）                     ▼
                                  |                   │ dma_req/more/wr/addr/be/data   PIC
                                  |                   ▼
                                  |        x86_k62_top：SM_* 桥 ── L1D / 合并缓冲 ── L2 ── DDR4
                                  |                                  └─ snoop → L1I、微指令缓存、LSU、描述符
 pc_s3_pci_bridge：新功能 0:1.1（8086:7010，BAR4＝F000h，IDETIM）
```

### A.5 信号

**核**（`rtl/x86_k62_top.sv`；Windows 需要的只有这一处，轮询状态的程序另需 A.7 第 3 条）：
```systemverilog
input logic dma_more = 1'b0,            // 这一拍之后还有：不放开端口
...
end else if ((dma_ack && !dma_more) || !dma_req) begin dma_grant_q <= 1'b0; end      // 原来：dma_ack || !dma_req
```
主控在 `dma_ack` 那一拍换到下一个地址，桥的状态机下一拍就能接受，每拍数据 2 个时钟，每行首拍多 1 个。

**新模块 `soc/pc_ide_dma.sv`**：

| 组 | 信号 | 说明 |
|---|---|---|
| 寄存器 | `io_req, io_wr, io_a[2:0], io_width[1:0], io_wdata[31:0]` → `io_ack, io_rdata[31:0]` | BAR4＋0..7；驱动用 8 位写 +0、+2，用 32 位写 +4 |
| ATA | `ata_req, ata_wr, ata_lba[27:0], ata_cnt[8:0]` → `ata_done, ata_err` | `ata_req`：已收到 DMA 命令，等启动位 |
| 扇区 | `sec_req, sec_wr, sec_lba[27:0]` ← `sec_ack`；`rb_a[6:0]`/`rb_q[31:0]`；`wb_we, wb_a[6:0], wb_d[31:0]` | 直接用 `ku5_link` 里的 16 行缓冲，不再经过 `sec_buf` 逐字复制 |
| 端口 | `m_req, m_more, m_wr, m_addr[31:0], m_wdata[31:0], m_be[3:0]` ← `m_ack, m_rdata[31:0]` | 接 `cpu_dma_*` 仲裁 |

**`ku5_link.sv`**：`B_WAIT` 收到应答后，DMA 请求进新状态 `B_HOLD`（数据停在 `rb` 里，直到 `sec_req` 落下），不进 `B_COPY`；`rb` 的读地址在 `bn` 与 `rb_a` 间二选一；`wb` 的写口同理。
**`pc_soc_top.sv`**：`io_is_bmide = (cpu_io_port[15:4] == 12'hF00)`（取自 BAR4）；仲裁里 8237 优先（声音怕断流），只在一组结束后切换。

### A.6 状态机（`pc_ide_dma`）

```
D_IDLE   启动位=1 且 ata_req → D_PRD。（驱动先发 ATA 命令、后写启动位，方向位与启动位同时写：方向以 ATA 命令为准）
D_PRD    一致性读 8 字节：地址[31:1]；长度[15:1]，0 表示 64 KB，忽略位 16～30；位 31＝表尾 → 读盘 D_SEC，写盘 D_FILL
D_SEC    要一个扇区；没到之前不占端口（可能要等网络）→ D_PUT
D_PUT    一组最多 4 行，组间至少空 16 拍；表项用完 → D_PRD；扇区写完 → 还有扇区 D_SEC，否则 D_SETTLE
D_FILL   一组 4 行读进 wb；满一扇区 → 交给 ku5_store，等应答 → 还有扇区 D_FILL，否则 D_SETTLE
D_SETTLE 等 32 拍 → ATA 状态 BSY=0、INTRQ=1，BM 状态位 2＝1；到了表尾则位 0＝0 → D_IDLE
D_ABORT  启动位被写 0、SRST、复位：在拍边界停下并放开端口 → D_IDLE
```
地址与扇区内偏移同为 4 字节对齐时每拍 32 位；否则每拍 2 字节（少见，但驱动只挡奇数地址，必须正确）。
表项先用完而命令没完：照 QEMU 的做法，活动位清 0、BSY 清 0、**不发中断**，由驱动超时处理；86Box 则置错误位 `[文]`。Win98 的驱动自己算表，正常不会出现。

### A.7 必须遵守的次序

1. **命令之前的存储**：`OUT` 要等存储队列空才执行（`sys_drain_rdy` 含 `sq_empty`）`[码]`，驱动写好的表和缓冲区 DMA 一定看得到。
2. **中断在数据之后**：`dma_ack` 时数据已对后续装载可见；代码行的作废还要经过 L1I 的 4 项队列，所以最后一拍之后再等 32 拍才改状态、发 IRQ14。
3. **查询状态的 `IN` 不挡住年轻的装载**：`IN` 是“零冲刷”的 `[码]`（`ooo_backend.sv` 的 `UOP_IN`），排在它后面的装载可能在 DMA 写完之前就读了旧数据。走中断没有问题（进中断会冲刷），**轮询的程序会读错**。
   做法：单独的 `IN` 且端口是 1F7h、3F6h 或 BAR4+2 时，按 `imm[12]=0`、`sys_u_is_temp_io_q=0` 发出，走系统单元里原有的整体冲刷路径，约 5 行。
4. PRD 表也走一致性端口读，不能直接读 DDR4。

### A.8 对处理器的影响与面积

- 一组占用 L1D 约 68 拍（0.41 µs）；4 KB 合计 13～17 µs，PIO 是 188 µs。整行数据直接进 L2，不冲掉 L1D 的内容（测试台里 4 KB 只多读 0～2 行 DDR4 `[仿]`）。
- 64 KB 一次请求的停顿：PIO 3.0 ms，PIO 快一倍 1.5 ms，DMA 约 0.3 ms `[估]`。
- 面积约 550～650 LUT、约 450 FF、0 块 RAM `[估]`：状态机与寄存器 350，对齐与数据选择 80，PCI 功能 80，ATA 60，仲裁 40。s26 用了 151,395 LUT（69.8%），CLB 92.8% `[时序]`。
- 时序：核里只在 `dma_grant_q` 的使能上多一个输入。新模块的输出全部打拍，不进 s26 的那批关键路径（余量只有 +0.016 ns `[时序]`）。

### A.9 ATA 一侧（`soc/pc_ata_ide.sv`）

- 命令：`C8h/C9h` READ DMA，`CAh/CBh` WRITE DMA。收到后 BSY=1、`ata_req`=1，不置 DRQ，完成时才发 IRQ14（整条命令一次）。
- `EFh`（现在是空操作）：子功能 03h 收下计数寄存器 08h～0Ch（PIO）与 20h～22h（多字 DMA），记入字 63 高字节；其他传输模式回 ABRT。
- IDENTIFY：

| 字 | 现在 | 改为 | 含义 `[文]` |
|---|---|---|---|
| 49 | 0200h | 0300h | 位 8：支持 DMA |
| 53 | 0001h | 0003h | 字 64～70 有效；位 2 不置，表示没有字 88 |
| 63 | 0 | 0407h | 多字 DMA 0～2，当前模式 2 |
| 64 | 0 | 0003h | PIO 3、4 |
| 65～68 | 0 | 0078h | 周期 120 ns |
| 88 | 0 | 0 | **不报 Ultra DMA**：PIIX3 没有，也避开 KB Q171353 那类问题 |

### A.10 PCI 一侧（`soc/pc_s3_pci_bridge.sv`，功能 0:1.1）

| 偏移 | 复位值 | 说明 |
|---|---|---|
| 00h | 7010_8086h | PIIX3 IDE |
| 04h | 0005h | I/O＋总线主控，可写。我们的 BIOS 不分配 PCI 资源，必须像 S3 那样由硬件预置 `[码]` |
| 06h | 0280h | |
| 08h～0Bh | 00h, **80h**, 01h, 01h | 编程接口位 7 必须为 1，见 A.11 |
| 20h | 0000_F001h | BAR4，16 字节，可写 |
| 2Ch | 1100_1AF4h | 子系统号：与镜像里已有的设备节点一致，见 A.11 |
| 40h | 8000h（可写） | IDETIM：**位 15＝1 主通道有效** |
| 42h | 0000h（可写） | **位 15＝0 副通道关闭**，于是不用处理 170h/376h。如果光驱（`agent/cdrom`）放在副通道，这里要改 |

BMIDE 寄存器（BAR4＋）`[文]`：0 命令（位 0 启动，位 3 方向：1＝写进内存）；2 状态（位 0 活动，位 1 错误、位 2 中断都是写 1 清零，位 5/6 可读写）；4 表指针（位 31～2）；8～15 副通道，读 0。
0:1.0 的头类型已经是 80h（多功能），不用改。

### A.11 Win98 需要什么

**有文档的** `[文]`
- 寄存器、PRD 表与命令次序：QEMU、86Box、Linux libata 的实现一致（只有“表太短”这种出错情形处理不同，见 A.6）。
- 微软 KB Q154435：DMA 降低处理器占用，不缩短传输时间。
- KB Q159560、Q229085：DMA 复选框属于 ESDI_506.PDR；硬盘不支持多字 DMA 时勾选不保留（只看到搜索摘要，没有读到全文）。

**从镜像里的文件反汇编得到的** `[码]`（ESDI_506.PDR 4.10.2222，PCI.VXD、PCIMP.PCI、IOSCLASS.DLL 1999-04-23）

| 事实 | 位置 |
|---|---|
| 主／副通道是否存在，由 PCIMP.PCI 读配置空间 40h 的位 15 与位 31 决定 | 11B9Bh；MACHINE.INF 的 `IDEMiniports\70108086` |
| 兼容模式的通道固定给 1F0h～1F7h、3F6h、IRQ14 | PCI.VXD 32347h |
| 编程接口位 7＝1 时才把 BAR4 作为资源交给驱动 | PCI.VXD 323BFh |
| 第三段 I/O 资源就是总线主控基址；为 0 就不用 DMA | ESDI_506 41B20h、412FBh |
| 注册表 `IDEDMADRIVE0`＝01（二进制）**且** IDENTIFY 字 49 位 8＝1 才启用 DMA；值不存在就是 PIO | 412F7h、40660h |
| 不看字 53 位 1、字 63、字 88，**从不设置传输模式**（只在可移动介质上用 EFh 的 95h、31h） | 全文检索 |
| 顺序：表指针（32 位）→ 状态写 06h → 命令 C8h/CAh → 命令寄存器 09h/01h | 10BF6h、107CFh、10801h |
| 表最多 17 项，跨 64 KB 时拆开；对齐的整 64 KB 写成 10000h（低 16 位为 0，**位 16 为 1**） | 10BD6h |
| 地址或长度为奇数：这一次改走 PIO | 10BC2h、10BD1h |
| 中断：先读 1F7h，再写 00h 停止，读状态但不判断，只看 1F7h 的位 7 与位 0 | 10CB6h、10FFDh |
| 出错时（另有一个条件位）清掉这块盘的 DMA 标志，之后走 PIO | 116DCh～116EDh |
| 实际在用时写 `DMACurrentlyUsed`＝1，可用来验收 | 41605h～41639h |

镜像里**已经有**这个控制器的全部节点（当初在 QEMU 里装的）：`Enum\PCI\VEN_8086&DEV_7010&SUBSYS_11001AF4&REV_00\BUS_00&DEV_01&FUNC_01`，驱动 `hdc\0003`，主通道 `hdc\0004`，`PCIDualIDE=01`；板子现在用的是 `ROOT\*PNP0600`。
所以子系统号照抄 1AF4:1100、位置放在 0:1.1，就能沿用旧节点。

**假设，要在第一次启动时核实** `[估]`
- Windows 直接沿用旧节点，不弹新硬件向导。
- 只需加一个值：`HKLM\System\CurrentControlSet\Services\Class\hdc\0004`，`IDEDMADrive0`=hex:01。
- BIOS 和 PCI.VXD 不改 BAR4。

### A.12 诚实的比较

访问记录 s26 `[板]`；PIO 188 µs、网络 375 µs 是实测；DDR4 取扇区 1.2 µs，DMA 17 µs（写盘 28 µs）另加每次请求 3 µs 编程，都是 `[估]`。单位秒，读写都算。

| 场景 | 时长 | s26 现状 | 新链路＋现在的 PIO | ＋PIO 快一倍 | ＋DMA | DMA 比“快一倍”多省 |
|---|---|---|---|---|---|---|
| 开机 | 151.4 | 6.85 | 2.50 | 1.31 | 0.28 | 1.03 |
| **StarCraft：启动** | 26.5 | 2.38 | 0.84 | 0.44 | 0.09 | **0.35** |
| StarCraft：载入回放 | 42.0 | 1.26 | 0.45 | 0.23 | 0.05 | 0.19 |
| 红警：一场战斗 | 61.9 | 2.35 | 0.83 | 0.43 | 0.09 | 0.35 |
| Quake II：演示 | 61.4 | 0.24 | 0.08 | 0.04 | 0.01 | 0.04 |
| 画图、写字板、资源管理器 | 32.2 | 1.16 | 0.43 | 0.22 | 0.05 | 0.18 |
| DOS 窗口复制 20 MB | 38.9 | 9.16 | 4.79 | 2.51 | 0.87 | 1.64 |

- 最大的一步是新链路（已经在做），第二步是 PIO 快一倍，DMA 是第三步，省得最少，改动面最大（磁盘通路、PCI、Windows 驱动栈），出错的后果是**悄悄写坏内存或磁盘**。
- 如果 PIO 能到每双字 8～10 拍（50～60 µs/4 KB），DMA 的剩余收益再减半。

**触发条件**（任一出现就值得做）：
1. 光盘影片或边读边玩的游戏：每 1 MB/s 的数据流，PIO 占处理器 4.8%，快一倍后 2.4%，DMA 0.5%。
2. 逐帧检查（采集卡）显示掉帧与 1.5～3 ms 的磁盘停顿对得上。
3. 要在后台复制的同时测性能。

### A.13 步骤与规模

| 步 | 内容 | 规模 `[估]` |
|---|---|---|
| 0 | Windows 小程序：不经缓存读 4 KB～64 KB，用 RDTSC 量 PIO 的真实占用。**先做，决定后面值不值** | 60 行 C |
| 1 | `dma_more`；`sim/ut/caches.cpp` 加成组 DMA；变异测试 | RTL 5，测试 50 |
| 2 | `pc_ide_dma.sv`＋模块测试台 | RTL 280，测试 350 |
| 3 | `pc_ata_ide.sv`：命令、IDENTIFY、`EF/03` | RTL 90，测试 80 |
| 4 | `ku5_link`（`B_HOLD`、读写口）、`pc_soc_top`（译码、仲裁）、PCI 功能 0:1.1 | RTL 160 |
| 5 | `IN` 状态口的冲刷（A.7 第 3 条） | RTL 5，测试 40 |
| 6 | 整机仿真的 DOS 程序 `DMATEST.COM` | 200 行汇编 |
| 7 | 一次综合布线；镜像里加注册表值；Windows 验收 | 位流 1～2 个 |

合计 RTL 约 540 行，测试约 780 行。

### A.14 测试

- **模块**（`sim/tb_ide_dma.cpp`，进快速回归）：每种 2 字节偏移；1～17 个表项；长度 0 与 10000h；表短于、等于、长于命令；先命令后启动（驱动的次序）；中途写 0 停止再重来；写 1 清零；扇区延迟从 1 µs 到网络重试；IRQ14 恰好一次且在最后一拍之后。
- **缓存**：`caches.cpp` 随机插入成组 DMA，与装载、存储、取指同时进行。
- **整机**：DMA 读与 PIO 读逐字节比较；目标页是正在执行的代码、是页表、是 GDT；写盘的数据刚写过、还在 L1D 里；轮询 1F7h 后立刻读缓冲区。
- **变异**（每条都要被抓住）：中断提前 40 拍；DMA 存储不发 `snoop`；授权不等 `sq_empty`；长度 0 当成 0；忽略位 16 失败；`dma_more` 不放开端口；去掉第 5 步的冲刷。
- **板上**：`DMACurrentlyUsed`=1；500 MB 复制后 `FC /B`；声音播放时读盘；完整的游戏与应用回归。先用镜像的副本。

### A.15 风险与未知

| 风险 | 对策 |
|---|---|
| 静默的数据损坏 | 只用镜像的副本，直到 A.14 的写盘测试和 500 MB 比较全部通过；驱动不能只开读、不开写，所以没有中间状态 |
| Windows 不接受旧节点，或进入安全模式 | 保留镜像副本；PCI 功能由一个 `ctrl` 位隐藏，关掉就回到 `*PNP0600` |
| 声霸卡断流 | 8237 优先；一组不超过 4 行 |
| 188 µs 不代表 Windows | 第 0 步先量 |
| 总线主控规范原文与 PIIX3 数据手册没有读到 | 当前依据是三份开源实现与驱动本身；动手前补读（C.1） |

---

## B. 实机检查点

### B.1 仿真器读什么，板子能给什么

真正的检查点运行器是 **`sim/tb_ckpt.cpp`**，格式由 `sim/qemu_ckpt.py` 写出；`tb_k62.cpp` 只有单步用例（`--pm-stdin`，64 MB），不适合。

格式：`.ram`＝128 MiB 原始内存；`.regs` 为文本：`eax…eip eflags cr0 cr2 cr3 cr4 fcw fsw`；`gdt|idt 基址 界限`；
`es cs ss ds fs gs ldt tr`＝选择子、基址、20 位界限、标志（`类型<<12|S<<11|DPL<<9|P<<8|DB<<7|G<<6|A<<5`）；`pic0|pic1 irr imr isr base`；`pit 重装值`。

| 内容 | `tb_ckpt` 怎样用 | 板上现在能读到 | 缺口 |
|---|---|---|---|
| 内存 | `.ram` | `42h`：512 字节一包，共 262,144 包 | L1D/L2 里的脏行；**A0000h～FFFFFh 不在 DDR4 里** |
| 通用寄存器 | 端口注入 | JTAG 组 1、3：EAX EBX EDX ESP，ECX 低 8 位 | ESI EDI EBP ECX |
| EIP、EFLAGS、CR0/2/3 | 注入（CR2 不用） | 有 | 不同步：读的时候机器在跑 |
| CR4、DR0～7、TSC | **不注入** | 无 | 要靠代码恢复 |
| 描述符的隐藏部分 | 注入 | 只有 CS、SS 的选择子 | 全部 |
| GDTR IDTR LDTR TR | 注入 | 无 | 全部 |
| x87/MMX | 只有控制字；数值靠用户栈下的 `FRSTOR` 小段 | 无 | 全部 |
| PIC、PIT | 只模拟定时器（`pic0.irr&=1`，`pic1.irr=0`） | 无 | 中断屏蔽、重装值 |
| 8237、声卡、键盘、磁盘 | **不模拟** | — | 选没有未完成 I/O 的时刻 |

停机的硬件手段目前没有：`ENABLE_INIT_DBG=0` 把注入和单步都编译掉了，`ext_nmi` 接 0 `[码]`。

### B.2 变体比较

| 变体 | LUT `[估]` | 动关键路径 | 完整 | 软件死机时可用 | 规模 |
|---|---|---|---|---|---|
| 1. 系统单元里的隐藏微码 | 约 700 | **是**，76 个字的选择器进最紧的模块 | 是 | 部分 | RTL 250 |
| 2. 类似 SMM 的入口＋ROM 里的处理程序 | 约 1,000 | **是**，另加恢复路径 | 是 | 是 | RTL 400＋汇编 300 |
| 3. 保持＋扫描（调试口） | 约 800 | 两个条件各多一个输入 | 是 | 是 | RTL 250＋主机 250 |
| **4. 常驻程序 `SNAP.EXE`** | **0** | 否 | 是（见 B.3） | 否 | 软件 680 |
| **4b. 同上，由 NMI 触发** | **约 20** | `intr_ready` 多一个输入 | 是 | **是** | RTL 5＋软件 60 |

变体 4 胜出的原因：板子和仿真器**从同一条指令继续**，执行同一段恢复代码。描述符隐藏部分、CR2、CR4、调试寄存器、TSC、x87/MMX 全由这段代码装载，不必导出，也不必给仿真器加注入口。

### B.3 第一步：`SNAP.EXE`

#### B.3.1 框图

```
 主机                                                   客户机（Win98，SNAP.EXE 常驻，实时优先级）
 ─────────────────────────────────────                 ─────────────────────────────────────────────
 ku5_server.py /hotkey（ScrollLock）──按键包────────►   GetAsyncKeyState → INT 5（临时改过的门）→ ring 0，IF=0
                                                       存寄存器到 S（一页）→ 读 8 MB 把脏行挤进 DDR4
 收到控制台 "SNAP <序号>" ◄──── 端口 E9h ──────────    在键盘口上空转，不写内存
 42h 读 128 MB（＋4 MB 显存）──► DDR4（不经过处理器）
 /hotkey（Escape）────────────────────────────────►    收到 Esc → resume：恢复全部状态 → IRETD，Windows 继续
 board_ckpt.py：.ram ＋ .regs ──► tb_ckpt，从同一个 resume 开始
```

#### B.3.2 状态机（ring 0 部分）

```
ENTER → 磁盘忙（3F6h 的 BSY 或 DRQ）？ 是：IRETD，10 ms 后再试
      → SAVE（寄存器、x87、PIC、PIT、CMOS）→ WASH（8 MB 每 32 字节读一次，两圈）
      → 输出 "SNAP n" → WAIT（只轮询 64h/60h，收到 81h＝Esc 松开）→ RESUME → IRETD
```
触发键用 ScrollLock：Pause、F10 之类在很多游戏里有作用。从 WASH 开始到 RESUME 为止**不写内存**，计数只用寄存器，否则 DDR4 里的内容会变。

#### B.3.3 数据块（一页，4 KB 对齐，静态变量）

`魔数[16]、序号、自身线性地址、esp、resume、cr0/2/3/4、dr0..7、tsc、gdtr、idtr、ldtr、tr、pic[6]（IRR、ISR、IMR ×2）、pit（状态、当前值、估计的重装值）、cmos[64]、fpu[108]`。
主机在 128 MB 里找魔数，用序号和“自身地址”两项排除空闲页里的旧副本，从而得到这一页的物理地址。

#### B.3.4 代码骨架（`tools/lab/guest/snap.c`，由现有的 `build.py` 编译）

```c
static void go(void) {                       // ring 3：把向量 5（BOUND，没人用）的门换掉几条指令的时间
  struct { u16 lim; u32 base; } __attribute__((packed)) t; asm("sidt %0" : "=m"(t));
  u32 *g = (u32 *)(t.base + 5 * 8), a = g[0], b = g[1], h = (u32)ring0;
  g[0] = 0x00280000 | (h & 0xFFFF); g[1] = (h & 0xFFFF0000) | 0xEE00;      // 选择子 28h，DPL 3，中断门
  asm("int $5"); g[0] = a; g[1] = b; }
```
```nasm
ring0:  pushad
        push ds
        push es
        push fs
        push gs
        mov  ax, ss            ; 30h，平坦
        mov  ds, ax
        mov  es, ax
        mov  [S.esp], esp
        ; CR0/2/3/4、DR、SGDT/SIDT/SLDT/STR → S；CLTS；FNSAVE＋FRSTOR；RDTSC；OCW3 读 PIC；43h ← C2h 读 PIT
        ; WASH ×2；输出 "SNAP n"；等 Esc
resume:                        ; <<< 板子和仿真器都从这里继续，EIP 存在 S.resume
        mov  eax, [S.cr4]
        mov  cr4, eax
        mov  eax, [S.cr2]
        mov  cr2, eax
        ; DR0..3、DR6、DR7
        mov  ecx, 10h
        mov  eax, [S.tsc]
        mov  edx, [S.tsc+4]
        wrmsr                  ; 核支持写 TSC [码]
        clts
        frstor [S.fpu]
        mov  eax, [S.cr0]      ; TS 可能是 1
        mov  cr0, eax
        mov  esp, [S.esp]
        pop  gs
        pop  fs
        pop  es
        pop  ds
        popad
        iretd
```
依据 `[状态]`（笔记 1.1、1.2）：所有程序 CR3＝7EA000h；CR4＝0；CR0.WP＝0；ring 0 的 CS＝28h、数据段＝30h；IDT 在 800AC000h，界限 2FFh，即只有向量 0～5Fh。

恢复后先回到 `SNAP.EXE`，它立即 `Sleep`，调度器再切回游戏。所以仿真的头几万条指令是 Windows 的调度代码，测量要从游戏代码第一次出现时开始（B.3.7 的 `--from-eip`）。

#### B.3.5 为什么写回是完整的

- L2 有 8,192 组 × 4 路，每路 256 KB，即 64 种页颜色；L1D 只有 8 种。每组读进 4 个以上不同的新行，伪 LRU 就会换掉全部 4 路；取 8 行作余量。
- 8 MB 是 2,048 个物理页，平均每种颜色 32 页。按随机分布，某种颜色少于 8 页的概率约 7×10⁻⁶；**4 MB 不够**（约 0.64）。`WBINVD` 在我们的核上**不写回缓存** `[码]`，不能用。
- 合并缓冲 63 拍不动就自己排出 `[码]`。`WAIT` 循环不写内存，声霸卡 DMA 只读，所以 DDR4 里的内容停住不变。
- 不靠推理，靠检查：再洗一遍、再读一次，两份 128 MB 必须逐字节相同（B.6 的 V0）。

#### B.3.6 主机端

- `ku5_server.py`：加带窗口的内存读取 `/mem?line=&count=&file=`。未答复的行 20 ms 后重发（读取没有副作用，可以重复），窗口 8（接收队列 16，发送缓冲 8）。128 MB 线速 1.25 s，Python 约 5～13 s `[估]`。约 60 行。
- `sim/board_ckpt.py`（新，约 180 行）：
  1. 读 DDR4 行 0～3FFFFFh 得 `.ram`；行 400000h 起 4 MB 得 `.vram`（S3 显存，可选）。
  2. **改写 A0000h～FFFFFh**：板上这一段不来自 DDR4。C0000h 起 32 KB 填 `64V1506.ROM`，F0000h 起填 `boot0_pci.rom`，其余填 FFh `[码]`。
  3. 找数据块，写 `.regs`：`eip`=S.resume，`esp`=S.esp，`eflags`=2，`cr0/cr3` 取自 S；CS＝28h、其他段＝30h，隐藏部分从内存里的 GDT 读；`ldt`、`tr` 同样从 GDT 读；`pic0/pic1` 用 S 的值，基址 50h/58h（与 IDT 界限 2FFh 相符 `[估]`，用 IDT 里 50h～5Fh 的门核对）；`pit` 用 S 的估计。

#### B.3.7 `tb_ckpt.cpp` 要补的（约 90 行）

| 项 | 原因 |
|---|---|
| `.regs` 新键 `lfb e0000000 4`：`ext_lfb_tag`、`ext_lfb_4m`、三处地址掩码 | 现在写死 FC000000h（QEMU 的 Cirrus），投递写和行读只有 1 MB；板上 S3 在 E0000000h（以 BAR0 为准），4 MB |
| 端口 9AE8h 与 MMIO 8118h 返回 0400h（空闲、队列空），42E8h 返回 0 | 现在返回 FFFFh＝一直忙，S3 驱动会死等 |
| ROM 区丢弃写入 | 与板子一致 |
| 端口 E9h 打印；第二次出现 `SNAP` 时按 `--dump-ram` 写出内存 | 验证用 |
| `--from-eip 起-止`：该范围的 ring 3 指令第一次退休时开始计量 | 跳过调度代码 |
| 可选：ATA PIO 读模型，直接读磁盘镜像（另加约 80 行） | 现在缺页读盘永远等不到；镜像已经在手里 |

### B.4 第二步：NMI 触发

- RTL：`pc_soc_top.sv` 把 `.ext_nmi(1'b0)` 改成端口；`ku5p_pc_top.sv` 用 `jtag_ctrl_q[3]`（空闲位）打两拍接上。核里的边沿检测、优先级、HLT 唤醒都已写好 `[码]`，只是现在被常数 0 优化掉。
- 软件：处理程序与数据块必须在所有程序都能看到的、不会换出的内存里（ring 0 的 `_HeapAllocate`，驱动里可见的服务号 0001:004Fh；默认不可换出 `[估]`），向量 2 的门在布防期间一直替换。
- 好处：停在**被打断的那个程序**里，恢复后第一条指令就是游戏代码；关中断的内核代码、死循环也能抓；还能做 B.6 的逐条对照。

### B.5 第三步（备用）：硬件保持＋扫描

利用现成的“中断撤回”路径：`sys_quiesce_q <= sys_u_want_quiesce` 每拍更新，请求消失就自动放行 `[码]`。

```systemverilog
// ooo_backend.sv
wire hold_here     = hold_q && !begun_insn && !in_atomic_ret_q && !sys_h0_committed_se;
wire intr_rdy      = sys_intr_ready || ss_pend_q || hold_q;     // 在指令边界停止退休并排空
wire sys_drain_rdy = ... && !hold_here;                         // 但什么都不启动
held <= sys_quiesce_q && hold_here && sq_empty && aux_idle && !l1d_busy_in;
```
```
H_RUN ─hold→ H_DRAIN ─held→ H_FLUSH ─→ H_READY ─hold=0→ H_RUN
             （HLT 中：拒绝，稍后再试）   经 cpu_dma_* 读 2 × 4 MB，每 32 字节一次，约 15 M 拍 [估]
```
扫描内容 2,416 位＝76 个字：通用寄存器 256，EIP/EFLAGS 64，CR 128，六个段 504，LDTR/TR 168，GDTR/IDTR 96，DR 256，TSC 64，x87 688，PIC 72，PIT 120。`x86_k62_top` 的 `arch_*` 输出已有大部分；x87 数值借用 `sys_fp_ridx`；DR、TSC、PIC、PIT 要新引出。
选择器约 650 LUT，其余约 150 LUT；保持期间信号不变，扫描路径可以设多周期。JTAG 组 7 有 128 位空闲，每次读 4 个字，19 次读完。x87 仍需 `qemu_ckpt.py` 的 `FRSTOR` 小段；仿真器没有 CR4 注入口，好在 Win98 的 CR4＝0。

### B.6 怎样证明检查点是对的

| 级 | 做法 | 通过标准 |
|---|---|---|
| V0 静态 | 洗一次、读一次，再洗、再读（中间不写内存）；从 CR3 走页表到 S 与 `resume` | 两份 128 MB 相同；`resume` 处的字节等于 `SNAP.EXE` 文件里的代码；GDT/IDT/TSS 描述符合法 |
| **V1 确定性内核** | `SNAP /k`：恢复后保持 IF=0，跑约 2 M 条固定的整数、x87、MMX、REP、跨页代码，把校验和写到 E9h，再洗缓存、报第二次 `SNAP`；第二次**不读** TSC、PIT、PIC、CMOS，这些值两边必然不同。仿真器从第一张开始跑同样的代码，到第二次 `SNAP` 时写出内存 | 校验和相同，**两份 128 MB 逐字节相同**（A0000h～FFFFFh 除外）。没有中断，没有写内存的设备；页表的 A/D 位也应相同，因为推测访问只查二级 TLB，遍历页表都不是推测的 `[码]` |
| V2 逐条对照（要 B.4） | 恢复时置 TF、关中断，向量 1 指向计数程序：每步把 EIP、通用寄存器、EFLAGS 并入散列，每 256 步记一次，N＝50,000 步 | 散列序列与最终内存相同；第一处不同要能归因于读设备端口。核支持单步 `[码]` |
| V3 真实程序 | 仿真继续跑游戏；与板上 `ku5_jtag_probe.py --profile`、PMU 比较 | 热点函数一致；缺失率、IPC 相差在 15% 内，否则先校准仿真的 DDR 延迟和显存延迟 |

V1、V2 顺带检验**板子与 RTL 是否一致**：同一状态、同样的指令、结果不同，就是时序或物理问题。
先在仿真里自测：`tb_ckpt` 跑到 `SNAP`，写出内存，再从写出的内存重新开始，与没有中断过的那次比较。

### B.7 步骤与规模

| 步 | 内容 | 规模 `[估]` | 前提 |
|---|---|---|---|
| 0 | 30 行测试程序：读 IDT 的门，原样写回，看是否出错 | 30 行 | 任何现有位流 |
| 1 | `snap.c`（含 `/k` 内核） | 220 行 | 0 |
| 2 | 服务器的 `/mem`（与正在改 `ku5_server.py` 的人协调） | 60 行 | |
| 3 | `sim/board_ckpt.py` | 180 行 | |
| 4 | `tb_ckpt.cpp` | 90 行（＋80 可选） | |
| 5 | 仿真自测；上板 V0、V1、V3 | 脚本 100 行 | 新链路的位流 |
| 6 | NMI 线随下一次综合带上；V2 | RTL 5，软件 60 | |

每个检查点 128 MB（＋4 MB），放 `.build/lab/ck`，不进仓库。取之前先把场景跑一遍，让文件进磁盘缓存（笔记第 6 节的老经验）。

### B.8 风险与未知

| 风险 | 对策 |
|---|---|
| **ring 3 能否改写 IDT 没有查到可靠文档** `[估]`。依据只有：IDT 在 800AC000h，属于各程序共享的区域。微软 DDK 明确要求虚拟设备不要修改 IDT 描述符 `[文]` | 第 0 步先试；只改几条指令的时间并立刻恢复。不行就写一个小 VxD（nasm＋自写的 LE 打包，约 150 行），其余不变 |
| 停十几秒，声音循环播放、系统时间变慢 | 不影响检查点；恢复后可继续玩 |
| 恢复后等声霸卡或磁盘中断 | 仿真器没有这些设备；选安静的时刻，或加 ATA 读模型 |
| 现有位流（s29 及以前）没有 `42h` | 退路：处理程序用 PIO 把内存写到服务器认识的特殊扇区号；要改旧协议的服务器端，约 7～13 s 一张 `[估]`。建议等新链路 |
| DOS 实模式、BIOS 阶段 | `SNAP.EXE` 不适用；用 B.5 或整机仿真 |

---

## C. 出处

### C.1 网页

读过全文或源码的：
- BMIDE 与 PRD 的行为：[QEMU hw/ide/pci.c](https://raw.githubusercontent.com/qemu/qemu/master/hw/ide/pci.c)、[QEMU hw/ide/piix.c](https://raw.githubusercontent.com/qemu/qemu/master/hw/ide/piix.c)（编程接口 80h、状态 0280h、BAR4 复位值 1）、[86Box hdc_ide_sff8038i.c](https://raw.githubusercontent.com/86Box/86Box/master/src/disk/hdc_ide_sff8038i.c)
- IDENTIFY 字与传输模式编号：[Linux include/linux/ata.h](https://raw.githubusercontent.com/torvalds/linux/master/include/linux/ata.h)；主机端次序：[Linux libata-sff.c](https://raw.githubusercontent.com/torvalds/linux/master/drivers/ata/libata-sff.c)
- 微软 KB：[Q154435](https://techshelps.github.io/MSDN/KB/Source/win95x/q154435.htm)（DMA 降低占用）、[Q171353](https://raw.githubusercontent.com/jeffpar/kbarchive/master/kb/171/Q171353/README.md)（Ultra DMA 出错死锁）
- Windows 95 DDK：[虚拟设备](https://techshelps.github.io/MSDN/WIN95DDK/HTML/S22EB.HTM)（不得修改 IDT 描述符）

只看到搜索摘要、没有读到全文的：
- [Q229085](https://ftp.zx.net.nz/pub/archive/ftp.microsoft.com/MISC/KB/en-us/229/085.HTM)、[Q159560](https://ftp.zx.net.nz/pub/archive/ftp.microsoft.com/MISC/KB/en-us/159/560.HTM)（DMA 复选框）
- [总线主控 IDE 规范 1.0](https://pdos.csail.mit.edu/6.828/2005/readings/hardware/IDE-BusMaster.pdf)、[PIIX/PIIX3 数据手册](https://bitsavers.mirrorservice.org/components/intel/pci/290550-001_82371FB_82371SB_PCI_ISA_IDE_Xcelerator_199605.pdf)：**动手前要读**

### C.2 本地

磁盘访问：`.build/lab/board/trace/s26.bin`，分析 `.build/lab/t/dtana.py`。Win98 文件取自 `.build/lab/board/img/lab.img` 的 C:（`mcopy -i lab.img@@32256`，只读）：`WINDOWS\SYSTEM\` 下的 ESDI_506.PDR、PCI.VXD、PCIMP.PCI、IOSCLASS.DLL，以及 `MSHDC.INF`、`MACHINE.INF`、`SYSTEM.DAT`。

### C.3 小测试台怎样重做

`sim/ut/caches_wrap.sv` 的副本改六处：桥加 `b_wdata_hi`、`b_hbe`、`b_rdata_hi`；`b_hold` 使 `b_use` 在一组内保持为 1；可选“当拍应答”。C++ 侧用流水线内存模型（延迟 25 与 45 拍），对 4 KB 逐拍读写并与参考内存比较，三种初始状态：缓存里没有、只在 L2、在 L1D 且是脏的。
每种 8 次取平均，全部 0 错。写入的拍数与初始状态、延迟都无关（差别不到 0.5%）；读出最多差 6%。它不含处理器的流量，所以是下限；“每次授权 20 拍”是 `[估]`，应在第 1 步用 `caches.cpp` 的随机流量量出来。
