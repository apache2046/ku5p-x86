# 应用程序基准：恢复记录（2026-12-24）

主机重启清空了草稿目录，`WIN98-NOTES.md` 7.2 的程序、素材和参考结果随之丢失。本文记录它们从哪里重新取得、怎样重新生成、怎样核对。
**本次没有启动过镜像，恢复后的程序都还没有运行过**（不允许用板子和虚拟机）；下面的“一致”都是与 2026-12-22 第一次制作时留下的记录逐项比较的结果。

- 数据：`.build/lab/dl_apps/<名>/`：`dl` 下载原件，`x` 解包，`put` 可直接复制到 D: 的目录；`_tools` 脚本，`_ref` 参考文本和截图，`_meta` 清单（每个文件的网址、大小、SHA-256）。不在 git 里。
- 镜像：`python3 tools/lab/board/mkapps.py` → `.build/lab/board/img/apps.img`。
- 全部重做（约 1 分钟，已下载的不再下载）：`python3 -B .build/lab/dl_apps/_tools/all.py`。连做两次，227 个文件逐字节相同。
- 脚本来自第一次工作的会话记录，按顺序重放了其中的全部修改，只改了路径。
- 下载内容从不在本机执行：不运行 `configure`、makefile、安装程序；只调用已安装的 MinGW GCC 16.2.0、NASM 3.02、ffmpeg 9.1（版本与第一次相同）。

## 1. 状态

| 目录（D:） | 内容 | 状态 |
|---|---|---|
| WINAMP | Winamp 2.95＋《Hustle》 | 恢复。安装包哈希一致；7-Zip 不认识这个早期 NSIS 2 格式，用自己写的 `nsis2b.py` 当数据解包（安装包自带的 CRC 正确），得到 140 个文件，数量和文件名与当时安装出来的一致（内容当时没有留哈希）；三个 INI 按记录恢复，大小一致 |
| MPLAYER | MPlayer 1.0pre8-3.4.2＋三个片段 | 恢复，哈希一致 |
| MPEG2DEC | mpeg2dec 0.4.0b | 重新编译：大小、指令数都与第一次相同 |
| XVID | Xvid 1.0.3 的测试、解码、编码程序 | 重新编译：大小相同，MMX 指令数 25,054 相同 |
| LAME | LAME 3.93.1 | 重新编译：大小、指令数相同 |
| CRAFTY | Crafty 17.14 | 重新编译：大小、指令数相同 |
| PRIME95 | gwnum 31.7 的 x87 代码＋自己的外壳 `P95TEST.EXE` | 重新编译：有大小记录的中间版本可以做出同样大小；最终版（多了构造函数调用）没有大小记录 |
| VDUB | VirtualDub-MPEG2 1.6.19 | 恢复，哈希一致 |
| DOSBENCH | MMX Speed Test 1.1（DOS） | 恢复，哈希一致；同包里的其他程序没有许可说明，没有解包 |
| ZSNES | ZSNES-Legacy 1.51.1（DOS）＋GothicVania | 恢复，哈希一致；`ZSNES.CFG` 没有留底，重写成只含 6 行的短文件（程序自己把缺少的行补成默认值，见其源码 `cfg.psr`、`parsegen.cpp`） |
| SECOND | Second Reality | 恢复，`SECOND.EXE` 的 MD5 一致 |
| OMNISCNT | Omniscent（4 KB 演示） | 恢复，哈希一致 |
| WMP、SAVERS | Win98 自带的播放器和 OpenGL 屏保，只有批处理和片段 | 恢复；`lab.img` 里有所需的系统文件 |
| DXDEMO | Diablo 计时演示的录像和存档 | 恢复，取自与 `lab.img` 里程序相同的提交 080011e。`lab.img` 原来**缺这个目录**；`D:\DIABLO\spawn.mpq` 与官方发布逐字节相同 |

片段：`BBBVCD.MPG`、`BBB.M4V`、`HUSTLE.MP3` 的 MD5 与第一次一致。另有独立核对：用本机 ffmpeg 解码恢复的片段，按 MPlayer 的格式写出逐帧 MD5，
得到的文件 CRC32 正好是参考值 `cf901ff3`（VCDS）和 `766d7c18`（DXS）（`chk_mplayer.py`）。

**没有找到或没有恢复**：
- 单独的参考截图（QEMU）：从会话记录里找回 21 张，多数是缩小的拼图，在 `_ref/pictures/`；需要逐像素比较时要重新录制。
- `ZSNES.CFG` 的原件（见上）；Xvid、mpeg2dec、MPlayer 的逐帧 MD5 清单原件（只有它们的 CRC32）。
- 3DBench、PC Player Benchmark、Chris's 3D Benchmark：没有许可证明，等用户决定，没有放入。
- 本机只能访问 GitHub；试过的 archive.org、download.mersenne.ca、files.scene.org、roylongbottom.org.uk 都不通，所以没有与作者网站上的原件比较。

## 2. 来源、SHA-256、许可证

“一致”指与第一次下载时记录的 SHA-256 相同；源码包由 GitHub 现场打包，以提交号为准（包内注明的提交号已核对）。

| 文件 | 来源（GitHub） | 字节 | SHA-256 | 许可证 |
|---|---|---|---|---|
| winamp295.exe | pfahlr/winamp-releases@ebf98e4 `releases/` | 2,478,784 | `ef1423999cbefd4f2a3a98acee2b194a4260268cb4517abda9f12963e866b7e5` 一致 | Nullsoft 免费软件：个人或内部使用，**不得再分发**（安装包内的协议；镜像站的说明里没有许可信息） |
| mplayer.exe | atlemarkeng/Delphi-Mplayer@9a9b4d7 | 8,031,232 | `f5ac5a1e17e5dc059c6bdb1e13dd53b76679c5b64e2e85ff4ceb6c778a30488e` 一致 | GPL v2 |
| vdub1619_mpeg2.zip | cwuensch/VideoToolset@7ebbde4 `Install/VirtualDub/` | 977,109 | `52803bd0812ca1586c8917699caa0e1bcb1cf3f43019e9f4107a612948cf9a0a` 一致 | GPL v2 |
| mpeg2dec 源码 | aholtzma/mpeg2dec 标签 v0.4.0b（d2128d0） | 471,524 | `1db103a78238b8586f1deb34ed313efa0af174d6f83110adb57e2021ed4e17d1` | GPL v2 |
| Xvid 源码 | Distrotech/xvidcore 标签 release-1_0_3（75fcbbb） | 561,756 | `7dc78f4c52812328042b9c6fb805aa9f3455318b14168a624b26e5952689f325` | GPL v2 |
| LAME 源码 | rbrito/deprecated-lame-mirror 标签 RELEASE__3_93_1（a00cd71） | 1,047,691 | `5c8e0c4a4da018b7ba78643e5118fc06c1d5b868b5d04893746c5f36251626c4` | LGPL v2 |
| Crafty 源码 | lazydroid/crafty-chess@39c13ce | 359,016 | `1f7ce3f9797d9681d0fe5beca1f2670ee9bab59c87d9bfbff58e05285ce33f7d` | 作者 R. Hyatt：仅限个人使用，保留声明（`NOTICE.TXT`） |
| Prime95 源码（59 个文件） | primesearch/Prime95@027cb13 | 3,489,551 | 逐个与该提交的 git 对象号核对，清单在 `_meta/manifest.json` | 免费软件，“按原样”提供（`LICENSE.TXT`） |
| Second Reality（83 个文件） | mtuomi/SecondReality@5ac51c6 | 2,563,565 | 同上 | Unlicense（公有领域） |
| zsnes1511dos.zip | Leofnunes/ZSNES-Legacy 发布 v1.51.1 | 977,098 | `c5c660c59bfc563aae35569c2e08ebbc8b3ebea76fc1d68c9d28a8aeff20ff7b` 一致 | GPL v2 |
| gothicvania.sfc | donth77/snes-homebrew 发布 v1.0.0 | 524,288 | `11d32045c69839309490676fe2dd46e3385806f79c8dad279c2d1f4ffa6027df` 一致 | 代码 MIT，美术 CC0 |
| dosbench.zip | user-attachments/files/21093233（PhilsComputerLab 的测试包） | 14,270,491 | `fb7fbc7e6a0509f545c40ba80b4a875442fe6e2d1ee5d72df3cbe53549238ef1` 一致 | 只取 Roy Longbottom 的 MMXSPEED（据上次的记录，作者在自己的网站上公开提供；包内无许可文本）和 ZSNES 用的 CWSDPMI（C. W. Sandmann，免费） |
| OMNISCENT_DEMO.zip | user-attachments/files/16945847 | 4,270 | `ab28d3b55e6a1116ce8afe22abe8a80408b99708d7b4b0884041215afd405975` 一致 | 1997 年公开发布的演示作品，无许可文本 |
| big_buck_bunny.mp4 | mediaelement/mediaelement-files@4d21a04 | 5,510,872 | `543a4ad9fef4c9e0004ec9482cb7225c2574b0f889291e8270b1c4d61dbc1ab8` 一致 | CC BY 3.0，© 2008 Blender Foundation / www.bigbuckbunny.org |
| hustle.mp3 | cjthomas-opensource/mcmusic-kevin-macleod@22cb68a | 1,930,388 | `b18d5793ec2d177e47d36f5e6d559d7ad17cdd302595a9359e906e16ebaa38a6` 一致 | CC BY 3.0，Kevin MacLeod（incompetech.com） |
| demo_0.dmo | diasurgical/devilutionX@080011e `test/fixtures/timedemo/WarriorLevel1to2/` | 79,012 | `1c414e1bce2828b74a59dc18290d393578920c715eed1bc951836ed3985a9050` | Sustainable Use License 1.0（非商业或个人使用） |
| spawn_0.sv | 同上 | 574,799 | `7a16077788921e9866f8762b76133d68fb973ae9183a488d96f399aed051cd43` | 同上 |
| demo_0_reference_spawn_0.sv | 同上 | 574,799 | `78c0708ab632c23abfdd5ed75d633aafcf2777c6738dd300e38a170ca6c95597` | 同上 |
| spawn.mpq | diasurgical/devilutionx-assets 发布 v5 | 25,448,219 | `64427cd7c1ba904eaa2e0031c16a6b136d0ecef9abc888c5ff8344b459356e38` 与 `lab.img` 一致 | 暴雪的 Diablo 共享版数据 |

含 Winamp、Crafty 和 Windows 的镜像只能自己用，不要公开发布。

重新生成的文件（`put`）：

| 文件 | 字节 | SHA-256 |
|---|---|---|
| `MPEG2DEC.EXE` | 134,656 | `98d5f8d7e9bc99efee67537b6c6434f4eff0ab8603a7c51616e12d5e876c36a6` |
| `XVBENCH.EXE` | 368,128 | `cab35d3aad8e306704acadb64784025bb6b69419843a2be6366a210246502fb3` |
| `XVDEC.EXE` | 346,624 | `ac275bcae4325a9efea8f9fc82efdd83969e5c8bb8e814c49ce298038d7212f5` |
| `XVENC.EXE` | 407,040 | `bb52a06f03308552e2b0ba92d9dac0c1175a75be14cafb7554a7fcffbe586b3e` |
| `LAME.EXE` | 275,456 | `86ad946bf805e1092a9b9fe3494f7dd4c9e7a132aab4070493029d8e2fb93251` |
| `CRAFTY.EXE` | 577,536 | `60dd04192d106f2fba2de94fdf4c61ed526f10f0a171260a8712577a33c1fede` |
| `P95TEST.EXE` | 1,318,912 | `4d3f067b5747fcba61792e9b86d17cf1ec493206d6c643fdfd9bf75c8ec5ddef` |
| `GO.EXE` | 8,192 | `734f6fb33f34226a2880be055e790ed809587e97bb1f66a119d8ce39b3305d34` |
| `SECOND.EXE` | 1,562,784 | `15630a2ba458f74412edf23e4dcee3531ab74498947bf7446c692b71f817df08` |
| `BBBVCD.MPG` | 6,960,380 | `4becdcbe807a48f72f3c5f2a71c11e0f669b354f3ac67635c8ca03650aa0b702` |
| `BBBDX.AVI` | 4,694,370 | `d5c7859e3027c1070653cf6bfbb3f989778c5be5cc1de6bf5401f00cb0fd7a64` |
| `BBB.M4V` | 3,982,331 | `4cfdc7fcf76ee4241d826bca737e07cc06a2e3aee513646797046db83f83df38` |
| `BBB25.YUV` | 3,801,600 | `b13d86b1baefbc78e73ecb6a6fd7d8c33b7988ed86eeea3982f7498717ce3074` |
| `HUST20.WAV` | 3,528,044 | `6480e3bd9749a4ca08da424237b6c9841bd62d6dd0fb8d866bb15c8420c5bb6e` |

程序的 PE 时间戳固定为 0，断言里的源文件路径映射成第一次的路径，所以重编译得到同样的文件。只链接 Win98 自己的 `MSVCRT.DLL`；导入函数已对照 `lab.img` 里的 DLL，没有缺少的。

## 3. 镜像 `apps.img`

- `lab.img` 的克隆（`lab.img` 前后 SHA-256 相同）。为腾地方去掉 `PAL`、`WAR2`；`WAR1`、`BENCH`、`DIABLO`、`ERA`、`ERAG`、`BW`、`RA95` 都在。加入上表 15 个目录和 `D:\APPS.BAT`，剩 58 MB。
- 227 个文件全部回读比较；另用独立的 FAT 读取程序核对 SHA-256，`fsck_msdos -n` 没有错误。
- 跑完全部应用会写出约 100 MB 的 WAV 和 AVI，放不下。镜像里有三个批处理与 `put` 不同：`WINAMP\WADEC.BAT`、`MPLAYER\BENCH.BAT`、`VDUB\RUN.BAT` 写完校验和就删掉输出文件。要留下输出文件，用 `put` 里的原件。
- `mkapps.py` 同时把参考校验和写到 `.build/lab/apps/<名>/ref/{mmx,nommx}_*`，`board/apps2.py` 从那里读。

上板：`fullboard.py` 的 `apps` 部分还写着已丢失的镜像 `n23181726` 和 `../bat/APPS.BAT`，要改成 `'apps': ('apps', [], [('apps2.py', tag)])`；`diablo` 部分也可以改用 `apps`（`lab.img` 没有 `DXDEMO`）。
也可以手工：`start.py <位流> --image img/apps.img --fresh`，再 `apps2.py <标签>`。

## 4. 启动命令与预期结果

时间是笔记和 `RESULTS.md` 里的板上数字（`[板]`）。校验和是 QEMU 有 MMX 时的 CRC32，完整的表（含无 MMX）在 `mkapps.py` 的 `REF`。

| 命令 | 正确性 | 时间：v6.4 / s23d |
|---|---|---|
| `D:\APPS.BAT`（无人值守，前十项全部） | `apps2.py` 比较 32 个校验和；预期 30 个一致，另两个是 Xvid 的 XB7、XB8（已知，末位统计数字） | |
| `D:\WINAMP\WADEC.BAT` | WAV `6594c278` | 29.0 / 21.2 s |
| `D:\MPLAYER\BENCH.BAT` | `MP3.WAV` `bb9ac51f`（无 MMX `221bbd24`） | 三项合计 100 / 50 s（10 秒一档） |
| `D:\MPLAYER\MD5.BAT` | `MD5.LOG`：VCD `1d3b7c02`，DX、DXM `be188754`，VCDS `cf901ff3`，DXS `766d7c18`，VCDM `bd3430cd` | 331 / 231 s |
| `D:\MPEG2DEC\RUN.BAT` | YUV `4e2ad7d5`，YUVC `bf24971b`，RGB16 `91dd698c`，RGB32 `4bc50f62`，RGB16C `88404b8c` | 49.3 / 29.2 s |
| `D:\LAME\RUN.BAT` | H128 `c88d34a9`，HV4 `a27ed12b`，HDEC `c2e34a1d` | 86.4 / 49.7 s |
| `D:\XVID\RUN.BAT` | XB0 `61334a14`（其中两行 `ERROR` 是预期的），ENCA `7858b008`，ENCC `cc362865`，ENCQ `24597fe6`，YUVA `f058fd50` | 271 / 200 s |
| `D:\CRAFTY\RUN.BAT` | `Total nodes: 58581811` | 673.6 / 395.4 s |
| `D:\PRIME95\RUN.BAT` | `17 runs, 0 errors`；SELFTEST `f2564f38`，LL `3864e073` | v6.4 崩溃 / 391 s |
| `D:\DOSBENCH\MMX.BAT` | `MMXSPEED\MMXRES.TXT` 末列依次：ff0000ff×2，00000020×2，efffff00×2，ffffffff×2，fff0f0ff×2，ffffffff | s11：por 565 MB/s |
| `D:\VDUB\RUN.BAT` | F1 `16beaf93`，F2 `faf892cb`，F3 `cd5d5f18` | – / 60 s |
| `d:\diablo\devilutionx.exe --data-dir d:\diablo --config-dir d:\dxdemo --save-dir d:\dxdemo --demo 0 --timedemo` | `D:\DIABLO\STDERR.TXT`：4853 帧，“Same outcome as initial run” | 576.9 / 363.4 s |
| `D:\WINAMP\WAPLAY.BAT`、`WAAVS.BAT` | 60 秒后自己关闭；AVS 需要 MMX | s11：AVS 14.1 fps |
| `D:\MPLAYER\PLAY.BAT` | 画面（软件 OpenGL，各 60 帧） | |
| `D:\WMP\PLAYVCD.BAT` | 40 秒后自己关闭；播放中按 Alt+V、T 看丢帧 | s11：25 fps，0 丢帧 |
| `D:\ZSNES\GAME.BAT`、`GAMENMMX.BAT` | 左下角 60/60；回车开始，Esc 退出 | s11：60/60 |
| `D:\SAVERS\SAVERS.BAT` | 五个屏保各 60 秒，看画面 | s13f：18.4～30.5 fps |
| 纯 DOS：`CD \SECOND`、`SECOND` | 看画面：8 秒，右方向键（无声），回车，3 秒，回车；约 9 分钟，Esc 跳过一段 | |
| 纯 DOS 或 DOS 窗口：`CD \OMNISCNT`、`OMNISCNT` | 看画面，Esc 退出 | |

进纯 DOS：Ctrl+Esc，1.5 秒，U，3 秒，M，1 秒，回车，25 秒。

## 5. 要点

- QEMU 的时间没有意义，只有校验和可用；QEMU 的 `FSIN` 类指令只有双精度，LAME 和 MP3 解码在正确的硬件上末位仍可能不同（s11、s21 实测一致）。
- MPlayer 的 `MD5.BAT` 必须带 `-noslices`，否则 B 帧的校验取自旧内存。
- MMX 版与 C 版的校验和本来就不同；XVBENCH 的 `quant_mpeg_intra`、`quant_mpeg_inter` 两行 `ERROR` 是 MMX 版的预期值（源码注释里有真机输出）。
- 在 Windows 里 Winamp 第一次启动会弹用户信息框；批处理先写 `C:\WINDOWS\WINAMP.INI` 避免。
- 为了与以前的板上时间可比，每个程序都用它最后一次编译时的辅助文件状态和参数（`w98m0.c`、`w98p0.c` 是较早的状态），不要“统一”它们。
- 旧素材 `BBBDX.AVI` 有两个版本：最终版 4,694,370 字节（每帧一个 slice）；4,696,222 字节的是被替换的第一版。
