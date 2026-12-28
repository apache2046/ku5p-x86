# vd15：166.7 MHz

- 代码：提交 `967a40ecc45c261c0b85424ef4de43e9c2b9339a`（分支 `claude-perf`）；Vivado 2025.2，器件 xcku5p-ffvb676-2-i。
- 时序 `[时序报告]`：建立余量 +0.025 ns，保持余量 +0.011 ns，脉宽余量 +0.000 ns，383209 个端点中失败 0 个。
- 资源：LUT 169816 (78.27 %)，触发器 90164 (20.78 %)，块 RAM 420.5 (87.60 %)，URAM 64 (100.00 %)，DSP 267 (14.64 %)。
- 位流 SHA-256：`173e97ac735cc6e4124dcbbaaa3b1a65a2c4cae1865daf358ff0644ab088468e`（文件不在 git 里，从 [Releases](https://github.com/apache2046/ku5p-x86/releases/tag/vd15) 下载）。
- vd14 的同一份网表，按更紧的时钟重新布局布线：166.7 MHz（vd14 是 164.4）。各项快约 1.3 % [板]：半条命 Uplink 50.6 帧/秒（不等垂直同步），Unreal 30.2 / 29.8，UT 14.2，Tribes 约 40，Diablo 定时演示 14.3，Quake II 23.6，Crafty 15.1 万节点/秒。
- 板上完整验收（2026-12-27～28）：GDI 5,100 次绘图零错误，8 种显示模式颜色逐像素精确，磁盘拷贝零差异，14 个 SPEC95 类程序和 Prime95 自检通过，DOS 游戏、StarCraft、红色警报、Diablo、应用程序、Windows 游戏的画面都看过。
- 已知：先跑 Need for Speed 再跑 Monster Truck Madness，后者只有 22～23 帧/秒，或者不出来；vd13、vd14 也一样，是 Windows 98 里 DOS 窗口继续接收定时器中断造成的（不出来的原因没有查明）。重启 Windows 后正常（41.5 帧/秒）。
- 性能与缺陷修复：[../../docs/RESULTS.md](../../docs/RESULTS.md)。

## 使用

```sh
./ku5 start --bit vd15        # 只写 FPGA 的 SRAM，断电即失效；不动板上闪存
./ku5 stop
```

退回原版：下载 `ku5p-x86/fpga/out_pc_soc/ku5p_x86_pc_soc.bit`（v6.4，未改动）。磁盘镜像各版通用；4 MB 显存会让 Windows 的显示设置里多出 32 位色和更高分辨率，退回原版前先切回 800×600 16 位色。
