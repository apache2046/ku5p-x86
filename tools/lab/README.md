# tools/lab: helper scripts of the optimisation work

Copies of the scripts used from the scratch directory. Constants at the top name absolute directories: `S` (scratch directory: checkpoints `ck/`, disk images `board/img/`, worktrees `v/`), `W` (this tree).
Adjust them before use elsewhere. Started as `python -B <script> …`; findings and how they were used: `docs/WIN98-NOTES.md`.

## Board: start Windows, keyboard and mouse, pictures, games, benchmarks (`board/`)

| File | What it does |
|---|---|
| `after.py` | after.py <fullboard arguments>...: waits until no other fullboard.py runs, then starts it (the board can do one thing at a time) |
| `alive.py` | alive.py [n]: is the CPU of the board going on? retired instructions, clocks, flushes and program counters over n seconds (JTAG) |
| `ana.py` |  |
| `apps2.py` | apps2.py <tag>: runs D:\APPS.BAT (Winamp, MPlayer, mpeg2dec, LAME, Xvid, Crafty, Prime95, MMX speed test, VirtualDub), waits for its log, reads the result files from the guest's disk and compares every checksum with the reference  |
| `appsrun.py` | appsrun.py: open a DOS box and start all applications that write checksums, one after another |
| `audlvl.py` | audlvl.py <seconds> [label]: level of the samples that go to HDMI (peak of one picture's time, about every 60 ms): time course in dBFS |
| `bcap.py` | bcap.py <out.npy> <seconds> <decx> <decy>: capture the board's screen as fast as possible (RGB565, decimated), all frames of the most common size |
| `bd.py` | bd.py — thin client for the KU5 UDP server's web API (keys, mouse, screenshots) |
| `boardq.py` | boardq.py <fullboard arguments>...: queue for the board: waits until neither after.py nor fullboard.py runs and it has the lock, then starts fullboard.py (the board can do one thing at a time) |
| `bootloop.py` | bootloop.py <tag> <n> [timeout s]: reset the PC (JTAG) n times without configuring the FPGA; time until the desktop is there; a picture, the registers and the server's log when it is not |
| `clk.py` | clk.py <png> <x> <y> [double]: click at a screen position, photograph |
| `cpugames.py` | cpugames.py <tag>: the Windows games that are limited by the processor, measured so that versions can be compared: Half-Life Uplink: timedemo ku1 four times, the game's own result from its console log (-condebug); Tribes: the same |
| `crashtime.py` | crashtime.py <command> <max seconds>: start a command in the DOS box; when does the crash message appear, or the prompt come back? (looks at the picture) |
| `csmap.py` | csmap.py <n>: which code segments does the CPU spend its time in? selector, base, EIP of n samples |
| `ddb.py` | ddb.py <n>: the same on the board |
| `demover.py` | demover.py <tag> [doom,heretic,hexen,strife]: pictures of the DOS games on the board against the complete reference sequences (QEMU); a DOS box is open |
| `deskwait.py` | deskwait.py [max_s]: wait until the board shows the 800x600 desktop (teal), then 5 s more |
| `dgcmp.py` | dgcmp.py <tag> [reference tag]: results of dosgames.py side by side (realtics: smaller is better; fps: larger is better) |
| `diskspeed.py` | diskspeed.py <file on the guest>: DOS prompt copies the file to NUL; my server's log gives the rate |
| `dos.py` | dos.py <png> <wait_s> <cmd> [<cmd> ...]: type commands into the open DOS box, wait after each, photograph the text area (found by its black background, x2) |
| `dosbox.py` | dosbox.py: start programs on the board with a check on the picture (keys sent to a desktop that is not ready are lost), and marks that tell a new result file from an old one open_box(b): a DOS box with the prompt D:\>; start_prog( |
| `dosgames.py` | dosgames.py <tag>: the DOS games of D:\ERAG\RUNG.BAT (Doom, Heretic, Hexen, Strife, Quake); results res64/<tag>_dg.txt, host times of the display modes in res64/<tag>_dg_times.txt |
| `dospix.py` | dospix.py <tag>: the demos of Doom, Heretic, Hexen and Strife are recorded on the board and every distinct picture is compared pixel by pixel with the complete recording from QEMU (vid/explain.py): identical / rows or pixels of ne |
| `down.py` | down.py: close the DOS box and shut Windows down cleanly; wait for the 'safe to turn off' screen |
| `endrun.py` | endrun.py <tag>: ends my running fullboard.py for this tag together with the script it is running (the board itself stays as it is) |
| `era_run.py` | era_run.py <tag> [max_s]: run D:\ERA\RUNALL.BAT in a DOS box on the board, wait for the end, photograph the result table |
| `film.py` | film.py <key> <seconds> [interval]: hold a key and take pictures meanwhile: how many are different, sheet of them in sheet.png |
| `firstcheck.py` | firstcheck.py <tag>: the first checks of a new bitstream: GDICHK (random GDI operations against a DIB, pixel by pixel) in several modes, VGAWR (clocks per write through the window at A0000h). Results: res64/<tag>_gdi*.txt, res64/< |
| `flip60.py` | flip60.py [hold ms]: FLIPCHK.EXE (in D:\) from an open DOS prompt; screenshots as fast as possible; every one is identified by the numbers drawn into it and compared pixel by pixel |
| `flipboard.py` | flipboard.py <tag> [hold ms]: run FLIPCHK.EXE on the board, take screenshots all the time, fetch its log; every screenshot is matched exactly against the two pictures of every mode; then the sequence of pictures shown is compared  |
| `flipwatch.py` | flipwatch.py <seconds>: when does the picture change (mode and picture number of FLIPCHK) |
| `flipwhy.py` | flipwhy.py: the screenshots of flip60.py that differ from their picture: is every pixel that of picture 0, picture 1 or not drawn yet (black / previous mode)? |
| `fpsq.py` | fpsq.py <seconds> [label]: frame rate and the main counters on one line |
| `fsbox.py` | fsbox.py <tag> [rounds]: DOS boxes on the full screen: open two boxes, switch each to the full screen, switch between them, back to windows; the text of the full screens is compared with the VGA font (any glyph that is not in the  |
| `fullboard.py` | fullboard.py <bit> <tag> [parts]: the whole set of board tests for a bitstream, unattended. Every part starts Windows from a fresh copy of its image. Log: res64/<tag>_full.txt (one block per part, with the number of late answers o |
| `gamet.py` | gamet.py <name> <start wait s> <fps seconds> <shots> <command> [keys before measuring ...]: start a program from the DOS box, press keys (kk syntax), measure unique frames, take pictures -> S/apps/_shots/<name>_<i>.png and a sheet |
| `getd.py` | getd.py <file on D:> <local file>: copy a file of the running guest (through the server, only the blocks that are needed) |
| `gfile.py` | gfile.py <file on D:>... [--to dir] [--ls dir]: files of the running guest's D: through my UDP server (image plus what the guest has written), reading only the blocks that are needed. As a module: Guest().read('ERAG/ALLRES.TXT') - |
| `gkey.py` | gkey.py <action>...: actions in a running program: Key+Key \| seconds \| =text (\n = Enter) \| @x,y (click) \| @@x,y (double click) \| !x,y (move only) \| snap:<name> |
| `gplay.py` | gplay.py <name> <fps seconds> <shots> <action>...: like gkey.py (start command as '=cd \dir\nprog\n'), then measure unique frames and photograph; sheet gsheet.png: board above, reference below |
| `gtamodes.py` | gtamodes.py: GTA (running, 800x600x32 chosen): frame rate in the display modes of its F11 menu |
| `gtawalk.py` | gtawalk.py: GTA (running, 640x480x32 shown): frame rate in its four display modes while the player walks up and down the street (every frame is different then) |
| `hang.py` | hang.py <n> <cmd...>: boot is done; start the program in a DOS box and watch the retired-instruction counter; report a hang with the X-ray |
| `hist.py` | hist.py <seconds> [bin bits]: histogram of the retired program counters (samples without a retirement left out) |
| `hostip.py` | hostip.py: this computer's address on the network that leads to the board (switch or direct cable) |
| `kbirq.py` | kbirq.py <n>: press Escape n times; which interrupts does the CPU take meanwhile? (JTAG bank with the last four vectors, polled) |
| `kk.py` | kk.py <png> <key+key> ...: press key combinations (a number = pause in seconds), then photograph the screen |
| `ku2.py` |  |
| `linkwatch.py` | linkwatch.py <seconds>: state of the USB network port, of the start script and of the server, once a second when it changes |
| `look.py` | look.py <n> <interval s>: a few pictures of the running program on one sheet |
| `mass.py` | mass.py <tag> [windows] [--nav \| --restart]: 200v200 battle, FPS/PMU in 5 s windows from the first battle frame. --nav: from the episode screen; --restart: from inside the running battle (F10, End Mission, Restart); default: map a |
| `mkbat.py` | mkbat.py <name.bat> <line> ...: write a batch file on D: through the open DOS box (COPY CON) and start it |
| `modeboard.py` | modeboard.py <tag>: run MODECHK.EXE on the board, capture every mode, fetch its log from the disk and verify all pictures exactly |
| `netup.py` | netup.py check\|on\|off: direct cable to the board on the USB network port, without touching any other network. The host gets an address in a small range of its own (192.168.246.1/30). The board's address is fixed in its bitstream ( |
| `oldrun.py` | oldrun.py <image name without ending> <file on D:>...: files of a finished run: image plus overlay (.cow), read without a server. As a module: Old(name).read(path) |
| `opendos.py` | opendos.py: open a DOS box by Start / Run and check on the picture that it is there (window or full screen) |
| `ovl60.py` | ovl60.py [hold ms]: DDPROBE.EXE (overlays) from the open DOS prompt; screenshots all the time (frames/ovl60), log resapps/PROBE.TXT |
| `ovlnum.py` | ovlnum.py: every screenshot of ovl60.py that shows an overlay: position, size and colours against the formula (RGB565 as grabbed) |
| `ovlsheet.py` | ovlsheet.py: the different pictures of the last overlay run, by size; one sheet; summary of the log for the streams modes |
| `pcs.py` | pcs.py <samples>: flush breakdown and a histogram of retired PCs (JTAG samples) |
| `pcw.py` | pcw.py: raw telemetry words, a few samples (which word is the PC) |
| `pcx2.py` | pcx2.py <dir a> <dir b>: the three sets of Quake screenshots of two runs against each other |
| `pcxall.py` | pcxall.py <tag>: copy the Quake screenshots (QSHOT) from the board's disk and compare every pixel with those of QEMU |
| `pcxcmp.py` | pcxcmp.py <refdir> <testdir>: compare PCX screenshots pixel by pixel (palette applied) |
| `peek.py` | peek.py <file on D:> ...: copy files from the running guest's D: (through my server, only the needed blocks) to resapps/ and show their end |
| `picheck.py` | picheck.py: the files Super PI wrote on the running guest's D:, their digits against pi computed on the host (Machin's formula with Python integers) |
| `pidig.py` | pidig.py: pi_data.txt of Super PI from the board against pi of the host (Chudnovsky series, binary splitting) |
| `pimon.py` | pimon.py <n> <seconds>: run RUNPI <n> on the board; every few seconds MIPS / IPC (JTAG) and the disk requests of my server |
| `pipc.py` | pipc.py <n> <seconds>: RUNPI <n>; every 5 s: flushes by kind and the most frequent PCs (JTAG) |
| `probe.py` | probe.py <seconds>: run DDPROBE.EXE on the board, wait for the desktop, fetch its log |
| `prof.py` | prof.py <seconds> <out.npy> [n blocks]: statistical profile of the running machine: samples by JTAG (last retired linear address, CPL, halted), as fast as the cable allows; prints the share of the modules and of the hottest 64-byt |
| `pull.py` | pull.py <out.img>: read the whole disk (image + overlay) from my running UDP server and store it as a flat image |
| `pullres.py` | pullres.py: read the board's disk through my server and compare the results of the applications with the QEMU references (checksums) |
| `q2match.py` | q2match.py <tag> [seconds]: Quake II timedemo at 640x480 on the board: every captured picture against the complete reference sequence from QEMU (vid/ref/q2demo640.npy); a DOS window is open |
| `report.py` | report.py <reference tag> <tag>...: all board results of some versions side by side, read from the raw result files (nothing typed in by hand): markdown table, change against the reference in percent speed (times and realtics: old |
| `resp.py` | resp.py [n]: time from Ctrl+Esc until the start menu is on the screen, and from Escape until it is gone |
| `rosstage.py` | rosstage.py [LOG [--wait SECONDS]]: how far has ReactOS come? Its messages on COM1 (server_run.log, tb_pc_soc, QEMU) against the stages of a good start; without LOG: the list |
| `run.py` |  |
| `rung.py` | rung.py <tag> <dir on D:> <batch> <result file> [max_s] [still_s]: run a batch file of D: in a DOS box, wait until the 800x600 screen has not changed for still_s seconds, fetch the result file (res64/<tag>_<batch>.txt) |
| `savers.py` | savers.py <name>...: OpenGL screen savers from the DOS prompt in D:\SAVERS: 14 s each, frame rate over 7 s, two pictures each -> sheet.png |
| `sc.py` | sc.py — screen-checked StarCraft control on the board. sc.py load <index> \| sc.py state \| sc.py speed <u\|d> <n> |
| `sc1x.py` | sc1x.py <index> <tag> <progress> <mapx> <mapy> <seconds> [speed-down presses]: fast-forward a replay, go to 1x at a fixed game time with the camera on the fight, sample FPS |
| `scall.py` | scall.py <tag> [x16,fight,mass,prof]: all StarCraft measurements exactly as for v6.4, starting from the desktop: replays BOTA and LONG at x16, the BOTA fight at 1x (60 s), the 200 v 200 battle three times (8 windows of 5 s); pictu |
| `scend.py` | scend.py <idx> <out.png> <ref.png>: play a replay to its end on the board (x16) and compare the final, static screen with the QEMU reference |
| `scflush.py` | scflush.py <tag> <replay index> <wait s>...: StarCraft replay at x16 from the desktop or the list; after each wait 20 s of the counters: IPC, misses, causes of the flushes |
| `scmem.py` | scmem.py <tag> <replay index> <seconds>: StarCraft replay at x16, share of the time in L1D misses and in L2 misses (DDR4) every second, from the desktop |
| `scq.py` | scq.py — the board's StarCraft control (sc.py) driving a QEMU guest instead: scq.py <guest> replay <idx> <out.png> [start] |
| `screplay.py` | screplay.py <index> <tag> [mapx mapy at_fraction]... : play one replay at x16 on the board, log progress bar vs wall time and PMU samples |
| `screst.py` | screst.py: all StarCraft measurements so far: replays at x16 (seconds, mean fps and IPC) and fights at 1x |
| `scrollspd.py` | scrollspd.py <tag>: how fast the map scrolls in the 2D games whose frame rate is set by their timer: Outpost 2 (GDI) and Caesar III. From the left border the mouse stays at the right edge for a fixed time; the way of the frame in  |
| `scstart.py` | scstart.py: start StarCraft from the desktop and go to the list of saved games and replays (import and call go(), or run it) |
| `sheet.py` | sheet.py <out.png> <png>...: contact sheet, 3 per row |
| `slow.py` | slow.py <seconds>: histogram of program counters and code segment bases, interrupts per second, photographs before and after |
| `snap.py` | snap.py take <name> [--key] [--wait seconds] [--test] [--hold]: a snapshot of the running machine for the RTL simulator (SNAP.EXE has to be resident); snap.py go: a waiting machine goes on; snap.py <png>: photograph the board's screen |
| `soak.py` | soak.py <tag> <minutes>: long test: the replays BOTA and LONG at x16 again and again, from the desktop. A replay is computed again by the game itself: one wrong result of the processor and the units go other ways. So the picture a |
| `srvrestart.py` | srvrestart.py: restart my disk server with the same image and overlay (the guest keeps retrying meanwhile) |
| `start.py` | start.py <bitstream> [--image <img>] [--put <src> <dst on D:>]...: configure the board and boot Windows (it must be shut down, or its disk state is given up). With the direct cable the link goes down when the FPGA is configured: w |
| `step1.py` | step1.py <bit> <tag> [tests]: start Windows with this bitstream on a fresh copy of the image, picture of the desktop, pixel checks of the drawing engine (firstcheck.py) |
| `step2.py` | step2.py <tag> [skipdos]: DOS games (dosgames.py), then the Windows games with the same actions each time (wingames.py); from the desktop |
| `step3.py` | step3.py <bit> <tag> [game,...]: start Windows with the image that holds the Windows games, check that every game's directory and GRUN.EXE are there, then wingames.py |
| `step4.py` | step4.py <bit> <tag> [x16,fight,mass,prof]: start Windows with the image that holds StarCraft, check that it is there, then scall.py |
| `strip.py` | strip.py [n]: put pictures next to each other: strip.py out.png a.png b.png ... |
| `suite.py` | suite.py <tag> [diablo] [sc] [mass] [s3]: the board measurements in one go, starting from the desktop (or an open DOS box) |
| `swapimg.py` | swapimg.py <image> <bitstream> [nodown]: shut Windows down, let my disk server serve another image (with its own overlay), program the board, wait for the desktop |
| `text3.py` | text3.py: 3D Text started three times: which colours does it choose? |
| `typecmd.py` | typecmd.py <seconds> <command line>: type a command into the open DOS box, wait, photograph (now.png) |
| `udpmon.py` | udpmon.py <n> <s>: retries and errors of the network disk, disk activity, interrupts |
| `uplk.py` | uplk.py <tag>: the Half-Life Uplink demo with its console, started from a window of DOS; a picture every 6 s (frames/ul_<tag>_<n>.png), then Alt+Tab, cls, dir in the DOS box |
| `waitdesk.py` | waitdesk.py <max_s> : poll screenshots until the 800x600 desktop is back, print the elapsed seconds since t0 |
| `watch.py` | watch.py <dir> <count> <gap_s>: photograph the running program at regular intervals and build a contact sheet (picture check before any FPS counts) |
| `wgaudio.py` | wgaudio.py <tag> [game,...]: sound of the Windows games: level of the samples that go to HDMI at the title and in the game (idle: a constant). Uses the steps of wingames.py |
| `wgsheet.py` | wgsheet.py <tag a> <tag b> [n]: picture n (default 2) of every Windows game of two versions side by side -> wg_cmp.png |
| `wingames.py` | wingames.py <tag> [game,...]: the Windows games one after the other with the same actions every time; frame rate and counters by JTAG, a picture of every step (res64/<tag>_wg.json, frames/wg_<tag>_<game>_<n>.png). Starts from the  |
| `xr.py` | xr.py <n> <s>: the state of the CPU n times |
| `zoom.py` | zoom.py <in.png> <x> <y> <w> <h> <scale> <out.png> |

## Simulation, builds, analysis (`sim/`)

| File | What it does |
|---|---|
| `ku.py` | ku.py: helper library; every step of the work is a small script that imports this and is started with one plain command |
| `build.py` | build.py <tag> <vm> [threads] [KEY=VALUE...] [prog=SYNTH_AREA] [nosnap]: start a board build (snapshot of the work tree) in the background; log S/t/build_<tag>.log and W/.build/<tag>/vivado_build_ku5p_pc.log. Keys go into the envi |
| `bld2.py` | bld2.py <tree> <name>: both simulators of a tree at the same time: ck/<name> and reg/tb_k62_<name> |
| `snapqemu.py` | snapqemu.py [--image <disk>] [--tb <tb_ckpt>] [--new]: SNAP.EXE in Windows 98 under QEMU (Windows, DOS and DPMI programs), and from there into the RTL simulator: same instruction, same 128 MB after a test |
| `stopb.py` | stopb.py <tag>: stop my board build <tag> (its container is recognised by the working directory .build/<tag>/fpga) |
| `ckb.py` | ckb.py <source tree> <name> [verilator args]: build the checkpoint simulator ck/<name>/tb_ckpt from a source tree |
| `ckmany.py` | ckmany.py <name>=<tree>[,macro...] ...: checkpoint simulators of several trees with the probes (-DPERF_PROBE), side by side |
| `ckvar.py` | ckvar.py <tree> <jobs> <name>=<macro,macro>...: checkpoint simulators of variants of one tree, built side by side |
| `spd.py` | spd.py <insns> <jobs> <set>[,<set>] <build> [<build> ...]: same-work speed on real-program checkpoints (deterministic runs). sets: era (SPEC95-like), gam (games and Super PI), data (Win98 scenes) Work = bytes written by committed  |
| `perturb.py` | perturb.py <insns> <jobs> <scene,...> <lat,lat,...> <build>...: IPC of the same program with slightly different memory latencies: how much of a difference is chance |
| `mispl.py` | mispl.py <warm> <insns> <jobs> <scene,...> <build>...: mispredicted branches per 1000 instructions and clocks after a long warm-up; the first build is the reference |
| `refill.py` | refill.py <tree> <scene>...: histogram of the clocks between the flush by a mispredicted branch and the next dispatched micro-op, and between dispatch and resolution of the mispredicted branches |
| `tdsum.py` | tdsum.py <build with PERF_PROBE> <insns> <jobs> <scene pattern>...: one line for each scene: share of the dispatch slots in %, head-of-ROB waits, misses |
| `tdfull.py` | tdfull.py <build with PERF_PROBE> <insns> <scene>...: the complete report of the probes for some scenes |
| `sysops.py` | sysops.py <build with PERF_PROBE> <insns> <scene>...: system operations of some scenes: number per 1000 instructions, clocks each, share of the time; summary of the slots |
| `hot.py` | hot.py <build> <set/scene> [n]: basic view of where the cycles go: PCs at the ROB head by cycles, with the disassembly of the hottest |
| `hotw.py` | hotw.py <build> <scene> <warm> <insns> [n]: cycles by program counter for a chosen window, with the bytes at the hottest addresses |
| `ckdis.py` | dis.py <set/scene> <linear hex> [bytes]: disassemble code of a checkpoint (page walk through its CR3) |
| `cptr2.py` | cptr2.py <tree> <scene> <first clock> <clocks> [warm] [insns]: trace of L1D and the pipelined L2, one line per clock (compact): v/cptr2 |
| `cpview2.py` | cpview2.py <first clock offset> <clocks>: compact view of ck/h/cptr2.txt; addresses as line numbers relative to the first one of their 1 MiB region |
| `cpstat.py` | cpstat.py: ck/h/cptr2.txt: clocks at which the copy first stores into each line, states of the L1D by kind of miss, waits of more than 12 clocks |
| `missprof.py` | missprof.py <tree> <scene> <warm> <insns> [--build]: demand load misses of the L1D and misses of the L1I: program counters and address patterns (v/mprof, ck/mprof; raw data ck/h/mprof_<scene>.txt) |
| `missana.py` | missana.py <raw file of missprof.py>...: patterns of the misses: same line again, next line, constant stride for a program counter; top program counters; fetch misses that follow the line before; clocks per fetch miss |
| `cachebuild.py` | cachebuild.py <rtl dir> <bench dir (sim/ut)> <out dir>: module bench of the caches -> <out dir>/sim/obj_c2/caches |
| `cachemany2.py` | cachemany.py <tree> <clocks> <jobs> <first seed> <n>: module bench of the caches (built by regress.py --only caches) with many seeds: failures and a summary |
| `cachefind.py` | cachefind.py <tree> <clocks> <jobs> <first seed> <n>: seeds that fail |
| `cachedbg.py` | cachedbg.py <tree> <seed> <line address hex> <clocks> [lines] [first clock]: the module bench of the caches with a trace of every event for one line's set (L2) and line (L1D) |
| `cachehang.py` | cachehang.py <tree> <seed> <clocks> <first clock> <n>: the module bench of the caches, state of the L2 clock by clock |
| `fz.py` | fz.py <source tree> <tb binary> <scale> <jobs> <seed base> [categories] [sys]: random programs against Unicorn; prints the summary and the first failures |
| `ooc2.py` | ooc2.py <name> <vm> <module>[,<module>] <tree>[@<git rev>] ...: out-of-context synthesis of modules of several trees / revisions (area, estimated timing); blocks until done results: .build/ooc_<name>/fpga/{util,tim}_<module>_<i>.r |
| `ooc_bpu.py` | module synthesis of the branch predictor, 4096 and 16384 entries |
| `pathdet.py` | pathdet.py <timing report> <text in the end point> [n]: nets of the worst path to it (arrival, fan-out, delay, name) |
| `pathsum.py` | pathsum.py <report_timing -path_type summary> [n]: failing paths grouped by start and end register (indices removed) |
| `pgrp.py` | pgrp.py <timing report> [slack limit]: failing paths grouped by (module of the start, module of the end, register names without indices): number, worst slack |
| `dse.py` | dse.py <build tag>: nets that phys_opt_design worked on after the placement, grouped by register or module, with the number of times |
| `hierlut.py` | hierlut.py <hierarchical utilization report> [min LUTs]: LUTs, of these logic / LUTRAM / SRL, FFs, block RAM for every module |
| `merge16.py` | merge16.py <branch> <subject>: merge one local branch into claude-perf, lint, build both simulators (reg/tb_k62_<branch>m, ck/<branch>m) |
| `soctier2.py` | soctier2.py: whole-PC simulator from the work tree, then the SoC tier of the regression in three independent groups side by side (the long ones apart); log S/reg/soctier2.log |
| `wait4.py` | wait4.py <file> <regex> <max s>: wait until a line matches, print the last lines |
| `tscan.py` | tscan.py <regex> [max]: Bash commands of this session's transcript that match (own notes on how something was run) |
| `ra95b.py` | ra95b.py <tag> [secs]: Red Alert battle map on the board: walk through the menus, then photos and frame rate during the battle |
| `ldport.py` | ldport.py <build with PERF_PROBE> <insns> <jobs> <dir/pattern>...: how often a second load port would have something to do: loads issued per cycle, ready loads left waiting per cycle, share of cycles in which the head of the ROB w |
| `violpc.py` | violpc.py <build> <scene> <insns>: which loads cause the order violations (from the trace of flushes, if the build prints them) |
| `segstat.py` | segstat.py: private copy of the tree with a probe that prints statistics of every segment load (register, mode, null, descriptor-cache hit, same selector); runs a few scenes |
| `lines.py` | lines.py <tag> <instance substring> [n] [name\|line]: LUTs of a synthesized design grouped by the name of the signal they drive, or by RTL source line (with the text of the line) |
| `fields.py` | fields.py <tag> <regex on cell name> [n]: LUT cells grouped by the last fields of the name (indices removed) |
| `load.py` | load.py: who uses the processors? |
| `status.py` | status.py [tag]: where do all background jobs stand |
| `icp1.py` | icp1.py: experiment v/icp (copy of v/l1f): XIC: ideal probe for a fetch miss: only a modified copy in the L1D (or in its write-back buffer) takes the old way, everything else is answered at once (simulation only: looks into the ar |
| `tg1.py` | tg1.py: experiment: TAGE tables with 2^(12+x) entries -> v/tg<x>, ck/tg<x>; the extra index bits come from bits that the other index bits fold together |
| `nli1.py` | nli1.py: experiment v/nli (copy of v/l1f): XNLI: ideal next-line prefetch of the L1I: with each refill the next line of the page is installed too, at once, if the L2 has it and the L1D has no modified copy (simulation only: looks  |
| `mutrate.py` | mutrate.py <tree> <defect> <clocks> <jobs> <first seed> <n>: how many seeds of the cache bench find a planted defect |
| `dcptim.py` | dcptim.py <tag> <vm> <slack> <n>: full detail of the longest paths of a routed build: .build/tim_<tag>/fpga/paths_full.rpt (opens post_route.dcp in a Vivado of its own: about 9 GB) |
| `soctier3.py` | soctier3.py <tree>: whole-PC simulator of a tree, then the SoC tier of the regression in three independent groups side by side (the long ones apart); log S/reg/soctier3.log |
| `mshr.py` | mshr.py <raw file of missprof.py>...: load misses that are reported again for the same line within 150 clocks: the load missed under another miss and had to wait; how often, how long |
| `pgrp2.py` | pgrp2.py <timing report> [slack limit]: like pgrp.py, all groups, sorted by the number of paths, start and end shortened |
| `lmcov.py` | lmcov.py <jobs> <seeds>: how often does a load in the AGU report an exception in the clock in which a parked load reports its miss? copy v/lmcov of clk6 with a counter, random programs with many page misses |
| `lmone.py` | lmone.py <category> <seed>: one random program on the counting simulator: command line, clocks, instructions, reports of parked misses, their distance in clocks |
| `guardmem.py` | guardmem.py <context> <limit GB> <tag to stop> <max s>: stops my build <tag> when the containers of a VM need more memory than the limit; ends when only one container is left |
| `mktree.py` | mktree.py <new dir> <git tree> <rev> [script ...]: export a revision into a new directory and replay edit scripts (S/t/<name>.py <dir>) on it |
| `area.py` | area.py <tag> [<tag2>] [report]: LUT / FF / memory by module of one or two builds (opt_hier.rpt by default) |
| `getfile.py` | getfile.py <local dir> <dos path on D:> [...]: read the board's disk (image + overlay) through my server and copy files out of drive D: |
| `gdimode.py` | gdimode.py: GDICHK.EXE: optional display mode (width height bits) for the test |
| `latsens.py` | latsens.py <build> <insns> <jobs> <lat,lat,...> <set/prefix,...>: cycles for the same work (bytes written) with other DDR latencies; the first is the reference |
| `ldiff.py` | ldiff.py <tag a> <tag b> <instance substring> [n]: synthesized LUT cells by the signal they drive, difference b - a |
| `cycdiff.py` | cycdiff.py <build a> <build b> <set/scene> [insns]: first cycle in which two builds retire differently |
| `pcdiff.py` | pcdiff.py <dir/ckpt> <binA> <binB> <pc hex> [insns]: retired-PC traces of two builds of the same checkpoint: first divergence, and every x87/system instruction executed up to the first visits of <pc> |
| `profcommit.py` | profcommit.py: commit the profiler on clk3, merge into claude-perf (fast forward) |
| `keeplab.py` | keeplab.py: copy the helper scripts worth keeping from the scratchpad to tools/lab in the work tree (again after changes), with a list made of their first lines |
| `fz4.py` |  |

## Programs and batch files that run in Windows 98 (`guest/`)

| File | What it does |
|---|---|
| `ddprobe.c` | ddprobe.c - registers of all modes and an overlay; from flipchk.c - does a DirectDraw page flip show the other buffer? In every mode that has room for a back buffer: the front buffer gets picture 0, the back buffer picture 1; then |
| `flipchk.c` | flipchk.c - does a DirectDraw page flip show the other buffer? In every mode that has room for a back buffer: the front buffer gets picture 0, the back buffer picture 1; then flips, each picture held for a while. The picture carri |
| `gdichk.c` | gdichk.c - random GDI operations on the screen (S3 driver, drawing engine) and on a DIB section (software); every pixel compared. For the first error of every kind: position of the wrong pixels, and what the driver has programmed  |
| `gdiregs.c` | gdiregs.c - times GDI operations and reads back what the S3 driver programmed into the drawing engine (own code) |
| `grun.c` | GRUN <seconds> <program and arguments>: start a program; when the time is over end it and everything it has started, and restore the display mode. So a series of games always starts from a clean desktop. (Win98: Toolhelp32 from KE |
| `modechk.c` | modechk.c - shows an exactly known picture in every DirectDraw display mode and logs the CRTC registers (own code) |
| `modegdi.c` | modegdi.c - like modechk, but through ChangeDisplaySettings/GDI (the way SDL 1.2's windib driver sets modes): two-colour pattern, CRTC log |
| `snap.c` | SNAP [/t=<seconds>] [/n=<number>] [/any] ...: resident; stops the machine at an instruction of the running program, puts everything into the DDR4 and waits while the host reads it (board/snap.py) |
| `spin.c` | SPIN <seconds>: known values in all registers and x87, checked all the time: does a snapshot change anything? dspin.asm: the same in V86 mode, dpspin.asm: in 32-bit protected mode (DPMI) |
| `APPS.BAT` |  |
| `RUNN.BAT` |  |
| `RUNS.BAT` |  |
