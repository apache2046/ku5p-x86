"""resdoc.py <tag of the measurements> [<release>]: writes docs/RESULTS.md (the release may be a later one than the version with the complete set of measurements: the document says so): the tables of mkresults.py, the new games (res64/<tag>_ng.json, _nga.json), refbench (res64/<tag>_rb.json or the numbers given in docs/results-more.json), timing from release/<tag>, and the fixed parts below.
Values without a raw file are in docs/results-more.json, each with the place it comes from"""
import os, labpath; labpath.cd('board')
import json, re, subprocess, sys
tag = sys.argv[1]; fin = sys.argv[2] if len(sys.argv) > 2 else tag; W = labpath.W; M = json.load(open(W + '/docs/results-more.json')); o = subprocess.run([sys.executable, '-B', 'mkresults.py', tag], capture_output=True, text=True).stdout; T, _, rest = o.partition('\n\n'); G = [l for l in rest.split('\n') if l.startswith('比 ')]; WR = [l for l in rest.split('\n') if l.startswith('算错')]
rd = open(f'{W}/release/{fin}/README.md').read(); mhz = re.search(r'：([\d.]+) MHz', rd)[1]; rev = re.search(r'提交 `(\w{7})', rd)[1]; res = re.search(r'资源：(.*)', rd)[1]; tim = re.search(r'时序 `\[时序报告\]`：(.*)', rd)[1]
sh = lambda x: f'{x:.0f}' if isinstance(x, float) and x >= 100 else f'{x:.2f}'.rstrip('0').rstrip('.') if isinstance(x, float) and x < 10 else f'{x:.1f}' if isinstance(x, float) else str(x)
def table(h, R): return '\n'.join(['| ' + ' | '.join(h) + ' |', '|---' * len(h) + '|'] + ['| ' + ' | '.join('–' if x is None else sh(x) for x in r) + ' |' for r in R])
def pct(a, b, low): return '' if not (isinstance(a, (int, float)) and isinstance(b, (int, float)) and a and b) else f'{100 * ((a / b if low else b / a) - 1):+.0f}%'
rows = lambda k: [[r['name'], r['v64'], r[tag] if tag in r else r.get('new'), pct(r['v64'], r[tag] if tag in r else r.get('new'), r.get('lower'))] for r in M[k]]
open(W + '/docs/RESULTS.md', 'w').write(f'''# KU5P x86 PC：结果总结

表里的数字由 `tools/lab/board/resdoc.py` 从原始结果文件生成（板上测量、Vivado 报告）；没有原始文件的放在 `docs/results-more.json` 并注明出处。细节、过程和坑见 [WIN98-NOTES.md](WIN98-NOTES.md)。

- 基线：原版 `ku5p-x86` v6.4 的位流（160 MHz）。中间版：`s23d`（12 月 24 日凌晨）。
- 最终版：**`{fin}`**（提交 `{rev}`，**{mhz} MHz**），位流和用法见 `release/{fin}/`。
{'' if fin == tag else f'- 1.1、1.2、1.4 和下面这张大表是 `{tag}` 的数字：它比最终版少一块 3D 显卡，处理器和 2D 部分相同。加上 3D 显卡以后把大表的内容重测过一遍，各组平均的差别都在重复误差之内（笔记 3.10）。' + chr(10)}
## 1. 板上性能

同一块板、同一套无人值守脚本（`tools/lab/board/fullboard.py`），都从刚启动的 Win98 开始测。v6.4 和 s23d 的多数数字是 12 月 23～24 日测的；磁盘映像在 24 日主机重启后按同样内容重建过，s33 起用的是重建的这份（s23d 的 200 对 200 用它重测，结果一致：31.4 对 31.7 fps）。用数字之前先核对过画面。单次测量的重复误差约 1%～2%（红警大战约 10%，战况每次不同）。

{T}

{chr(10).join('- ' + g for g in G)}

{chr(10).join(WR)}

说明：
- 200 对 200：用同一映像、同一脚本又各测三遍，前 20 秒 s33 平均 31.4 fps、s23d 31.4 fps，两版没有差别；表里 −2%～−5% 是单次波动。
- Windows 游戏那一组用 12 月 25 日重做的磁盘映像（原来的在主机重启时丢失，部分游戏的显示设置不同），原版 v6.4 也用新映像重测过；s23d 没有重测，所以留空。
- 16 倍速回放：跑完同一场回放所用的时间，最能反映处理器快慢。1 倍速时帧率由游戏自己的节拍决定。
- v6.4 的画面计数器比后来的版本更容易漏掉小变化，所以英雄无敌 3 的 +19% 可能有一部分是计数的差别，不全是变快。
- 英雄无敌 3、凯撒大帝 3、主题医院、Outpost 2、Need for Speed 的帧率由游戏自己的定时器限制，各版接近是正常的（“不同画面数”还会数到只画了一半的画面，慢的机器反而可能略高）。“地图滚动速度”不受这个影响。
- “SPEC95 类”是同名基准的开源替代程序，不是 SPEC 的官方程序和输入，只用于各版互比。原版的 hydro2d 和 tomcatv 算错了，时间列出但不比较。
- 应用程序一组不是处理器核单独的贡献：原版没有 MMX，磁盘走实模式 BIOS。MPlayer、Xvid 等几项的计时是 10 秒一档。
- IPC 不作为速度：受自身定时器限制的游戏把等待循环也计入指令数。原版的凯撒大帝 3 没有可比的帧率（测量时镜头停在地图角上）。

### 1.1 新增的游戏（{tag} 与原版）

{table(['', '原版 v6.4', tag, '提高'], rows('games'))}

百战天虫 2：新版以严格的 50 帧/秒出画面，是游戏自己的定时器在限速；原版每次刷新都有新画面，但水波只有约 30 次/秒，原因没有查清。这一行不能当速度比较。

### 1.2 磁盘（Windows 里的文件操作，秒）

{table(['', '原版 v6.4', tag, '提高'], rows('disk'))}

（都是千兆直连。）原因有两个：磁盘内容现在整个放在板上 DDR4 里（开机后约 40 秒由千兆网送完，之后读盘不等网络）；补上 PCI IDE 控制器后，Windows 98 用自己的 32 位磁盘驱动，不再经过实模式 BIOS。
主机端服务程序在写盘中途被杀掉再启动，数据不丢，Windows 不报错（板上做过 3 轮，逐字节核对）。

### 1.3 3D 游戏（3dfx Voodoo，Glide，官方驱动；帧/秒）

{table(['', '软件渲染', 'Voodoo 第一版', fin], [[x['name'], x['soft'], x['first'], x['new']] for x in M['games3d']])}

显卡是开源的 zSST，填充通路重做过（笔记 3.10）：仿真里画一帧从 64.5 到 14.0 毫秒，除了修掉的几处画错，像素逐位不变。几个游戏现在都主要受处理器限制：虚幻竞技场像素少 36 % 只快 7 %，半条命只快 14 %（512×384 时 57.6 帧，vd15）。换页都不等垂直同步；驱动默认要等，半条命就是 45 帧（vd15）。

### 1.4 有公开成绩的参考基准（可以和真机比，见 [research/cpu2000.md](research/cpu2000.md)）

{table(['', '原版 v6.4', tag, '提高'], rows('ref'))}

## 2. 原来卡在哪，做了什么

| 场景 | v6.4 的瓶颈 | 对应的改动 |
|---|---|---|
| StarCraft BOTA / LONG 后期大战 | 译好的指令在切换代码段、改写代码页时整个作废；分支猜错后重填慢；装载队列满；Win98 的 16 位转换层频繁换段 | 微指令缓存 4 路 4096 行、按代码上下文区分不再清空；更大的分支预测表；链表式返回栈；装载提前释放队列项；段寄存器重命名 |
| StarCraft 200 对 200 | 装载延迟、存储逐条占用数据缓存 | 存储合并缓冲、访存冲突预测、流水线化的二级缓存、下一行预取 |
| 红警大战地图 | DirectDraw 走 16 位显卡驱动：换段、中断、端口写；整屏搬运 | 描述符缓存、系统指令进微指令缓存、显卡寄存器“投递写”、绘图引擎成组处理 |
| Quake / Quake II / 半条命 / 浮点基准 | x87 装载和除法排队；浮点值每次经过内存要 12 拍；超越函数 200～400 拍 | x87 装载流水化；FPU 直接写存储队列（来回 4 拍）；除法改进；超越函数改用乘法器加表格（32～64 拍，2^63 以内任何自变量都精确） |
| Tribes | 渲染内循环每约 300 条指令改写一次自己，每次都清空全部译好的指令 | 只作废被改写的几行 |
| Doom / Heretic / Hexen / Strife（DOS） | 向 A0000h 显存窗口逐字节写，每次都等设备应答 | 窗口写改为投递写，每次 1～2 拍 |
| Diablo | Win98 虚拟机管理器的系统指令、页表遍历 | 系统指令流水化、更大的一级 TLB（128 项）、第二个装载停放位（一级 TLB 缺失而二级命中时不冲刷，v6.4 已有一个） |
| MMX 程序（Xvid、MPEG-2、Winamp 可视化） | v6.4 没有 MMX | 新增两条流水的 MMX 单元，带等候室的发射队列 |
| 解释器、编译器（perl、gcc、m88ksim） | 间接跳转反复猜错 | 间接跳转表一次占两项；TAGE 分配改进；微指令缓存的行直接进队列 |

## 3. 新功能

- **TF 卡当硬盘**（s34i 起）：`./ku5 card [编号]` 从板上卡槽里的卡启动；开机菜单，最多 16 张盘（每张不超过 1792 MB），整张盘读进 DDR4，写入只留在内存里，卡从不被写。做卡：`tools/mkcard.py`，写卡：`tools/ku5_card.py`（要先烧写卡工具的位流）。
- **3D 显卡**：3dfx Voodoo Graphics（zSST，PCI 0:3.0，125 MHz，4 MB 帧缓冲＋4 MB 纹理），Windows 98 自动识别；`./ku5 start --image games_d`（虚幻竞技场）、`games_a`（Unreal）、`games_c`（半条命、暗黑 II），桌面图标带“3D”。
- **不接电脑启动**：位流可以放进板上的配置闪存（`fpga/flash_bit.tcl`、`openFPGALoader -f`），上电后从闪存和 TF 卡启动，用板上的 KEY0/KEY1 选盘；键盘和鼠标仍要经网线。
- **Windows 2000 SP4、Windows XP SP3**：`./ku5 start --image w2k`、`xp`，见 [research/win2000-xp.md](research/win2000-xp.md)。
- **Linux**：Debian 9 桌面（4.9 内核），见 [research/linux.md](research/linux.md)。
- **光驱**：`./ku5 start --cd 光盘`，运行中 `./ku5 cd 另一张`、`./ku5 eject`；光盘可以是 ISO、BIN/CUE 或本机的一个目录。Windows 98 自带驱动直接识别。
- **虚拟键盘和滚轮鼠标**：不经过模拟的 PS/2 导线，绝对定位，100 字符/秒打字不丢；画面窗口 KU5View 里可以直接用本机键鼠控制。
- 4 MB 显存，15/16/24（非压缩 32 位）色，DirectDraw 翻页和视频叠加层，HDMI 24 位逐像素精确输出，1024×768 不撕裂。
- **快照**：把运行中的 Windows 停在某条指令，128 MB 内存和全部寄存器搬进 RTL 仿真，与板子逐字节一致地继续跑（笔记 6.6）。

## 4. 原版 v6.4 的正确性缺陷（在 {fin} 里都已修复）

{table(['#', '缺陷', '表现'], [[i + 1, a, b] for i, (a, b) in enumerate(M['bugs'])])}

我自己在过程中也引入过缺陷，都已修复并各有一个回归测试；清单见 WIN98-NOTES.md 2.2。

## 5. 资源与时序

- 原版 v6.4：160 MHz，建立 / 保持余量 0.000 / 0.004 ns；LUT 162,304（74.8%），触发器 76,136，块 RAM 418，URAM 64，DSP 71。
- {fin}：{mhz} MHz，{tim}资源：{res}

## 6. 已知限制

{chr(10).join('- ' + x for x in M['limits'])}

## 7. 怎么复现

- 快速回归：`make regress`；完整：`make regress-full`；整机：`make regress-soc`；把已知缺陷逐个放回去检验测试：`make regress-mutants`。
- 位流：`python3 tools/lab/sim/build.py <标签> <虚拟机> 8 prog=SYNTH_AREA`，再 `tools/lab/sim/trials.py <标签> <虚拟机>:3 … route`（Vivado 2025.2；时钟在布线后按实际余量选定）。
- 整套板测：`python3 tools/lab/board/fullboard.py <位流> <标签>`；这份文档：`tools/lab/board/resdoc.py <标签>`。
- 板子直连网线的地址设置：`tools/lab/board/netup.py check|on|off`。
'''); print('docs/RESULTS.md written')
