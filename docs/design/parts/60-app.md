#part app|附录|使用、源码与数据|ev|使用与构建、源码结构、改动清单、跑过的程序、资料来源

## 使用与构建 {use}
!data cmds
构建使用 Vivado 2025.2。时钟在布线之后按实际余量选定，脚本拒绝发布有任何建立、保持或脉宽违例的位流。

## 源码结构 {tree}
!data tree tree|仓库目录
处理器核 40,219 行 SystemVerilog（其中 8,383 行是两个生成的表），平台自有部分 9,410 行，移植的 S3、芯片组与 HDMI 部分 16,046 行 [仓库]；为 s34i 的统计，不含 zSST。

## 全部改动 {changes}
按所属部分排列。每条给出原状、改动、效果与出处；不同条目的效果口径不同，不能相加。
!data changes

## 跑过的程序 {programs}
!data games

## 资料来源 {sources}
- 结构参数：`rtl/`、`soc/`、`soc/vendor/`；表下的“来源”给出文件与行号，对应 vd15（提交 967a40e）；仲裁器、时钟约束和声音采样三处对应 vd18（提交 609c1a6）。处理器核与 2D 部分的行号查对于 vd9；此后只有 `rtl/sys_unit.sv` 因 V86 返回的修正移动了几行。
- 资源与时序：`.build/vd18/fpga/out_pc_soc/` 下的 Vivado 报告，摘要在 `release/vd18/`。
- 测量：`docs/RESULTS.md`、`docs/results-more.json`、`docs/WIN98-NOTES.md`；原始输出在 `.build/lab/board/res64/` 与 `.build/lab/voodoo/`。
- 与同期处理器的比较：`docs/research/cpu2000.md`，列出每个公开成绩的网址与核对程度。
- 开源部分：zSST（Voodoo 核）、Bochs BIOS、PC 芯片组与 OPL3 核；zSST 的来源与修改记录见 `soc/vendor/zsst/SOURCE.txt`。
- 对照用资料：Intel 软件开发手册；Bochs 的源码，用于 V86 返回这类手册与实际行为不一致之处。
