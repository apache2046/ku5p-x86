# ku5p-x86 — Quick Build, Verification & Benchmark Targets
RTL := \
	rtl/x86_k62_pkg.sv rtl/int_alu.sv rtl/int_muldiv.sv rtl/bpu.sv \
	rtl/l1i_cache.sv rtl/l1d_cache.sv rtl/l2_uram_cache.sv \
	rtl/x87_expand.sv rtl/x87_divsqrt_rom.sv rtl/x87_trans_rom.sv rtl/x87_trans.sv rtl/x87_fpu.sv \
	rtl/lsu.sv rtl/x86_len_dec.sv rtl/x86_uop_dec.sv rtl/ucode_seq.sv \
	rtl/uop_cache.sv rtl/fetch_decode.sv rtl/sys_unit.sv rtl/mmu_tlb.sv rtl/ooo_backend.sv \
	rtl/x86_k62_top.sv

.PHONY: help lint build smoke test fuzz probes bench bench-full clean

help:
	@echo "Targets:"
	@echo "  make lint       - Verilator -Wall zero-warning lint"
	@echo "  make build      - Compile Verilator simulator (sim/tb_k62)"
	@echo "  make smoke      - Rebuild + Tier F0 unit (5) + F1 conformance (33)"
	@echo "  make test       - Rebuild + F0 + F1 + F2 fast Unicorn fuzz (151)"
	@echo "  make fuzz       - Rebuild + F0 + F1 + F2 FULL Unicorn fuzz (459)"
	@echo "  make probes     - Run 14 single-factor microarchitectural probes"
	@echo "  make bench      - Run fast macro benchmark suite (12 workloads)"
	@echo "  make bench-full - Run ALL 19 macro benchmarks vs v5.6 baseline"
	@echo "  make clean      - Remove Verilator build artifacts"

lint:
	verilator --lint-only -Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME \
		--top-module x86_k62_top $(RTL)

build:
	verilator --cc --exe --build -j 0 -O3 --x-assign 0 \
		-Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME \
		-DSIMULATION --top-module x86_k62_top -Mdir sim/obj_dir \
		-o ../tb_k62 $(RTL) sim/tb_k62.cpp

smoke:
	python3 sim/run_func_suite.py --rebuild --mode smoke

test:
	python3 sim/run_func_suite.py --rebuild --mode fast

fuzz:
	python3 sim/run_func_suite.py --rebuild --mode full

probes: build
	python3 sim/run_perf_suite.py --mode probes --ddr-lat 25 --fmax 192.20 --compare tests/baselines/v5.6.json

bench: build
	python3 sim/run_perf_suite.py --mode fast --ddr-lat 25 --fmax 192.20 --compare tests/baselines/v5.6.json

bench-full: build
	python3 sim/run_perf_suite.py --mode full --ddr-lat 25 --fmax 192.20 --compare tests/baselines/v5.6.json

clean:
	rm -rf sim/obj_dir sim/tb_k62 sim/__pycache__
