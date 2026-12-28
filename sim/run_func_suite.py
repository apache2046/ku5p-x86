#!/usr/bin/env python3
"""Master Functional & ISA Conformance Regression Gate for x86_k62_ku5p.

Tiers:
  --fast : F0 unit tests (5) + F1 conformance corner cases (21) + F2 quick fuzz (--scale 0.5, ~140 tests)
  --full : F0 unit tests (5) + F1 conformance corner cases (21) + F2 full fuzz (--scale 1.5, 414 tests)
  --lint : Also run Verilator -Wall lint-only check first (default: on)
"""
import argparse
import importlib.util
import os
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def unicorn_py():
    if importlib.util.find_spec("unicorn") is not None:
        return [sys.executable]
    if shutil.which("uv") is not None:
        return ["uv", "run", "--with", "unicorn", "python3"]
    return [sys.executable]
RTL_ORDER = [
    "rtl/x86_k62_pkg.sv", "rtl/int_alu.sv", "rtl/int_muldiv.sv", "rtl/bpu.sv",
    "rtl/l1i_cache.sv", "rtl/l1d_cache.sv", "rtl/l2_uram_cache.sv",
    "rtl/x87_expand.sv", "rtl/x87_divsqrt_rom.sv", "rtl/x87_trans_rom.sv", "rtl/x87_trans.sv", "rtl/mmx_unit.sv", "rtl/x87_fpu.sv",
    "rtl/lfb_rbuf.sv", "rtl/lsu.sv", "rtl/x86_len_dec.sv", "rtl/x86_uop_dec.sv", "rtl/ucode_seq.sv",
    "rtl/uop_cache.sv", "rtl/fetch_decode.sv", "rtl/sys_unit.sv", "rtl/mmu_tlb.sv", "rtl/ooo_backend.sv",
    "rtl/x86_k62_top.sv",
]


def run_step(title, cmd):
    t0 = time.time()
    print(f"\n>>> [{title}]", flush=True)
    r = subprocess.run(cmd, cwd=ROOT)
    dt = time.time() - t0
    if r.returncode != 0:
        print(f"!!! FAILED [{title}] after {dt:.1f}s (rc={r.returncode})", flush=True)
        sys.exit(r.returncode)
    print(f"+++ PASSED [{title}] ({dt:.1f}s)", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["smoke", "fast", "full"], default="fast")
    ap.add_argument("--no-lint", action="store_true")
    ap.add_argument("--rebuild", action="store_true", help="Rebuild sim/tb_k62 with -Wall first")
    args = ap.parse_args()

    t_all = time.time()
    if args.rebuild:
        run_step(
            "Verilator -Wall Build",
            ["verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0",
             "-Wall", "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-DECLFILENAME",
             "-DSIMULATION", "--top-module", "x86_k62_top", "-Mdir", "sim/obj_dir",
             "-o", "../tb_k62"] + RTL_ORDER + ["sim/tb_k62.cpp"],
        )
    elif not args.no_lint:
        run_step(
            "Verilator -Wall Lint",
            ["verilator", "--lint-only", "-Wall", "-Wno-UNUSEDSIGNAL",
             "-Wno-UNUSEDPARAM", "-Wno-DECLFILENAME", "--top-module", "x86_k62_top"]
            + RTL_ORDER,
        )

    py = unicorn_py()
    run_step("Tier F0: Core Unit Tests (5)", py + ["sim/unit_tests.py"])
    run_step("Tier F1: Corner-Case & Win32 Conformance (36 cases / 42 runs)", py + ["sim/func_conformance.py"])
    run_step("Tier F1b: 16-Bit Mode, Segments & Prefix Peel (4 cases)", py + ["sim/test_mode16_seg.py"])
    run_step("Tier F1c: x87 Transcendentals, FPREM1 IEEE & INS/OUTS", [sys.executable, "sim/test_x87_trans.py"])
    run_step("Tier F1d: M1.2 Protected-Mode & V86 End-to-End System Suite (8 cases)", [sys.executable, "sim/test_sys_m12.py"])
    run_step("Tier F1e: M1.3 2-Level Paging MMU End-to-End Suite (6 cases)", [sys.executable, "sim/test_paging_m13.py"])
    if os.path.isdir(os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "x86_graphics_reference_library/verification/80386-protected/v1")):
        run_step("Tier F1f: 86Box 80386 Protected-Mode, V86 & Paging Suite (122 files / 6,100 cases)", [sys.executable, "sim/test_protected_mode.py", "--include-paging"])

    if args.mode == "fast":
        run_step(
            "Tier F2: Unicorn Fuzz Gate (--scale 0.5, 151 tests)",
            py + ["sim/fuzz_unicorn.py", "--scale", "0.5", "--stop-on-fail"],
        )
    elif args.mode == "full":
        run_step(
            "Tier F2: Full Unicorn Fuzz Sign-Off (--scale 1.5, 459 tests)",
            py + ["sim/fuzz_unicorn.py", "--scale", "1.5", "--stop-on-fail"],
        )

    print(f"\n=== ALL FUNCTIONAL GATES ({args.mode.upper()}) PASSED in {time.time() - t_all:.1f}s ===")


if __name__ == "__main__":
    main()
