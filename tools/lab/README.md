# tools/lab：实验和板测用的脚本

`python3 tools/lab/setup.py` 建好实验目录 `.build/lab`（在外置盘上；环境变量 `KU5_LAB` 可以换地方）：把这里的脚本链接进去，装好 Python 环境（numpy、pillow、unicorn）。

脚本从自己的位置算出目录（`labpath.py`），不依赖临时目录；用 `.build/lab/venv/bin/python -B <脚本>` 运行。怎么用、得到过什么：`docs/WIN98-NOTES.md`。

常用的几个：`board/qualify.py`（新位流的整套验收）、`board/fullboard.py`（其中的游戏和基准）、`board/start.py`（启动 Windows）、`sim/build.py` → `sim/trials.py … route` → `sim/mkrelease.py`（从源码到正式版位流）。

这份清单由 `mkindex.py` 从各脚本的第一行说明生成。

## `board/`：Board: start Windows, keyboard and mouse, pictures, games, benchmarks（linked into `.build/lab/board/`）

| File | What it does |
|---|---|
| `after.py` | after.py <fullboard arguments>...: waits until no other fullboard.py runs, then starts it (the board can do one thing at a time) |
| `alive.py` | alive.py [n]: is the CPU of the board going on? retired instructions, clocks, flushes and program counters over n seconds (JTAG) |
| `ana.py` | ana.py <res_*.json>...: a StarCraft replay (screplay.py): seconds at every tenth of it, mean frame rate and IPC, frame rate over the progress |
| `apps2.py` | apps2.py <tag>: runs D:\APPS.BAT (Winamp, MPlayer, mpeg2dec, LAME, Xvid, Crafty, Prime95, MMX speed test, VirtualDub), waits for its log, reads the result files from the guest's disk and compares every checksum with the reference from QEMU (apps/<name>/ref/mmx … |
| `appsrun.py` | open a DOS box and start all applications that write checksums, one after another |
| `around.py` | around.py <tag> <game of newgames.py> [seconds=...]: what is on HDMI AROUND the picture of a game (every other tool cuts the black border off): newgames.py plays, meanwhile the whole 1280x720 picture is looked at about 8 times a second; the frame around the pi … |
| `audlvl.py` | audlvl.py <seconds> [label]: level of the samples that go to HDMI (peak of one picture's time, about every 60 ms): time course in dBFS |
| `bcap.py` | bcap.py <out.npy> <seconds> <decx> <decy>: capture the board's screen as fast as possible (RGB565, decimated), all frames of the most common size |
| `bd.py` | bd.py — thin client for the KU5 UDP server's web API (keys, mouse, screenshots) |
| `boardq.py` | boardq.py <fullboard arguments>...: queue for the board: waits until neither after.py nor fullboard.py runs and it has the lock, then starts fullboard.py (the board can do one thing at a time) |
| `bootloop.py` | bootloop.py <tag> <n> [timeout s]: reset the PC (JTAG) n times without configuring the FPGA; time until the desktop is there; a picture, the registers and the server's log when it is not |
| `cardcheck.py` | cardcheck.py <image of the card> [disk]: is the disk that the PC got from the card the one of the image? Reads it back out of the DDR4 of the running board (GET /look of a server without a disk, which is started here if none runs; the FPGA is not configured, t … |
| `cdcheck.py` | cdcheck.py <bitstream> [image]: the CD-ROM drive in Windows 98 on the board. Two discs made of folders (a big file of random numbers, small files with long names, folders); Windows copies the first one to D: in a DOS box, the host compares what arrived byte by … |
| `cleanclones.py` | cleanclones.py [delete]: the clones of disk images that start.py makes for every test (img/n<day><time>.img with .cow, .cow.id): lists, or deletes, those older than an hour that no server uses. Images with names of their own are never touched |
| `clk.py` | clk.py <png> <x> <y> [double]: click at a screen position, photograph |
| `colorshd.py` | colorshd.py [again] [hold=1200]: COLORS on the board against what a monitor must get, bit by bit: every dot of every mode; how many are exact, and the error of each colour |
| `colorsloop.py` | colorsloop.py <n>: colorshd.py again and again on the Windows that runs, until a mode is not exact; then the palette that was really shown is worked out from the picture (8 bits: every index 0..255 has its own place) and kept: hdmi/colors_bad.json (December 27 … |
| `copycheck.py` | copycheck.py [rounds] [kill]: is what Windows writes really on the disk? Windows runs. Each round: a DOS box copies a big file (StarCraft's BROODAT.MPQ, 23.5 MB; D: of the test image has 90 MB free) and a tree of small ones, compares them itself (FC), then the … |
| `cowfiles.py` | cowfiles.py <image> [cow] [--text FILE]: which files the PC has changed since the image was made: every record of the .cow file (in the order of the writes) is assigned to a file of C: or D:. --text: print this file as it is with the changes |
| `cowfrom.py` | cowfrom.py <image that failed> <image that ran before>: do the sectors written to the first one belong to the second one? |
| `cpugames.py` | cpugames.py <tag> [tribes]: the Windows games that are limited by the processor, measured so that versions can be compared: Half-Life Uplink: timedemo ku1 four times, the game's own result from its console log (-condebug); Tribes: the same view, three windows  … |
| `crashtime.py` | crashtime.py <command> <max seconds>: start a command in the DOS box; when does the crash message appear, or the prompt come back? (looks at the picture) |
| `creep.py` | StarCraft is left completely, started again, and LONG is the first replay: is the end picture that of round 0 of the soak test (creep tiles) and are the scores those of the later rounds? |
| `csmap.py` | csmap.py <n>: which code segments does the CPU spend its time in? selector, base, EIP of n samples |
| `curhd.py` | curhd.py [seconds] [again]: the hardware cursor on the HDMI output: the mouse moves in circles over the empty part of the desktop; EVERY HDMI picture must be the background plus one whole cursor at one place. A picture whose upper part shows the cursor at one  … |
| `ddb.py` | ddb.py <n>: the same on the board |
| `demover.py` | demover.py <tag> [doom,heretic,hexen,strife]: pictures of the DOS games on the board against the complete reference sequences (QEMU); a DOS box is open |
| `deskicons.py` | deskicons.py list <image> what gets an icon on the desktop of that image (lab, games_a, games_c, games_d, apps; vd_<name>: the same with the driver of the 3D card) deskicons.py make <bitstream> <image>... board: a copy of the image, Windows makes the shortcuts … |
| `deskwait.py` | deskwait.py [max_s]: wait until the board shows the 800x600 desktop (teal), then 5 s more |
| `dgcmp.py` | dgcmp.py <tag> [reference tag]: results of dosgames.py side by side (realtics: smaller is better; fps: larger is better) |
| `diskab.py` | diskab.py <bitstream> <image>...: times of file operations in a DOS box of Windows for each image (DT.BAT: read a big file, copy, many small files, directory of C:, delete) |
| `diskspeed.py` | diskspeed.py <file on the guest>: DOS prompt copies the file to NUL; my server's log gives the rate |
| `disktrace.py` | disktrace.py <name> <bitstream> [scenario,...]: boots a fresh image with the disk server's trace, runs the scenarios (boot is always the first), shuts Windows down; .build/lab/board/trace/<name>.bin and .json (marks: name, seconds) |
| `dos.py` | dos.py <png> <wait_s> <cmd> [<cmd> ...]: type commands into the open DOS box, wait after each, photograph the text area (found by its black background, x2) |
| `dosbench.py` | dosbench.py <bitstream> [tag]: programs of Phil's DOS benchmark pack as other FPGA projects run them: 3DBench 1.0c, PC Player Benchmark (/vgamode), Doom demo3 with max.cfg, Quake 1.06 demo1 with mode0.cfg without sound; in a DOS box of Windows 98, three times  … |
| `dosbox.py` | start programs on the board with a check on the picture (keys sent to a desktop that is not ready are lost), and marks that tell a new result file from an old one open_box(b): a DOS box with the prompt D:\>; start_prog(b, cmd): Start / Run, until th … |
| `dosgames.py` | dosgames.py <tag>: the DOS games of D:\ERAG\RUNG.BAT (Doom, Heretic, Hexen, Strife, Quake); results res64/<tag>_dg.txt, host times of the display modes in res64/<tag>_dg_times.txt |
| `doshd.py` | doshd.py <name> <directory on D:> <command> <wait> <seconds> [keys to leave]: a DOS game from a DOS box, every HDMI picture recorded; both frame counters (HDMI, JTAG), flashes, tears |
| `dospix.py` | dospix.py <tag>: the demos of Doom, Heretic, Hexen and Strife are recorded on the board and every distinct picture is compared pixel by pixel with the complete recording from QEMU (vid/explain.py): identical / rows or pixels of neighbouring pictures (tearing:  … |
| `down.py` | down.py [noexit]: close the DOS box (not with noexit) and shut Windows down cleanly; wait for the 'safe to turn off' screen |
| `endrun.py` | endrun.py <tag>: ends my running fullboard.py for this tag together with the script it is running (the board itself stays as it is) |
| `endsoak.py` | ends my running soak.py and the replay script it has started |
| `era_run.py` | era_run.py <tag> [max_s]: run D:\ERA\RUNALL.BAT in a DOS box on the board, wait for the end, photograph the result table |
| `erarep.py` | erarep.py <program> <n>: one of the SPEC95-like programs (D:\ERA\<program>.EXE) n times in a DOS box: the checksums, and how often each came |
| `fillmore.py` | fillmore.py <tag> [name=value]...: the column of a version in docs/results-more.json, from its raw files: refbench.py (res64/<tag>_runl.txt), newgames.py (<tag>_ng.json, <tag>a_ng.json), diskab.py (in <tag>_qual.txt), unreal.py; values read from a picture (MDK … |
| `film.py` | film.py <key> <seconds> [interval]: hold a key and take pictures meanwhile: how many are different, sheet of them in sheet.png |
| `firstcheck.py` | firstcheck.py <tag>: the first checks of a new bitstream: GDICHK (random GDI operations against a DIB, pixel by pixel) in several modes, VGAWR (clocks per write through the window at A0000h). Results: res64/<tag>_gdi*.txt, res64/<tag>_vgawr.txt |
| `flashboot.py` | flashboot.py [disk,...]: the board without the computer: the FPGA loads itself from its configuration flash (openFPGALoader -r, as after power on), the PC starts from the card in the slot, no server runs. JTAG only gives the order and chooses the disk (the men … |
| `flashinfo.py` | flashinfo.py DUMP.bin [OTHER.bin]: what is in a dump of the configuration flash (openFPGALoader --dump-flash): bitstreams with their IDCODE and options, how much is used, whether the upper half only repeats the lower one; with OTHER: are they the same |
| `flip60.py` | flip60.py [hold ms]: FLIPCHK.EXE (in D:\) from an open DOS prompt; screenshots as fast as possible; every one is identified by the numbers drawn into it and compared pixel by pixel |
| `flipboard.py` | flipboard.py <tag> [hold ms]: run FLIPCHK.EXE on the board, take screenshots all the time, fetch its log; every screenshot is matched exactly against the two pictures of every mode; then the sequence of pictures shown is compared with what the program expects |
| `fliphd.py` | fliphd.py [hold ms] [again]: FLIPCHK (all DirectDraw modes, page flips) with the capture card as the witness: EVERY HDMI picture is recorded (60 a second), identified by the numbers drawn into it and compared pixel by pixel. A picture must be one of the two dr … |
| `fliplist.py` | fliplist.py <modes>: every HDMI picture of these modes in the last recording of fliphd.py: share equal to picture 0 / 1 and the row where one goes over into the other |
| `fliprunhd.py` | fliprunhd.py [ms] [again]: FLIPRUN on the board, every HDMI picture: is it of one colour? The number of the picture is in the colour (red + 31 * green), so skipped or repeated pictures are seen, too |
| `flipseq.py` | flipseq.py <width> <height>: FLIPRUN's recording: number of the picture and how many HDMI frames it stood, in turn |
| `flipwatch.py` | flipwatch.py <seconds>: when does the picture change (mode and picture number of FLIPCHK) |
| `flipwhy.py` | the screenshots of flip60.py that differ from their picture: is every pixel that of picture 0, picture 1 or not drawn yet (black / previous mode)? |
| `fpsq.py` | fpsq.py <seconds> [label]: frame rate and the main counters on one line |
| `fsbox.py` | fsbox.py <tag> [rounds]: DOS boxes on the full screen: open two boxes, switch each to the full screen, switch between them, back to windows; the text of the full screens is compared with the VGA font (any glyph that is not in the font counts as damaged). Pictu … |
| `fsckimg.py` | fsckimg.py <image>...: checks both FAT file systems of disk images (fsck_msdos -n: nothing is changed, nothing is mounted); an image that is running has to be given as a clone. Exit code 0 only if both partitions of every image were found and checked and are i … |
| `fullboard.py` | fullboard.py <bit> <tag> [parts]: the whole set of board tests for a bitstream, unattended. Every part starts Windows from a fresh copy of its image. Log: res64/<tag>_full.txt (one block per part, with the number of late answers of the disk server: figures of  … |
| `gamehd.py` | gamehd.py <name> <seconds to wait> <seconds to record> <x y w h or 0> <command...>: a game through GRUN (ended after the time), all different HDMI pictures recorded (.build/lab/hdmi/g_<name>.rgb); prints pictures a second (each second), short-lived pictures (g … |
| `gamet.py` | gamet.py <name> <start wait s> <fps seconds> <shots> <command> [keys before measuring ...]: start a program from the DOS box, press keys (kk syntax), measure unique frames, take pictures -> S/apps/_shots/<name>_<i>.png and a sheet with the reference |
| `getd.py` | getd.py <file on D:> <local file>: copy a file of the running guest (through the server, only the blocks that are needed) |
| `gfile.py` | gfile.py <file on D:>... [--to dir] [--ls dir]: files of the running PC's D: from tools/ku5_server.py (image plus what the PC has written), reading only the blocks that are needed. As a module: Guest().read('ERAG/ALLRES.TXT') -> bytes, .ls('ERAG') |
| `gkey.py` | gkey.py <action>...: actions in a running program: Key+Key \| seconds \| =text (\n = Enter) \| @x,y (click) \| @@x,y (double click) \| !x,y (move only) \| snap:<name> |
| `gplay.py` | gplay.py <name> <fps seconds> <shots> <action>...: like gkey.py (start command as '=cd \dir\nprog\n'), then measure unique frames and photograph; sheet gsheet.png: board above, reference below |
| `gtamodes.py` | GTA (running, 800x600x32 chosen): frame rate in the display modes of its F11 menu |
| `gtawalk.py` | GTA (running, 640x480x32 shown): frame rate in its four display modes while the player walks up and down the street (every frame is different then) |
| `gtry.py` | gtry.py <image tag> <bitstream> <image> <NAME>[:seconds[:step;step...]] ...: does a game start at all? For each: D:\NAME.BAT <seconds> (GRUN ends it after the time), the steps (as in gkey.py: seconds, @x,y click, keys), nine pictures meanwhile on one sheet gtr … |
| `hang.py` | hang.py <n> <cmd...>: boot is done; start the program in a DOS box and watch the retired-instruction counter; report a hang with the X-ray |
| `hdgame.py` | StarCraft to its main menu; different pictures a second there: capture card (every HDMI picture) and the hardware counter (JTAG) at the same time |
| `hdswitch.py` | StarCraft is quit, started again up to its main menu: every HDMI picture that differs from the one before is recorded (.build/lab/hdmi/switch.rgb) |
| `hist.py` | hist.py <seconds> [bin bits]: histogram of the retired program counters (samples without a retirement left out) |
| `hostip.py` | this computer's address on the network that leads to the board (switch or direct cable) |
| `kbirq.py` | kbirq.py <n>: press Escape n times; which interrupts does the CPU take meanwhile? (JTAG bank with the last four vectors, polled) |
| `keepimg.py` | keepimg.py <new image>: Windows is shut down: stop my server and write the running clone with all its changes to a new image (the clone stays as it is) |
| `kk.py` | kk.py <png> <key+key> ...: press key combinations (a number = pause in seconds), then photograph the screen |
| `ku2.py` | helpers of the first board scripts (paths, python interpreter) |
| `linkwatch.py` | linkwatch.py <seconds>: state of the USB network port, of the start script and of the server, once a second when it changes |
| `look.py` | look.py <n> <interval s>: a few pictures of the running program on one sheet |
| `mass.py` | mass.py <tag> [windows] [--nav \| --restart]: 200v200 battle, FPS/PMU in 5 s windows from the first battle frame. --nav: from the episode screen; --restart: from inside the running battle (F10, End Mission, Restart); default: map already selected |
| `mkapps.py` | mkapps.py [new image [source image]]: second test disk with the applications of docs/WIN98-NOTES.md 7.2 and the Diablo timedemo (default board/img/apps.img): clone of lab.img, on D: as few as necessary of PAL, WAR2, WAR1, BENCH, DIABLO left out, dl_apps/<name> … |
| `mkbat.py` | mkbat.py <name.bat> <line> ...: write a batch file on D: through the open DOS box (COPY CON) and start it |
| `mkimg.py` | mkimg.py <new image>: the test disk again: base_s3.img (Windows with the S3 driver, StarCraft, Red Alert, Diablo ...) + ERA (SPEC95-like) + ERAG (DOS games, Quake, 7-Zip, Super PI) from benches/era95 + my display test programs, on D: |
| `mkresults.py` | mkresults.py <tag>: the tables of docs/RESULTS.md: v6.4 and s23d from docs/results-v64-s23d.json (their raw files were lost when the computer was restarted on 24 December; the numbers are those of the document made from them), the new version from its raw file … |
| `modeboard.py` | modeboard.py <tag>: run MODECHK.EXE on the board, capture every mode, fetch its log from the disk and verify all pictures exactly |
| `moregames.py` | moregames.py <bit> <tag> [game,...]: the other games, each from a fresh start of Windows: Shadow Warrior and Destruction Derby (need the single-step trap), Duke Nukem 3D, GTA, WarCraft II demo, ZSNES (MMX). Pictures frames/mg_<tag>_<game>_<n>.png and one sheet … |
| `mousechk.py` | mousechk.py [n]: the virtual mouse on the board (link version 2): n moves to random places, is the hardware cursor there? time for a move; then relative movements that must add up; text typed at full speed into a DOS box is read back from a file |
| `mousediag.py` | mousediag.py [n] [seed]: like the first part of mousechk.py, but every move is written down: where to, where the cursor is after it has come to rest, how the error changes, and the counters of the link; then 5 s without any input: does the cursor stay? |
| `netup.py` | netup.py check\|on\|off: direct cable to the board on the USB network port, without touching any other network. The host gets an address in a small range of its own (192.168.246.1/30). The board's address is fixed in its bitstream (10.10.23.246, which may lie in … |
| `newgames.py` | newgames.py <tag> [game,...]: the games of games_a.img, games_b.img, games_c.img and games_d.img (tsfull, ut, ut512) that have a batch file D:\NAME.BAT, one after the other from the desktop, with the same actions every time (the older games: wingames.py, moreg … |
| `offfile.py` | offfile.py <image> <file on D:>... [--c] [--ls dir] [--df]: files of an image that is not being served (with the changes in its .cow file); --c: partition C:. As a module: Off(image, part).read(path) |
| `oldrun.py` | oldrun.py <image name without ending> <file on D:>...: files of a finished run: image plus overlay (.cow), read without a server. As a module: Old(name).read(path) |
| `opendos.py` | open a DOS box by Start / Run and check on the picture that it is there (window or full screen) |
| `ovl60.py` | ovl60.py [hold ms]: DDPROBE.EXE (overlays) from the open DOS prompt; screenshots all the time (frames/ovl60), log resapps/PROBE.TXT |
| `ovlhd.py` | ovlhd.py [hold ms] [again]: DDPROBE (YUY2 overlays of DirectDraw, unscaled and stretched, in every mode that allows one) with every HDMI picture recorded; a sheet of the pictures that stood still |
| `ovlnum.py` | every screenshot of ovl60.py that shows an overlay: position, size and colours against the formula (RGB565 as grabbed) |
| `ovlsheet.py` | the different pictures of the last overlay run, by size; one sheet; summary of the log for the streams modes |
| `pcs.py` | pcs.py <samples>: flush breakdown and a histogram of retired PCs (JTAG samples) |
| `pcw.py` | raw telemetry words, a few samples (which word is the PC) |
| `pcx2.py` | pcx2.py <dir a> <dir b>: the three sets of Quake screenshots of two runs against each other |
| `pcxall.py` | pcxall.py <tag>: copy the Quake screenshots (QSHOT) from the board's disk and compare every pixel with those of QEMU |
| `pcxcmp.py` | pcxcmp.py <refdir> <testdir>: compare PCX screenshots pixel by pixel (palette applied) |
| `peek.py` | peek.py <file on D:> ...: copy files from the running guest's D: (through my server, only the needed blocks) to resapps/ and show their end |
| `picheck.py` | the files Super PI wrote on the running guest's D:, their digits against pi computed on the host (Machin's formula with Python integers) |
| `pidig.py` | pi_data.txt of Super PI from the board against pi of the host (Chudnovsky series, binary splitting) |
| `pimon.py` | pimon.py <n> <seconds>: run RUNPI <n> on the board; every few seconds MIPS / IPC (JTAG) and the disk requests of my server |
| `pipc.py` | pipc.py <n> <seconds>: RUNPI <n>; every 5 s: flushes by kind and the most frequent PCs (JTAG) |
| `pmu.py` | pmu.py <file>...: what ku5_jtag_probe.py --fps N or --pmu N has printed -> the values of the WHOLE window, all of the same window. In a script: pmu.read(text)['ipc']. Never take the first "IPC=" of the text: the lines [t+01s] are the window up to there. A valu … |
| `prepimg.py` | prepimg.py <bitstream> <image> [dir to delete on D:]...: settings that unattended runs need, made inside Windows itself and kept in the image: no message about little disk space (DisableLowDiskSpaceBroadcast), a pointer without acceleration; the image is repla … |
| `probe.py` | probe.py <seconds>: run DDPROBE.EXE on the board, wait for the desktop, fetch its log |
| `prof.py` | prof.py <seconds> <out.npy> [n blocks]: statistical profile of the running machine: samples by JTAG (last retired linear address, CPL, halted), as fast as the cable allows; prints the share of the modules and of the hottest 64-byte blocks. Compare with a disas … |
| `pullres.py` | read the board's disk through my server and compare the results of the applications with the QEMU references (checksums) |
| `q2match.py` | q2match.py <tag> [seconds]: Quake II timedemo at 640x480 on the board: every captured picture against the complete reference sequence from QEMU (vid/ref/q2demo640.npy); a DOS window is open |
| `qbd.py` | a Windows 98 guest in QEMU with the interface of bd.py (key, type, click, move, snap, mouse), so that the scripts for the board can be tried without the board. As a program (images and pictures in LAB/games_vm; no network, SB16 without sound output, 12 … |
| `qscript.py` | qscript.py GUEST script.py [arguments]: runs a script for the board unchanged against a Windows 98 guest in QEMU (qbd.py), for example SLOW=3 python3 -B qscript.py gb wingames.py qemu tribes,mtm What the script gets instead of the board: bd.B is qbd.B(GUEST);  … |
| `qualify.py` | qualify.py <bitstream> <tag> [first step]: everything a new bitstream goes through, one after the other (about 3.5 hours): checksums of the FPU and MMX units against the RTL, ReactOS, fullboard.py, CD-ROM, disk, mouse, reference benchmarks, the newer games. Lo … |
| `refbench.py` | refbench.py <tag> <bitstream> [image] [skip=SUPERPI,QUAKE]: the benchmarks that have published results of processors of 1997 to 2001 (docs/research/cpu2000.md, section 6): Roy Longbottom's DOS programs, Super PI 1M, Quake 640x480, Doom, 7-Zip with a 4 MB dicti … |
| `report.py` | report.py <reference tag> <tag>...: all board results of some versions side by side, read from the raw result files (nothing typed in by hand): markdown table, change against the reference in percent speed (times and realtics: old / new - 1; rates: new / old - … |
| `resdoc.py` | resdoc.py <tag of the measurements> [<release>]: writes docs/RESULTS.md (the release may be a later one than the version with the complete set of measurements: the document says so): the tables of mkresults.py, the new games (res64/<tag>_ng.json, _nga.json), r … |
| `resp.py` | resp.py [n]: time from Ctrl+Esc until the start menu is on the screen, and from Escape until it is gone |
| `restfps.py` | restfps.py <tag> <game>[,...]: like wingames.py, but the pointer rests at a border of the picture while the pictures are counted (the map scrolls): movements of the pointer make pictures of their own, and how many depends on the way the mouse reaches the PC. C … |
| `rosshot.py` | ReactOS runs: pictures of the desktop after some time, the start menu, a program (screens of the board) |
| `rosstage.py` | rosstage.py [LOG [--wait SECONDS]]: how far has ReactOS 0.4.16 come? Reads its messages (COM1) from the log of ku5_server.py (server_run.log), of tb_pc_soc or of QEMU and compares them with the stages of a good start (QEMU with our BIOS, 440FX, PIIX3, CPUID 58 … |
| `run.py` | run.py <command>: starts a program with the Run dialog of Windows. The command is typed only when the dialog is on the screen: keys that go to the desktop select and open whatever begins with that letter |
| `rung.py` | rung.py <tag> <dir on D:> <batch> <result file> [max_s] [still_s]: run a batch file of D: in a DOS box, wait until the 800x600 screen has not changed for still_s seconds, fetch the result file (res64/<tag>_<batch>.txt) |
| `savers.py` | savers.py <name>...: OpenGL screen savers from the DOS prompt in D:\SAVERS: 14 s each, frame rate over 7 s, two pictures each -> sheet.png |
| `sc.py` | sc.py — screen-checked StarCraft control on the board. sc.py load <index> \| sc.py state \| sc.py speed <u\|d> <n> |
| `sc1x.py` | sc1x.py <index> <tag> <progress> <mapx> <mapy> <seconds> [speed-down presses]: fast-forward a replay, go to 1x at a fixed game time with the camera on the fight, sample FPS |
| `scall.py` | scall.py <tag> [x16,fight,mass,prof]: all StarCraft measurements exactly as for v6.4, starting from the desktop: replays BOTA and LONG at x16, the BOTA fight at 1x (60 s), the 200 v 200 battle three times (8 windows of 5 s); pictures of every step; a profile ( … |
| `scend.py` | scend.py <idx> <out.png> <ref.png>: play a replay to its end on the board (x16) and compare the final, static screen with the QEMU reference |
| `scflush.py` | scflush.py <tag> <replay index> <wait s>...: StarCraft replay at x16 from the desktop or the list; after each wait 20 s of the counters: IPC, misses, causes of the flushes |
| `schd.py` | schd.py <replay index> <seconds> [x y]: StarCraft: load a replay, play it at x16 for a while (or 1x: 'one'), record every HDMI picture of the game's window; flash.py and tears of the picture |
| `scleave.py` | leave StarCraft from wherever it is, to the desktop (the main menu is known by its green words; Escape or X there means Exit) |
| `scmem.py` | scmem.py <tag> <replay index> <seconds>: StarCraft replay at x16, share of the time in L1D misses and in L2 misses (DDR4), from the desktop. Each line of the table is the window from the start up to there |
| `scq.py` | scq.py — the board's StarCraft control (sc.py) driving a QEMU guest instead: scq.py <guest> replay <idx> <out.png> [start] |
| `screplay.py` | screplay.py <index> <tag> [mapx mapy at_fraction]... : play one replay at x16 on the board, log progress bar vs wall time and PMU samples |
| `screst.py` | all StarCraft measurements so far: replays at x16 (seconds, mean fps and IPC) and fights at 1x |
| `scrollspd.py` | scrollspd.py <tag>: how fast the map scrolls in the 2D games whose frame rate is set by their timer: Outpost 2 (GDI) and Caesar III. From the left border the mouse stays at the right edge for a fixed time; the way of the frame in the small map is measured in i … |
| `scsnap.py` | scsnap.py <name> [count] [seconds between]: snapshots of the BOTA battle for the RTL simulator (SNAP.EXE must be resident, StarCraft's replay list or the finished replay on the screen, as after scall.py <tag> fight): fast forward to 68 % of the replay, 1x, cam … |
| `scstart.py` | start StarCraft from the desktop and go to the list of saved games and replays (import and call go(), or run it) |
| `sdboot.py` | sdboot.py <bitstream> [net]: the PC starts from the card in the slot (docs/research/tf-disk.md, section 9), pictures from the HDMI capture (frames/sd_*.png, one sheet sdboot.png): 1 no server: load the bitstream, menu, the default disk after the countdown, des … |
| `setbpp.py` | setbpp.py <bits>: the desktop of Windows with 8, 16 or 32 bits for a dot (SETBPP.EXE has to be on D:). The figures of the Windows games since December 23 are those of a desktop with 256 colours; Outpost 2 and Monster Truck Madness are slower with more |
| `sheet.py` | sheet.py <out.png> <png>...: contact sheet, 3 per row |
| `slow.py` | slow.py <seconds>: histogram of program counters and code segment bases, interrupts per second, photographs before and after |
| `snap.py` | snap.py take <name> [--key] [--wait seconds] [--test] [--sim tb_ckpt] [--hold]: a snapshot of the running machine for the RTL simulator: lab/ck/<name>.ram .regs .vram snap.py go lets a machine that waits go on snap.py <png> photographs the board's screen In Wi … |
| `soak.py` | soak.py <tag> <minutes> [numbers of the replays in the list, default 0,7]: long test: the replays BOTA and LONG at x16 again and again, from the desktop. A replay is computed again by the game itself: one wrong result of the processor and the units go other wa … |
| `srvrestart.py` | srvrestart.py [kill]: restart my disk server with the same command line (server_args.json from start.py), the PC goes on meanwhile; kill: end it with -9 |
| `start.py` | start.py <bitstream> [--image <img>] [--put <src> <dst on D:>]...: configure the board and boot Windows (it must be shut down, or its disk state is given up). With the direct cable the link goes down when the FPGA is configured: the PC waits in reset until it  … |
| `state.py` | state.py [seconds [interval]]: what the disk server knows about the board (GET /state), once or for a while: version of the link, sectors sent ahead, writes that wait, input |
| `step1.py` | step1.py <bit> <tag> [tests]: start Windows with this bitstream on a fresh copy of the image, picture of the desktop, pixel checks of the drawing engine (firstcheck.py) |
| `step2.py` | step2.py <tag> [skipdos]: DOS games (dosgames.py), then the Windows games with the same actions each time (wingames.py); from the desktop |
| `step3.py` | step3.py <bit> <tag> [game,...]: start Windows with the image that holds the Windows games, check that every game's directory and GRUN.EXE are there, then wingames.py |
| `step4.py` | step4.py <bit> <tag> [x16,fight,mass,prof]: start Windows with the image that holds StarCraft, check that it is there, then scall.py |
| `strip.py` | strip.py [n]: put pictures next to each other: strip.py out.png a.png b.png ... |
| `suite.py` | suite.py <tag> [diablo] [sc] [mass] [s3]: the board measurements in one go, starting from the desktop (or an open DOS box) |
| `swapcheck.py` | swapcheck.py <bitstream> [n=3]: another disk while the PC is still writing: Windows on one image copies a file full of marks without end, then start.py starts another image; no sector with a mark may be in the .cow file of the new one. Done n times with start. … |
| `swapdrive.py` | swapdrive.py <image>...: the swap file of Windows 98 goes to D: (SYSTEM.INI, [386Enh] PagingDrive=D:): C: of our images has only some 25 MB free, and after a few large games in a row Windows said "Hard Disk is Full". Images that are not running; changed as a c … |
| `text3.py` | 3D Text started three times: which colours does it choose? |
| `thmouse.py` | thmouse.py <game of wingames.py> <y>: where the pointer of a game ends after the same movement sent at different speeds; strips of the pictures with a red cross at the place meant |
| `tidyimg.py` | tidyimg.py [hours=1]: removes the clones start.py makes for single runs (img/nDDHHMMSS.img with .cow, .id, .hot) that are older than so many hours; the one the server uses now stays |
| `typecmd.py` | typecmd.py <seconds> <command line>: type a command into the open DOS box, wait, photograph (now.png) |
| `udpmon.py` | udpmon.py <n> <s>: retries and errors of the network disk, disk activity, interrupts |
| `unreal.py` | unreal.py <tag> [laps] [switch...]: Unreal Gold (D:\UNREAL of games_a.img, software renderer 640x480x16): the castle flyby as a time demo (timedemo 1 1 <laps>), from the desktop; switches of the game, e.g. -nommx. A picture in the middle, the counters (JTAG) e … |
| `uplk.py` | uplk.py <tag>: the Half-Life Uplink demo with its console, started from a window of DOS; a picture every 6 s (frames/ul_<tag>_<n>.png), then Alt+Tab, cls, dir in the DOS box |
| `vgamodes.py` | the VGA BIOS modes on the HDMI output: VGAM.COM in a full-screen DOS box, every different picture recorded; for each mode the window the picture has on HDMI and a sheet |
| `waitdesk.py` | waitdesk.py <max_s> : poll screenshots until the 800x600 desktop is back, print the elapsed seconds since t0 |
| `watch.py` | watch.py <dir> <count> <gap_s>: photograph the running program at regular intervals and build a contact sheet (picture check before any FPS counts) |
| `wgaudio.py` | wgaudio.py <tag> [game,...]: sound of the Windows games: level of the samples that go to HDMI at the title and in the game (idle: a constant). Uses the steps of wingames.py |
| `wgsheet.py` | wgsheet.py <tag a> <tag b> [n]: picture n (default 2) of every Windows game of two versions side by side -> wg_cmp.png |
| `wingames.py` | wingames.py <tag> [game,...]: the Windows games one after the other with the same actions every time; frame rate and counters by JTAG, a picture of every step (res64/<tag>_wg.json, frames/wg_<tag>_<game>_<n>.png). Starts from the desktop; a DOS box is opened a … |
| `xr.py` | xr.py <n> <s>: the state of the CPU n times |
| `zoom.py` | zoom.py <in.png> <x> <y> <w> <h> <scale> <out.png> |

## `sim/`：Simulation, builds, analysis（linked into `.build/lab/t/`）

| File | What it does |
|---|---|
| `adoptroute.py` | adoptroute.py <tag> <directive>: the result of routeone.py (out_<directive>) becomes the result of the build (out_pc_soc), where mkrelease.py and the checks look for it. Files that are there already (of another routing) stop it |
| `archive.py` | archive.py <tag>...: a build that is not needed any more: logs, reports and REV.txt go to .build/archive/<tag>, the rest of .build/<tag> is deleted. Refuses a build that has a release or whose synthesis or routing runs |
| `area.py` | area.py <tag> [<tag2>] [report]: LUT / FF / memory by module of one or two builds (opt_hier.rpt by default) |
| `bld2.py` | bld2.py <tree> <name>: both simulators of a tree at the same time: ck/<name> and reg/tb_k62_<name> |
| `bldclean.py` | bldclean.py <tag>...: an old build keeps its bitstream, reports, REV.txt and logs (.build/archive/builds/<tag>), checkpoints and copies of the sources go (the sources are the commit in REV.txt) |
| `build.py` | build.py <tag> <vm> [threads] [KEY=VALUE...] [prog=SYNTH_AREA] [nosnap]: start a board build (snapshot of the work tree) in the background; log S/t/build_<tag>.log and W/.build/<tag>/vivado_build_ku5p_pc.log. Keys go into the environment: SOC_CLK_DIV_F=9.0 SOC … |
| `bynice.py` | processor use by nice level, and the largest users with nice below 5 |
| `cachebuild.py` | cachebuild.py <rtl dir> <bench dir (sim/ut)> <out dir>: module bench of the caches -> <out dir>/sim/obj_c2/caches |
| `cachedbg.py` | cachedbg.py <tree> <seed> <line address hex> <clocks> [lines] [first clock]: the module bench of the caches with a trace of every event for one line's set (L2) and line (L1D) |
| `cachefind.py` | cachefind.py <tree> <clocks> <jobs> <first seed> <n>: seeds that fail |
| `cachehang.py` | cachehang.py <tree> <seed> <clocks> <first clock> <n>: the module bench of the caches, state of the L2 clock by clock |
| `cachemany2.py` | cachemany.py <tree> <clocks> <jobs> <first seed> <n>: module bench of the caches (built by regress.py --only caches) with many seeds: failures and a summary |
| `ckb.py` | ckb.py <source tree> <name> [verilator args]: build the checkpoint simulator ck/<name>/tb_ckpt from a source tree |
| `ckdis.py` | dis.py <set/scene> <linear hex> [bytes]: disassemble code of a checkpoint (page walk through its CR3) |
| `ckmany.py` | ckmany.py <name>=<tree>[,macro...] ...: checkpoint simulators of several trees with the probes (-DPERF_PROBE), side by side |
| `ckvar.py` | ckvar.py <tree> <jobs> <name>=<macro,macro>...: checkpoint simulators of variants of one tree, built side by side |
| `cowdir.py` | cowdir.py <image> [cow]: files of C: and D: whose directory entry differs (new, gone, size, date, cluster) between the image and the image with its changes |
| `cpstat.py` | ck/h/cptr2.txt: clocks at which the copy first stores into each line, states of the L1D by kind of miss, waits of more than 12 clocks |
| `cptr2.py` | cptr2.py <tree> <scene> <first clock> <clocks> [warm] [insns]: trace of L1D and the pipelined L2, one line per clock (compact): v/cptr2 |
| `cpview2.py` | cpview2.py <first clock offset> <clocks>: compact view of ck/h/cptr2.txt; addresses as line numbers relative to the first one of their 1 MiB region |
| `cycdiff.py` | cycdiff.py <build a> <build b> <set/scene> [insns]: first cycle in which two builds retire differently |
| `dcptim.py` | dcptim.py <tag> <vm> <slack> <n>: full detail of the longest paths of a routed build: .build/tim_<tag>/fpga/paths_full.rpt (opens post_route.dcp in a Vivado of its own: about 9 GB) |
| `dse.py` | dse.py <build tag>: nets that phys_opt_design worked on after the placement, grouped by register or module, with the number of times |
| `du1.py` | du1.py <dir>...: size of every entry one level below (blocks used, clones of APFS counted fully), largest first |
| `fastplace.py` | fastplace.py <tag> <vm> <divider> <directive>[,...] [threads] [over]: placements of the finished netlist for another clock (fpga/place_trial.tcl with SOC_CLK_DIV_F) in the background; logs vivado_trial_<directive>_<divider>.log |
| `fields.py` | fields.py <tag> <regex on cell name> [n]: LUT cells grouped by the last fields of the name (indices removed) |
| `freshboot.py` | freshboot.py <bitstream> <n> [image]: n first starts from a fresh clone of the image (as the board tests do): is the desktop there within 60 s? The picture of a failed one stays (deskwait.py) |
| `fwd.py` | fwd.py [tb_k62 [tb_k62 ...]]: the way of a value through memory. Chains: latency of loops in which a value is stored and read back at once, in clocks for each step; what old compilers do with every floating point temporary (8 dependent steps in each loop; the  … |
| `fz.py` | fz.py <source tree> <tb binary> <scale> <jobs> <seed base> [categories] [sys]: random programs against Unicorn; prints the summary and the first failures |
| `fz1.py` | fz1.py <tree> <seed> <address>: the instructions of a random program of fuzz_isa.py (forms) before an address and what the registers of the reference are there |
| `fz4.py` | Random programs: protected mode + 4 KiB paging + timer interrupts on the simulator, flat run in Unicorn as reference. |
| `gdimode.py` | GDICHK.EXE: optional display mode (width height bits) for the test |
| `getfile.py` | getfile.py <local dir> <dos path on D:> [...]: read the board's disk (image + overlay) through my server and copy files out of drive D: |
| `guardmem.py` | guardmem.py <context> <limit GB> <tag to stop> <max s>: stops my build <tag> when the containers of a VM need more memory than the limit; ends when only one container is left |
| `hierlut.py` | hierlut.py <hierarchical utilization report> [min LUTs]: LUTs, of these logic / LUTRAM / SRL, FFs, block RAM for every module |
| `hot.py` | hot.py <build> <set/scene> [n]: basic view of where the cycles go: PCs at the ROB head by cycles, with the disassembly of the hottest |
| `hotw.py` | hotw.py <build> <scene> <warm> <insns> [n]: cycles by program counter for a chosen window, with the bytes at the hottest addresses |
| `icp1.py` | experiment v/icp (copy of v/l1f): XIC: ideal probe for a fetch miss: only a modified copy in the L1D (or in its write-back buffer) takes the old way, everything else is answered at once (simulation only: looks into the arrays) |
| `imgls.py` | imgls.py <image>...: D: of an image file that is not running: directories with sizes, batch files in the root with their contents |
| `keeplab.py` | copy the helper scripts worth keeping from the scratchpad to tools/lab in the work tree (again after changes), with a list made of their first lines |
| `ku.py` | helper library; every step of the work is a small script that imports this and is started with one plain command |
| `latsens.py` | latsens.py <build> <insns> <jobs> <lat,lat,...> <set/prefix,...>: cycles for the same work (bytes written) with other DDR latencies; the first is the reference |
| `ldiff.py` | ldiff.py <tag a> <tag b> <instance substring> [n]: synthesized LUT cells by the signal they drive, difference b - a |
| `ldport.py` | ldport.py <build with PERF_PROBE> <insns> <jobs> <dir/pattern>...: how often a second load port would have something to do: loads issued per cycle, ready loads left waiting per cycle, share of cycles in which the head of the ROB waits for a load, share of slot … |
| `lerun.py` | 32-bit DOS/4GW programs (LE executables of the Watcom compiler) under Unicorn: loader, the few services of DOS that a benchmark needs, a clock that the caller moves. As a module: Prog(path, args) - .run(until=...) - used by livsim.py to take single l … |
| `lines.py` | lines.py <tag> <instance substring> [n] [name\|line]: LUTs of a synthesized design grouped by the name of the signal they drive, or by RTL source line (with the text of the line) |
| `lmcov.py` | lmcov.py <jobs> <seeds>: how often does a load in the AGU report an exception in the clock in which a parked load reports its miss? copy v/lmcov of clk6 with a counter, random programs with many page misses |
| `lmone.py` | lmone.py <category> <seed>: one random program on the counting simulator: command line, clocks, instructions, reports of parked misses, their distance in clocks |
| `load.py` | who uses the processors? |
| `load2.py` | processor use by worktree of the sub-agents (found through the parents of each process), with the number of busy processes |
| `merge16.py` | merge16.py <branch> <subject>: merge one local branch into claude-perf, lint, build both simulators (reg/tb_k62_<branch>m, ck/<branch>m) |
| `mergecow.py` | mergecow.py <image> <overlay.cow> <new image>: image with the overlay of ku5_server.py written into it (the two sources are only read) |
| `mispl.py` | mispl.py <warm> <insns> <jobs> <scene,...> <build>...: mispredicted branches per 1000 instructions and clocks after a long warm-up; the first build is the reference |
| `missana.py` | missana.py <raw file of missprof.py>...: patterns of the misses: same line again, next line, constant stride for a program counter; top program counters; fetch misses that follow the line before; clocks per fetch miss |
| `missprof.py` | missprof.py <tree> <scene> <warm> <insns> [--build]: demand load misses of the L1D and misses of the L1I: program counters and address patterns (v/mprof, ck/mprof; raw data ck/h/mprof_<scene>.txt) |
| `mkrelease.py` | mkrelease.py <tag> [current] [old] ["<line about it>"...]: release/<tag>/ from the build .build/<tag>: bitstream (not in git), utilisation, timing summary, README with commit, clock, slack and SHA-256; 'current': release/current points to it. Refuses a build w … |
| `mktree.py` | mktree.py <new dir> <git tree> <rev> [script ...]: export a revision into a new directory and replay edit scripts (S/t/<name>.py <dir>) on it |
| `mmxkern.py` | mmxkern.py [-j N] [-k REGEX] [-v N] <tb_k62> [<tb_k62> ...]: real MMX code as flat programs: the MMX routines of the Xvid codec (IDCT, DCT, motion compensation, quantiser, SAD, colour conversion: NASM sources in LAB/dl_apps/xvid) and inner loops as software re … |
| `mmxlat.py` | mmxlat.py [tb_k62]: MMX in clocks: latencies (dependent chains) and throughput (independent operations), ways between MMX, integer registers and memory, and small inner loops as software renderers and codecs have them. Values of the Pentium MMX (P5) and the Pe … |
| `mshr.py` | mshr.py <raw file of missprof.py>...: load misses that are reported again for the same line within 150 clocks: the load missed under another miss and had to wait; how often, how long |
| `mutone.py` | mutone.py <tree> <name of a planted defect>: builds the simulator of <tree> with this defect of tests/mutants.json into .build/lab/mut/<name> (to look at a test that does not find it); prints the simulator's path |
| `mutrate.py` | mutrate.py <tree> <defect> <clocks> <jobs> <first seed> <n>: how many seeds of the cache bench find a planted defect |
| `nli1.py` | experiment v/nli (copy of v/l1f): XNLI: ideal next-line prefetch of the L1I: with each refill the next line of the page is installed too, at once, if the L2 has it and the L1D has no modified copy (simulation only: looks into the arrays) |
| `oldfp.py` | oldfp.py prep \| run <tb_k62> [<tb_k62> ...] [only=text] [jobs=n]: floating point code of old compilers on the RTL: the 24 kernels of the Livermore loops (LIVECOD.EXE, double precision, long vectors) and the sections N1..N8 of Whetstone (WHETDCD.EXE double, WHE … |
| `ooc2.py` | ooc2.py <name> <vm> <module>[,<module>] <tree>[@<git rev>] ...: out-of-context synthesis of modules of several trees / revisions (area, estimated timing); blocks until done results: .build/ooc_<name>/fpga/{util,tim}_<module>_<i>.rpt; prints LUT / FF / DSP / CA … |
| `ooc_bpu.py` | module synthesis of the branch predictor, 4096 and 16384 entries |
| `pathdet.py` | pathdet.py <timing report> <text in the end point> [n]: nets of the worst path to it (arrival, fan-out, delay, name) |
| `pathsum.py` | pathsum.py <report_timing -path_type summary> [n]: failing paths grouped by start and end register (indices removed) |
| `pcdiff.py` | pcdiff.py <dir/ckpt> <binA> <binB> <pc hex> [insns]: retired-PC traces of two builds of the same checkpoint: first divergence, and every x87/system instruction executed up to the first visits of <pc> |
| `perturb.py` | perturb.py <insns> <jobs> <scene,...> <lat,lat,...> <build>...: IPC of the same program with slightly different memory latencies: how much of a difference is chance |
| `pgrp.py` | pgrp.py <timing report> [slack limit]: failing paths grouped by (module of the start, module of the end, register names without indices): number, worst slack |
| `pgrp2.py` | pgrp2.py <timing report> [slack limit]: like pgrp.py, all groups, sorted by the number of paths, start and end shortened |
| `plpaths.py` | plpaths.py <report>... [n=25] [w=<slack>]: paths of fpga/closing_lib.tcl's report_paths (slack, levels, logic, net, start, end), grouped by register to register: how many, the worst slack, levels, share of the wire |
| `profcommit.py` | commit the profiler on clk3, merge into claude-perf (fast forward) |
| `ra95b.py` | ra95b.py <tag> [secs]: Red Alert battle map on the board: walk through the menus, then photos and frame rate during the battle |
| `refill.py` | refill.py <tree> <scene>...: histogram of the clocks between the flush by a mispredicted branch and the next dispatched micro-op, and between dispatch and resolution of the mispredicted branches |
| `routeone.py` | routeone.py <tag> <vm> <directive> [threads]: route one more placement (fpga/route_trial.tcl) in the background; results in out_pc_soc as usual: only for a second choice, it overwrites post_route.dcp and the bitstream -> own directory out_<directive> |
| `rq.py` | rq.py <worktree> <jobs> [regress.py arguments]: quick regression of a worktree in the background, nice 12; log .build/wt/<worktree>.regress.log |
| `rqstop.py` | rqstop.py <worktree>: ends the regression of a worktree with everything it has started |
| `segstat.py` | private copy of the tree with a probe that prints statistics of every segment load (register, mode, null, descriptor-cache hit, same selector); runs a few scenes |
| `seq.py` | seq.py [-k] "<script> <args>"...: runs scripts of the board / lab directory one after the other with the lab's Python, prints time, exit code and output of each; stops at the first failure (-k: goes on) |
| `slowroute.py` | slowroute.py <tag> <vm> <directive> <divider>: fpga/slow_route.tcl in the background: a test bitstream with a slower clock from a placement that misses its timing |
| `snapqemu.py` | snapqemu.py [--image <Windows 98 disk>] [--tb <tb_ckpt>] [--new] [--only win,v86,dpmi] [--slow <factor>]: SNAP.EXE (guest/snap.c) in Windows 98 under QEMU, and from there into the RTL simulator (default image: lab/board/img/base.img; it is only read, Windows w … |
| `soctier2.py` | whole-PC simulator from the work tree, then the SoC tier of the regression in three independent groups side by side (the long ones apart); log S/reg/soctier2.log |
| `soctier3.py` | soctier3.py <tree>: whole-PC simulator of a tree, then the SoC tier of the regression in three independent groups side by side (the long ones apart); log S/reg/soctier3.log |
| `spd.py` | spd.py <insns> <jobs> <set>[,<set>] <build> [<build> ...]: same-work speed on real-program checkpoints (deterministic runs). sets: era (SPEC95-like), gam (games and Super PI), data (Win98 scenes) Work = bytes written by committed stores. The writes must agree  … |
| `spdiff.py` | spdiff.py <insns> <set/scene> <build A> <build B>: which bytes two builds write differently (spd.py says how many): address, how many-th write to it, both values, number of the store and the stores around it |
| `srvloop.py` | srvloop.py <n>: the server test n times one after the other; what failed is kept (.build/lab/t/srvloop_<i>.txt) |
| `status.py` | status.py [tag]: where do all background jobs stand |
| `stopb.py` | stopb.py <tag>: stop my board build <tag> (its container is recognised by the working directory .build/<tag>/fpga) |
| `stoproute.py` | stoproute.py <vm> <text in the command>: ends the Vivado container whose command contains the text |
| `sysops.py` | sysops.py <build with PERF_PROBE> <insns> <scene>...: system operations of some scenes: number per 1000 instructions, clocks each, share of the time; summary of the slots |
| `td.py` | td.py <build> <insns> <scene>...: top-down counters of checkpoints side by side |
| `tdfull.py` | tdfull.py <build with PERF_PROBE> <insns> <scene>...: the complete report of the probes for some scenes |
| `tdsum.py` | tdsum.py <build with PERF_PROBE> <insns> <jobs> <scene pattern>...: one line for each scene: share of the dispatch slots in %, head-of-ROB waits, misses |
| `tg1.py` | experiment: TAGE tables with 2^(12+x) entries -> v/tg<x>, ck/tg<x>; the extra index bits come from bits that the other index bits fold together |
| `timeproof.py` | timeproof.py <set> <commit> <commit> [insns]: spd.py says BYTES DIFFER for two versions of the core: is it only because the program reads the time (RDTSC)? Both versions are built with an RDTSC that always gives the same number (not a count of RDTSC: instructi … |
| `trials.py` | trials.py <tag> <vm>[:<runs side by side>][,<vm>...] <directive>[,<directive>...] [over=0.08] [threads=4] [route] [stop=<ns>]: several placements of one netlist (.build/<tag>/fpga/out_pc_soc/post_opt.dcp, which may still be on its way), then the list of their  … |
| `trlat.py` | trlat.py [tb_k62]: latency of the slow x87 instructions in clocks (dependent chains), and of the integer conversions of old C libraries; the values of a Pentium II (Fog's tables, from memory: check before quoting) |
| `violpc.py` | violpc.py <build> <scene> <insns>: which loads cause the order violations (from the trace of flushes, if the build prints them) |
| `vtcl.py` | vtcl.py <tag> <vm> <file in .build/<tag>/fpga> [KEY=value...]: a Tcl script in Vivado 2025.2, in the foreground; prints the lines with >>> and the errors |
| `wait4.py` | wait4.py <file> <regex> <max s>: wait until a line matches, print the last lines |
| `waitlog.py` | waitlog.py <max seconds> <log> <pattern> [<log> <pattern>]...: ends as soon as one of the logs has a line with its pattern (or ERROR / exit) that was not there at the start; prints the milestones |
| `wbit.py` | wbit.py <tag> <vm> [checkpoint]: bitstream of a routed checkpoint (fpga/wbit.tcl) |
| `x87sum.py` | x87sum.py [n=10000] [tb=<tb_k62>] [board]: checksums over n operations of each kind (tests/dos/x87sum.asm) in the RTL simulator, written to LAB/x87sum_<n>.txt; with 'board' the same program runs in a DOS box of Windows on the board, and the sums are compared:  … |

## `voodoo/`：The 3D card: recorded frames of games (gtrace_*: a Glide that writes down every command; vdtrace.py replays them in the RTL), the processor in the 3D games (c3_*), disks with the driver, measurements on the board（linked into `.build/lab/t/`）

| File | What it does |
|---|---|
| `c3_bases.py` | preferred addresses of the games' modules (PE headers of the files on the guests' disks) -> cpu3d/bases.json |
| `c3_build.py` | a glide2x.dll (open Glide source, own copy in cpu3d/glide) for scenes of 3D games on the core's simulator: as gtrace_build.py, but nothing is logged: a write to the chip is the plain store of the original macros. The "card" is 16 MB of memory at 6 … |
| `c3_card.c` | gtrace_src.c without the log (c3_edit.py) |
| `c3_cmp.py` | c3_cmp.py <warm> <insns> <jobs> <variant>[,...] <scene>...: clocks for the same instructions (--det, card) against c3f. A variant is a build (c3_lq32) or c3f with options (c3f:--ddr-lat:3); instructions differ by a few of 1000 where clock values are printed or … |
| `c3_mod.py` | modules of a scene (PE headers at 64 KB steps in the linear space of the stopped program), and the linear memory of a checkpoint |
| `c3_prof.py` | c3_prof.py <build> <scene>...: shares of the time (clocks at the head of the ROB) and of the instructions by module, and the hottest 64-byte blocks, from ck/h/c3_<build>_<scene>.prof |
| `c3_run.py` | c3_run.py <build> <warm> <insns> <jobs> <scene>... [-- more options]: scenes of ck/v3c with the card (--vd); output in ck/h/c3_<build>_<scene>.txt; one line each: IPC, frames, shares |
| `c3_scene.py` | c3_scene.py <scene>...: ck/v3/<scene>.ram -> ck/v3c/<scene>.ram: the page table entries of 60000000h..60FFFFFFh (the card of the plain Glide, ordinary memory in QEMU) point to E4000000h.. ; prints which modules' code the stop is in and how much of the region w … |
| `c3_uni.py` | c3_uni.py <scene> [max instructions]: the scene (as it was in QEMU: the card is ordinary memory) in Unicorn, ring 3 only, flat linear memory made from the page tables, until the program enters the kernel or an unmapped page; then the same instructions on the R … |
| `c3_up.py` | c3_up.py lq32\|uc8k: upper-bound experiments on copies of wt/cpu3d (.build/wt/x_c3_<name>), simulators ck/c3_<name> (no counters); nothing is kept in git |
| `c3_vm.py` | c3_vm.py prep ut\|un \| run ut\|un SECONDS FIRST GAP COUNT: the game with the plain Glide (c3_build.py) in QEMU, own clones in cpu3d/vm; COUNT checkpoints (ring 3, any program address) from FIRST seconds after the start of the batch file, every GAP seconds -> ck/ … |
| `glidebuild.py` | glide2x.dll and glide3x.dll for the Voodoo 1 (sst1) and Windows 98 from the open Glide source (sezero/glide, 3DFX GLIDE Source Code General Public License) in a copy, sources unchanged. fxinline.h is written here: the build computes it on this c … |
| `glidetests.py` | the test programs of the open Glide source (test00..test29) as programs for Windows 98 that use 3dfx's own glide2x.dll (names _grGlideInit@0); .build/lab/voodoo/gtests/*.EXE and their textures; options of the tests: -n <frames>, -d <file> (frame … |
| `gtget.py` | gtget.py <name>: fetches the frame buffers of the Glide tests (D:\GTESTS\T*.OUT, GT.LOG) from the running machine into .build/lab/voodoo/<name>/, decodes them (SRLE, 565) into PNG, one sheet of all: board/gt_<name>.png |
| `gtrace_all.py` | gtrace_all.py RAWLOG NAME FIRST LAST: numbers of every frame FIRST..LAST of a run (records and the software Voodoo) -> trace/<NAME>_frames.csv; prints the distribution, so that windows can be chosen that stand for the whole |
| `gtrace_build.py` | the logging glide2x.dll (own copy of the open Glide source in voodoo/glide_trace): like glidebuild.py, but no board is needed and every write to the chip goes into a file (gtrace_src.c). Changed files carry a note, as the 3DFX GLIDE Source Cod … |
| `gtrace_check.py` | checks of the finished traces: does a picture depend on what was in the frame buffer before (VDT_GARBAGE), swap values, byte enables, registers written in the frames, checksums |
| `gtrace_cut.py` | gtrace_cut.py RAWLOG NAME LABEL:FIRSTFRAME:COUNT ... : cuts windows out of a raw log (gtrace_src.c) -> voodoo/trace/<NAME>_<LABEL>.vdt (format: trace/README.md) INIT = everything up to the opening of the window as it was written; STATE = what is still in force … |
| `gtrace_info.py` | gtrace_info.py FILE.vdt ... [--states N]: reads .vdt files (format: README.md) and prints per frame: triangles, writes by kind, texture upload bytes, histogram of the triangle areas, and the values of fbzMode, alphaMode, fogMode, textureMode, tLOD, fbzColorPat … |
| `gtrace_lib.py` | the record functions are in voodoo/trace/gtrace_info.py (one copy); here only the raw log of the logging Glide |
| `gtrace_png.py` | gtrace_png.py OUT.png WIDTH FILE...: pictures side by side (each scaled to WIDTH), for looking at |
| `gtrace_raw.py` | gtrace_raw.py LOG [first last]: what is in a raw log: marks, frames (triangles, area, writes, texture bytes); --regs: the names of the first writes |
| `gtrace_ref.py` | gtrace_ref.py FILE.vdt ...: replays every file in the software Voodoo (trace/vdtdraw), pictures and numbers -> trace/ref/<name>_<frame>.png, .raw and <name>.txt, and one sheet trace/ref/sheet.png |
| `gtrace_run2.py` | gtrace_run2.py ut\|un SECONDS [picture interval]: the game with the logging Glide in QEMU: \grun ends it after SECONDS, then Windows shuts down (so that everything is on the disk); the log -> trace/raw/<name>.bin, the game's own log -> trace/raw/<name>.log |
| `gtrace_src.c` | the "card" of the logging Glide (gtrace_build.py copies it to init/initvg/gtrace.inc, included at the end of util.c). No board: 16 MB of ordinary memory, status always idle, one ICS5342 DAC for the detection; every write goes into a file, 8 bytes … |
| `gtrace_vm.py` | gtrace_vm.py prep ut\|un \| run ut\|un SECONDS 'command line' [picture interval] \| get ut\|un FILE OUT \| dir ut\|un DIR : the QEMU guests of the trace (images in voodoo/trace/vm; own clones). prep: C: with the Cirrus driver (games_vm/ga.img), D: of vd_games_d (Unre … |
| `look.py` | look.py <name> [seconds before] [keys, e.g. Enter or Tab,Enter or 'text:abc' or 'click:400:300' or 'dbl:..' or 'run:command']...: acts on the machine that runs, then one picture board/vd_<name>.png |
| `samecode.py` | Compare the code of two source trees without their comments and white space. samecode.py <treeA> <treeB> [-v] every .sv/.svh/.v/.vh file in rtl/ and soc/ samecode.py --self-test A tree is a directory, or a git revision (then the files come from the repository  … |
| `synthrev.py` | synthrev.py <tag> <commit> <vm> [threads] [prog=SYNTH_AREA] [KEY=VALUE...]: build of a commit (rtl/, soc/ and fpga/ from git, the IP from the main tree) without touching the work tree |
| `utprof.py` | utprof.py <name> [seconds]: Unreal Tournament with Glide (UTGLBEN.BAT) from the desktop; when the demo runs: profile by JTAG (prof.py) and counters; then out of the game, the result |
| `utres.py` | result lines and the lines about Glide in the log of Unreal Tournament on the running machine |
| `utvar.py` | utvar.py <tag> <batch>[,<batch>...] [profile seconds]: the demo of Unreal Tournament with each batch file: profile, counters, picture (board/vd_<tag>_<batch>.png), result of the game |
| `vdall.py` | vdall.py <bitstream> <tag> [ut,unreal,gdi]: a bitstream with the Voodoo on the board: GDI pixel check, Unreal Tournament (demo, twice) and Unreal (time demo, two laps) with Glide, pictures every few seconds (board/vdall_<tag>_ut_NN.png, ..._un_NN.png; a sheet  … |
| `vdcdc.py` | vdcdc.py <vd3\|vd3b> <vm>: our own timing check on the reports of a routed build, area, and the skew of the Voodoo's queues between two clocks (vd_cdc.tcl) |
| `vdicons.py` | start files on the desktop for the games that use the 3D card, on the disks with its driver (img/vd_<name>.img, made by vdprep.py): Unreal Tournament (games_d), Unreal (games_a), Half-Life Uplink and Diablo II (games_c). C: of all these disks is th … |
| `vdparam.py` | vdparam.py <name>:<file>:<old>=><new>[;<file>:<old>=><new>] ...: variants of the Voodoo (text replaced in a copy of .build/wt/vd), each built and run over the recorded frames; one line each. Variants from a file: @<file>, one a line |
| `vdprep.py` | vdprep.py [other images, e.g. games_a lab]: finishes the test disk with the driver (img/vd_games_d.img): marks of a clean shutdown, no 3dfx logo at the start of every program (only on this disk), Unreal Tournament with Glide (UTGL.INI, UTGLBEN.BAT: same demo a … |
| `vdref.py` | vdref.py [tree]: the frames that the RTL drew from the recorded commands (vdtrace.py) against those of the software renderer (trace/vdtdraw.c, written on its own): colour and depth; a sheet with both and the difference x 8 |
| `vdtdraw.c` | a small software Voodoo Graphics (one TMU) that replays a .vdt file: proves that the trace is complete, gives reference pictures and exact pixel counts. Written from the SST-1 specification; independent of the RTL. Not claimed to be exact in the las … |
| `vdtrace.py` | vdtrace.py <tree>[,<tree>] [windows\|all] [think] [-v]: replays recorded frames of games in the Voodoo bench of the work trees (.build/wt/<tree>); one line a frame, checksums compared between the trees; -v: where the clocks go |
| `vdunreal.py` | the Glide driver of Unreal (from its own disc) onto img/vd_games_a.img; the batch file waits for no refresh, as in the test of Unreal Tournament |
| `vduplink.py` | vduplink.py <tag> [seconds of the first start] [options of the game]: the timedemo of Half-Life Uplink (ku1, three times; option sw: the game's own renderer; vsync: every swap waits for the retrace as the driver does by itself, a frame then takes a multiple of … |

## `vid/`：Pictures and video（linked into `.build/lab/vid/`）

| File | What it does |
|---|---|
| `bands.py` | bands.py <board.npy> <window> <ref.npy>...: for the pictures explain.py leaves over in a game that draws into the visible memory: pixels in no neighbouring picture of ANY of the recordings (each recording misses other pictures), and how they lie: a picture mis … |
| `dosref.py` | dosref.py [doom,heretic,hexen,strife] [step=3] [shift=5]: the reference pictures for board/dospix.py: every distinct picture of the first demo of the DOS games in QEMU (a clone of lab.img for each game that stops at the DOS prompt: BootGUI=0; all at the same t … |
| `dots.py` | dots.py <ref.npy> <recording.npy>...: all frames of a recording that differ from a picture of the reference by 1..60 pixels only: where, which values, and is the value the one of a pixel beside it / of the same pixel in an earlier picture? |
| `exact2.py` | exact2.py <board.npy> <ref.npy> [<ref.npy> ...]: distinct board frames that are identical to a frame of any reference recording |
| `explain.py` | explain.py <board.npy> <window> <ref.npy> [<ref.npy> ...]: every distinct board frame of a game that draws directly into the visible memory: identical to a reference frame / rows of neighbouring reference frames (tearing) / pixels of neighbouring frames / the  … |
| `fewpix.py` | fewpix.py <board.npy> <ref.npy> <frame:ref,...>: the few pixels that differ from the reference picture: position, value, in which neighbouring reference pictures the pixel has this value |
| `framematch.py` | framematch.py <ref.npy> <board.npy> [window]: every captured board frame against the complete set of reference frames. exact = identical to one reference frame; spliced = every row identical to the row of a reference frame inside the window (tearing); mixed =  … |
| `gapcheck.py` | gapcheck.py <board.npy> <frame,...> <ref.npy> <other recording.npy>...: a frame that no reference holds: are the distinct frames before and after it neighbours in the reference (the reference has a gap there)? Do the other recordings (other versions of the CPU … |
| `leftall.py` | leftall.py <board.npy> <window> <out.png> <ref.npy>...: ALL frames that explain.py leaves over: number, time, best reference, unexplained pixels, how the unexplained pixels lie (rows/columns), are they in a time gap between two references? Sheet: board \| best  … |
| `leftshow.py` | leftshow.py <board.npy> <ref.npy> <out.png> <frame:ref,...>: board \| reference \| places that differ \| after the best colour mapping still different |
| `leftzoom.py` | leftzoom.py <board.npy> <ref.npy> <out.png> <frame:ref,...> <x0,y0,x1,y1> [zoom]: part of the board frame \| of the reference frames before, best, after \| of the difference to the best, enlarged |
| `linesim.py` | the lines of GDICHK (seed 12345, 1500 operations) again: which of them differ between a software line (GDI's DIB engine) and a Bresenham line of the S3 when only (a) the direction at an exact tie and (b) the slope of a line clipped at the left edge … |
| `melt.py` | melt.py <recording.npy> <first> <last>: the opening melt of Doom: start delay of each of the 160 columns from the picture, compared with the sequence that Doom's random table gives from each of the 256 positions. y[0] = -(rnd%16); y[i] = y[i-1] + rnd%3 - 1, li … |
| `modever.py` | modever.py <png...>: compare captured frames with the exact MODECHK picture; prints every deviation (geometry and pixels) |
| `palmatch.py` | palmatch.py <board.npy> <ref.npy> [<ref.npy> ...]: board frames that are in no recording: is the picture that of a reference frame with another palette? Every colour of the reference frame must become one colour of the board frame (majority mapping, both direc … |
| `palorder.py` | palorder.py <wad> <recording.npy>...: every change of the palette in a recording: X/p -> X/q (the picture stays: palette written after the flip), X/p -> Y/q (both between two samples), and whether X/q was seen before Y/q. If the game wrote the palette BEFORE i … |
| `palproof.py` | palproof.py <board.npy> <ref.npy> <wad> <window> [frame,...]: frames that no reference holds: is there a reference picture k and a pair of the game's own palettes (PLAYPAL) so that EVERY pixel is the same palette index, shown with another palette? Without a li … |
| `palseq.py` | palseq.py <recording.npy> <wad> <first> <last> [recording2 first2 last2 ...]: sequence of distinct frames as (picture, palette): pictures that are equal except for the palette get the same letter; times when known |
| `q2amp.py` | q2amp.py <a.npy> <ref.npy> [jobs]: how far are the pictures of a from the reference sequence, when every row may take the most similar reference frame near the best one (tearing)? Brightness differences up to 12 of 187 come from Quake II's random light radii ( … |
| `q2bands.py` | q2bands.py <board.npy> <ref.npy> [jobs]: the board's Quake II pictures that no single reference frame explains, looked at in bands of 8 rows. Every band may come from its own reference frame (tearing: the picture is captured while the next frame is copied) and … |
| `q2class.py` | q2class.py <board.npy> <ref.npy>: Quake II frames of the board that are not in the reference sequence: how do they differ from the best reference frame? few = less than 3 % of the pixels (random particles) colour = one mapping of the colours explains at least  … |
| `q2look.py` | q2look.py <board.npy> <ref.npy> <out.png> <frame,...>: board frame \| the most similar reference frames before and after it (by structure) \| difference to the better one |
| `qrec.py` | qrec.py <qmp socket> <out.npy> <max_s> <decx> <decy> <WxH>: record every distinct picture of a slow-running guest (icount), RGB565, decimated |
| `qstep.py` | qstep.py <qmp socket> <out.npy> <slice_ms> <max_s> <decx> <decy>: run the guest in short slices, dump the screen after each one, keep every distinct frame (RGB565, decimated to the native resolution) as the reference for framematch.py. Stops when the picture s … |
| `refmem.py` | refmem.py <name> <MB> <slice ms> [smartdrv KB]: Doom's demo in a plain DOS guest of QEMU with another memory size, every distinct picture recorded (larger slices than the reference: a picture stays for 28 ms), then the frames with only a few different pixels ( … |
| `refmem2.py` | three memory sizes at the same time |
| `refmem3.py` | Strife's demo in QEMU with three other memory sizes: which pixels change against the reference? (the same places as on the board = Strife reads behind the end of a sprite) |
| `refmem4.py` | only the first part of Strife's demo (reference picture 995) in QEMU with other memory sizes / disk cache sizes / command line options: value at (186..190,113) |
| `refmem5.py` | the first part of Strife's demo in QEMU slowed down (-icount: some tics are not drawn, so the graphics are loaded in another order): value at (186..190,113) of reference picture 995 |
| `refs4.py` | refs4.py <name> <slice ms> <max s> <command> ...: a fresh DOS guest (QEMU, disk writes discarded), type the commands, record every distinct frame |
| `refs5.py` | when the Doom recording is done: finer reference recordings of Hexen, Heretic and Strife one after another |
| `showbad.py` | showbad.py <ref.npy> <board.npy> <out.png> <frame:ref> ...: board frame, best reference, difference |
| `strict.py` | strict.py <doom\|heretic\|hexen\|strife> <board.npy> <ref.npy>...: every distinct picture recorded from the board must be explained completely, pixel by pixel: identical the picture is in the reference recording (QEMU) palette one reference picture, every pixel t … |
| `tornpal.py` | tornpal.py <board.npy> <wad> <window> <frame,...> <ref.npy>...: for games that draw into the visible memory: is every pixel of the frame the pixel of one of the reference pictures near the place where the recording is (from the frames before and after it), als … |
| `where.py` | where.py <board.npy> <frame> <ref.npy> <first> <last> <out.png> <x0,y0,x1,y1> [zoom]: pixels of a board frame that none of the reference pictures first..last has; enlarged: board, marks, some reference pictures |

## `guest/`：Programs for the PC itself (`build.py` compiles them into `.build/lab/guest/`)

| File | What it does |
|---|---|
| `APPS.BAT` | all applications one after the other (apps2.py) |
| `RUNN.BAT` | nbench, Super PI, 7-Zip (rung.py) |
| `RUNS.BAT` | WinQuake and Quake II (rung.py) |
| `build.py` | build.py [name...]: compiles the test programs of this directory for Windows 98 into .build/lab/guest/<NAME>.EXE and lists imports that Windows 98 does not have |
| `colors.c` | colors.c - pictures with every level of every colour, to compare the monitor's signal bit by bit: 8 bits a pixel: a palette with all 64 levels of red, green, blue and grey (a VGA DAC has 6 bits); 16 and 32 bits a pixel: all levels in patterns of x and y. usage … |
| `crt98.c` | crt98.c - start-up code for test programs on Windows 98: only MSVCRT.DLL and KERNEL32.DLL, nothing of the mingw-w64 start-up files (they import functions that Windows 98 has not) |
| `ddprobe.c` | ddprobe.c - registers of all modes and an overlay; from flipchk.c - does a DirectDraw page flip show the other buffer? In every mode that has room for a back buffer: the front buffer gets picture 0, the back buffer picture 1; then flips, each picture held for  … |
| `dpspin.asm` | DPSPIN: a DPMI program (as DOS/4GW games are): 32-bit protected mode in a DOS box, known values in all registers for about 40 s; answers on port E9h |
| `dsk.asm` | dsk.asm - time of disk accesses through INT 13h, 8 sectors (4 KB) at a time: the same block again and again (no network, only the controller and the processor), then blocks in turn, then far apart. |
| `dspin.asm` | DSPIN: a DOS program that keeps known values in all registers for about 60 s and says so on port E9h |
| `flipchk.c` | flipchk.c - does a DirectDraw page flip show the other buffer? In every mode that has room for a back buffer: the front buffer gets picture 0, the back buffer picture 1; then flips, each picture held for a while. The picture carries its number (8 blocks at (32 … |
| `fliprun.c` | fliprun.c - a game's loop: draw the whole back buffer in one colour, flip, draw at once again. Every picture on the monitor must have ONE colour; a mixed one means that the driver was told too early that a flip was done and the drawing went into the buffer sti … |
| `gdichk.c` | gdichk.c - random GDI operations on the screen (S3 driver, drawing engine) and on a DIB section (software); every pixel compared. For the first error of every kind: position of the wrong pixels, and what the driver has programmed into the engine (own code) GDI … |
| `gdiregs.c` | gdiregs.c - times GDI operations and reads back what the S3 driver programmed into the drawing engine (own code) |
| `grun.c` | GRUN <seconds> <program and arguments>: start a program; when the time is over end it and everything it has started, and restore the display mode. So a series of games always starts from a clean desktop. GRUN <seconds> - starts nothing: ends what somebody else … |
| `mklinux.py` | mklinux.py [STEP ...] : makes the disk images of Linux for the FPGA PC: linux.img (CrunchBang++ 9 = Debian 9, i686, cut down) and linux_small.img (kernel, BusyBox, tests in a RAM disk) Everything that was downloaded runs only inside QEMU. The parts of the gues … |
| `mklnk.c` | MKLNK [list]: makes shortcuts on the desktop of Windows 98 from a list (default D:\ICONS\ICONS.LST), one per line, fields separated by \|: title \| program \| arguments \| directory \| icon file \| number of the icon in it \| 1 normal, 7 minimized Lines that begin wi … |
| `modechk.c` | modechk.c - shows an exactly known picture in every DirectDraw display mode and logs the CRTC registers (own code) |
| `modegdi.c` | modegdi.c - like modechk, but through ChangeDisplaySettings/GDI (the way SDL 1.2's windib driver sets modes): two-colour pattern, CRTC log |
| `play.py` | play.py <image>...: puts D:\PLAY.BAT on disk images (not on one that is running): "play" lists what is there, "play <name>" starts it. The list is made from the programs that are on the image |
| `rundos.c` | RUNDOS <directory> <command> [arguments]: starts a DOS program full screen in its directory; its window closes when it ends. For shortcuts on the desktop: the shell of Windows 98 does not take an .lnk to a DOS program (it wants a .pif), and COMMAND.COM /c does … |
| `setbpp.c` | SETBPP <bits> [width height]: the desktop with so many bits for a dot (kept in the registry), without a question; D:\BPP.TXT tells the mode afterwards |
| `snap.c` | SNAP [/t=<seconds>] [/n=<number>] [/every=<seconds>] [/eip=<from>-<to>] [/any] [/key=<virtual key>] [/wait=<seconds>] [/quit]: stops the machine at an instruction of the running program and holds it while the host reads the memory (tools/lab/board/snap.py); th … |
| `spin.c` | SPIN <seconds>: keeps known values in all registers, in x87 and in flags, and checks them in a loop: a snapshot (snap.c) must not change anything for the program it stops. Result on the screen and on port E9h |
| `vgam.asm` | vgam.asm - VGA BIOS modes one after another, each with a picture that shows its whole width: a frame of the brightest colour around the picture, colour bars, a diagonal. |

## `archive/`：Analysis scripts that the documents name, as they were when they were used（not kept up; paths and formats may have changed）

| File | What it does |
|---|---|
| `cptr.py` | cptr.py <scene> <first clock> <clocks> [warm] [insns] [tree]: trace of both data caches clock by clock in a copy of the RTL (v/cptr); prints the changes |
| `cpview.py` | cpview.py <first clock offset> <clocks>: compact view of ck/h/cptr.txt, one line for each clock in which something changed; addresses as line numbers relative to the first one of their 1 MiB region |
| `dtana.py` | dtana.py <name>: what the guest did with the disk (trace of disktrace.py): per scenario requests, time waiting for the network, repeated blocks, sequential share; then a model of other schemes on the same trace |
| `equiv.py` | equiv.py ref,var[,var...] [--insns N]: deterministic runs (--det), compare retired-PC and committed-store streams |
| `fecmp.py` | fecmp.py <probe build a> <probe build b> <insns> <jobs> <set/prefix,...>: front end numbers of two probe builds side by side (deterministic runs) |
| `ffs.py` | ffs.py <tag> [min bits] [instance substring]: arrays of flip-flops (names with an index before the bit index), with the LUTs that drive or carry the same name. Candidates for RAM. |
| `governor.py` | governor.py <seconds> <worktree>[,<worktree>...]: simulations started below .build/wt/<worktree> run on the efficiency cores (taskpolicy -b), so that the Vivado machines get the others. Only processes of my own sub-agents, found by the path in their command li … |
| `iq3.py` | builds the two queue experiments (one after the other: the computer is busy), then compares them with the same source without the change (clk7a) in scenes of every kind |
| `mk.py` | mk.py <source tree> [out binary]: build the core test bench of a tree (sim/tb_k62); the old binary is removed first, errors are shown |
| `mk_tomcatv.py` | the grid sweep of the tomcatv-like program as a program without an operating system, any number of columns (hunt for the wrong reciprocal of v6.4) |
| `mkra.py` | mkra.py <out.ini> [seed]: a Red Alert mission file made from scratch: two large armies attack each other around the start view (own data, no game files used) |
| `noram.py` | noram.py <build log>: arrays that Vivado did not make a RAM although asked to, or dissolved into registers; and the RAMs of the final report with their size |
| `opt_afifo_eq.py` | opt_afifo_eq.py [workdir] - check of a proposed change of vid_afifo (soc/vid_mem_port.sv; nothing in soc/ is changed): the free entry is written in every clock while the FIFO is not full, only the pointers wait for 'we'. Two unrelated clocks, random writes and … |
| `opt_bridge_eq.py` | opt_bridge_eq.py [workdir] - lock-step check of a proposed change of soc/ku5p_ddr4_bridge.sv (nothing in soc/ is changed): the address and data registers wf_addr, rf_req_addr, pend_addr_q, pend_wdata_q are loaded whenever they are free, only the pointers and t … |
| `opt_clk.py` | opt_clk.py tag... - clock tree of clk_soc: root, arrival at launch (max) and capture (min) by position, skew by direction |
| `opt_dist.py` | opt_dist.py tag... - per loop, over the fully reported paths: largest fan-out, longest single net, distance start -> end and way travelled (slice columns / rows) |
| `opt_gone.py` | opt_gone.py tag... - fixed placement: how much the WNS improves when a group of paths is removed and the next one decides (ps), and endpoints left within 0.1 ns of the old WNS |
| `opt_hops.py` | opt_hops.py tag [regex of 'loop \| start -> end'] [max] - hop by hop list of fully reported paths: arrival inside the cycle, cell, net delay and fan-out |
| `opt_idx_eq.py` | opt_idx_eq.py [workdir] - the address enters the index of all six tagged predictor tables (rtl/bpu.sv fold_idx1..6) only as one common XOR term of 14 bits, pcx(pc) = {pc[13:12]^pc[1:0], pc[11:0]^pc[23:12]}: checked with the functions of the RTL on 2 million ra … |
| `opt_l1i_eq.py` | opt_l1i_eq.py [workdir] - lock-step check of a proposed change of rtl/l1i_cache.sv (nothing in rtl/ is changed): 'the line in F2 is invalidated in this clock' from flip-flops only f2_snoop_hit = sn_s1_v_q && ({sn_s1_tag_q, sn_s1_idx_q} == f2_addr_q[31:5]) inst … |
| `opt_loops.py` | opt_loops.py [-v] tag... - endpoints of route_paths.rpt sorted into functional loops; counts at 0.05/0.1/0.2/0.3 ns behind the worst path |
| `opt_pkg2.py` | opt_pkg2.py tag... - how many critical endpoints each proposed change removes (each endpoint counted once, in this order), and what is left. X: same clocks, no area; Y: a rare operation or a device takes one clock more; Z: restructured, same clocks |
| `opt_pred.py` | opt_pred.py - does the state after placement / phys_opt predict the routed result? Numbers from opt_runs.py (all runs that were routed to the end) |
| `opt_rare.py` | opt_rare.py tag... - loops I1 / I2 (issue): share of endpoints whose worst path starts at a condition of a rare operation; and which start registers dominate |
| `opt_runs.py` | opt_runs.py - one line per build log found: clock, directives, WNS/TNS after place / phys_opt / first route pass / route end / final, congestion level, run times |
| `opt_skew.py` | opt_skew.py tag... - what is left of the period that is neither logic nor routing (skew + setup + uncertainty), for all paths in route_paths.rpt; exact skew for the 20 worst paths from route_timing.rpt |
| `opt_struct.py` | opt_struct.py tag... - for every loop: distance of its worst endpoint from the WNS and endpoints within 0.1 ns in each build; sorted by the LARGEST distance over the builds (small = comes back in every build) |
| `pd2.py` | pd2.py <timing report> <regular expression of the start> <regular expression of the end> [n]: nets of the worst paths between them (arrival, fan-out, delay, name), with the number of such paths |
| `q2rec.py` | every picture of Quake II's timedemo q2demo1 at 640x480 (software renderer) in QEMU -> vid/ref/q2demo640.npy (RGB565), the reference for the board's pictures (q2match.py) |
| `rasana.py` | rasana.py <build> <warm> <insns> <scene>...: wrongly predicted returns: where, and how the true target relates to the return stack |
| `second.py` | second.py <finished tag> <new tag> <vm> <threads> <place directive> [KEY=VALUE...]: place and route the netlist of another build again with another directive: waits until the first build has written post_opt.dcp and started its placement, copies its sources (t … |
| `sysop2.py` | sysop2.py <build with PERF_PROBE> <warm> <insns> <jobs> <scene>...: like sysops.py with a chosen warm-up: the system operations with the largest share of the time, with their names, and the summary of the slots |
| `tiny.py` | tiny.py <tag> <new tag> <vm> <threads>: the last picoseconds of a routed build: single steps of the post-route optimization, one after the other, each followed by the timing; writes checkpoint, reports and bitstream when setup and hold are met (or when it got  … |
| `viotrace.py` | viotrace.py <dos\|win> <image> <directory of Doom> [seconds] [name]: Doom's demo in QEMU (disk writes discarded), trace of the VGA port writes: how long before / after a page flip (CRTC 0Ch) does the game (or Windows) write the palette (3C8h/3C9h)? |
