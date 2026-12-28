# Third-party parts / 第三方部分

The files written for this project (the processor core in `rtl/`, the platform in `soc/` outside of `soc/vendor/` except where a file says otherwise, tools, tests, documents) are released under the [MIT licence](LICENSE). The parts below come from others or were developed from their work and keep their licences.

**Some of them are under the GNU GPL, version 3: the S3 adapter, the shell of the Voodoo card and a FIFO of the OPL3. The PC as a whole, and every bitstream made from it, can therefore only be passed on under the terms of the [GPL 3.0](LICENSES/GPL-3.0.txt).** The processor core alone does not contain them. The same is true for branch `v1`, whose files do not say it.

为本项目写的文件（`rtl/` 里的处理器核、`soc/` 里除 `soc/vendor/` 和另有注明者以外的平台部分、工具、测试、文档）以 MIT 许可证发布。下列部分来自他人或由他人的作品改进而来，保留各自的许可证。

**其中 S3 显卡、Voodoo 卡的外壳和 OPL3 的一个 FIFO 是 GPL 第 3 版，所以整机以及由它生成的位流只能按 [GPL 3.0](LICENSES/GPL-3.0.txt) 的条款分发。** 单独的处理器核不含这些部分。分支 `v1` 也是如此，那里的文件没有注明。

| Part | Where | Origin | Licence |
|---|---|---|---|
| 3D accelerator (zSST) | `soc/vendor/zsst/` | [nand2mario/zSST](https://github.com/nand2mario/zSST), with the patches of kr260-pc; our changes in [SOURCE.txt](soc/vendor/zsst/SOURCE.txt) | Apache-2.0 |
| PC chipset: DMA, PIC, PIT, PS/2, RTC, Sound Blaster | `soc/vendor/pc_chipset/` | ao486 by Aleksander Osman, MiSTer port by Alexey Melnikov | BSD style, see the file headers |
| PS/2 device model | `soc/vendor/pc_chipset/common/ps2_device.v` | MiSTer | no licence in the file |
| OPL3 synthesiser | `soc/vendor/pc_chipset/sound/opl3/` | opl3_fpga by Greg Taylor | LGPL-3.0-or-later |
| Asynchronous FIFO of the OPL3 | `soc/vendor/pc_chipset/sound/opl3/afifo.v` | ETH10G by Gisselquist Technology | GPL-3.0 |
| HDMI packets | `soc/vendor/hdmi/hdl_util/` | [hdl-util/hdmi](https://github.com/hdl-util/hdmi) | MIT |
| DVI encoder, serialiser | `soc/vendor/hdmi/dvi_encoder.v`, `asyn_rst_syn.v`, `serializer_10_to_1.v` | Xilinx example code; ALIENTEK board examples | see the file headers |
| EGA/VGA and S3 Trio64V+ adapter | `soc/vendor/s3/` | [the-parts-bin/kr260-pc](https://github.com/the-parts-bin/kr260-pc), changed and extended here | GPL-3.0-or-later |
| Shell of the Voodoo card | `soc/voodoo/voodoo_card.sv`, `sim/ut/voodoo_card_tb.sv` | kr260-pc, changed here | GPL-3.0-or-later |
| System BIOS | `soc/firmware/boot0*.rom` | Bochs BIOS, changed by `patch_bios_pci.py` | LGPL |
| Video BIOS | `soc/firmware/64V1506.ROM` | S3 Incorporated | proprietary, belongs to its owner |

A bitstream made from this tree contains all of these parts.

Not in the repository: operating systems, games, application programs, the 3dfx driver and SPEC software. The benchmark programs in `benches/` are open stand-ins; they are not the programs or the inputs of SPEC. Screenshots of games and operating systems belong to their owners. Windows, StarCraft, Voodoo and other names are trademarks of their owners; this project is not connected with them.
