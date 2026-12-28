# Third-party parts / 第三方部分

The project itself is released under the [MIT licence](LICENSE). The parts below are not ours, or are derived from the work of others; they keep the licence and the notices in their files. What a file says in its header takes precedence over this table.

项目自身以 MIT 许可证发布。下列部分来自他人或由他人的作品改进而来，保留各自的许可证和声明；以文件头为准。

| Part | Where | Origin | Licence |
|---|---|---|---|
| 3D accelerator (zSST) | `soc/vendor/zsst/` | [nand2mario/zSST](https://github.com/nand2mario/zSST), changes in [SOURCE.txt](soc/vendor/zsst/SOURCE.txt) | Apache-2.0 |
| PC chipset: DMA, PIC, PIT, PS/2, RTC, Sound Blaster | `soc/vendor/pc_chipset/` | ao486 by Aleksander Osman, MiSTer port by Alexey Melnikov | BSD style, see the file headers |
| PS/2 device model | `soc/vendor/pc_chipset/common/ps2_device.v` | MiSTer | no licence in the file |
| OPL3 synthesiser | `soc/vendor/pc_chipset/sound/opl3/` | opl3_fpga by Greg Taylor | LGPL-3.0-or-later |
| Asynchronous FIFO of the OPL3 | `soc/vendor/pc_chipset/sound/opl3/afifo.v` | ETH10G by Gisselquist Technology | GPL-3.0 |
| HDMI packets | `soc/vendor/hdmi/hdl_util/` | [hdl-util/hdmi](https://github.com/hdl-util/hdmi) | MIT |
| DVI encoder, serialiser | `soc/vendor/hdmi/dvi_encoder.v`, `asyn_rst_syn.v`, `serializer_10_to_1.v` | Xilinx example code; ALIENTEK board examples | see the file headers |
| VGA/S3 adapter | `soc/vendor/s3/` | ported and extended here | no notice in the files |
| System BIOS | `soc/firmware/boot0*.rom` | Bochs BIOS, changed by `patch_bios_pci.py` | LGPL |
| Video BIOS | `soc/firmware/64V1506.ROM` | S3 Incorporated | proprietary, belongs to its owner |

A bitstream made from this tree contains all of these parts.

Not in the repository: operating systems, games, application programs, the 3dfx driver and SPEC software. The benchmark programs in `benches/` are open stand-ins; they are not the programs or the inputs of SPEC. Screenshots of games and operating systems belong to their owners. Windows, StarCraft, Voodoo and other names are trademarks of their owners; this project is not connected with them.
