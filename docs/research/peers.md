# 与同类开源项目的比较

2026-12-28；本项目的成绩 12 月 30 日用 vd18 重测过。范围：源码公开、在真的 FPGA 上运行、能启动 Windows 9x 或更新系统的 x86 PC。其他项目的数字取自它们自己的说明，当天查阅，**我们没有复测**；没有写的标“未写明”。

## 1. 速度

Phil 的 DOS 测试包（PhilsComputerLab DOS Benchmark Pack），320×200，帧/秒：

| 测试 | 本项目 vd18 `[板]` | z86_pc 0.2，FULL [1] | ao486 TetriumDX [2] | open486 [3] | 对第二名 |
|---|--:|--:|--:|--:|--:|
| 3DBench 1.0c | 377.6 | 154.7 | 110.7 | 95.6 | 2.44 |
| PC Player Benchmark | 137.5 | 61.8 | 22.6 | 22.8 | 2.22 |
| Doom 1.9，demo3，最高画质 | 199.7 | 90.0 | 50.6 | 50.4 | 2.22 |
| Quake 1.06，demo1 | 95.4 | 37.8 | 16.5（未写明哪段） | 17.0 | 2.52 |
| 时钟 | 169.0 MHz | 150 MHz | 75 MHz | 100 MHz | |

- 本项目：每项跑三次取中位数（377.3 / 377.6 / 377.6；137.5 / 137.9 / 136.9；2134 gametics 用 381 / 374 / 374 realtics；95.9 / 94.9 / 95.4）。在 Windows 98 的 DOS 窗口（全屏）里运行，命令与测试包相同，无声。脚本 `tools/lab/board/dosbench.py`。
- z86_pc 的 150 MHz 是室温下能稳定运行的频率；它的说明给出的最坏情况时钟是 104.7 MHz。在 100 MHz 下四项为 102.9、41.4、61.3、25.6。本项目的 169.0 MHz 是 Vivado 按 −2I 器件最坏情况报告的收敛结果。
- TetriumDX 另有 90 MHz 的超频版（132.6、26.9、60.1、19.7），说明写明时序不收敛。
- z486 的一个分支（P2i-Lab）[5] 公布 Quake demo3（有声）24.7 帧/秒；本项目 demo3（无声）90.3。条件不同，没有列入。
- 器件不同：本项目 XCKU5P，z86 的 FULL 版 XCZU7EV（同为 UltraScale+），TetriumDX 是 Cyclone V，open486 是 Artix-7。后两种器件慢得多，这张表比的是整机成绩，不是设计的优劣。

## 2. 功能

| | 本项目 vd18 | z86_pc 0.2 [1] | kr260-pc [4] | ao486 TetriumDX [2] | open486 [3] |
|---|---|---|---|---|---|
| 处理器核 | 三发射乱序 | 三发射乱序 | z486 或 Tetrium，顺序 | 单发射顺序 | 8 级流水 |
| x87 / MMX | 有 / 有 | 有 / 无 | 有 / 无 | 有 / 未写明 | 有 / 未写明 |
| Windows | 98 SE、2000 SP4、XP SP3 | 95、98 SE、NT 4.0 | 98 SE；写明 XP 不能运行 | 98 | 95、98 SE；写着可选的 Pentium 版能运行 2000 / XP，没有给出细节 |
| 其他系统 | Linux 4.9、ReactOS | Linux 6.18 | DOS | DOS | DOS |
| 2D 加速 | S3 Trio64V+ | ET4000，加速未写明 | S3 Trio64V+ | SVGA | 自己的 2D 引擎 |
| 3D 加速 | Voodoo Graphics | 未写明 | Voodoo Graphics | 无 | 没有提到 |
| 芯片里的 ARM 处理器 | 没有 | 用：磁盘、显示、USB | 用：磁盘、光盘、网络、显示、USB | MiSTer 平台有 | 没有提到 |
| LUT | 169,508 | 约 185,000 | 未写明 | 34,556 ALM | 约 52,000 |

## 3. 结论

- 在这些项目里，本项目四项测试的成绩都最高，是第二名的 2.2～2.5 倍；也没有找到别的公开项目成绩更高。搜索不可能穷尽，所以只说“据我们所知”。
- 没有找到第二个把乱序核、2D 引擎和 Voodoo 放进同一片 FPGA 的开源项目。
- **不能说“第一个”。** 第一个公开的开源乱序 x86 核是 nand2mario 的 z86（作者的声明，2026 年 12 月 1～2 日），早于本仓库的第一次公开（12 月 16 日）。2000 和 XP 也不能说“唯一”，见 open486。
- 别人做得更好的地方：z86 与 86Box 逐条退休锁步核对，支持两种开发板，不接电脑就能用 USB 键盘鼠标；open486 在便宜得多的 Artix-7 上做到 100 MHz，有软驱、NE2000 网卡和 USB；MiSTer 的核有大量用户和成熟的周边。本项目的键盘鼠标目前要经网线来自电脑，也没有网卡给 Windows 用。
- 本项目的两块显卡建立在别人的工作上：S3 来自 kr260-pc，Voodoo 的芯片是 nand2mario 的 zSST（见 [THIRD_PARTY.md](../../THIRD_PARTY.md)）。

## 出处

1. <https://github.com/nand2mario/z86>、<https://github.com/nand2mario/z86_pc>（0.2 版，2026-12-05），<https://nand2mario.github.io/posts/2026/z86/>
2. <https://github.com/ZbuntowanyKamulec/ao486_TetriumDX_MiSTer>、<https://github.com/ZbuntowanyKamulec/Tetrium>
3. <https://github.com/open486/open486_fpga>（README、docs/PERFORMANCE.md）
4. <https://github.com/the-parts-bin/kr260-pc>
5. <https://github.com/P2i-Lab/z486_MiSTer>
