# Win98 时代经典游戏：能合法免费用的版本

日期：2026-12-24。目标机器：本项目的 FPGA PC（x86-32，约奔腾 II/III 的整数速度，128 MB 内存，S3 Trio64V+ 4 MB，只有 DirectDraw 2D，SB16，Win98 SE 和 DOS，**没有光驱**）。
文件在 `.build/lab/dl_games/<目录>/`（不入库），下载记录在 `.build/lab/dl_games/_meta/downloads.tsv`。

**这里没有一项是实测。** 没有在板上、QEMU 或主机上运行过任何下载的程序。结论来自包内说明、文件列表、程序的导入表和字符串；标“静态”的就是这种证据，上机后要重新确认。
**例外（2026-12-25 补）：** 泰伯利亚之日完整版（3.2）和虚幻竞技场（3.4）已经装好并在 QEMU 里试过，标 `[QEMU]` 的是看过画面的结果；板上还没有测。

## 1. 结论

- **文明 2：没有合法的免费版。** 只找到 Macintosh 的演示版，没有找到 Windows 演示版。要玩只能用自己的正版光盘（第 6 节）。替代品已备好：同一位设计者的《半人马座阿尔法星》演示版，以及规则与文明 2 基本一致的开源 Freeciv。
- **仙剑奇侠传 1：没有合法的免费版，也没有找到演示版。** 大宇从 2021-04 起在 Steam 上卖（App 1546570，含 DOS 版和 98 柔情篇；2026-12-24 查到原价 ¥20，折后 ¥13）。SDLPal 只是引擎，必须自带原版数据（第 6 节）。
- 已经下载、可以拿来试的：15 项主选（第 2、3 节）、7 个附带的小游戏（第 4 节）、7 个以前丢失的旧文件（第 5 节）。都不需要 3D 卡。
- **建议先测这 5 个：**
  1. **帝国时代 II 试玩版**：国内很熟的一款；256 色 DirectDraw，800×600 起；DirectX 6.1 即可（98 SE 自带 6.1a）；许可明文允许非商业复制；不查光盘（静态）；命令行加 `LOGFPS` 会往 `c:\fps.txt` 写数据（静态）。
  2. **虚幻 黄金版**：完整版，默认就是软件渲染 640×480×16；**自带现成的基准测试**：开场城堡飞行时输入 `timedemo 1`，逐圈计时，不用自己录像。
  3. **泰伯利亚之日**：16 位色、单位多、吃处理器；先用 44 MB 的演示版，解压就能运行，不需要光盘和光驱（静态）；完整版也已下载。
  4. **半人马座阿尔法星 演示版**：文明 2 的替代；`DirectDraw=0` 可以关掉 DirectDraw，正好比较两条绘图路径。
  5. **暗黑破坏神 II 演示版**：256 色，软件混合，边走边读盘，和前四个的负载都不同。

  想先花几分钟试水，用 **MDK 演示版**：7.8 MB，解压即用，DOS 和 Win95 程序都有，选项菜单里自带性能测试。

### “授权依据”一栏的意思
- **条文**：包内文字明确允许非商业复制或分发。
- **声明**：权利人公开宣布可以免费使用；包内的许可证仍是当年的零售条款，没有改。
- **演示**：权利人自己发行的免费演示版，但包内没写可以再分发，或者写了不得复制。
- **不论哪一种，都不要把这些文件放进公开的发布包或磁盘镜像。** “条文”类多数要求原样、完整、非商业；“声明”和“演示”类没有给我们再分发的权利。

## 2. 选出的 15 项

全部不需要 3D 卡。“下载版”指本来就是从网上下载安装的版本，没有光盘；没有逐个确认程序会不会找光驱。

| # | 游戏 | DirectX | 画面 | 光盘 | 可重复的测速办法 | 没有光驱怎么装 | 授权依据 |
|---|---|---|---|---|---|---|---|
| 1 | 帝国时代 II 试玩（＋征服者试玩） | 6.1 | 256 色，800×600～1280×1024 | 不查（静态） | `LOGFPS` → `c:\fps.txt`；程序里有录像回放功能（试玩版能否用未知） | 单个安装程序，双击 | 条文 |
| 2 | 泰伯利亚之日（演示版；完整版） | 6.0 | 16 位色，640×480 起 | 演示版不查，也不要光驱（静态）；完整版不要 `[QEMU]` | 没有正式的 | 演示版：自解压 ZIP；完整版：RAR，解开就能运行 | 演示；完整版：声明 |
| 3 | 虚幻 黄金版 226b | 盘上带 7.0a | 默认 640×480×16，软件渲染 | 完整安装后应当不需要 | **有，自带**：城堡飞行 `timedemo` | ISO 就是普通目录，拷到硬盘运行 `SETUP.EXE` | 声明 |
| 4 | 虚幻竞技场 年度版 432 | 盘上带 7.0 | 默认 640×480×16，软件渲染 | 不需要 `[QEMU]` | **有**：`timedemo`＋`demoplay`，已录好一段（3.4） | 同上，运行 `Setup.exe` | 声明 |
| 5 | 暗黑破坏神 II 演示 1.04 | 6.1 | 256 色，800×600 | 下载版 | 没有 | 单个安装程序，双击 | 演示 |
| 6 | 半人马座阿尔法星 演示 1.1 | 3 以上，readme 建议 6 | 256 色，800×600 / 1024×768 | 下载版 | 没有；可存盘后反复按“结束回合”计时 | 自解压 ZIP，内含可直接运行的 `programs\` | 演示 |
| 7 | 模拟城市 3000 演示 | 未写明 | 640×480 起；颜色未写明（多半 16 位） | 下载版 | 没有；自带小城市，每次起点相同，有时间限制 | ZIP 就是普通目录 | 演示 |
| 8 | 帝国时代 I 试玩（＋罗马复兴试玩） | 5.0 | 256 色，固定 640×480 | 不查（静态） | 没有 | 单个安装程序，双击 | 条文 |
| 9 | 英雄无敌 II 演示 | 全屏要 3.0 | 256 色，640×480 起 | 下载版 | 没有 | ZIP 就是普通目录；**缺 `WING32.DLL`**，见 3.9 | 条文 |
| 10 | 傲世三国 演示 2（北京目标软件） | **7.0** | 16 位色 | 下载版 | 程序里有 FPS 显示的字串（静态） | 自解压 ZIP → InstallShield 6 | 演示 |
| 11 | 极品飞车 III 演示（＋II 演示） | 未写明 / 3 | III：软件渲染固定 320×240；II：256 色 | 下载版 | 没有 | III：普通目录加安装程序；II：自解压 ZIP | 演示 |
| 12 | 工人物语 IV 演示 | **7.0** | 16 位色，800×600 / 1024×768 | 下载版 | 程序里有 FPS 和分项耗时的字串（静态） | 自解压 → InstallShield 5；**要 MMX** | 演示 |
| 13 | 博德之门 非交互演示 | 5.0 | 16 位色 | 下载版 | **自动播放**，每次内容相同 | 自解压 ZIP，普通目录 | 条文 |
| 14 | MDK 演示 3.0 | Win95 版要 3.0；DOS 版不要 | 256 色，640×480，软件渲染 | 下载版 | **有，自带**：Options → Performance | 自解压 ZIP，普通目录 | 条文 |
| 15 | 开源：OpenTTD（运输大亨）、Freeciv（文明 2 规则） | 不要（GDI） | 窗口，跟随桌面 | 不需要 | **有**：命令行无画面运行 | ZIP；NSIS 安装包 | GPLv2 |

## 3. 每一项的文件、证据和要点

### 3.1 帝国时代 II（`age-of-empires-2/`）
- 文件 `AoE2demo.exe`，49,083,656 字节，[来源](https://www.classicdosgames.com/files/games/ensemble/AoE2demo.exe)
  SHA-256 `0f5df430b54a377a6cfd1e253169de2cf8a60a1751d6e8b72718d297bd45174c`
- 文件 `Age2XTrial.exe`，38,028,824 字节，[来源](https://www.classicdosgames.com/files/extras/ensemble/Age2XTrial.exe)
  SHA-256 `bea4e47e27bbb52953cad4517252e50ac2c8ac62336467af2021eab7468a5c9a`
- 授权：包内 `EULA.RTF`：“You may reproduce and distribute copies of the SOFTWARE PRODUCT; provided that a) each copy shall be a true and complete copy … c) such distribution shall not be for commercial purposes.” 征服者试玩版的 `EULAx.RTF` 有同一条。
- 要求：奔腾 166、32 MB 内存、2 MB 显存（1024×768×256 色）、DirectX 6.1。游戏内最低 800×600；征服者试玩版最低 1024×768。
- 内容：威廉·华莱士教学战役、一张随机地图（对两个电脑）、四人联机。征服者试玩版：玛雅和阿兹特克，蒙特祖玛战役的一关。
- 不查光盘（静态）：启动时把“检查光盘”这一项设为 0，检查函数见到 0 就直接通过。
- 测速（静态）：命令行带 `LOGFPS`（或 `LOG_FPS`、`"LOG FPS"`）时，程序新建 `c:\fps.txt`，游戏进行中不断写入，每行 30 个数，没有表头，含义要自己对照。
- readme 给的开关：画面有黑块加 `Mfill`；开场动画后黑屏加 `Nostartup`；有些显卡换分辨率或 Alt+Tab 后鼠标指针会消失，可试 `NormalMouse`。

### 3.2 泰伯利亚之日（`tiberian-sun/`）
- 文件 `TS_DEMO.EXE`，44,521,580 字节，[来源](https://files.cncnz.com/cc2_tiberian_sun_firestorm/TS_DEMO.EXE)
  SHA-256 `d0ace12c2e21038395c419e7b715e3d7674659b4809f4cfb7393f3e8409f652c`
- 文件 `OfficialCnCTiberianSun.rar`，1,334,180,630 字节，[来源](https://files.cncnz.com/cc2_tiberian_sun_firestorm/full_game/OfficialCnCTiberianSun.rar)
  SHA-256 `b04219e715511de9baa2feb9827013c8e106f8d6b9b563936b8a2f650305dec5`
- 授权：EA 于 2010-02-12 宣布完整版连同资料片“火线风暴”免费，见 [CNCNZ 的免费版页面](https://cncnz.com/features/freeware-classic-command-conquer-games/)和它保存的 [EA 安装说明原文](https://cncnz.com/features/technical-support-help-guides/tiberian-sun-install-online-instructions/)（“version patch 2.03 of Tiberian Sun and a direct copy from Command & Conquer The First Decade”）。
  **疑点**：包里的 `LICENSE.DOC` 还是 1999 年的零售条款，禁止再分发和反汇编；免费的依据只有 EA 当年的公告。
- 演示版：两个 GDI 任务。自解压到 `Westwood\TS Demo`，运行 `SUN.EXE`。readme：DirectX 6.0 以上；虚拟内存交给 Windows 管理。
- 演示版不需要光盘和光驱（静态）：没有光驱时程序把盘号记为 −1，照样往下走；查光盘和查卷标的两个函数在演示版里直接返回“通过”。只读了启动部分。
- 完整版：RAR 里 125 个文件，解开 1.74 GB（其中 `MOVIES01.MIX` 占 955 MB），125 个文件的 CRC 全部核对通过。本机的 7-Zip 没有 RAR 解码器（报 Unsupported Method），用系统自带的 `bsdtar -xf` 解。
  EA 的说明：解到 `C:\Program Files`（解开后第一层是 `EA Games`），点里面的 “Play Tiberian Sun” 快捷方式或 `SUN` 目录里的 `Game.exe`，没有安装步骤，也没有提到光盘。
- **已装在 `games_d.img` 的 `D:\TS`** `[QEMU]`：把 `SUN` 目录拷过去（不含 `MOVIES01.MIX`），导入包里自带的注册表项（路径改成 `D:\TS`，即 `D:\REG\TSFULL.REG`），没有别的步骤。启动：`D:\TSFULL.BAT [秒数]`，或 `D:\PLAY.BAT` 里的 `tiberian`。版本 2.03，800×600×16，菜单是居中的 640×400。
- 没有光盘、没有光驱时能用的 `[QEMU]`：两个主菜单、遭遇战、存盘和读盘、GDI 第 1 关、Nod 第 1 关、“火线风暴”第 1 关。后面的关卡没有试。
- **影片：** GDI 第 1 关之前的影片在 `MOVIES01.MIX`（955 MB，D: 放不下）里，缺了就直接跳过，没有报错；Nod 第 1 关之前的影片和菜单里的 Intro / Sneak Peek 用硬盘上的文件，能放。
  把 `MOVIES01.MIX` 放在游戏目录里，GDI 影片能放；**放在光盘上不行**：试过只含这个文件的盘、另加 `TS1.DSK` 且卷标为 `TS1` 的盘、光驱接在主通道从盘或副通道、命令行 `-CD`，都不放。文件留在 `.build/lab/games_vm/ts_cd/`。
- 固定的战斗场面：存盘 `KU3`（`SAVE0029.SAV`），在 Load Mission 列表第一行，已选中。约 25 个步兵进攻三台泰坦机甲和喷气兵；游戏速度设为最快（`SUN.INI` 的 `GameSpeed=0`），所以帧率不受游戏自己限制。游戏没有自带的帧率统计，要从外面数画面。
- 已知问题（与游戏无关，两个游戏都见到 `[QEMU]`）：开机后第一个用 `GRUN` 启动的游戏正常退出后，`GRUN` 窗口不关，一直等到时限；从 `grun.c` 看，时限到时它会结束当时开着的所有新程序，包括下一个游戏。推测是它把留驻的 `DDHELP.EXE`/`RPCSS.EXE` 也算作“游戏还没退完”（未证实）。
- 分辨率在 `sun.ini` 的 `[Video]` 里改（`ScreenWidth`、`ScreenHeight`）。

### 3.3 虚幻 黄金版（`unreal-gold/`）
- 文件 `UNREAL_GOLD.ISO`，676,734,976 字节，[来源](https://files3.oldunreal.net/UNREAL_GOLD.ISO)
  SHA-256 `7e360d0cc9e5533f38859819fd3cbfea7c475ecd428f9f433b5f8e1d5742cbca`
- 授权：Epic 发言人 2024-11-14：“We can confirm that Unreal 1 and Unreal Tournament are available on archive.org and people are free to independently link to and play these versions.”（[GamingOnLinux](https://www.gamingonlinux.com/2024/11/classic-unreal-tournament-and-unreal-now-easier-to-download-free-thanks-to-oldunreal/)）[OldUnreal](https://www.oldunreal.com/) 说明它分发这个 ISO 得到了 Epic 批准。SHA-256 与 OldUnreal [安装脚本](https://github.com/OldUnreal/FullGameInstallers)里公布的值一致。
- 要求：奔腾 166、16 MB 内存、2 MB 显卡。`Default.ini` 里默认的渲染器就是软件渲染，640×480×16。
- **测速**：`ReadMe220.htm` 写明，在开场的城堡飞行中输入 `timedemo 1`，得到的正好是一圈的统计，“for comparison to other systems”。随盘的脚本源码是 `TimeDemo(开关, 是否存文件, 跑几圈后退出)`，所以 `timedemo 1 1 3` 应当跑完 3 圈、把结果写进 `fps.txt` 并自动退出（未试）。每圈的帧数、秒数和平均帧率也写进日志。第一圈含读盘，用后面几圈。
- 安装：把 ISO 内容（676 MB）用 `7z x` 解成目录，拷到 Win98 的硬盘上运行 `SETUP.EXE`，**勾选 Game Content**；安装程序自己说明，不勾就要在游戏时从光盘读。

### 3.4 虚幻竞技场（`unreal-tournament/`）
- 文件 `UT_GOTY_CD1.ISO`，649,633,792 字节，[来源](https://files3.oldunreal.net/UT_GOTY_CD1.ISO)
  SHA-256 `e184984ca88f001c5ddd52035d76cd64e266e26c74975161b5ed72366c74704f`
- 授权：同 3.3 的 Epic 声明；SHA-256 与 OldUnreal 公布值一致。包内许可证仍是 Infogrames 的零售条款。
- 要求：奔腾 MMX 233、32 MB 内存、4 MB 显卡。readme 对奔腾 II 的说法：“Software rendering runs smooth in 512x384”。
- 安装：同 3.3，运行 `Setup.exe`，勾选 Game Content。地图是压缩的（`.unr.uz`），只拷目录不行。安装清单里 SafeDisk 一组是注释掉的，盘上也没有 SafeDisc 的文件。
- 测速的办法（来自随盘的脚本源码，已照此做成）：先用 `demorec 名字` 录一段，`stopdemo` 停止。以后每次：`timedemo 1 1`，`demoplay 名字`，结束后 `timedemo 0`，得到帧数、秒数、最小、最大和平均帧率。超过 0.5 秒的单帧不计入。盘上没有现成的录像文件。
  按 [OpenUT 的说明](https://openut.sourceforge.net/bench.php)，测速前关声音，并把 `MinDesiredFrameRate` 设为 0，否则引擎会自动降细节。
- **已装在 `games_d.img` 的 `D:\UT`** `[QEMU]`：从 ISO 运行 `Setup.exe`，勾选 Game Content 和 NetGames，不装 DirectX；没有往 C: 加系统文件。之后不需要光盘。软件渲染，声音开着，`MinDesiredFrameRate=0`。
  启动：`D:\UT.BAT`（640×480×16）、`D:\UT512.BAT`（512×384×16），参数是时限秒数；`D:\PLAY.BAT` 里是 `ut`。试过：城市飞行、菜单、角色页、练习赛页、Deck 16 上的一场比赛。
- **基准** `[QEMU]`：`D:\UTBENCH.BAT`（640×480）和 `D:\UTBEN512.BAT`（512×384）自动播放 `KU.DEM`：Deck 16 地图，15 个电脑玩家，旁观者视角，共 320 个录制步，每步画一帧，所以每台机器画的内容相同，快的机器先放完。
  读结果：放完后画面停在 “Press ESC to begin.”，按 Tab，输入 `exit`，日志这时才写全。看 `D:\UT\SYSTEM\UnrealTournament.log` 里 `N frames rendered in T seconds. Min a Max b Avg c fps.`，**取帧数最多的那一行**：菜单和开场也各记一行，只有几帧；`FPS.TXT` 只留最后一次统计。超过 0.5 秒的帧不计入，所以慢机器的帧数少于 320（QEMU 里 292 帧、86.5 秒；这个速度取决于主机当时多忙，不能拿来比较）。
- 512×384 没有真正验证：QEMU 的 Cirrus 卡没有这个 16 位模式，游戏自己改用了 640×400。
- 录像是在 `slomo 0.2` 下录的，否则慢机器录出来的步子太大。做法见 `.build/lab/games_ref/ut/README.txt`。

### 3.5 暗黑破坏神 II（`diablo2/`）
- 文件 `DiabloIIDemo.exe`，138,309,685 字节，[来源](https://www.classicdosgames.com/files/games/blizzard/DiabloIIDemo.exe)
  SHA-256 `89352716523e474514553e2092a1ae9349c5c7ff9e79c7861dd65fe19be88b61`
- 授权：[RGB Classic Games](https://www.classicdosgames.com/game/Diablo_II.html) 列为 shareware；[GameSpot](https://www.gamespot.com/articles/diablo-ii-demo-available/1100-2670261/) 报道过暴雪发布官方演示版（只看到搜索摘要，网站拒绝自动读取）。许可证安装时才显示，没有读到原文。
- 要求：奔腾 233、32 MB 内存、200 MB 硬盘、DirectX 6.1。内容：只有野蛮人，第一幕的一部分。
- 第一次运行会做显示测试；没有 3D 卡，选 DirectDraw。

### 3.6 半人马座阿尔法星（`alpha-centauri/`）
- 文件 `smac_demo1_1.zip`，21,913,178 字节，[来源](https://www.dosdays.co.uk/media/games/alpha/smac_demo1_1.zip)
  SHA-256 `86af7b240078bb6ac6a8aa47fb36603271df93c143285ab16ae74423e5e077b0`
- 授权：readme：“This demo is intended for promotional purposes only, and may not be sold, rented or reproduced by any party.” 只自己用，不要转发。
- 里面的程序是 1999-01 的；外层 ZIP 是 DOS Days 网站 2022 年重新打的。限 100 回合，单人。
- 解开后可以直接运行 `programs\terran.exe`（未试），或运行 `SETUP.EXE`。
- `Alpha Centauri.ini`：`DirectDraw=0` 关掉 DirectDraw；`Video Mode=800` 或 `1024` 固定分辨率。

### 3.7 模拟城市 3000（`simcity3000/`）
- 文件 `sc3000_demo.zip`，123,939,643 字节，[来源](https://www.classicdosgames.com/files/games/maxis/sc3000_demo.zip)
  SHA-256 `3d8f1e949a171487b4827d18c723c5ab37b7084cda81cd33f886a7b1496928be`
- 授权：程序自称 “SimCity 3000 Interactive Demo”，包内没有许可文字；[RGB](https://www.classicdosgames.com/game/SimCity_3000.html) 列为可自由分发的演示版。
- 解开 `SC3\`，运行 `sc3demo.exe`。readme：低端机器默认 640×480，高端默认 800×600，可以开到 1152×864 以上；全速模拟、全部动画、声音音乐都打开时最吃机器。

### 3.8 帝国时代 I（`age-of-empires/`）
- 文件 `MSAoE.exe`，24,785,176 字节，[来源](https://www.classicdosgames.com/files/games/ensemble/MSAoE.exe)
  SHA-256 `cbcf501a11c82c2b0a0c8d65f690814ea3e384be29889da850e62479b188f709`
- 文件 `msaoex.exe`，21,738,792 字节，[来源](https://www.classicdosgames.com/files/extras/ensemble/msaoex.exe)
  SHA-256 `4f6508ae5e11c1e3cfe16f0bd89124646157854d71a056a8e0f11080512fdd27`
- 授权：`eula.txt` 允许 “reproduce and distribute an unlimited number of copies”，不得用于商业目的。罗马复兴试玩版的 `EULA.RTF` 有与 3.1 相同的条款。
- 要求：奔腾 90、16 MB 内存、1 MB 显存、DirectX 5。没有随机地图和铁器时代，分辨率固定 640×480。
- readme 仍列着光驱，但启动代码把“检查光盘”设为 0（静态）。

### 3.9 英雄无敌 II（`heroes2/`）
- 文件 `homm2demo.zip`，21,848,903 字节，[来源](https://www.gamepressure.com/download/heroes-of-might-and-magic-ii-the-succession-wars-demo/z71400b)
  SHA-256 `12048c8b03875c81e69534a3813aaf6340975e77b762dc1b79a4ff5514240e3c`
- 授权：`license.txt`：“Feel free to give copies of this demonstration version … to your friends, as long as you don't sell it.”
- 解开后运行 `H2DEMOW.EXE`。只有一张地图 Broken Alliance。按 F4 切全屏，要 DirectX 3。
- **程序直接依赖 `WING32.DLL`，包里没有**，Win98 SE 多半也没有（没找到确切资料）。先装 `_runtime/wing10.exe`（微软 WinG 1.0）。

### 3.10 傲世三国（`fate-of-the-dragon/`）
- 文件 `fatedemo.zip`，67,637,319 字节，[来源](https://www.gamepressure.com/download/three-kingdoms-fate-of-the-dragon-mp-demo/z9108)
  SHA-256 `c492a5e22b4cb14bd768a20e72219a724c8dcdba5a97c54ec275e32d1f92dd48`
- 授权：[GameSpot](https://www.gamespot.com/articles/fate-of-the-dragon-demo-available/1100-2668599/) 报道过 Eidos 发布这个演示版（只看到搜索摘要）；包内没有许可文字。
- 要求：奔腾 II 233、32 MB 内存、2 MB 显卡、DirectX 7.0（先装 `_runtime/DX7Aeng.exe`）、16 位色。readme 说只支持 555 格式的显卡颜色会错；我们的 S3 是 565。
- 四个单人关，两张联机/遭遇战地图。主程序是 `sanguo.exe`。安装界面可选简体中文，但包里只有英文的文字数据。

### 3.11 极品飞车 III、II（`nfs3/`、`nfs2/`）
- 文件 `nfs3demo.zip`，17,251,623 字节，[来源](https://www.gamepressure.com/download/need-for-speed-iii-hot-pursuit-demo/z9140ca)
  SHA-256 `f06e7a630f528d3f3b664fec37144f7a6f46cf0d8a1645e68b4943c7ada160c4`
- 文件 `nfs2demo.exe`，16,892,928 字节，[来源](https://www.classicdosgames.com/files/games/electronicarts/nfs2demo.exe)
  SHA-256 `b73ed58f8a3d36f733fceba70192137f01654fa75e10827c7c4be7f63ff0e6d9`
- 授权：III 的 readme 写着 “Final Demo: Sept 1st 1998”，没有再分发条款（包内 `license.txt` 只管微软的运行库）。II 包内没有任何说明，[RGB](https://www.classicdosgames.com/game/Need_for_Speed_II.html) 列为可自由分发的演示版。
- III：软件渲染固定 320×240，内存至少 16 MB。每次随机决定比赛方式、对手强弱和天气，**所以不能直接拿来比帧率**。运行一次安装程序，让它选中软件渲染。
- II：解开后运行 `nfsw.exe`。

### 3.12 工人物语 IV（`settlers4/`）
- 文件 `thesettlers4_demo.exe`，99,940,199 字节，[来源](https://www.gamepressure.com/download/the-settlers-iv-demo/z61b3)
  SHA-256 `0293dd06a2070cd46defe2f89086355fb517107c54f2a8ccdfa33656f8751e87`
- 授权：来源页标为 “Free and legal download”，日期 2001-04-20；包内没有许可文字。
- 程序会检查 MMX、DirectX 7 和 16 位色桌面（静态）。显示只用 DirectDraw，有软件绘制路径（静态）。

### 3.13 博德之门（`baldurs-gate/`）
- 文件 `bg1demo.zip`，34,293,914 字节，[来源](https://www.gamepressure.com/download/baldurs-gate-demo/z014227)
  SHA-256 `0a63aaea3034a4c7ae73daf61dcb0a8fe3aae177304c785626e1593cb0d70280`
- 授权：`ReadMe.txt` 允许 “for your personal noncommercial home entertainment use and to give to friends and acquaintances on a no cost noncommercial basis”。程序文件是 1998-05 的；外层 ZIP 是 2022 年重新打的。
- 要求：奔腾 100、16 MB 内存、2 MB 显存、DirectX 5。readme 专门列了 **S3 显卡**的显示问题，说新驱动可以解决。
- 不能操作，自动巡游，适合重复测量；程序里有 FPS 显示的字串（静态）。

### 3.14 MDK（`mdk/`）
- 文件 `mdkpcw95.exe`，7,792,830 字节，[来源](https://www.classicdosgames.com/files/games/shiny/mdkpcw95.exe)
  SHA-256 `d956519ac0d5c2ebf8f73f9be18a8b479f63147ca6fef5e59c62b9dc47f1b59f`
- 授权：`LEGAL.TXT`：“You are authorized to make and use copies of the Playable Internet Demo.”
- `MDKDEM95.EXE`（Win95）和 `MDKDEMO.EXE`（DOS）。要求：奔腾 60、16 MB 内存、14 MB 硬盘。
- 菜单 Options → Performance 测本机的速度，并与几台参考机器比较。

### 3.15 开源：OpenTTD 与 Freeciv（`openttd/`、`freeciv/`）
- 文件 `openttd-1.4.4-windows-win9x.zip`，6,630,915 字节，[来源](https://cdn.openttd.org/openttd-releases/1.4.4/openttd-1.4.4-windows-win9x.zip)
  SHA-256 `2dcb77cbff841d6674860a3242e098b6094b41c22a03626aec2e257d2959a362`
- 文件 `openttd-1.0.5-windows-win9x.zip`，4,486,423 字节，[来源](https://cdn.openttd.org/openttd-releases/1.0.5/openttd-1.0.5-windows-win9x.zip)
  SHA-256 `32e6005e10fe7af22cd4c987b8654f72c9c107e19c5b8373cb13740bf40c3069`
- 文件 `opengfx-0.4.7-all.zip`，3,471,843 字节，[来源](https://cdn.openttd.org/opengfx-releases/0.4.7/opengfx-0.4.7-all.zip)
  SHA-256 `10032c683f98b4d378c0651118a4858ae6d3f0a5059302dc3f96bfbfcdc67241`
- 文件 `Freeciv-2.1.11-win32-win32-setup.exe`，9,143,342 字节，[来源](https://files.freeciv.org/packages/windows/Freeciv-2.1.11-win32-win32-setup.exe)
  SHA-256 `61a1bfb8c5823dabbc1f4ac3daa4b6af6709d43c88cc82a4f19fbe7fbe61aa8f`
- 文件 `Freeciv-2.0.10-win32-win32-setup.exe`，5,376,352 字节，[来源](https://files.freeciv.org/packages/windows/Freeciv-2.0.10-win32-win32-setup.exe)
  SHA-256 `9d175d42eae8e79d72fb30cccbc652029010ef457aad93f3c16f82677d63fdb0`
- OpenTTD 官方出过 Win9x 版，到 1.8.0 为止。把 OpenGFX 的 `opengfx-0.4.7` 目录放进 `baseset\`，就不需要原版图形。
- OpenTTD 测速：`openttd -s null -m null -v null:ticks=5000 -g 存档.sav`，不画图，只把同一个存档往前推 5000 步，记总时间（`ticks` 参数在 1.4.4 源码里确认过）。
- Freeciv 的 README：“aims to be mostly rule-compatible with Civilization II”，安装包里有 `civ2` 规则集。NSIS 安装包可以用 7-Zip 解开。
- Freeciv 测速：`civserver.exe` 是独立的命令行程序，`set mapseed`、`set gameseed` 固定随机数，`set aifill` 补满电脑玩家。全自动对局的 `set timeout -1` 可能只有调试编译才有，没有确认。
- 两个 Freeciv 版本都没有官方的 Win98 支持声明。查过 2.1.11 和 OpenTTD 1.4.4 的导入表，没有发现 Win98 缺少的函数（对照表不完整）。

## 4. 附带的小游戏和运行库

| 游戏 | 要点 | 授权依据 |
|---|---|---|
| 辐射 演示（`fallout/`） | DirectX 3，奔腾 90，16 MB；ZIP 就是普通目录，运行 `Falldemo.exe`；一分钟没有操作会自动重来 | 条文（同博德之门那段文字） |
| 地下城守护者 演示（`dungeon-keeper/`） | DirectX 3，奔腾 75，16 MB，软件渲染；运行 `SETUP.BAT` 解包，再运行 `KEEPER95.EXE` | 演示：“promotional purposes only … may not be sold or rented” |
| 百战天虫 2 演示（`worms2/`） | DirectX 3，奔腾 120；InstallShield 5；限时一关，两人轮流 | 条文：“Team17 permit authority to redistribute this demo as long as the original files remain intact and unchanged.” |
| 铁路大亨 II：第二世纪 演示（`railroad-tycoon-2/`） | 单个安装程序，内容无法静态查看；安装数据里的程序名是 “The Second Century Demo” | 演示，**证据最弱**：只有来源页的说法和这个名字 |
| 主题医院 演示（`theme-hospital/`） | 486DX2-66，8 MB；DOS 和 Win95 程序都有；ZIP 就是普通目录 | 演示；文件来自开源重制项目 CorsixTH 的网站 |
| 古墓丽影 II 演示两个（`tomb-raider-2/`） | DirectX 5，可选 256 色软件渲染；自解压 ZIP；程序里有“请插入光盘”的文字，会不会触发要上机看 | 演示（[RGB](https://www.classicdosgames.com/game/Tomb_Raider_II.html)） |
| 三国志武将争霸 1、2（`sango-fighter/`） | DOS，VGA，几乎不吃处理器；1 代另有中文版 | 声明：权利人 Super Fighter Team 在官网免费提供（[1 代](https://www.superfighter.com/sango/dos/index.html)、[2 代](https://www.superfighter.com/sango2/index.html)） |
| 运行库（`_runtime/`） | 微软 DirectX 7.0a、WinG 1.0 | 只能配合需要它的程序使用 |

- 文件 `falldemo.zip`，20,529,953 字节，[来源](https://www.gamepressure.com/download/fallout-demo/z114075)
  SHA-256 `5e3a6af80c8e68b93ecf161bf5670b6a8aa3ca69ee5534b9ef97fbd9c403bc74`
- 文件 `dkdemo.zip`，13,035,898 字节，[来源](https://www.dosgamesarchive.com/download/dungeon-keeper)
  SHA-256 `93391d18bb1cf3552a89a920c7a2880345f94e7ddd9882063b488f1cbb91f736`
- 文件 `Worms2Demo10OctA.zip`，10,384,762 字节，[来源](https://www.classicdosgames.com/files/games/team17/Worms2Demo10OctA.zip)
  SHA-256 `ea83187b3cf1e8fbbab747cdd0cc5e25accdc83d84a51e6c709ab2db8680a638`
- 文件 `rt2scdemo.zip`，53,058,409 字节，[来源](https://www.gamepressure.com/download/railroad-tycoon-ii-the-second-century-demo/zd14888)
  SHA-256 `ee8655eebe8e29573c92ff112d3a3c5713ce353838d65cf7a17770879aa652a7`
- 文件 `Demo.zip`，12,878,920 字节，[来源](https://th.corsix.org/Demo.zip)
  SHA-256 `d6b79b6f76e91413ecbf552a397e283e124a223263491cb08f803ae0b660f897`
- 文件 `tr2demo1.exe`，3,624,960 字节，[来源](https://www.classicdosgames.com/files/games/eidos/tr2demo1.exe)
  SHA-256 `8c73266fd5b7a350354ae654fff41156f24bec7b734e0ada95c99bb5f40f4dd9`
- 文件 `tr2demo2.exe`，3,781,120 字节，[来源](https://www.classicdosgames.com/files/games/eidos/tr2demo2.exe)
  SHA-256 `7dfa3e85e8302323c5673be3490fe54933478735a46ce472bae3d6fbe5e2470f`
- 文件 `Sango_Fighter.zip`，1,816,162 字节，[来源](https://www.superfighter.com/downloads/Sango_Fighter.zip)
  SHA-256 `8ab161e9b27a11b5c3050657575b28224c5e5689a2f272922b6fc76bf99a434f`
- 文件 `Sango_Fighter_2.zip`，15,779,791 字节，[来源](https://www.superfighter.com/downloads/Sango_Fighter_2.zip)
  SHA-256 `c6f8e594ee45bb369327d6cf1c6ad67d6dd0deb9be93e5524bb755918493c397`
- 文件 `sango_fighter-chinese.zip`，1,635,872 字节，[来源](https://www.classicdosgames.com/files/games/panda/sango_fighter-chinese.zip)
  SHA-256 `fa4229ac5591e29a54fff399ab1df7013ed885bbd755e7b21527130afef6ffc9`
- 文件 `DX7Aeng.exe`，6,340,040 字节，[来源](https://www.classicdosgames.com/files/utilities/DX7Aeng.exe)
  SHA-256 `564de93dcc50691480332e2ccb5565908760b295faa70f8c68854f69dad87189`
- 文件 `wing10.exe`，856,034 字节，[来源](https://www.classicdosgames.com/files/utilities/wing10.exe)
  SHA-256 `f67a73df1ede7bf23c079b1328203ccbf1f5cb0c455b9df8ca3a73dec0828b65`

## 5. 找回的旧文件（主机重启时丢失的那批）

- 文件 `web-halflife-v56-r3.zip`，51,827,571 字节，[来源](https://github.com/amanetize/wasmr/releases/download/game-files/web-halflife-v56-r3.zip)
  SHA-256 `0c01f41af9dc72ac4026488465a0d736882922de08eb96efe3c54ec87b28e784`
- 文件 `Tribes_1.11_Noxwizard.zip`，86,401,168 字节，[来源](https://raw.githubusercontent.com/shaykbake/Tribes/main/Installations/1.11/Tribes%201.11%20by%20Noxwizard.zip)
  SHA-256 `3b176fb391805b3a1a63c41360cfc4ac7c55836ebe352789c8fe2a4e79ea1e1e`
- 文件 `Tribes_1.41_Plasmatic.7z`，95,283,768 字节，[来源](https://raw.githubusercontent.com/shaykbake/Tribes/main/Installations/1.41/Tribes%201.41%20Original%20by%20Plasmatic.7z)
  SHA-256 `4df9ae2d5b081b443606dc7444274c44d8965b0a8eb9db8140e97009752ee2b9`
- 文件 `TribesDemo.exe`，26,160,757 字节，[来源](https://raw.githubusercontent.com/shaykbake/Tribes/main/Installations/TribesDemo.exe)
  SHA-256 `fc849b2b883451c408f43c2c9c4274ce8daef9852eb1c55143bc9b05645c3a62`
- 文件 `mtm.zip`，9,468,466 字节，[来源](https://github.com/amanetize/wasmr/releases/download/game-files/mtm.zip)
  SHA-256 `840ada6e54984ea8813177b3e32504f983d26ae6ad46e72ee9be8fa6d52f9c4d`
- 文件 `mtmtrial.exe`，12,229,632 字节，[来源](https://www.classicdosgames.com/files/games/terminalreality/mtmtrial.exe)
  SHA-256 `fa7cf83157412e7cb5dc9a7d8afa3cab49962dc253b485af54a579adf6724b38`
- 文件 `h3demo.exe`，98,265,058 字节，[来源](https://raw.githubusercontent.com/GeorgeK1ng/heroes3demo/main/h3demo.exe)
  SHA-256 `83cbb6319386d6deba65273f53a60395fda8cce74cc24177b2ac3560ded9c315`
- 文件 `c3.zip`，18,243,448 字节，[来源](https://github.com/amanetize/wasmr/releases/download/game-files/c3.zip)
  SHA-256 `d610055bdb88accf36a5f7ea34a491d6071d0bc4f88d2e3579cbb582014b33a4`
- 文件 `OP2Demo.zip`，28,735,592 字节，[来源](https://github.com/amanetize/wasmr/releases/download/game-files/OP2Demo.zip)
  SHA-256 `55c5dc172b4d53717b506b3bad08069169fc2f4db16c315a24d551f5328dc2eb`
- 文件 `gta24.zip`，9,531,378 字节，[来源](https://www.classicdosgames.com/files/games/dmadesign/gta24.zip)
  SHA-256 `76f1e1da5c898f755597b86357c4d77b7447cb483673a23d10d34f40cfe03ec9`
- 文件 `gta8.zip`，5,662,741 字节，[来源](https://www.classicdosgames.com/files/games/dmadesign/gta8.zip)
  SHA-256 `c0762cc4e94a83bb5c495acaaea8e20b37b83331624e38f51b2bfacd4f4d920d`
- **半条命 Uplink**：这个包是给浏览器里的 Wine 用的，游戏在 `home/username/.wine/drive_c/Sierra/Half-LifeUplink/`，只取这一层。授权依据：演示（Valve 1999-02 发行的免费独立演示）；包是 GitHub 上别人打的。
- **Tribes**：1.11 和 1.41 两个是社区打的包（1.11 里有 2004 年的 `TribesHook.dll`），`TribesDemo.exe` 是原版演示。笔记里没写以前用的是哪一个，读数对不上时先查版本。授权依据：声明（Hi-Rez 2015-10-30 宣布全系列免费，见 [PC Gamer](https://www.pcgamer.com/hi-rez-makes-previous-tribes-games-free)）；包内的 `EULA.txt` 仍是旧条款。
- **怪物卡车**：`mtm.zip` 是装好的目录，`mtmtrial.exe` 是微软原版试玩安装程序，带微软的试玩许可。授权依据：演示。
- **英雄无敌 III**：`h3demo.exe` 是 1999 年的原版安装程序（InstallShield 5），要 DirectX 6.1、800×600×16。授权依据：演示；3DO 的许可只写了可以使用，没写可以再分发。
- **凯撒大帝 III、Outpost 2**：装好的目录，解开就能用。授权依据：演示（都是 Sierra 当年发行的）；包是 GitHub 上别人打的，里面没有看到再分发条款。
- **GTA**：和以前一样是官方 DOS 演示版；`gta24` 是 24 位色版，`gta8` 是 8 位色版。授权依据：演示（[RGB](https://www.classicdosgames.com/game/Grand_Theft_Auto.html)）。Rockstar 曾免费发放过完整版，后来撤下，没有去找。

## 6. 没有合法免费版的，以及用户要自己带什么

- **文明 2**：版权在 2004/05 年归了 Take-Two，之后没有数字重发，[GOG 上还只是愿望单](https://www.gog.com/dreamlist/game/sid-meier-s-civilization-ii)。SourceForge 有个条目写着 “free re-release”，没有权利人出处，不可信。
  **要带：1996 年最初的 Windows 版光盘**，在别的电脑上读出文件。按 [Apolyton 论坛的说法](https://apolyton.net/forum/civilization-series/civilization-i-and-civilization-ii/160507-play-civ-2-without-using-the-cd-rom)，最初的版本把光盘上的 `Kings` 和 `Video` 目录拷进游戏目录就不用插盘，只是没有音乐（音乐是 CD 音轨）。后来的多人黄金版和《时间的考验》会查光盘，要改程序才能免盘，我们不这样做。（未验证。）
- **仙剑奇侠传 1**：DOS 版 2020-12-01 在方块游戏上限时免费领过（[IT之家](https://www.ithome.com/0/522/294.htm)），活动已结束。
  **要带：[Steam 版](https://store.steampowered.com/app/1546570/)**。商品页写明包含 98 柔情篇和 DOS 版两个版本。把 DOS 版的文件拷进我们的机器，应该能在真 DOS 下直接运行，不需要 SDLPal。（未验证。）
  SDLPal 是 GPLv3，README 写明 “does **NOT** include any code or data files from the original game”，并建议去 Steam 买原版取数据。它列出的平台是现代 Windows、Linux、macOS、Android 和 iOS，没有 Win98；搬过来要另花工夫，不建议。
- **大富翁 4、轩辕剑系列**：都在 Steam 上卖（例如[大富翁 4](https://store.steampowered.com/app/2059810/)），没有找到免费版。
- **金庸群侠传、剑侠情缘**：没有找到权利人的免费声明。开源的 kys-cpp 用的是 DOS 版素材，授权不清，没有下载。
- **红色警戒 2**：不在 EA 的免费名单里，也没找到官方演示版（CNCNZ 和 cnc-comm 的下载区只有补丁和工具）。
- **命令与征服 1**：EA 已宣布免费，但能找到的是光盘镜像，要光驱，所以没有下载。

## 7. 已知存在但没拿到的

archive.org 和 DiscMaster 从本机连不上（直连超时，代理只放行 GitHub、Google 等少数域名），没有绕过；FilePlanet、Softpedia 拒绝自动下载。因此这几个官方演示版没有拿到：**横扫千军（Total Annihilation）**、**盟军敢死队**、工人物语 III。网络通了以后先补横扫千军，它是当时最吃处理器的即时战略游戏之一。

## 8. 装进机器的通用办法

1. 普通目录和自解压 ZIP：在主机上用 `7z x` 解开，写进第二块盘，在 Win98 里直接运行。
2. 安装程序：把那个 EXE 写进第二块盘，在 Win98 里双击。
3. ISO：在主机上解成目录再写进第二块盘，Win98 自己不能挂载 ISO。
4. DirectX：98 SE 自带 6.1a。第 10、12 项要先装 7.0a；第 3、4 项的盘上带着 7.0，安装程序里是可选项。
5. 每个游戏都从干净的磁盘镜像副本开始装，免得 DirectX 或 DLL 互相影响。
6. 帧率算数之前，先把画面和参考画面核对一遍。

## 9. 来源站点有多可信

- [RGB Classic Games](https://www.classicdosgames.com/about.html) 和 [DOS Games Archive](https://www.dosgamesarchive.com/about)：都声明只放可以合法分发的软件（shareware、freeware、演示版）。
- [gamepressure](https://www.gamepressure.com/download/)：标注 “Free and legal download”，但会重新打包，没写原始出处，可信度低一级。英雄无敌 II、傲世三国、辐射、博德之门、铁路大亨 II、极品飞车 III、工人物语 IV 来自这里。它的下载地址会过期，所以上面给的是页面地址。
- [OldUnreal](https://www.oldunreal.com/)、[OpenTTD](https://cdn.openttd.org/)、[Freeciv](https://files.freeciv.org/)、[Super Fighter Team](https://www.superfighter.com/)：权利人、项目自己或得到批准的站点。
- [CNCNZ](https://cncnz.com/)、[DOS Days](https://www.dosdays.co.uk/topics/Games/game_alpha.php)、[CorsixTH](https://th.corsix.org/)，以及 GitHub 上的 amanetize/wasmr、GeorgeK1ng/heroes3demo、shaykbake/Tribes：爱好者站点。

重新核对全部 46 个文件（大小、SHA-256，ZIP、7z 和 RAR 还检查包内校验和）：`python3 -I -B .build/lab/dl_games/_tools/verify.py`。2026-12-24 的结果：0 个问题。
