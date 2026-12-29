#!/usr/bin/env python3
"""Master Scientific Performance Suite, JSON Baseline Tracker & Regression Gate.

Modes:
  --mode probes : P1 Microarchitectural single-factor probes only (~5s)
  --mode fast   : P1 probes + P2 fast macro suite (sort8111, idea4000, huff5000,
                  ray96, dhrystone, coremark_algo, nb_lu, alu4, bits3, copy8) (~35s)
  --mode full   : P1 probes + ALL 11 legacy benches + ALL 10 nbench 2.2.3 kernels
                  + Dhrystone 2.1 + CoreMark-Algo (computes MEM/INT/FP indices)

Baseline comparison:
  --compare tests/baselines/v4.9.json  : Compare every metric vs baseline & flag >1% regressions
  --save    tests/baselines/v5.0.json  : Save measured snapshot JSON
"""
import argparse
import json
import math
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_microbench

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB   = os.path.join(ROOT, "sim", "tb_k62")
BDIR = os.path.join(ROOT, "benches", "build")
PDIR = os.path.join(ROOT, "benches", "payloads")

# Official nbench 2.2.3 AMD K6-233 Linux baseline (lx_bindex[])
LX_BINDEX = {
    "sort8111":    118.73,
    "emu3000":     9.0314,
    "idea4000":    220.21,
    "huff5000":    112.93,
    "nb_strsort":  14.459,
    "nb_bitfield": 27910000.0,
    "nb_assign":   1.0132,
    "nb_fourier":  1565.5,
    "nb_nnet":     1.4799,
    "nb_lu":       26.732,
}
WORK_UNITS = {
    "nb_strsort":    1.0,
    "nb_bitfield":   2258842.0,
    "nb_assign":     1.0,
    "nb_fourier":    199.0,
    "nb_nnet":       1.0,
    "nb_lu":         1.0,
    "dhrystone":     5000.0,
    "coremark_algo": 10.0,
}

# (name, bin_path, exp_ebx_hex, extras, fast_tier, max_cycles)
MACRO_BENCHES = [
    ("alu4",          f"{PDIR}/alu4.bin",       "0c535de4", [], True,  20000000),
    ("byte-copy",     f"{PDIR}/byte-copy.bin",  "59d78fc5", [], False, 20000000),
    ("byte-flags",    f"{PDIR}/byte-flags.bin", "59d78fc5", [], False, 20000000),
    ("byte-table",    f"{PDIR}/byte-table.bin", "4d3d67c5", [], False, 20000000),
    ("copy8",         f"{PDIR}/copy8.bin",      "5e0ace18", [], True,  20000000),
    ("bits3",         f"{PDIR}/bits3.bin",      "580cfd6d", [], True,  20000000),
    ("sort8111",      f"{PDIR}/sort8111.bin",   "a093e03d", [], True,  40000000),
    ("idea4000",      f"{PDIR}/idea4000.bin",   "cdc18ec4", [], True,  40000000),
    ("huff5000",      f"{PDIR}/huff5000.bin",   "f212b3c3", [], True,  40000000),
    ("emu3000",       f"{PDIR}/emu3000/payload.bin", "6a8cfb8d",
     [(0x30000, f"{PDIR}/emu3000/a.bin"), (0x40000, f"{PDIR}/emu3000/b.bin")], False, 100000000),
    ("ray96",         f"{PDIR}/ray96.bin",      "0ad27b16", [], True,  40000000),
    ("nb_strsort",    f"{BDIR}/nb_strsort.bin",         "ebbc7b8e", [], False, 200000000),
    ("nb_bitfield",   f"{BDIR}/nb_bitfield.bin",        "c3d630d6", [], True,  100000000),
    ("nb_assign",     f"{BDIR}/nb_assign.bin",          "8b8b7039", [], False, 250000000),
    ("nb_fourier",    f"{BDIR}/nb_fourier.bin",         "7c5f0c71", [], True,  120000000),
    ("nb_nnet",       f"{BDIR}/nb_nnet.bin",            "bc86f5b9", [], False, 400000000),
    ("nb_lu",         f"{BDIR}/nb_lu.bin",              "e88131de", [], True,  40000000),
    ("dhrystone",     f"{BDIR}/dhrystone.bin",          "081bb5b6", [], True,  40000000),
    ("coremark_algo", f"{BDIR}/coremark_algo.bin",      "19c02f24", [], True,  40000000),
]


def run_macro(name, path, exp_hex, extras, ddr_lat, max_cycles):
    cmd = [TB, "--bin", path, "--load", "10000", "--entry", "10010",
           "--ddr-lat", str(ddr_lat), "--max-cycles", str(max_cycles)]
    for addr, ep in extras:
        cmd += ["--extra", f"{addr:x}:{ep}"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    out = r.stdout
    m_st  = re.search(r"STATUS=(\S+)", out)
    m_ebx = re.search(r"ebx=([0-9a-f]{8})", out)
    m_k   = re.search(
        r"KERNEL CYCLES=(\d+) INSNS=(\d+) UOPS=(\d+) IPC=([\d.]+) "
        r"BR=(\d+) MISP=(\d+) \(([\d.]+)%\) FP=(\d+) SQF=(\d+) L1DM=(\d+) L2=(\d+)/(\d+)",
        out,
    )
    ok = bool(m_st and m_st.group(1) == "HALT" and m_ebx and m_ebx.group(1).lower() == exp_hex.lower() and m_k)
    res = {
        "pass": ok,
        "ebx": m_ebx.group(1) if m_ebx else "ERR",
        "kcyc": int(m_k.group(1)) if m_k else 0,
        "kinsns": int(m_k.group(2)) if m_k else 0,
        "kuops": int(m_k.group(3)) if m_k else 0,
        "ipc": float(m_k.group(4)) if m_k else 0.0,
        "br": int(m_k.group(5)) if m_k else 0,
        "misp_cnt": int(m_k.group(6)) if m_k else 0,
        "misp_pct": float(m_k.group(7)) if m_k else 0.0,
        "fp_ops": int(m_k.group(8)) if m_k else 0,
        "sqf": int(m_k.group(9)) if m_k else 0,
        "l1dm": int(m_k.group(10)) if m_k else 0,
        "l2h": int(m_k.group(11)) if m_k else 0,
        "l2m": int(m_k.group(12)) if m_k else 0,
    }
    # Optional Top-Down stall telemetry line if present
    m_td = re.search(r"STALLS\s+(.+)", out)
    if m_td:
        stalls = {}
        for kv in m_td.group(1).split():
            if "=" in kv:
                k, v = kv.split("=", 1)
                try:
                    stalls[k] = int(v)
                except ValueError:
                    pass
        res["stalls"] = stalls
    return res


def geomean_idx(macro_map, keys, mhz):
    ratios = []
    for k in keys:
        units = WORK_UNITS.get(k, 1.0)
        rate = units * (mhz * 1e6) / macro_map[k]["kcyc"]
        ratios.append(rate / LX_BINDEX[k])
    return math.exp(sum(math.log(r) for r in ratios) / len(ratios)), ratios


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["probes", "fast", "full"], default="fast")
    ap.add_argument("--ddr-lat", type=int, default=25)
    ap.add_argument("--fmax", type=float, default=166.667, help="MHz for the results in seconds and indexes (vd15: 166.667)")
    ap.add_argument("--compare", help="Path to baseline JSON")
    ap.add_argument("--save", help="Path to save JSON snapshot")
    ap.add_argument("--tb", help="simulator (default: sim/tb_k62)")
    ap.add_argument("--fail-on-regress", type=float, default=0.0,
                    help="If >0, exit nonzero if any macro bench cycle count regresses > N%%")
    args = ap.parse_args()

    base = None
    if args.tb:
        global TB
        TB = perf_microbench.TB = os.path.abspath(args.tb)
    if args.compare and os.path.exists(args.compare):
        with open(args.compare) as f:
            base = json.load(f)

    t0 = time.time()
    snap = {
        "ddr_lat": args.ddr_lat,
        "fmax_mhz": args.fmax,
        "mode": args.mode,
        "probes": {},
        "macro": {},
        "summary": {},
    }

    # 1. P1 Microarchitectural Probes
    all_pass, regressions, n_cmp = True, [], 0
    snap["probes"] = perf_microbench.run_all(args.ddr_lat, quiet=False)
    if base and "probes" in base:
        print("\n--- P1 Probe Delta vs Baseline ---")
        limit = args.fail_on_regress or 2.0
        for k, v in snap["probes"].items():
            b = base["probes"].get(k)
            if not b or b["unit"] != v["unit"]: print(f"  {k:18s}: {v['val']:7.2f} {v['unit']}  MISSING in the baseline: nobody would notice if it became slower (--save)"); all_pass = False; continue
            pct = (v["val"] - b["val"]) / b["val"] * 100.0; n_cmp += 1
            flag = "  <-- FASTER!" if pct < -limit else ("  <-- REGRESS!" if pct > limit else "")
            print(f"  {k:18s}: {b['val']:7.2f} -> {v['val']:7.2f} {v['unit']:11s} ({pct:+6.2f}%){flag}")
            if pct > 0: regressions.append((k, pct))
        print(f"{n_cmp} probes compared with {args.compare}")
        gone = [k for k in base["probes"] if k not in snap["probes"]]
        if gone: print(f"!!! MISSING: probes of the baseline that were not measured: {gone} !!!"); all_pass = False
        if base.get("ddr_lat") != args.ddr_lat: print(f"!!! WRONG baseline: DDR latency {base.get('ddr_lat')}, not {args.ddr_lat} !!!"); all_pass = False

    # 2. P2/P3 Macro Benchmarks
    if args.mode in ("fast", "full"):
        print(f"\n=== Macro Benchmarks ({args.mode.upper()}, ddr_lat={args.ddr_lat}, ref Fmax={args.fmax:.2f} MHz) ===")
        hdr = f"{'Bench':14s} {'Pass':4s} {'KernCyc':>12s} {'IPC':>7s} {'Misp%':>6s} {'L2 H/M':>11s} {'DeltaCyc':>10s}"
        print(hdr)
        print("-" * len(hdr))
        for name, path, exp_hex, extras, is_fast, max_cyc in MACRO_BENCHES:
            if args.mode == "fast" and not is_fast:
                continue
            res = run_macro(name, path, exp_hex, extras, args.ddr_lat, max_cyc)
            snap["macro"][name] = res
            if not res["pass"]:
                all_pass = False
            delta_s = "     n/a"
            if base and "macro" in base and name in base["macro"] and base["macro"][name]["kcyc"] > 0:
                bc = base["macro"][name]["kcyc"]
                pct = (res["kcyc"] - bc) / bc * 100.0
                delta_s = f"{pct:+8.2f}%"
                if pct > 1.0:
                    delta_s += "!"
                    regressions.append((name, pct))
            print(f"{name:14s} {'PASS' if res['pass'] else 'FAIL':4s} {res['kcyc']:12,d} "
                  f"{res['ipc']:7.4f} {res['misp_pct']:5.2f}% "
                  f"{res['l2h']:5d}/{res['l2m']:<5d} {delta_s:>10s}", flush=True)

        # Compute summary indices when available
        m = snap["macro"]
        int_keys = ["sort8111", "emu3000", "idea4000", "huff5000"]
        mem_keys = ["nb_strsort", "nb_bitfield", "nb_assign"]
        fp_keys  = ["nb_fourier", "nb_nnet", "nb_lu"]
        print("-" * len(hdr))
        if all(k in m and m[k]["pass"] for k in int_keys):
            i_idx, _ = geomean_idx(m, int_keys, args.fmax)
            i_ipc = math.exp(sum(math.log(m[k]["ipc"]) for k in int_keys) / 4.0)
            snap["summary"]["nbench_int_idx"] = i_idx
            snap["summary"]["nbench_int_ipc"] = i_ipc
            print(f"nbench 2.2.3 INT Index @ {args.fmax:.2f} MHz = {i_idx:.3f} (4-bench geomean IPC = {i_ipc:.4f})")
        if all(k in m and m[k]["pass"] for k in mem_keys):
            m_idx, mr = geomean_idx(m, mem_keys, args.fmax)
            snap["summary"]["nbench_mem_idx"] = m_idx
            print(f"nbench 2.2.3 MEM Index @ {args.fmax:.2f} MHz = {m_idx:.3f} (Str={mr[0]:.3f}, Bit={mr[1]:.3f}, Asgn={mr[2]:.3f})")
        if all(k in m and m[k]["pass"] for k in fp_keys):
            f_idx, fr = geomean_idx(m, fp_keys, args.fmax)
            snap["summary"]["nbench_fp_idx"] = f_idx
            print(f"nbench 2.2.3 FP  Index @ {args.fmax:.2f} MHz = {f_idx:.3f} (Four={fr[0]:.3f}, NNet={fr[1]:.3f}, LU={fr[2]:.3f})")
        if "ray96" in m and m["ray96"]["pass"]:
            cray_s = (m["ray96"]["kcyc"] / 7424118.0) * 226.03 * (160.0 / args.fmax)
            snap["summary"]["cray_800x600_s"] = cray_s
            print(f"C-Ray 800x600 est @ {args.fmax:.2f} MHz = {cray_s:.2f} s (ray96={m['ray96']['kcyc']:,d} cyc, IPC={m['ray96']['ipc']:.4f})")
        if "dhrystone" in m and m["dhrystone"]["pass"]:
            dmips_mhz = (1e6 / (m["dhrystone"]["kcyc"] / 5000.0)) / 1757.0
            snap["summary"]["dhrystone_dmips_mhz"] = dmips_mhz
            print(f"Dhrystone 2.1 = {dmips_mhz:.4f} DMIPS/MHz ({dmips_mhz * args.fmax:.1f} DMIPS @ {args.fmax:.2f} MHz)")
        if "coremark_algo" in m and m["coremark_algo"]["pass"]:
            cm_mhz = 1e6 / (m["coremark_algo"]["kcyc"] / 10.0)
            snap["summary"]["coremark_iter_s_mhz"] = cm_mhz
            print(f"CoreMark-Algo = {cm_mhz:.2f} iter/s/MHz ({cm_mhz * args.fmax:,.0f} iter/s @ {args.fmax:.2f} MHz, IPC={m['coremark_algo']['ipc']:.4f})")

    if args.save:
        os.makedirs(os.path.dirname(os.path.abspath(args.save)), exist_ok=True)
        with open(args.save, "w") as f:
            json.dump(snap, f, indent=2)
        print(f"\nSaved baseline snapshot to {args.save}")

    print(f"Done in {time.time() - t0:.1f}s")
    if not all_pass:
        print("!!! A RESULT IS WRONG, OR THERE IS NOTHING TO COMPARE IT WITH !!!")
        sys.exit(1)
    if args.fail_on_regress > 0:
        bad = [(n, round(p, 3)) for n, p in regressions if p > args.fail_on_regress]          # (exactly the limit is allowed; nothing is rounded before)
        if bad:
            print(f"!!! PERFORMANCE REGRESSION EXCEEDED +{args.fail_on_regress}%: {bad} !!!")
            sys.exit(2)


if __name__ == "__main__":
    main()
