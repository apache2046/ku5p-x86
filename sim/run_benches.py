#!/usr/bin/env python3
"""Run all 11 compiled x86-32 / x87 benchmarks on x86_k62_ku5p (Verilator)
and compare kernel cycles, IPC, and projected nbench INT / C-Ray vs orbit160 & AMD K6-2 400."""
import math, os, re, subprocess, sys

SIM_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT    = os.path.dirname(SIM_DIR)
TB      = os.path.join(SIM_DIR, "tb_k62")
PDIR    = os.path.join(ROOT, "benches", "payloads")

# (name, bin_path, expected_ebx, extras, orbit160_cycles, orbit160_ipc)
BENCHES = [
    ("alu4",       f"{PDIR}/alu4.bin",       "0c535de4", [], 327825,   1.9992),
    ("byte-copy",  f"{PDIR}/byte-copy.bin",  "59d78fc5", [], 290892,   0.6759),
    ("byte-flags", f"{PDIR}/byte-flags.bin", "59d78fc5", [], 413768,   0.4752),
    ("byte-table", f"{PDIR}/byte-table.bin", "4d3d67c5", [], 359378,   0.6383),
    ("copy8",      f"{PDIR}/copy8.bin",      "5e0ace18", [], 245318,   0.6600),
    ("bits3",      f"{PDIR}/bits3.bin",      "580cfd6d", [], 2909162,  0.4428),
    ("sort8111",   f"{PDIR}/sort8111.bin",   "a093e03d", [], 3984839,  0.5563),
    ("idea4000",   f"{PDIR}/idea4000.bin",   "cdc18ec4", [], 1389062,  0.4888),
    ("huff5000",   f"{PDIR}/huff5000.bin",   "f212b3c3", [], 2640251,  0.4931),
    ("emu3000",    f"{PDIR}/emu3000/payload.bin", "6a8cfb8d",
     [(0x30000, f"{PDIR}/emu3000/a.bin"), (0x40000, f"{PDIR}/emu3000/b.bin")],
     43954089, 0.5421),
    ("ray96",      f"{PDIR}/ray96.bin",      "0ad27b16", [], 7424118,  0.0491),
]

# K6-233 nbench INT baseline iter/s (derived from vector160/measurements.json)
K6_233_ITER = {
    "sort8111": 118.730,
    "emu3000":  9.0314,
    "idea4000": 220.210,
    "huff5000": 112.930,
}

def main():
    ddr_lat = int(sys.argv[1]) if len(sys.argv) > 1 else 25
    print(f"Running all 11 benchmarks with backing DDR4 latency = {ddr_lat} cycles...\n")
    hdr = f"{'Bench':11s} {'Pass':4s} {'EBX':8s} {'Orbit Cyc':>10s} {'K62 KernCyc':>11s} {'Speedup':>7s} {'K62 IPC':>7s} {'Misp%':>6s} {'SQFwd':>7s} {'L2 H/M':>11s}"
    print(hdr)
    print("-" * len(hdr))

    results = {}
    all_pass = True
    for name, path, exp, extras, orb_cyc, orb_ipc in BENCHES:
        cmd = [TB, "--bin", path, "--ddr-lat", str(ddr_lat), "--max-cycles", "60000000"]
        for addr, ep in extras:
            cmd += ["--extra", f"{addr:x}:{ep}"]
        r = subprocess.run(cmd, capture_output=True, text=True)
        out = r.stdout
        m_st  = re.search(r"STATUS=(\S+)", out)
        m_ebx = re.search(r"ebx=([0-9a-f]{8})", out)
        m_k   = re.search(r"KERNEL CYCLES=(\d+) INSNS=(\d+) UOPS=(\d+) IPC=([\d.]+) BR=(\d+) MISP=(\d+) \(([\d.]+)%\) FP=(\d+) SQF=(\d+) L1DM=(\d+) L2=(\d+)/(\d+)", out)
        st  = m_st.group(1) if m_st else "ERR"
        ebx = m_ebx.group(1) if m_ebx else "????????"
        ok  = (st == "HALT" and ebx == exp and m_k is not None)
        if not ok:
            all_pass = False
        if m_k:
            kcyc, kinsns, kuops = int(m_k.group(1)), int(m_k.group(2)), int(m_k.group(3))
            kipc, kmisp = float(m_k.group(4)), float(m_k.group(7))
            ksqf, kl2h, kl2m = int(m_k.group(9)), int(m_k.group(11)), int(m_k.group(12))
            spd = orb_cyc / kcyc if kcyc else 0.0
            results[name] = (kcyc, kinsns, kipc, spd)
            print(f"{name:11s} {'PASS' if ok else 'FAIL':4s} {ebx:8s} {orb_cyc:10,d} {kcyc:11,d} {spd:6.2f}x {kipc:7.4f} {kmisp:5.2f}% {ksqf:7,d} {kl2h:5d}/{kl2m:<5d}")
        else:
            print(f"{name:11s} FAIL {ebx:8s}  (out: {out.strip()})")

    print("-" * len(hdr))
    if all(k in results for k in K6_233_ITER):
        geo_ipc = math.exp(sum(math.log(results[k][2]) for k in K6_233_ITER) / 4.0)
        geo_spd = math.exp(sum(math.log(results[k][3]) for k in K6_233_ITER) / 4.0)
        print(f"4-Benchmark nbench INT Geomean: IPC = {geo_ipc:.4f} (vs orbit160 0.5192 = {geo_ipc/0.5192:.2f}x), Cycle Speedup = {geo_spd:.2f}x")
        for mhz in (160, 200, 225, 250):
            norms = [(mhz * 1e6 / results[k][0]) / K6_233_ITER[k] for k in K6_233_ITER]
            proj = math.exp(sum(math.log(x) for x in norms) / 4.0)
            cray_s = 226.03 * (results["ray96"][0] / 7424118.0) * (160.0 / mhz)
            print(f"  @ {mhz:3d} MHz -> projected nbench INT = {proj:.3f} (vs orbit160 0.442 = {proj/0.442:.2f}x, K6-2 400 = 1.503-1.671) | C-Ray 800x600 est = {cray_s:.2f} s (P-MMX166=21.4s)")
    sys.exit(0 if all_pass else 1)

if __name__ == "__main__":
    main()
