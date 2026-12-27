# vd9：164.4 MHz

- 代码：提交 `d5358124f7482b6135edfc41f7e3e1b785808a27`（分支 `claude-perf`）；Vivado 2025.2，器件 xcku5p-ffvb676-2-i。
- 时序 `[时序报告]`：建立余量 +0.021 ns，保持余量 +0.005 ns，脉宽余量 +0.000 ns，430923 个端点中失败 0 个。
- 资源：LUT 185251 (85.38 %)，触发器 107379 (24.75 %)，块 RAM 402 (83.75 %)，URAM 64 (100.00 %)，DSP 252 (13.82 %)。
- 位流 SHA-256：`0052af38e51892228c635fc0c4761d39c63cc9273bc016cc795d52448be15408`（文件不在 git 里）。
- 比 s34i 多一块 3D 显卡：3dfx Voodoo Graphics（开源 zSST，PCI 0:3.0，100 MHz，4 MB 帧缓冲＋4 MB 纹理，在 DDR4 里），填充通路重做过。Windows 98 里要装 3dfx 的官方驱动；`./ku5 start` 用的盘已经装好。
- 另外修了第 24 号原版缺陷（投递异常途中再出错一律变成 #DF），复位键现在同时清显卡队列的两侧。
- 已知：半透明的四边形（例如半条命的生命值图标）对角线上有一条亮一倍的斜线，两个三角形都画了公共边；修正已写好（`soc/vendor/zsst/fbi/sst1_spans.sv`），等下一个位流。
- 板上验收（2026-12-27）：见 [../../docs/WIN98-NOTES.md](../../docs/WIN98-NOTES.md) 3.10。
- 性能与缺陷修复：[../../docs/RESULTS.md](../../docs/RESULTS.md)。

## 使用

```sh
./ku5 start --bit vd9        # 只写 FPGA 的 SRAM，断电即失效；不动板上闪存
./ku5 stop
```

退回原版：下载 `ku5p-x86/fpga/out_pc_soc/ku5p_x86_pc_soc.bit`（v6.4，未改动）。磁盘镜像各版通用；4 MB 显存会让 Windows 的显示设置里多出 32 位色和更高分辨率，退回原版前先切回 800×600 16 位色。
