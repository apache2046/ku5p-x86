# FPGA 电脑上的 Linux：发行版、镜像、验证

2026-12-26。**板上能用**（2026-12-26 03:02，位流 s34c）`[板]`：小镜像两项都启动，整数、44 条 MMX、x87、内存 48 MB、读盘全部通过，内核测得 164.385 MHz；s3fb 800×600×16 读回 0 错误，写 63 MB/s、读 94 MB/s；完整镜像 13.0 秒到桌面，画面正确。
唯一不对的是声音：2.00 秒的测试音要 56 秒。原因是本核的第 23 号缺陷（处理器在 HLT 里时声卡 DMA 停住），已修好，从位流 s34e 起；上板验证 `[板]`（2026-12-26 06:52）：2.00 秒的音放了 2.00 秒，声卡中断 86 次。下面第 7 节的验证是上板之前在 QEMU 和 RTL 仿真里做的。证据标记：`[Q]` QEMU 11.1.4，处理器只给本核有的特性；`[仿]` RTL 仿真（`tb_pc_soc`）；`[码]` 源码；`[推]` 推断。

## 1. 结论

- **发行版：CrunchBang++ 9（Debian 9 “stretch”，i686，Openbox 桌面）**，裁剪后 1034 MB（544 个软件包），自己编译的内核 4.9.337。
- 镜像（在 `.build/lab/board/img/`，不进 git）：

| 文件 | 大小 | 用途 |
|---|---|---|
| `linux.img` | 1600 MB | 桌面、程序、游戏、编译器、自检 |
| `linux_small.img` | 48 MB | 第一次上板用：内核＋BusyBox＋测试，全在内存盘里，从不写盘 |

- SHA-256 在同名的 `.sha256` 文件里。用户 `ku5`，密码 `ku5`；root 的密码也是 `ku5`；开机自动登录，sudo 不用密码。
- 启动：`start.py <位流> --image img/linux_small.img --no-desktop`，通过后换 `img/linux.img`。

## 2. 为什么选它

处理器有 CMOV、CMPXCHG8B、TSC、MMX、PSE、PGE、80 位 x87 和长空操作（0F 18～1F，`rtl/x86_uop_dec.sv`）`[码]`，没有 SSE、SYSENTER、FXSR、PAE、APIC；CPUID 报告家族 5。

| 候选 | 结果 |
|---|---|
| Debian 12（i386 的最后一个完整版本） | 基线 i686＋长空操作，能满足；但程序多半是 GTK 3/4，128 MB 太紧。以后想要新软件可以换成它（同一项目的 CrunchBang++ 12 也有 i386 映像） |
| **Debian 9** | 基线 i686，不要 SSE；内核有不带 PAE 的版本；桌面程序还是 GTK 2，SDL 1.2 直接画 16 位色。**选它** |
| Slackware 15、Tiny Core、antiX | 合适，但这台 Mac 的代理不放行它们的服务器，没有试 |
| Alpine 32 位 | 要 SSE2，不能用 |
| Debian 3～6 | 更快，X 有 S3 加速驱动；软件源同样打不开 |

能用的来源只有 GitHub 和 Docker Hub，所以是从 CrunchBang++ 的安装映像里取已装好的系统，删掉不要的软件包。没有网卡，过了维护期没有安全上的影响。

## 3. 里面有什么

- 桌面：Openbox、tint2 面板、xterm、Thunar 文件管理器、Geany 编辑器、Gnumeric 表格、GIMP 2.8、Galculator、Viewnior、xscreensaver（不用 OpenGL 的画面）。
- 游戏：Doom（共享版）、Freedoom 第 1、2 部、Heretic、Hexen（演示版）、Quake（共享版，软件渲染，原来的 x86 汇编）、OpenTTD（图像 OpenGFX，声音 OpenSFX，没有音乐）、SuperTux。Doom 系列的音乐直接用板上的 OPL3。（Strife 演示版的数据 Chocolate Strife 不认，没有放。）
- 声音：SB16（ALSA，另有 OSS 接口），`mpg123`。没有 CD 音频（光驱不支持）。
- 编译器：gcc/g++ 6.3、make、gdb。中文字体有，界面是英文。
- 程序里有 SSE 指令的都是运行时按 CPUID 选择的库（libc、pixman、libjpeg 等）；QEMU 的处理器没有 SSE，都正常。
- 没有：浏览器（没有网卡，新浏览器也要 SSE2）、OpenGL（Mesa 要带上 LLVM，太大；AbiWord 启动时要它，所以也没有）。

## 4. 启动菜单和串口

菜单同时显示在屏幕和 COM1（115200，只有输出），4 秒后启动第一项。

| 菜单项 | 说明 |
|---|---|
| Linux desktop, 800x600 | 默认：s3fb 帧缓冲驱动，800×600×16 |
| Text mode | VGA 文本，自动登录 |
| Safe | 文本，没有帧缓冲、声音、X |
| Self test / endless | 文本方式下运行自检，一次或循环 |
| More … | 1024×768、640×480、用显卡 BIOS 的 X 驱动（vesa）、VESA 线性帧缓冲（QEMU 用）、高精度定时器、Debian 原来的内核（带 initrd）、只要一个 shell |

COM1 上能看到内核的全部信息，还有这些标记：`KU5 sound: …`、`KU5 starting X: driver …`、`KU5 X server is up`、`KU5 desktop is ready`、`KU5 game …`、`KU5TEST …`。

## 5. 自检

`sudo /root/selftest.sh`（菜单 Tools → Self test，或启动菜单）：整数、44 条 MMX 指令、x87（与精确软件浮点的校验和比较）、内存、写盘读回、gzip/bzip2 往返、gcc 编译结果与参考逐字节相同、全部安装文件的 MD5、设备、内核信息。
最后一行是 `KU5TEST RESULT: PASS in … s` 或 `FAIL, n parts`。`quick` 跳过文件的 MD5，`loop` 一直重复。

- 处理器部分在 s33 设计的 RTL 仿真里跑过 `[仿]`：整数、MMX、x87 都通过。
- **FPREM1 在 b/2 < a < b 时丢末位**：s33 里还有，源码已修（a331ca1）。自检只把它写成 `INFO`，不算失败。FSCALE 溢出时不看舍入方向（已知，笔记 2.1b），自检避开了。
- QEMU 自己也不全对：精度控制设为 24/53 位时，它连 FRNDINT、FPREM 都舍入；P6 只对加减乘除和开方这样做，本核是对的。

## 6. 针对这台 PC 的设置

| 设置 | 原因 |
|---|---|
| 自己的内核，没有 initrd，驱动都编进去 | 少占内存，启动快。配置在 `tools/lab/guest/linux/kernel.frag` |
| `nohz=off highres=off`，1000 Hz | 定时器通道 0 一直用模式 2，和 Windows、ReactOS 一样，板上验证过；高精度定时器要用模式 4，RTL 里有，但没有系统用过（菜单里有一项可以试） |
| `tsc=reliable` | TSC 频率不变，不必和 PIT 互相核对 |
| `libata.dma=0` | 只用 PIO，QEMU 里和板上走同一条路 |
| s3fb 打开线性窗口时把大小也设成 4 MB（CR58 位 1-0） | 原驱动只置“打开”位，大小靠 BIOS。我们的 BIOS 留下的正好是 4 MB，所以 Debian 原来的内核也能用 |
| `pnpbios=off`（Debian 的内核） | **我们 BIOS 的 PnP 入口在 Linux 调用时出错**（“Your PnP BIOS caused a fatal error”），内核能继续。没有查原因 |
| 时钟按本地时间（`/etc/adjtime`＝LOCAL），时区上海 | 和 Windows 共用 CMOS 时钟 |
| 屏蔽 `serial-getty@ttyS0` | COM1 没有发送中断，用户程序写 `/dev/ttyS0` 会一直等；要往串口写就写 `/dev/kmsg` |

## 7. 验证

在 QEMU 里 `[Q]`：处理器只有本核的特性（家族 5，没有 SSE、APIC、PAE），128 MB，IDE 只用 PIO，SB16＋OPL3；原始镜像直接启动，启动后镜像不变（除非注明）。截图我都看过，参考图在 `.build/lab/linux/ref/`（不进 git）。

| 项目 | 结果 |
|---|---|
| 启动 | 我们的 BIOS（`boot0_pci.rom`）＋std 和 Cirrus 显卡：GRUB、文本方式、自检都正常。SeaBIOS：桌面正常 |
| 启动菜单 | 13 项都启动过，内核信息里没有错误。没有 S3 卡时 1024×768、640×480 两项在 QEMU 里退回 800×600，所以**这两个显示方式没有验证** |
| 到桌面的时间 | 来宾时间约 8 秒（内核约 0.7 秒），Debian 原来的内核约 16 秒。QEMU 的速度和板子无关 |
| X 驱动 `fbdev`（板上用的） | 在 QEMU 里跑在 vesafb 上，桌面、Quake 正常 |
| X 驱动 `vesa` | SeaBIOS 下正常。我们的 BIOS 加 QEMU 显卡时不行：QEMU 的显卡 BIOS 报 256 KB 显存，是试验环境的问题 |
| 声音 | MP3 录下来与原曲相关系数 1.0000，没有丢数据；Doom 的音效和 OPL3 音乐、Quake、OpenTTD、SuperTux 有声音 |
| 游戏 | Doom、Freedoom 1/2、Heretic、Hexen 进入第一关；Quake 演示；OpenTTD 开新局；SuperTux 到故事开头。没有真正玩过 |
| 程序 | GIMP、Gnumeric、Geany、Thunar、计算器、终端；gcc、g++ 编译并运行；读光盘，MD5 一致。屏幕保护只在较早的试验镜像上看过 |
| 自检 | 从启动菜单运行，全部通过（29617 个文件），结果在 COM1 上 |
| 内存 | 桌面＋终端 27 MB，再加文件管理器 32 MB；文本方式 11 MB（较早的试验镜像，Debian 的内核） |
| 关机、重启 | “System halted”，所有文件系统已卸载，之后 `e2fsck -f` 没有错；重启正常 |
| 小镜像 | 我们的 BIOS，std 和 Cirrus，10 秒内全部通过，440 Hz 测试音录音正确；测试画面和帧缓冲读回在 vesafb 上正确 |

在 RTL 仿真里 `[仿]`：

- s3fb 设 800×600×16 的寄存器序列（驱动原来的代码），显示控制器的输出与应有的画面 0 点差别，滚动 100 行也对；用当前源码和 s33 各做一次。仿真用的是 1 MB 显存的版本，4 MB 的没有仿真。
- 自检程序的处理器部分在 s33 上通过（见第 5 节）。

## 8. 上板时注意

1. **先用 `linux_small.img`**：几十秒就有结果，COM1 上应出现 `KU5SMALL RESULT: PASS`，不写盘。第 1 项是文本方式，测处理器、内存、读盘、测试音、中断次数；**第 2 项另外用 s3fb 打开 800×600×16，画测试图并读回显存**，这是桌面之前最该看的一项。
2. s3fb 只在仿真里验证过。黑屏时在菜单里选 “Text mode”，或 More → “by the card's BIOS”（用 VBE 1.2 分页，板上也没有试过）。
3. COM1 只有输出。不要让程序写 `/dev/ttyS0`，写 `/dev/kmsg`。
4. 看 COM1 上 `tsc: Detected … MHz processor` 是不是核的时钟频率。主机很忙时 QEMU 里会校准失败（“Marking TSC unstable”，改用 PIT，能用），空闲时正常。
5. 小镜像里测试音应当是 2.00 秒，声卡中断 86 次，定时器中断约每秒 1000 次。QEMU 在主机很忙时会偏少。
6. 这台 PC 不能自己断电：等 “System halted” 再关。
7. 在 Doom 一类的游戏里 Alt+F4 会变成 F4（音量）：用 F10 再按 Y 退出。
8. Debian 原来的内核（More 菜单）要 `pnpbios=off`，已经写在菜单里。

## 9. 重做一遍

`python3 -B tools/lab/guest/mklinux.py`（步骤见文件头；改了 `tools/lab/guest/linux/` 里的设置只要 `config image small finish`；临时盘已删，要先重做前面几步，用 `saved` 代替编译内核和游戏，见文件头）。下载的东西只在 QEMU 里执行。在板子那样的机器上试：`tools/lab/guest/linux/board.py`。

在空盘上重做过一次（内核和游戏用存下的 `kernel.tar`、`games.tar`，约 14 分钟）：29617 个文件里 29612 个与交付的镜像逐位相同，另外 5 个是带时间的缓存和 Debian 的 initrd；交付的镜像多 32 个 Python 缓存文件。内核和游戏各自编译过，但**从下载到结束没有一口气跑过**；这两步约两小时。

## 10. 来源和许可

| 部分 | 来源 | 许可 |
|---|---|---|
| CrunchBang++ 9.0 i386，MD5 `d2a7cf74…` 与发布页一致 | <https://github.com/CBPP/cbpp/releases/tag/v9> | 各软件包自己的，在 `/usr/share/doc/*/copyright` |
| 编译环境 `i386/buildpack-deps:stretch`，各层 SHA-256 与清单一致 | <https://hub.docker.com/r/i386/buildpack-deps> | 不在镜像里 |
| Linux 4.9.337 | <https://github.com/gregkh/linux/tree/v4.9.337> | GPL-2.0 |
| BusyBox 1.36.1（小镜像） | <https://github.com/mirror/busybox/tree/1_36_1> | GPL-2.0 |
| Chocolate Doom 2.3.0 | <https://github.com/chocolate-doom/chocolate-doom> | GPL-2.0 |
| TyrQuake 0.71 | <https://github.com/sezero/tyrquake> | GPL-2.0 |
| OpenTTD 1.4.4、OpenGFX 0.4.7 | <https://github.com/OpenTTD> | GPL-2.0 |
| OpenSFX 0.2.3（从源码打包，`opensfx.py`） | <https://github.com/OpenTTD/OpenSFX/tree/0.2.3> | CC Sampling Plus 1.0 |
| SuperTux 0.1.3 | <https://github.com/SuperTux/supertux/tree/v0.1.3> | GPL-2.0 |
| mpg123、SDL_mixer/SDL_net 1.2 | <https://github.com/madebr/mpg123>、<https://github.com/libsdl-org> | LGPL-2.1、zlib |
| Freedoom 0.13.0，SHA-256 与发布页一致 | <https://github.com/freedoom/freedoom/releases/tag/v0.13.0> | BSD |
| Doom、Heretic、Quake 共享版，Hexen 演示版的数据 | 实验用的 Windows 98 磁盘里已有的（`docs/research/games.md`） | 共享版许可，文本在数据旁边；只供自己用 |

GitHub 的源码包没有签名，记下了提交号和 SHA-256（`mklinux.py`）。
