# ku5p-x86 — Quick Build, Verification & Benchmark Targets
RTL := \
	rtl/x86_k62_pkg.sv rtl/int_alu.sv rtl/int_muldiv.sv rtl/bpu.sv \
	rtl/l1i_cache.sv rtl/l1d_cache.sv rtl/l2_uram_cache.sv \
	rtl/x87_expand.sv rtl/x87_divsqrt_rom.sv rtl/x87_trans_rom.sv rtl/x87_trans.sv rtl/mmx_unit.sv rtl/x87_fpu.sv \
	rtl/lfb_rbuf.sv rtl/lsu.sv rtl/x86_len_dec.sv rtl/x86_uop_dec.sv rtl/ucode_seq.sv \
	rtl/uop_cache.sv rtl/fetch_decode.sv rtl/sys_unit.sv rtl/mmu_tlb.sv rtl/free_ring.sv rtl/ooo_backend.sv \
	rtl/x86_k62_top.sv

.PHONY: regress regress-full regress-soc regress-mutants help lint build ut smoke test fuzz test-sys test-paging test-soc perf-sys probes bench bench-full soc-build clean

help:
	@echo "Targets:"
	@echo "  make regress     - AFTER EVERY CHANGE: lint, module benches, directed tests, corpus of old failures, random programs, probes"
	@echo "  make regress-full | regress-soc | regress-mutants - long version | the PC around the core | do the tests find the known defects?"
	@echo "  make lint        - Verilator -Wall zero-warning lint"
	@echo "  make build       - Compile Verilator simulator (sim/tb_k62)"
	@echo "  make soc-build   - Compile standalone PC SoC Verilator simulator (soc/sim/tb_pc_soc)"
	@echo "  make ut          - Fast standalone module UTs (Vivado lint, len_dec, DDR4 CDC, UDP, HDMI, F0)"
	@echo "  make smoke       - Rebuild + Tier F0 unit (5) + F1 conformance (33)"
	@echo "  make test        - Rebuild + F0 + F1 + F2 fast Unicorn fuzz (151)"
	@echo "  make fuzz        - Rebuild + F0 + F1 + F2 FULL Unicorn fuzz (459)"
	@echo "  make test-sys    - M1.2 Protected Mode / IRQ / HLT / IOPB / OoO race suite (10)"
	@echo "  make test-paging - M1.3 PIPT 2-Level Paging MMU / PSE / Atomic #PF suite (7)"
	@echo "  make test-soc    - M2/M3 Standalone PC SoC + HDMI 720p60 A/V + GbE UDP suite"
	@echo "  make perf-sys    - System/Paging/OS Context-Switch microbenchmarks (5)"
	@echo "  make probes      - Run 14 single-factor microarchitectural probes"
	@echo "  make bench       - Run fast macro benchmark suite (12 workloads)"
	@echo "  make bench-full  - Run ALL 19 macro benchmarks vs v5.6 baseline"
	@echo "  make clean       - Remove Verilator build artifacts"

lint:
	verilator --lint-only -Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME \
		--top-module x86_k62_top $(RTL)

build:
	verilator --cc --exe --build -j 0 -O3 --x-assign 0 \
		-Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME \
		-DSIMULATION --top-module x86_k62_top -Mdir sim/obj_dir \
		-o ../tb_k62 $(RTL) sim/tb_k62.cpp

soc-build:
	verilator --cc --exe --build -j 0 -O3 -CFLAGS "-O3 -march=native" --x-assign 0 --x-initial 0 \
		--timescale-override 1ns/1ps \
		-Wno-lint -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-MULTIDRIVEN \
		-Wno-UNOPTFLAT -Wno-ASCRANGE -Wno-REALCVT -Wno-DECLFILENAME \
		-Wno-PINCONNECTEMPTY -Wno-TIMESCALEMOD \
		-DSIMULATION $(SOC_VFLAGS) --top-module pc_soc_top -Mdir soc/sim/obj_dir \
		-o ../tb_pc_soc -f soc/soc_files.f soc/sim/tb_pc_soc.cpp

# The x87 transcendental unit: tables and microprograms (the RTL file is written by the script), module bench against exact values
trans-rom:
	python3 tools/x87_trans_gen.py --write
trans:
	python3 sim/regress.py --only '^trans_|x87_trans_rom'

# The drawing engine against the engine of an earlier revision: random commands, memories and registers compared
S3_REF ?= 80144b0
s3-accel-cmp:
	mkdir -p soc/sim/s3_accel_cmp/obj_dir
	git show $(S3_REF):soc/vendor/s3/s3_accel.sv | sed 's/^module s3_accel (/module s3_accel_ref (/' > soc/sim/s3_accel_cmp/obj_dir/ref.sv
	verilator --cc --exe --build -j 4 -O3 -CFLAGS "-O3" -Wno-fatal -Wno-lint --timescale-override 1ns/1ps --top-module top \
		-Mdir soc/sim/s3_accel_cmp/obj_dir -o ../tb_s3_accel soc/sim/s3_accel_cmp/top.sv soc/sim/s3_accel_cmp/obj_dir/ref.sv \
		soc/vendor/s3/s3_accel.sv soc/sim/s3_accel_cmp/tb.cpp > /dev/null
	soc/sim/s3_accel_cmp/tb_s3_accel 20000 1
	soc/sim/s3_accel_cmp/tb_s3_accel 1 1 speed

# Posted writes into the window at A0000h (all modes, banks, registers) against the same card with a handshake for every access
win-post:
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O3" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module top -Mdir soc/sim/win_post/obj_dir -o ../tb_win_post \
		soc/sim/win_post/top.sv soc/konst.sv soc/vendor/s3/ega.sv soc/vendor/s3/s3_accel.sv soc/vendor/s3/s3_overlay.sv soc/vendor/s3/s3_trio64.sv soc/pc_piix_ide.sv soc/pc_s3_pci_bridge.sv soc/sim/win_post/tb.cpp > /dev/null
	for s in 1 2 3 4; do soc/sim/win_post/tb_win_post 60 $$s & p="$$p $$!"; done; for q in $$p; do wait $$q || exit 1; done

# The S3 with 4 MB (memory port, DDR4 bridge) against the 1 MB version (every clock of the raster) and an ideal drawing engine
s3-big:
	$(MAKE) s3-big-build
	$(MAKE) -j9 s3-big-modes-0 s3-big-modes-1 s3-big-modes-2 s3-big-modes-3 s3-big-dd-0 s3-big-dd-1 s3-big-dd-2 s3-big-dd-3 s3-big-engine
s3-big-build:
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O3" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module top -Mdir soc/sim/s3_big/obj_dir -o ../tb_s3_big \
		soc/sim/s3_big/top.sv soc/konst.sv soc/vendor/s3/ega.sv soc/vendor/s3/s3_accel.sv soc/vendor/s3/s3_overlay.sv soc/vendor/s3/s3_trio64.sv \
		soc/vid_mem_port.sv soc/ku5p_ddr4_bridge.sv soc/sim/s3_big/tb.cpp > /dev/null
s3-big-modes-%:
	soc/sim/s3_big/tb_s3_big raster soc/sim/s3_crtc/modes.txt $* 4
s3-big-dd-%:
	soc/sim/s3_big/tb_s3_big raster soc/sim/s3_crtc/modes_dd.txt $* 4
# (one true colour mode: the picture and a cursor that is moved while it is displayed)
s3-cursor: s3-big-build
	soc/sim/s3_big/tb_s3_big raster soc/sim/s3_crtc/modes_dd.txt 2 1000
s3-big-engine:
	soc/sim/s3_big/tb_s3_big engine soc/sim/s3_crtc/modes.txt 1 3000

# The drawing engine against an independent software model: 8, 16 and 32 bits a pixel, all bases and ways to write colours
s3-model:
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O3" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module top_model \
		-Mdir soc/sim/s3_accel_cmp/obj_model -o tb_s3_model soc/sim/s3_accel_cmp/top_model.sv soc/vendor/s3/s3_accel.sv soc/sim/s3_accel_cmp/tb_model.cpp > /dev/null
	soc/sim/s3_accel_cmp/obj_model/tb_s3_model 3000 1

# Every VESA mode of the video BIOS on the whole PC (needs: make soc-build SOC_VFLAGS=-GS3_MB=4)
vesa-modes:
	python3 sim/test_vesa_modes.py

# The video side of the DDR4: all clients at random against a memory model; the HDMI scaler with its frame store
vid-port:
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O3" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module vid_port_wrap -Mdir sim/obj_vid_port -o ../tb_vid_port \
		soc/ku5p_ddr4_bridge.sv soc/vid_mem_port.sv sim/vid_port_wrap.sv sim/tb_vid_port.cpp > /dev/null
	$(MAKE) vid-scaler-build
	$(MAKE) -j 5 vid-port-1 vid-port-2 vid-port-3 vid-port-4 vid-port-5
vid-scaler-build:
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O3" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module vid_scaler_wrap -Mdir sim/obj_scaler -o ../tb_scaler \
		soc/ku5p_ddr4_bridge.sv soc/vid_mem_port.sv soc/pc_video_scaler_720p.sv sim/vid_scaler_wrap.sv sim/tb_scaler.cpp > /dev/null
# (the quick regression: the heaviest writes; the memory stops now and then)
vid-scaler: vid-scaler-build
	$(MAKE) -j 2 vid-port-4 vid-port-5
vid-port-1:
	sim/tb_vid_port 1 2000000 && sim/tb_vid_port 2 2000000
vid-port-2:
	sim/tb_scaler 0
vid-port-3:
	sim/tb_scaler 1
vid-port-4:
	sim/tb_scaler 2
vid-port-5:
	sim/tb_scaler 3

# The samples of the Sound Blaster and of the OPL3 on their way into the mixer, two real clocks and wires of different lengths (tb_audio_cdc: milliseconds)
SND := soc/vendor/pc_chipset
audio-cdc:
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O2" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module audio_cdc_wrap -Mdir sim/obj_audio_cdc -o tb_audio_cdc \
		$(SND)/sound/opl3/opl3_pkg.sv $(SND)/common/synchronizer.sv $(SND)/common/cdc_vector_handshake_continuous.sv $(SND)/common/simple_fifo.v $(SND)/sound/opl3/dac_prep.sv \
		$(SND)/sound/sound_dsp.v $(SND)/sound/sound.v soc/pc_audio_mixer.sv sim/audio_cdc_wrap.sv sim/tb_audio_cdc.cpp > /dev/null
	sim/obj_audio_cdc/tb_audio_cdc 10

# The link to the host: network, disk store in the DDR4, input packets (tb_link: seed, milliseconds, packets lost of 1000)
link-build:
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O2" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module link_wrap -Mdir sim/obj_link -o ../tb_link \
		soc/ku5p_ddr4_bridge.sv soc/net/ku5_net.sv soc/net/ku5_store.sv soc/net/sd_phy.sv soc/net/sd_reader.sv soc/net/ku5_card.sv soc/net/ku5_link.sv sim/link_wrap.sv sim/tb_link.cpp > /dev/null
	verilator --cc --exe --build -j 4 -O3 --x-assign fast -CFLAGS "-O2" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module link_wrap -Mdir sim/obj_link_rev -o ../tb_link_rev \
		soc/ku5p_ddr4_bridge.sv soc/net/ku5_net.sv soc/net/ku5_store.sv soc/net/sd_phy.sv soc/net/sd_reader.sv soc/net/ku5_card.sv soc/net/ku5_link.sv sim/link_wrap.sv sim/tb_link_rev.cpp > /dev/null
	verilator --cc --exe --build -j 4 -O2 --x-assign fast -CFLAGS "-O2" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module link_phy_wrap -Mdir sim/obj_link_phy -o ../tb_link_phy \
		soc/net/rgmii_phy_ku5p.sv soc/net/ku5_net.sv sim/link_phy_wrap.sv sim/tb_link_phy.cpp > /dev/null
link: link-build
	$(MAKE) -j 4 link-1 link-2 link-3 link-4 link-5
link-1:
	sim/tb_link 1 300 0 calm
link-2:
	sim/tb_link 2 400 0
link-3:
	sim/tb_link 3 400 20
link-4:
	sim/tb_link 4 400 80
# (single races, found by a review; the real PHY module at 1000 and 100 Mbit/s)
link-5:
	for t in ack wake late abort again reset look old disk place ver time; do sim/tb_link_rev $$t || exit 1; done
	sim/tb_link_rev full 512
	sim/tb_link_phy

# The virtual keyboard and mouse at the keyboard controller, as programs see them at the ports 60h and 64h (tb_vhid: tests, seed=N); the second build has the times of the board
VHID := verilator --cc --exe --build -j 3 -O3 --x-assign unique --x-initial unique -CFLAGS "-O3" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module vhid_wrap \
	soc/vendor/pc_chipset/common/simple_fifo.v soc/vendor/pc_chipset/ps2.v soc/ku5_vhid.sv sim/vhid_wrap.sv sim/tb_vhid.cpp
vhid-build:
	$(VHID) -Mdir sim/obj_vhid -o ../tb_vhid > /dev/null
	$(VHID) -GCLK_HZ=164000000 -GGAP_US=300 -GREPORT_US=5000 -Mdir sim/obj_vhid_real -o ../tb_vhid_real > /dev/null
vhid: vhid-build
	$(MAKE) -j 3 vhid-1 vhid-2 vhid-3
vhid-1:
	sim/tb_vhid all
vhid-2:
	sim/tb_vhid_real bios dos
vhid-3:
	sim/tb_vhid_real win98 fast random

# The PC's disk from the microSD card: reader, local host, store, with a model of a card and of a host that comes and goes (tb_card: test, seed, milliseconds);
# the second build has the slow clock of the board at the beginning
CARD_SRC := soc/ku5p_ddr4_bridge.sv soc/net/ku5_net.sv soc/net/ku5_store.sv soc/net/sd_phy.sv soc/net/sd_reader.sv soc/net/ku5_card.sv soc/net/ku5_link.sv sim/card_wrap.sv sim/tb_card.cpp
CARD := verilator --cc --exe --build -j 4 -O3 --x-assign unique --x-initial unique -CFLAGS "-O2" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module card_wrap
card-build:
	$(CARD) -Mdir sim/obj_card -o ../tb_card $(CARD_SRC) > /dev/null
	$(CARD) -GSLOW=640 -Mdir sim/obj_card_640 -o ../tb_card_640 $(CARD_SRC) > /dev/null
card: card-build
	$(MAKE) -j 4 card-1 card-2 card-3 card-4 card-5 card-6
card-1:
	sim/tb_card places
	sim/tb_card boot
	sim/tb_card claim
	sim/tb_card cable
card-2:
	sim/tb_card alien
card-3:
	sim/tb_card stall
	sim/tb_card kinds
	sim/tb_card_640 boot
card-4:
	sim/tb_card bad
card-5:
	sim/tb_card mix $(CARD_SEED) 40
	sim/tb_card fill
card-6:
	sim/tb_card wide $(CARD_SEED) 40
CARD_SEED ?= 1

# The whole FPGA with a card in the slot (10 minutes)
card-soc:
	python3 -B sim/test_card_soc.py --build

# The card tool (a bitstream of its own that writes the microSD card): its RTL with a model of a card, driven by the real program tools/ku5_card.py over UDP
card-tool-build:
	verilator --cc --exe --build -j 4 -O3 --x-assign unique --x-initial unique -CFLAGS "-O2" -Wno-fatal -Wno-lint -DSIMULATION --timescale-override 1ns/1ps --top-module card_core -Mdir sim/obj_card_tool -o ../tb_card_tool \
		soc/net/sd_phy.sv soc/cardtool/sd_remote.sv soc/cardtool/card_net.sv soc/cardtool/card_core.sv sim/tb_card_tool.cpp > /dev/null
card-tool: card-tool-build
	python3 -B sim/test_ku5_card.py

# Displayed columns of every Win98 S3 driver mode
s3-crtc:
	verilator --cc --exe --build -j 4 -O3 -Wno-fatal -Wno-lint --timescale-override 1ns/1ps --top-module top \
		-Mdir soc/sim/s3_crtc/obj_dir -o ../tb_s3_crtc soc/sim/s3_crtc/top.sv soc/konst.sv soc/vendor/s3/ega.sv \
		soc/vendor/s3/s3_accel.sv soc/vendor/s3/s3_overlay.sv soc/vendor/s3/s3_trio64.sv soc/sim/s3_crtc/tb.cpp > /dev/null
	soc/sim/s3_crtc/tb_s3_crtc soc/sim/s3_crtc/modes.txt

# Quick regression after a change of the RTL (sim/regress.py; tests/README.md)
regress:
	python3 sim/regress.py quick
regress-full:
	python3 sim/regress.py full
regress-soc:
	python3 sim/regress.py soc
regress-mutants:
	python3 sim/regress.py mutants

ut:
	python3 sim/run_ut_suite.py

smoke:
	python3 sim/run_ut_suite.py
	python3 sim/run_func_suite.py --rebuild --mode smoke

test:
	python3 sim/run_func_suite.py --rebuild --mode fast

fuzz:
	python3 sim/run_func_suite.py --rebuild --mode full

test-sys: build
	python3 sim/test_sys_m12.py

test-paging: build
	python3 sim/test_paging_m13.py

test-soc: soc-build
	python3 sim/test_soc_m2.py
	python3 sim/test_pc_chipset_std.py
	python3 -B sim/test_ku5_server.py

perf-sys: build
	python3 sim/perf_sys_probes.py

FMAX ?= 166.667      # MHz of the processor in the bitstream (vd15); the baseline v5.6 ran at 192.2: compare clocks, not seconds

probes: build
	python3 sim/run_perf_suite.py --mode probes --ddr-lat 25 --fmax $(FMAX) --compare tests/baselines/v5.6.json

bench: build
	python3 sim/run_perf_suite.py --mode fast --ddr-lat 25 --fmax $(FMAX) --compare tests/baselines/v5.6.json

bench-full: build
	python3 sim/run_perf_suite.py --mode full --ddr-lat 25 --fmax $(FMAX) --compare tests/baselines/v5.6.json

clean:
	rm -rf sim/obj_dir sim/obj_len_dec sim/obj_ddr4_br sim/obj_link sim/obj_hdmi sim/obj_ata sim/obj_rtc \
		sim/tb_k62 sim/tb_len_dec sim/tb_ddr4_bridge sim/tb_link sim/tb_hdmi_av sim/tb_ata_ide sim/tb_atapi sim/tb_pcf8563_rtc sim/__pycache__
