#!/usr/bin/env python3
"""
run_ut_suite.py — Fast Standalone Module Unit Test Suite (`make ut`)

Runs targeted hardware-block unit tests in seconds for rapid regression
during RTL, chipset, HDMI, Gigabit UDP, DDR4 CDC, and Vivado bring-up:
  [UT0] Vivado 2025.2 Synthesis Safety Lint (mixed casez wildcards, ASYNC_REG)
  [UT1] x86_len_dec.sv Exhaustive 256-Opcode 16b/32b + ModR/M/SIB Predecode UT
  [UT2] ku5p_ddr4_bridge.sv Async CDC (122.92 MHz <-> 250 MHz MIG) 6/6 UT
  [UT3] ku5_link: network, disk store in the DDR4, input, console
  [UT4] pc_hdmi_av.sv + pc_video_scaler_720p.sv 720p60 + 48 kHz Audio CDC 5/5 UT
  [UT5] tools/ku5_server.py: disk, input, restarts
  [UT5d] CD-ROM drive: tools/ku5_atapi.py alone; pc_atapi_cd.sv at the link to the host, with a host model and with tools/ku5_atapi.py
  [UT5e] Snapshots: tools/lab/board/snap.py through the server, sim/snap_ckpt.py (the parts with the RTL: sim/test_snap.py --tb, --soc)
  [UT6] Core x86_k62_top Tier-F0 Unit Tests (5/5, if tb_k62 built or --with-cpu)
"""
import argparse
import importlib.util
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIM  = os.path.join(ROOT, "sim")


def needs_rebuild(target, deps):
    if not os.path.exists(target):
        return True
    t_mtime = os.path.getmtime(target)
    return any(os.path.getmtime(os.path.join(ROOT, d)) > t_mtime for d in deps)


def run_cmd(cmd, cwd=ROOT, must_contain=None, label=""):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0 or (must_contain and must_contain not in r.stdout):
        print(f"!!! FAILED {label}")
        if r.stdout:
            print(r.stdout)
        if r.stderr:
            print(r.stderr)
        sys.exit(1)
    for line in r.stdout.strip().splitlines():
        print(" ", line)


def ut0_vivado_synth_safety_lint():
    print("\n>>> [UT0] Vivado 2025.2 Synthesis Safety Lint (casez wildcards + ASYNC_REG)")
    bad = []
    scan_dirs = [os.path.join(ROOT, "rtl"), os.path.join(ROOT, "soc")]
    lit_wild_re = re.compile(r"\d*'[bBhHoO][0-9a-fA-F_]*\?")
    lit_any_re  = re.compile(r"\d*'[bBhHoOdD][0-9a-fA-F_?]+")
    async_re    = re.compile(r'ASYNC_REG\s*=\s*"TRUE"\s*\*\)\s*(?:logic|reg)\s*(?:\[\s*(\d+)\s*:\s*0\s*\])?\s+(\w+)')

    files_checked = 0
    async_checked = 0
    for base in scan_dirs:
        for dp, dns, fns in os.walk(base):
            dns[:] = [d for d in dns if d not in ("sim", "obj_dir")]
            for fn in sorted(fns):
                if not fn.endswith((".sv", ".v")):
                    continue
                files_checked += 1
                fp = os.path.join(dp, fn)
                raw = open(fp, errors="ignore").read()
                cleaned = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"), raw, flags=re.S)
                cleaned = re.sub(r"//.*", "", cleaned)

                # Rule 1: Forbid comma-separated casez arms containing '?' wildcards
                # (Vivado 2025.2 synth_design silently drops '?' items in mixed lists!)
                for m in re.finditer(r"\bcasez\s*\([^)]*\)(.*?)\bendcase\b", cleaned, flags=re.S):
                    body = m.group(1)
                    base_line = cleaned[:m.start()].count("\n") + 1
                    for lm in re.finditer(
                        r"((?:(?:\d*'[bBhHoOdD][0-9a-fA-F_?]+)\s*,\s*)+\d*'[bBhHoOdD][0-9a-fA-F_?]+)\s*:",
                        body,
                    ):
                        lbl = lm.group(1)
                        if lit_wild_re.search(lbl) and len(lit_any_re.findall(lbl)) > 1:
                            lno = base_line + body[:lm.start()].count("\n")
                            rel = os.path.relpath(fp, ROOT)
                            bad.append(f"{rel}:{lno}: comma-mixed casez '?' wildcard: {lbl.strip()[:72]}")

                # Rule 2: Verify ASYNC_REG shift-register synchronizers have >= 2 stages
                for am in async_re.finditer(cleaned):
                    async_checked += 1
                    msb_s, name = am.group(1), am.group(2)
                    if msb_s is not None and int(msb_s) < 1:
                        rel = os.path.relpath(fp, ROOT)
                        bad.append(f"{rel}: ASYNC_REG '{name}' has < 2 stages ([{msb_s}:0])")

    if bad:
        for b in bad:
            print("  !!!", b)
        sys.exit(1)
    print(f"  PASS [UT0] Checked {files_checked} RTL/SoC files, {async_checked} ASYNC_REG syncs: 0 violations")


def ut1_len_dec():
    print("\n>>> [UT1] x86_len_dec Exhaustive 256-Opcode 16b/32b + ModR/M/SIB Predecode UT")
    exe = os.path.join(SIM, "tb_len_dec")
    deps = ["rtl/x86_len_dec.sv", "sim/tb_len_dec.cpp"]
    if needs_rebuild(exe, deps):
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0",
            "-Wall", "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-DECLFILENAME",
            "--top-module", "x86_len_dec", "-Mdir", "sim/obj_len_dec",
            "-o", "../tb_len_dec", "rtl/x86_len_dec.sv", "sim/tb_len_dec.cpp",
        ], label="build tb_len_dec")
    run_cmd([exe], must_contain="ALL 5/5", label="[UT1] tb_len_dec")


def ut2_ddr4_bridge():
    print("\n>>> [UT2] ku5p_ddr4_bridge Async CDC (122.92 MHz <-> 250 MHz MIG) UT")
    exe = os.path.join(SIM, "tb_ddr4_bridge")
    deps = ["soc/ku5p_ddr4_bridge.sv", "sim/tb_ddr4_bridge.cpp"]
    if needs_rebuild(exe, deps):
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0",
            "-Wall", "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM",
            "--top-module", "ku5p_ddr4_bridge", "-Mdir", "sim/obj_ddr4_br",
            "-o", "../tb_ddr4_bridge", "soc/ku5p_ddr4_bridge.sv", "sim/tb_ddr4_bridge.cpp",
        ], label="build tb_ddr4_bridge")
    run_cmd([exe], must_contain="ALL 10/10", label="[UT2] tb_ddr4_bridge")


def ut2b_l2_ddr4_pipe():
    print("\n>>> [UT2b] Coupled L2(2-in-flight) + ROM/RAM Router + ku5p_ddr4_bridge Async UT")
    exe = os.path.join(SIM, "tb_l2_ddr4_pipe")
    deps = ["rtl/l2_uram_cache.sv", "soc/ku5p_ddr4_bridge.sv",
            "sim/l2_ddr4_pipe_wrap.sv", "sim/tb_l2_ddr4_pipe.cpp"]
    if needs_rebuild(exe, deps):
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0",
            "-DSIMULATION", "-Wall", "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM",
            "--top-module", "l2_ddr4_pipe_wrap", "-Mdir", "sim/obj_l2_ddr4_pipe",
            "-o", "../tb_l2_ddr4_pipe",
            "rtl/l2_uram_cache.sv", "soc/ku5p_ddr4_bridge.sv",
            "sim/l2_ddr4_pipe_wrap.sv", "sim/tb_l2_ddr4_pipe.cpp",
        ], label="build tb_l2_ddr4_pipe")
    run_cmd([exe], must_contain="ALL 3/3", label="[UT2b] tb_l2_ddr4_pipe")


def ut3_link():
    print("\n>>> [UT3] ku5_link: network, disk store in the DDR4, input packets, console (tb_link)")
    subprocess.run(["make", "link-build"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    run_cmd([os.path.join(SIM, "tb_link"), "1", "60", "20"], must_contain="tb_link: PASS", label="[UT3] tb_link")


def ut4_hdmi_av():
    print("\n>>> [UT4] pc_hdmi_av + pc_video_scaler_720p 720p60 + 48 kHz Audio CDC UT")
    exe = os.path.join(SIM, "tb_hdmi_av")
    hdmi_rtl = [
        "soc/vendor/hdmi/dvi_encoder.v",
        "soc/vendor/hdmi/hdl_util/audio_info_frame.sv",
        "soc/vendor/hdmi/hdl_util/audio_sample_packet.sv",
        "soc/vendor/hdmi/hdl_util/auxiliary_video_information_info_frame.sv",
        "soc/vendor/hdmi/hdl_util/packet_assembler.sv",
        "soc/vendor/hdmi/hdmi_packets.sv",
        "soc/pc_video_scaler_720p.sv",
        "soc/pc_hdmi_av.sv",
    ]
    if needs_rebuild(exe, hdmi_rtl + ["sim/tb_hdmi_av.cpp"]):
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0", "--no-timing",
            "-DSIMULATION", "-Wno-lint", "-Wno-DECLFILENAME", "-Wno-PINCONNECTEMPTY",
            "-Wno-UNOPTFLAT", "-Wno-PROCASSINIT", "-Wno-TIMESCALEMOD",
            "--top-module", "pc_hdmi_av_core", "-Mdir", "sim/obj_hdmi",
            "-o", "../tb_hdmi_av",
        ] + hdmi_rtl + ["sim/tb_hdmi_av.cpp"], label="build tb_hdmi_av")
    run_cmd([exe], must_contain="ALL 5/5", label="[UT4] tb_hdmi_av")
    # The signal as a monitor sees it: an independent decoder (guard bands, TERC4, BCH, info frames, clock regeneration, every audio sample)
    dec = os.path.join(SIM, "tb_hdmi_decode")
    if needs_rebuild(dec, hdmi_rtl + ["sim/tb_hdmi_decode.cpp"]):
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0", "--no-timing",
            "-DSIMULATION", "-Wno-lint", "-Wno-fatal", "-Wno-DECLFILENAME", "-Wno-PINCONNECTEMPTY",
            "-Wno-UNOPTFLAT", "-Wno-PROCASSINIT", "-Wno-TIMESCALEMOD",
            "--top-module", "pc_hdmi_av_core", "-Mdir", "sim/obj_hdmi_dec", "-o", "../tb_hdmi_decode",
        ] + hdmi_rtl + ["sim/tb_hdmi_decode.cpp"], label="build tb_hdmi_decode")
    run_cmd([dec], must_contain="HDMI AUDIO AND PACKETS RIGHT", label="[UT4] tb_hdmi_decode")


def ut5_server():
    print("\n>>> [UT5] tools/ku5_server.py against a model of the FPGA's side")
    run_cmd([sys.executable, "-B", os.path.join(SIM, "test_ku5_server.py")], must_contain="test_ku5_server: PASS", label="[UT5] test_ku5_server")


def ut5b_pcf8563_rtc():
    print("\n>>> [UT5b] pcf8563_rtc_bridge 100 kHz Open-Drain I2C Hardware RTC UT")
    exe = os.path.join(SIM, "tb_pcf8563_rtc")
    deps = ["soc/pcf8563_rtc_bridge.sv", "sim/tb_pcf8563_rtc.cpp"]
    if needs_rebuild(exe, deps):
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0",
            "-Wall", "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM",
            "-GCLK_HZ=2000000", "-GI2C_HZ=100000", "-GBOOT_WAIT=20",
            "--top-module", "pcf8563_rtc_bridge", "-Mdir", "sim/obj_pcf8563",
            "-o", "../tb_pcf8563_rtc", "soc/pcf8563_rtc_bridge.sv", "sim/tb_pcf8563_rtc.cpp",
        ], label="build tb_pcf8563_rtc")
    run_cmd([exe], must_contain="ALL 6/6", label="[UT5b] tb_pcf8563_rtc")


def ut5c_ata_ide():
    print("\n>>> [UT5c] pc_ata_ide ATA PIO Multi-Sector (0xC4/0xC5) Slow-Backend UT")
    exe = os.path.join(SIM, "tb_ata_ide")
    deps = ["soc/pc_atapi_cd.sv", "soc/pc_ata_ide.sv", "sim/tb_ata_ide.cpp"]
    if needs_rebuild(exe, deps):
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "0", "-O3", "--x-assign", "0",
            "-Wall", "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM",
            "--top-module", "pc_ata_ide", "-Mdir", "sim/obj_ata_ide",
            "-o", "../tb_ata_ide", "soc/pc_atapi_cd.sv", "soc/pc_ata_ide.sv", "sim/tb_ata_ide.cpp",
        ], label="build tb_ata_ide")
    run_cmd([exe], must_contain="ALL 6/6", label="[UT5c] tb_ata_ide")


def ut5d_atapi():
    print("\n>>> [UT5d] CD-ROM drive: host side alone, registers at the real link and disk store with a bad network, both together")
    run_cmd([sys.executable, "-B", "sim/test_ku5_atapi.py"], must_contain="ALL 4 CD-ROM HOST TESTS PASSED", label="[UT5d] test_ku5_atapi")
    exe = os.path.join(SIM, "tb_atapi")
    rtl = ["soc/net/ku5_net.sv", "soc/net/ku5_store.sv", "soc/net/sd_phy.sv", "soc/net/sd_reader.sv", "soc/net/ku5_card.sv", "soc/net/ku5_link.sv", "soc/ku5p_ddr4_bridge.sv", "soc/pc_atapi_cd.sv", "soc/pc_ata_ide.sv", "soc/vendor/pc_chipset/pic.v"]
    if needs_rebuild(exe, rtl + ["sim/atapi_wrap.sv", "sim/tb_atapi.cpp", "sim/cd_host.h"]):
        # the controller before the drive was added: the disk is compared with it
        r = subprocess.run(["git", "show", "54b67a3:soc/pc_ata_ide.sv"], cwd=ROOT, capture_output=True, text=True, check=True)
        ref = os.path.join(SIM, "obj_atapi", "ref.sv")
        os.makedirs(os.path.dirname(ref), exist_ok=True)
        old, words = "8'd3:  return 16'd16;", "8'd4: return 16'h7E00; 8'd5: return 16'h0200; "          # (IDENTIFY has the size of a sector since then)
        assert r.stdout.count(old) == 1
        open(ref, "w").write(r.stdout.replace("module pc_ata_ide (", "module pc_ata_ide_ref (", 1).replace(old, words + old))
        run_cmd([
            "verilator", "--cc", "--exe", "--build", "-j", "3", "-O3", "--x-assign", "unique", "--x-initial", "unique",
            "-CFLAGS", "-O2 -std=c++17", "-Wno-fatal", "-Wno-lint", "-DSIMULATION", "--timescale-override", "1ns/1ps",
            "--top-module", "atapi_wrap", "-Mdir", "sim/obj_atapi", "-o", "../tb_atapi", *rtl, ref, "sim/atapi_wrap.sv", "sim/tb_atapi.cpp",
        ], label="build tb_atapi")
    for a in (["1", "400", "0"], ["2", "400", "30"]):
        run_cmd([exe, *a], must_contain="tb_atapi: PASS", label="[UT5d] tb_atapi " + " ".join(a))
    with tempfile.TemporaryDirectory() as td:
        discs = [os.path.join(td, n) for n in ("a.iso", "b.iso")]
        for i, p in enumerate(discs):
            with open(p, "wb") as f:
                f.write(random.Random(i).randbytes(2048 * (1500 + 700 * i)))
        run_cmd([exe, "3", "200", "30", *discs, sys.executable, "-B", "tools/ku5_atapi.py", "pipe"], must_contain="tb_atapi: PASS",
                label="[UT5d] tb_atapi with tools/ku5_atapi.py")


def ut5e_snapshot():
    if not shutil.which("i686-w64-mingw32-gcc") or not shutil.which("nasm"):
        print("\n>>> [UT5e] Skipped snapshots (no i686-w64-mingw32-gcc or nasm)")
        return
    print("\n>>> [UT5e] Snapshots of the running machine: host tool, converter")
    run_cmd([sys.executable, "-B", os.path.join(SIM, "test_snap.py")], must_contain="test_snap: PASS", label="[UT5e] test_snap")


def unicorn_py():
    if importlib.util.find_spec("unicorn") is not None:
        return [sys.executable]
    if shutil.which("uv") is not None:
        return ["uv", "run", "--with", "unicorn", "python3"]
    return [sys.executable]


def ut6_cpu_f0(require_build=False):
    tb_k62 = os.path.join(SIM, "tb_k62")
    if not os.path.exists(tb_k62) and not require_build:
        print("\n>>> [UT6] Skipped core x86/Win98 standard UTs (sim/tb_k62 not built; run `make build` or pass --with-cpu)")
        return
    if require_build and not os.path.exists(tb_k62):
        run_cmd(["make", "build"], label="make build")
    print("\n>>> [UT6] Core x86_k62_top Tier-F0 Unit Tests (5/5)")
    run_cmd(unicorn_py() + [os.path.join(SIM, "unit_tests.py")], label="[UT6] unit_tests")
    print("\n>>> [UT7] Standard x86 / Windows 98 SE Compatibility UTs (V86, LDT/CallGate, Guard #PF, Bitmap, PM16, Async IRQ)")
    run_cmd([sys.executable, os.path.join(SIM, "test_win98_std.py")],
            must_contain="STANDARD X86 / WINDOWS 98 SE COMPATIBILITY TESTS PASSED", label="[UT7] test_win98_std")


def main():
    ap = argparse.ArgumentParser(description="ku5p-x86 Fast Standalone Module UT Suite")
    ap.add_argument("--with-cpu", action="store_true", help="Build tb_k62 if missing and run Tier-F0 CPU UTs")
    args = ap.parse_args()

    t0 = time.time()
    ut0_vivado_synth_safety_lint()
    ut1_len_dec()
    ut2_ddr4_bridge()
    ut2b_l2_ddr4_pipe()
    ut3_link()
    ut4_hdmi_av()
    ut5_server()
    ut5b_pcf8563_rtc()
    ut5c_ata_ide()
    ut5d_atapi()
    ut5e_snapshot()
    ut6_cpu_f0(require_build=args.with_cpu)
    print(f"\n=== ALL FAST MODULE UNIT TESTS PASSED ({time.time() - t0:.1f}s) ===")


if __name__ == "__main__":
    main()
