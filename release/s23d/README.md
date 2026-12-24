# s23d：164.4 MHz

- 代码：提交 `6ae25c77b8b886c115e5dd70232c430359bfd790`（分支 `claude-perf`）；工具 Vivado 2025.2，器件 xcku5p-ffvb676-2-i。
- 时序：建立余量 0.000 ns，保持余量 0.000 ns，失败端点 0（`timing_summary.txt`）；资源见 `route_util.rpt`。
- 位流 SHA-256：`64f850a6c498d863a11d93bc1ed34bd5e5eabfa2933b401315d8368683e9e1eb`
- 性能与缺陷修复：[../../docs/RESULTS.md](../../docs/RESULTS.md)。

## 使用

```sh
./ku5 start --bit s23d        # 只写 FPGA 的 SRAM，断电即失效；不动板上闪存
./ku5 stop
```

退回原版：下载 `ku5p-x86/fpga/out_pc_soc/ku5p_x86_pc_soc.bit`（v6.4，未改动）。
磁盘镜像两版通用；4 MB 显存会让 Win98 的显示设置里多出 32 位色和更高分辨率，退回原版前请先切回 800×600 16 位色。
