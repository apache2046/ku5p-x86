# KU5P x86 PC

English | [中文](README.zh-CN.md)　·　[Project page](https://apache2046.github.io/ku5p-x86/en/)　·　[Technical report (Chinese)](https://apache2046.github.io/ku5p-x86/#top)

[![Windows XP desktop, taken from the HDMI output of the board](docs/img/winxp.webp)](https://apache2046.github.io/ku5p-x86/en/)

A PC inside a single FPGA. The out-of-order x86 processor, the chipset, an S3 2D adapter and a 3dfx Voodoo 3D accelerator are all logic in one Kintex UltraScale+ `xcku5p-ffvb676-2-i` on the ALIENTEK ATK-KU5 board. It runs unmodified Windows 98 SE, Windows 2000 SP4, Windows XP SP3 and Linux, and the games and programs of that time.

This is the second generation (branch `main`, release vd18). The first one, v6.4, is on branch [`v1`](https://github.com/apache2046/ku5p-x86/tree/v1).

| | |
|---|---|
| Processor | three-wide out-of-order i686 with 80-bit x87 and MMX, 64-entry reorder buffer, 64 + 128 KB L1, 1 MB L2 |
| Clocks | 169.0 MHz processor and platform, 125 MHz 3D, 250 MHz memory side; all timing met after routing |
| Platform | i440FX/PIIX3 class: 128 MB of memory, IDE disk and CD-ROM, SB16 and OPL3, HDMI 720p60, gigabit Ethernet, microSD |
| Graphics | S3 Trio64V+ compatible, 4 MB; 3dfx Voodoo Graphics compatible, 4 + 4 MB |
| Area | 169,508 LUTs (78.1 %), 420.5 block RAMs, 64 UltraRAMs, 267 DSPs |

## Compared with other open-source x86 PCs on FPGAs

To our knowledge the fastest one that has been published. Phil's DOS benchmark pack, 320×200, frames a second:

| | this project | [z86_pc 0.2](https://github.com/nand2mario/z86_pc) | [ao486 TetriumDX](https://github.com/ZbuntowanyKamulec/ao486_TetriumDX_MiSTer) | [open486](https://github.com/open486/open486_fpga) |
|---|--:|--:|--:|--:|
| 3DBench 1.0c | **370.9** | 154.7 | 110.7 | 95.6 |
| PC Player Benchmark | **134.1** | 61.8 | 22.6 | 22.8 |
| Doom demo3, maximum detail | **197.1** | 90.0 | 50.6 | 50.4 |
| Quake demo1 | **94.6** | 37.8 | 16.5 | 17.0 |

Ours were measured with release vd15 at 166.7 MHz. The figures of the other projects are from their own pages (28 December 2026), not measured again; devices and conditions differ. The out-of-order processor, a 2D engine and a Voodoo share one FPGA without an ARM core. z86 is the closest relative, and its out-of-order core was public first. Conditions, sources and what others do better: [peers.md](docs/research/peers.md) (Chinese).

## Speed

Measured on the board, against v6.4 on the same board at 160 MHz (geometric means):

| Work | Speed ratio |
|---|--:|
| Applications (6 and 7 programs; includes MMX and 32-bit disk access) | 2.12–2.40 |
| SPEC95-class programs (12 open stand-ins) | 1.62 |
| DOS games (13 tests) | 1.61 |
| StarCraft battle replays (2) | 1.42–1.49 |
| of which the clock | 1.04 |

Compared with published results of real machines it is as fast as a Pentium II of about 250 to 450 MHz, depending on the program ([sources](docs/research/cpu2000.md), Chinese). With the Voodoo: Half-Life: Uplink 50.6 fps, Unreal 30.0 fps, Unreal Tournament 14.2 fps, all at 640×480.

## Try it without a board

Needs Verilator and Python 3.

```sh
git clone https://github.com/apache2046/ku5p-x86.git
cd ku5p-x86
python3 tools/lab/setup.py      # Python environment (unicorn, numpy, pillow)
make regress                    # lint, module tests, directed and random programs
```

## Start it on the board

Ready bitstreams are in the [releases](https://github.com/apache2046/ku5p-x86/releases). They are for the ALIENTEK ATK-KU5 with `xcku5p-ffvb676-2-i` only: other boards have other pins. The repository has no operating systems, games or 3dfx driver; disk images are made from your own installation media.

```sh
curl -L -o release/vd18/ku5p_x86_pc_soc.bit https://github.com/apache2046/ku5p-x86/releases/download/vd18/ku5p_x86_pc_soc.bit
./ku5 start                     # loads the bitstream over JTAG, serves disk, keyboard and mouse over Ethernet, starts Windows 98
./ku5 start --image xp          # another disk image
./ku5 card                      # disks from a microSD card; with the bitstream in the flash memory the board starts without a computer
```

The host side is written for macOS and needs `openFPGALoader`.

## Build from source

With Vivado 2025.2:

```sh
cd fpga
vivado -mode batch -source regen_ddr4_2025.tcl      # the DDR4 controller, from the settings in ddr4_0.xci
vivado -mode batch -source build_ku5p_pc.tcl        # the PC, 160 MHz by default; some hours, about 18 GB of memory
```

The 169.0 MHz of the release come from the best of several placements (`tools/lab/sim/build.py`, `trials.py`). These scripts were written for the author's environment; a complete build on another machine has not been tried yet.

## Where things are

| Directory | |
|---|---|
| `rtl/` | the processor core (SystemVerilog) |
| `soc/` | the PC around it: memory, disk, network, both graphics cards, sound, BIOS |
| `fpga/` | constraints and Vivado scripts |
| `sim/`, `tests/` | test benches; `tests/mutants.json` puts every repaired defect back in to check that the tests find it |
| `tools/` | host side: `ku5_server.py`, HDMI capture, board tests |
| `docs/` | project page and report, [results](docs/RESULTS.md), [working notes](docs/WIN98-NOTES.md) (Chinese) |

## Licence

[MIT](LICENSE) for the files written here, the processor core among them. The PC also contains parts under the GPL 3.0 (S3 adapter, shell of the Voodoo card), so the whole PC and its bitstreams are passed on under the [GPL 3.0](LICENSES/GPL-3.0.txt). Origins and licences of all parts: [THIRD_PARTY.md](THIRD_PARTY.md).
