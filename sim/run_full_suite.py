#!/usr/bin/env python3
"""Run and Unicorn-verify the complete expanded benchmark suite on x86_k62_ku5p:
  - Remaining 6 official BYTEmark / nbench 2.2.3 kernels (MEM: String Sort,
    Bitfield, Assignment; FP: Fourier, Neural Net, LU Decomposition)
  - Classic Weicker Dhrystone 2.1 (5,000 runs, strict noinline)
  - CoreMark-algorithm bare-metal integer suite (10 iters: list/matrix/FSM/CRC16)
Combines with the 4 existing official nbench INT kernels (Numeric Sort,
FP Emulation, IDEA, Huffman) to compute ALL THREE official nbench 2.2.3
Linux Indices (MEM, INT, FP) vs AMD K6-233 baseline and AMD K6-2 400 MHz!
"""
import math, os, re, subprocess, sys
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32
from unicorn.x86_const import UC_X86_REG_EBX, UC_X86_REG_ESP

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB   = os.path.join(ROOT, "sim", "tb_k62")
BDIR = os.path.join(ROOT, "benches", "build")
PDIR = os.path.join(ROOT, "benches", "payloads")

# Official nbench 2.2.3 AMD K6-233 Linux baseline (lx_bindex[] in nbench0.h:138-148)
LX_BINDEX = {
    # INT Index (geomean of tests 0, 3, 6, 7)
    "sort8111":    118.73,
    "emu3000":     9.0314,
    "idea4000":    220.21,
    "huff5000":    112.93,
    # MEM Index (geomean of tests 1, 2, 5)
    "nb_strsort":  14.459,
    "nb_bitfield": 27910000.0,
    "nb_assign":   1.0132,
    # FP Index (geomean of tests 4, 8, 9)
    "nb_fourier":  1565.5,
    "nb_nnet":     1.4799,
    "nb_lu":       26.732,
}

# Work units completed per single timed bench_kernel() invocation
WORK_UNITS = {
    "nb_strsort":    1.0,         # 1 array (STRINGARRAYSIZE = 8111)
    "nb_bitfield":   2258842.0,   # exact nbitops summed over 30 official runs
    "nb_assign":     1.0,         # 1 x 101x101 optimal assignment
    "nb_fourier":    199.0,       # 2*100 - 1 official Fourier coefficients
    "nb_nnet":       1.0,         # 1 full convergence learning pass (NNET.DAT)
    "nb_lu":         1.0,         # 1 x 101x101 LU decomposition + backsub
    "dhrystone":     5000.0,      # 5,000 Weicker Dhrystone 2.1 runs
    "coremark_algo": 10.0,        # 10 iterations of list/matrix/FSM/CRC16
}

NEW_BENCHES = [
    "nb_strsort", "nb_bitfield", "nb_assign",
    "nb_fourier", "nb_nnet", "nb_lu",
    "dhrystone", "coremark_algo",
]

ORIG_NBENCH_INT = [
    ("sort8111", f"{PDIR}/sort8111.bin", "a093e03d", []),
    ("emu3000",  f"{PDIR}/emu3000/payload.bin",  "6a8cfb8d",
     [(0x30000, f"{PDIR}/emu3000/a.bin"), (0x40000, f"{PDIR}/emu3000/b.bin")]),
    ("idea4000", f"{PDIR}/idea4000.bin", "cdc18ec4", []),
    ("huff5000", f"{PDIR}/huff5000.bin", "f212b3c3", []),
]

def run_unicorn(bin_path):
    code = open(bin_path, "rb").read()
    mu = Uc(UC_ARCH_X86, UC_MODE_32)
    mu.mem_map(0, 8 * 1024 * 1024)
    mu.mem_write(0x10000, code)
    mu.reg_write(UC_X86_REG_ESP, 0x90000)
    hlt_off = code.find(b"\xf4", 0x10, 0x40)
    assert hlt_off >= 0, f"HLT not found in {bin_path}"
    mu.emu_start(0x10010, 0x10000 + hlt_off)
    return mu.reg_read(UC_X86_REG_EBX)

def run_rtl(bin_path, ddr_lat, extras=None, max_cycles=500000000):
    cmd = [TB, "--bin", bin_path, "--load", "10000", "--entry", "10010",
           "--ddr-lat", str(ddr_lat), "--max-cycles", str(max_cycles)]
    for addr, ep in (extras or []):
        cmd += ["--extra", f"{addr:x}:{ep}"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    out = r.stdout
    m_st  = re.search(r"STATUS=(\S+)", out)
    m_ebx = re.search(r"ebx=([0-9a-f]{8})", out)
    m_k   = re.search(
        r"KERNEL CYCLES=(\d+) INSNS=(\d+) UOPS=(\d+) IPC=([\d.]+) "
        r"BR=(\d+) MISP=(\d+) \(([\d.]+)%\) FP=(\d+) SQF=(\d+) L1DM=(\d+) L2=(\d+)/(\d+)", out)
    return {
        "status": m_st.group(1) if m_st else "ERR",
        "ebx": int(m_ebx.group(1), 16) if m_ebx else -1,
        "kcyc": int(m_k.group(1)) if m_k else 0,
        "kinsns": int(m_k.group(2)) if m_k else 0,
        "kuops": int(m_k.group(3)) if m_k else 0,
        "ipc": float(m_k.group(4)) if m_k else 0.0,
        "misp": float(m_k.group(7)) if m_k else 0.0,
        "fp": int(m_k.group(8)) if m_k else 0,
        "sqf": int(m_k.group(9)) if m_k else 0,
        "l2h": int(m_k.group(11)) if m_k else 0,
        "l2m": int(m_k.group(12)) if m_k else 0,
        "raw": out,
    }

def main():
    ddr_lat = int(sys.argv[1]) if len(sys.argv) > 1 else 25
    fmax_mhz = float(sys.argv[2]) if len(sys.argv) > 2 else 192.23
    only = set(sys.argv[3].split(",")) if len(sys.argv) > 3 else None

    print(f"=== Full Expanded Suite (ddr_lat={ddr_lat}, ref Fmax={fmax_mhz:.2f} MHz) ===\n")
    hdr = f"{'Bench':14s} {'Match':5s} {'Unicorn':8s} {'RTL':8s} {'KernCyc':>12s} {'KernInsns':>11s} {'IPC':>7s} {'Misp%':>6s} {'FP_Ops':>9s} {'L2 H/M':>11s}"
    print(hdr)
    print("-" * len(hdr))

    all_ok = True
    kcyc_map = {}

    for name in NEW_BENCHES:
        if only and name not in only:
            continue
        p = f"{BDIR}/{name}.bin"
        uebx = run_unicorn(p)
        res = run_rtl(p, ddr_lat)
        ok = (res["status"] == "HALT" and res["ebx"] == uebx and res["kcyc"] > 0 and (uebx >> 16) != 0xDEAD)
        if not ok:
            all_ok = False
        kcyc_map[name] = res["kcyc"]
        print(f"{name:14s} {'PASS' if ok else 'FAIL':5s} {uebx:08x} {res['ebx']:08x} "
              f"{res['kcyc']:12,d} {res['kinsns']:11,d} {res['ipc']:7.4f} {res['misp']:5.2f}% "
              f"{res['fp']:9,d} {res['l2h']:5d}/{res['l2m']:<5d}", flush=True)
        if not ok:
            print("  RAW:", res["raw"].strip(), flush=True)

    # Also run the 4 original nbench INT kernels unless filtered
    if not only:
        print("-" * len(hdr))
        for name, p, exp_hex, extras in ORIG_NBENCH_INT:
            exp = int(exp_hex, 16)
            res = run_rtl(p, ddr_lat, extras=extras, max_cycles=80000000)
            ok = (res["status"] == "HALT" and res["ebx"] == exp and res["kcyc"] > 0)
            if not ok:
                all_ok = False
            kcyc_map[name] = res["kcyc"]
            print(f"{name:14s} {'PASS' if ok else 'FAIL':5s} {exp:08x} {res['ebx']:08x} "
                  f"{res['kcyc']:12,d} {res['kinsns']:11,d} {res['ipc']:7.4f} {res['misp']:5.2f}% "
                  f"{res['fp']:9,d} {res['l2h']:5d}/{res['l2m']:<5d}", flush=True)

    print("-" * len(hdr))

    # Compute official nbench 2.2.3 MEM / INT / FP indices & Dhrystone DMIPS/MHz
    int_keys = ["sort8111", "emu3000", "idea4000", "huff5000"]
    mem_keys = ["nb_strsort", "nb_bitfield", "nb_assign"]
    fp_keys  = ["nb_fourier", "nb_nnet", "nb_lu"]

    def geomean_idx(keys, mhz):
        ratios = []
        for k in keys:
            units = WORK_UNITS.get(k, 1.0)
            rate = units * (mhz * 1e6) / kcyc_map[k]
            ratios.append(rate / LX_BINDEX[k])
        return math.exp(sum(math.log(r) for r in ratios) / len(ratios)), ratios

    if all(k in kcyc_map and kcyc_map[k] > 0 for k in int_keys + mem_keys + fp_keys):
        print(f"\nOfficial nbench 2.2.3 Linux Indices (vs AMD K6-233 = 1.000; K6-2 400 MHz ref: MEM 1.90-1.95, INT 1.50-1.67, FP 1.99-2.30):")
        for mhz in (fmax_mhz, 200.0):
            m_idx, m_r = geomean_idx(mem_keys, mhz)
            i_idx, i_r = geomean_idx(int_keys, mhz)
            f_idx, f_r = geomean_idx(fp_keys,  mhz)
            print(f"  @ {mhz:6.2f} MHz:  MEM = {m_idx:.3f}  |  INT = {i_idx:.3f}  |  FP = {f_idx:.3f}")
            if abs(mhz - fmax_mhz) < 1e-6:
                print(f"     MEM per-test vs K6-233: StrSort={m_r[0]:.3f}, Bitfield={m_r[1]:.3f}, Assign={m_r[2]:.3f}")
                print(f"     INT per-test vs K6-233: NumSort={i_r[0]:.3f}, FP-Emu={i_r[1]:.3f}, IDEA={i_r[2]:.3f}, Huff={i_r[3]:.3f}")
                print(f"     FP  per-test vs K6-233: Fourier={f_r[0]:.3f}, NNet={f_r[1]:.3f}, LU={f_r[2]:.3f}")

    if "dhrystone" in kcyc_map and kcyc_map["dhrystone"] > 0:
        cyc_per_dhry = kcyc_map["dhrystone"] / 5000.0
        dmips_per_mhz = (1e6 / cyc_per_dhry) / 1757.0
        print(f"\nDhrystone 2.1 (5,000 runs, strict noinline): {cyc_per_dhry:.2f} cyc/run -> "
              f"{dmips_per_mhz:.4f} DMIPS/MHz ({dmips_per_mhz * fmax_mhz:.1f} DMIPS @ {fmax_mhz:.2f} MHz)")

    if "coremark_algo" in kcyc_map and kcyc_map["coremark_algo"] > 0:
        cyc_per_iter = kcyc_map["coremark_algo"] / 10.0
        cm_per_mhz = 1e6 / cyc_per_iter
        print(f"CoreMark-Algo (10 iters, clean-room): {cyc_per_iter:,.0f} cyc/iter -> "
              f"{cm_per_mhz:.2f} iter/s/MHz ({cm_per_mhz * fmax_mhz:,.0f} iter/s @ {fmax_mhz:.2f} MHz)")

    sys.exit(0 if all_ok else 1)

if __name__ == "__main__":
    main()
