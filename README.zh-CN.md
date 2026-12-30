# KU5P x86 PC

[English](README.md) | 中文　·　[项目主页与技术报告](https://apache2046.github.io/ku5p-x86/)

[![Windows XP 桌面，取自板子的 HDMI 输出](docs/img/winxp.webp)](https://apache2046.github.io/ku5p-x86/)

一台做在单片 FPGA 里的 PC：乱序执行的 x86 处理器，加上芯片组、S3 与 3dfx Voodoo 两块显卡、IDE 硬盘、声卡、键盘鼠标，能运行 Windows 98、2000、XP、Linux 和那个年代的游戏、应用程序。

这是第二代设计（分支 `main`，发布版 vd18，169.0 MHz）。第一代 v6.4 在分支 [`v1`](https://github.com/apache2046/ku5p-x86/tree/v1)；同样的工作，现在快 1.4～2.4 倍。

**据我们所知，这是成绩最高的开源 FPGA x86 PC**：同一个 DOS 测试包的四项（3DBench 377.6、PC Player 137.5、Doom 199.7、Quake 95.4 帧/秒）都是已公开的第二名 z86_pc 的 2.2～2.5 倍（用发布版 vd18 在 169.0 MHz 下测得）。别人的数字取自各自的说明，条件和出处见 [docs/research/peers.md](docs/research/peers.md)。

- 板子：正点原子 ATK-KU5（Xilinx Kintex UltraScale+ `xcku5p-ffvb676-2-i`，2 GB DDR4），HDMI 输出 720p60。
- 处理器：3 发射乱序 i686（P6 指令集加 MMX、80 位 x87），一级缓存 64 KB（指令）＋128 KB（数据），二级缓存 1 MB。
- **先看[项目主页](https://apache2046.github.io/ku5p-x86/)**（源文件 [docs/index.html](docs/index.html)）：结构、优化、缺陷、成绩和方法，数字都带出处。
- 性能、修过的缺陷、已知限制：[docs/RESULTS.md](docs/RESULTS.md)。与 1997～2001 年真实处理器的比较：[docs/research/cpu2000.md](docs/research/cpu2000.md)。

## 使用

现成的位流在 [Releases](https://github.com/apache2046/ku5p-x86/releases)，只能用于装 `xcku5p-ffvb676-2-i` 的正点原子 ATK-KU5（别的板子引脚不同），下载后放到 `release/vd18/`。电脑一侧的程序按 macOS 编写。


```sh
./ku5 capture                 # 采集卡驱动怎么启动（要在自己的终端里输入密码，一直开着）
./ku5 start                   # 启动磁盘和键鼠服务，烧写当前正式版，启动 Windows 98，打开画面窗口
./ku5 stop                    # 正常关闭 Windows（98、2000 或 XP），停止服务
./ku5 start --cd 游戏.iso      # 带一张光盘；运行中 ./ku5 cd 另一张.iso，./ku5 eject
./ku5 start --image games_c   # 换一张磁盘：lab（默认）、games_a、games_c、games_d、apps
./ku5 start --image w2k       # Windows 2000（约一分钟到登录画面；登录名 Administrator，密码留空）
./ku5 start --image xp        # Windows XP SP3（自动登录）
./ku5 card                    # 从板上卡槽里的 TF 卡启动（开机菜单；./ku5 card 4 直接进第 4 张盘）
```

桌面上每个能跑的游戏有一个图标，双击启动。也可以按 Win+R，输入 `d:\play` 列出这张盘上的游戏，`d:\play 名字` 启动：

| 磁盘 | 上面有什么（`d:\play` 用的名字） |
|---|---|
| `lab` | starcraft、redalert、diablo、warcraft、warcraft2、pal、doom、heretic、hexen、strife、quake、quake2 |
| `games_a` | aoe1、diablo2、worms2、alpha（半人马座阿尔法星）、unreal、fallout、tombraider、tombraider2、tiberian、mdk、baldur |
| `games_c` | aoe2、diablo2、mdk、baldur、tribes、heroes3、caesar3、hospital、outpost2、halflife、nfs、trucks、gta、duke3d、shadow、derby、war2demo、zsnes，和 `lab` 里除星际以外的 |
| `games_d` | 泰伯利亚之日完整版（带烈焰风暴）、虚幻竞技场：用桌面图标 |
| `apps` | winamp、vdub、second（Second Reality），另有 MPlayer、LAME、Xvid、Crafty、Prime95 等测试程序 |

用 3D 显卡（3dfx Voodoo）的游戏，桌面图标带“3D”：`games_d` 的 Unreal Tournament 3D，`games_a` 的 Unreal 3D，`games_c` 的 Half-Life Uplink 3D 和 Diablo II 3D。这些盘里已装好 3dfx 的官方驱动；以前克隆的盘没有，用 `--fresh` 换一份（原来的改名保留）。TF 卡上的盘也有。驱动和游戏都不在仓库里。

每张盘第一次用时克隆一份给你（`my_<名字>.img`），改动都在自己的那份里；测试用的原件不变。

**不接电脑启动**：板上的配置闪存里已写入 vd18，TF 卡里有 8 张盘。上电后 2 秒内出现菜单，用板上的 KEY1 换下一张、KEY0 启动；什么都不按，10 秒后启动第 1 张。盘：1 Windows 98、2 Windows 2000、3 Windows XP、4 Linux（用户名和密码都是 ku5）、5 games_a、6 games_c、7 games_d、8 apps。整张盘读进板上内存，之后的写入只留在内存里，断电或按 KEY_RST 就恢复原样，卡本身从不被写。键盘和鼠标仍然经网线来自电脑（`./ku5 card` 会启动键鼠服务）。
换卡的内容：整张卡用 `tools/mkcard.py` 和 `tools/ku5_card.py`，只换一张盘用 `tools/cardslot.py`；XP 这样的 FAT32 盘先用 `tools/lab/nt5/shrink32.py` 缩到 1792 MB。

`./ku5` 不带参数列出全部命令。画面窗口（KU5View）里 ⌘K 开始或结束用本机键鼠控制板子，⌘G 是游戏模式（锁定指针）。
`./ku5 start` 只把位流写进 FPGA 的 SRAM，断电后又从闪存启动。闪存里出厂时的内容备份在 `.build/flash/original_a.bin`（SHA-256 6dd901b2…），写回：`openFPGALoader -c digilent_hs2 --fpga-part xcku5p-ffvb676 -f --verify --file-type bin 文件`。换成新版本：`fpga/flash_bit.tcl` 生成闪存用的位流，再用同一条命令写入。

需要的东西：

| | |
|---|---|
| 烧写 | Digilent HS2 接 JTAG，`openFPGALoader` |
| 网线 | 板子的网口直连本机一个 USB 网口，千兆（磁盘、键盘、鼠标都走这根线）。地址由 `tools/lab/board/netup.py check\|on\|off` 设置，不碰其他网络 |
| 画面 | HDMI 接显示器；要在本机看画面或截图，接 UGREEN 95348 采集卡，用自己写的驱动 `tools/hdmicap/uvcrgb.c`（逐位无损 RGB） |
| 磁盘 | 一个原始磁盘镜像。镜像本身只读，Windows 的改动写进旁边的 `.cow` 文件 |

## 从源码构建

操作系统、游戏和 3dfx 驱动不在仓库里，磁盘映像要用自己的安装介质制作。位流可以下载，也可以用 Vivado 2025.2 生成：

```sh
cd fpga
vivado -mode batch -source regen_ddr4_2025.tcl      # DDR4 控制器，由仓库里的 ddr4_0.xci 生成
vivado -mode batch -source build_ku5p_pc.tcl        # 整机，默认 160 MHz；数小时，内存峰值约 18 GB
```

发布版的 169.0 MHz 来自多次布局中最好的一次（`tools/lab/sim/build.py`、`trials.py`）。这些脚本按作者的环境写成（虚拟机里的 Vivado），在别的机器上完整构建还没有试过。

## 目录

| 目录 | 内容 |
|---|---|
| `rtl/` | 处理器内核（SystemVerilog） |
| `soc/` | 整机：缓存外的内存、S3 显卡（`vendor/s3`）、3dfx Voodoo（`voodoo/` 是接口，`vendor/zsst` 是芯片）、芯片组（`vendor/pc_chipset`）、IDE 硬盘和光驱、键鼠、网络上的磁盘（`net/`）、BIOS（`firmware/`） |
| `fpga/` | 顶层约束和 Vivado 脚本 |
| `sim/`、`tests/` | 仿真、单元测试、整机测试；`tests/mutants.json`：每个修过的缺陷都能放回去，检验测试抓得到它 |
| `tools/` | `ku5_server.py`（磁盘、键鼠、光驱的主机端）、`hdmicap/`（采集和画面窗口）、`lab/`（板测、分析、构建脚本） |
| `benches/` | 基准程序；`era95/` 是 SPEC95 同名程序的开源替代 |
| `release/` | 正式版位流；`release/current` 指向当前版 |
| `docs/` | 见下 |
| `.build/` | 不进仓库：构建、`lab/`（镜像、板测原始结果）、`wt/`（工作树） |

## 改代码之后

```sh
make regress                  # 快速回归，5～10 分钟（要有 unicorn、numpy：python3 tools/lab/setup.py 会建好环境）
make regress-soc              # 整机（真 BIOS、硬盘、光驱、显卡模式）
make regress-mutants          # 把已知缺陷逐个放回去，检验测试
python3 tools/lab/sim/build.py <标签> <虚拟机> 8 prog=SYNTH_AREA     # 综合到 post_opt.dcp（Vivado 2025.2，约 1 小时，内存峰值 18 GB）
python3 tools/lab/sim/trials.py <标签> <虚拟机>:3 ExtraTimingOpt,AltSpreadLogic_high,ExtraNetDelay_high route     # 几次布局挑最好的一次布线
python3 tools/lab/board/fullboard.py <位流> <标签>                    # 整套板测，无人值守
python3 tools/lab/board/report.py <旧标签> <新标签>                    # 对比表
```

改动的规矩：先在仿真里和旧内核做同样的工作（写入逐字节一致）再比速度；先核对画面再看帧率；每个找到的缺陷都加一个测试和一条植入缺陷。

## 文档

- [docs/index.html](docs/index.html)：项目主页与技术报告，由 [docs/design/](docs/design/) 里的 `home.py`（主页，中英文）、`parts/*.md`（正文）、`figures.py`（图）、`facts.json` 和 `page.json`（数字和出处）、`template.html` 生成，样式和脚本是 `docs/style.css`、`docs/page.js`：`python3 docs/design/build.py`。
- [docs/WIN98-NOTES.md](docs/WIN98-NOTES.md)：工作笔记：Windows 98 的习惯、每个缺陷和每项优化的来龙去脉、板测数据、方法与坑。**接着做之前先读它。**
- [docs/RESULTS.md](docs/RESULTS.md)：结果总结。
- [docs/research/](docs/research/)：调研报告：时序与优化方向、同类项目、测试应用和游戏的来源、同代处理器、Windows 2000/XP、DMA 与检查点。
- [docs/v6.4/](docs/v6.4/)：原版 v6.4 的网页和说明（[中文](docs/v6.4/README-v6.4.zh-CN.md)），留作对照。

第三方的游戏、应用和基准的原始文件不在仓库里；来源在 `docs/research/apps.md`、`games.md`。为本项目写的文件（包括处理器核）以 [MIT 许可证](LICENSE)发布。整机还包含 GPL 3.0 的部分（S3 显卡、Voodoo 卡的外壳），所以整机和位流按 [GPL 3.0](LICENSES/GPL-3.0.txt) 分发。各部分的来源和许可证见 [THIRD_PARTY.md](THIRD_PARTY.md)。
