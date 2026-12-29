#!/usr/bin/env python3
"""86Box 80386 Protected-Mode / V86 Architectural Verification Harness for ku5p-x86.

Streams all 108 non-paging (M1.2) or all 122 including paging (M1.3) 86Box JSON
reference test files (~5,400 / 6,100 single-step cases) through `sim/tb_k62 --pm-stdin`
in parallel across worker processes, verifying:
  - Architectural GPRs (EAX..EDI), EIP, EFLAGS (bit-exact with SDM undefined-flag handling)
  - Segment registers (ES, CS, SS, DS, FS, GS) + TR (selector, base, limit_raw, flags)
  - Architectural fault vector & error code
  - Final RAM bytes (via coherent L1D store-commit shadow memory)
"""
import argparse
import concurrent.futures
import glob
import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, "sim", "tb_k62")
DEFAULT_SUITE = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "x86_graphics_reference_library/verification/80386-protected/v1")

SEG_ORDER = ["es", "cs", "ss", "ds", "fs", "gs"]
GPR_ORDER = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]
PG_KEYWORDS = ("_PG", "_PF_", "PTE_WB_")

# Defined EFLAGS bits we check strictly (CF,PF,AF,ZF,SF,TF,IF,DF,OF,IOPL,NT,RF,VM,AC,VIF,VIP,ID)
EFLAGS_MASK = 0x003F_7FD5


def build_case_input(t, max_cyc=20000):
    init = t["initial"]
    fin = t["final"]
    regs = init["regs"]
    segs = init["segs"]
    dt = init["dtables"]
    gdt = dt["gdt"]
    idt = dt["idt"]
    ldt = dt.get("ldt", {"sel": 0, "base": 0, "limit": 0, "flags": 0})
    tr = init.get("tr") or {"sel": 0, "base": 0, "limit": 0, "flags": 0}

    # Build initial RAM map (instruction bytes at CS.base + EIP may already be in initial.ram,
    # ensure instruction bytes are present too!)
    ram_map = {}
    for a, v in init.get("ram", []):
        ram_map[int(a)] = int(v) & 0xFF
    cs_base = int(segs["cs"]["base"])
    eip = int(regs["eip"])
    cr0_val = int(init.get("cr0", 1))
    # Only inject instruction bytes at linear cs_base+eip when paging is OFF (when PG=1, init.ram already has physical bytes!)
    if not (cr0_val & 0x8000_0000):
        for idx, b in enumerate(t.get("bytes", [])):
            addr = (cs_base + eip + idx) & 0xFFFF_FFFF
            if addr not in ram_map:
                ram_map[addr] = int(b) & 0xFF

    chk_ram = fin.get("ram", [])
    chk_addrs = [int(a) for a, _ in chk_ram]

    hdr = [
        "CASE",
        f"{eip:x}",
        f"{int(init.get('cr0', 1)):x}",
        f"{int(init.get('cr3', 0)):x}",
        f"{int(regs['eflags']):x}",
    ]
    for g in GPR_ORDER:
        hdr.append(f"{int(regs[g]) & 0xFFFFFFFF:x}")
    hdr += [
        f"{int(gdt['base']):x}", f"{int(gdt['limit']):x}",
        f"{int(idt['base']):x}", f"{int(idt['limit']):x}",
        f"{int(ldt['sel']):x}", f"{int(ldt['base']):x}", f"{int(ldt['limit']):x}", f"{int(ldt['flags']):x}",
        f"{int(tr['sel']):x}", f"{int(tr['base']):x}", f"{int(tr['limit']):x}", f"{int(tr['flags']):x}",
    ]
    for s in SEG_ORDER:
        sd = segs[s]
        hdr += [f"{int(sd['sel']):x}", f"{int(sd['base']):x}", f"{int(sd['limit']):x}", f"{int(sd['flags']):x}"]
    hdr += [str(len(ram_map)), str(len(chk_addrs)), str(max_cyc)]

    lines = [" ".join(hdr)]
    if ram_map:
        lines.append(" ".join(f"{a:x} {v:x}" for a, v in ram_map.items()))
    if chk_addrs:
        lines.append(" ".join(f"{a:x}" for a in chk_addrs))
    return "\n".join(lines) + "\n", chk_ram


def check_case_result(t, res_line, chk_ram, strict_86box=False):
    parts = res_line.strip().split()
    if not parts or parts[0] != "RES":
        return f"malformed output: {res_line!r}", 0
    ok = parts[1] == '1'                         # (0: out of time, 2: stopped by an exception that cannot be delivered)
    saw_fault = int(parts[2])
    fvec = int(parts[3], 16)
    ferr = int(parts[4], 16)
    got_eip = int(parts[5], 16)
    got_eflags = int(parts[6], 16)
    got_gprs = {GPR_ORDER[i]: int(parts[7 + i], 16) for i in range(8)}
    got_cr0 = int(parts[15], 16)
    got_cpl = int(parts[16], 16)
    idx = 17
    got_segs = {}
    for s in SEG_ORDER:
        got_segs[s] = {
            "sel": int(parts[idx], 16),
            "base": int(parts[idx + 1], 16),
            "limit": int(parts[idx + 2], 16),
            "flags": int(parts[idx + 3], 16),
        }
        idx += 4
    got_segs["tr"] = {
        "sel": int(parts[idx], 16),
        "base": int(parts[idx + 1], 16),
        "limit": int(parts[idx + 2], 16),
        "flags": int(parts[idx + 3], 16),
    }
    idx += 4
    # ldtr
    idx += 4
    got_ram = [int(parts[idx + i], 16) for i in range(len(chk_ram))]

    if not ok:
        return f"{'SHUTDOWN' if parts[1] == '2' else 'TIMEOUT/HANG'} (got_eip=0x{got_eip:x} fault={saw_fault}/{fvec})", 0

    init = t["initial"]
    fin = t["final"]
    tname = t.get("name", "")
    mismatches = []
    quirk_hits = 0

    # 1. Fault check
    exp_fault = fin.get("fault")
    if exp_fault is not None:
        if not saw_fault:
            mismatches.append(f"fault: expected vec={exp_fault['vector']} err=0x{exp_fault['error_code']:x}, got NO fault (eip=0x{got_eip:x})")
        else:
            exp_vec = int(exp_fault["vector"])
            exp_err = int(exp_fault["error_code"])
            # Documented 86Box bug (src/cpu/x86seg.c:291-293): null selector into SS raises #SS(0) (vec 12)
            # instead of Intel SDM #GP(0) (vec 13). Keep RTL 100% Intel SDM compliant.
            is_null_ss_quirk = (
                not strict_86box
                and exp_vec == 12
                and exp_err == 0
                and fvec == 13
                and ferr == 0
                and ("_null_" in tname)
                and any(k in tname for k in ("MOV_SS", "LSS", "POP_SS"))
            )
            if is_null_ss_quirk:
                quirk_hits += 1
            else:
                if fvec != exp_vec:
                    mismatches.append(f"fault.vec: exp={exp_vec} got={fvec}")
                if ferr != exp_err:
                    mismatches.append(f"fault.err: exp=0x{exp_err:x} got=0x{ferr:x}")
    else:
        if saw_fault:
            mismatches.append(f"unexpected fault vec={fvec} err=0x{ferr:x}")

    # 2. Registers (merged initial + final delta)
    exp_regs = dict(init["regs"])
    exp_regs.update(fin.get("regs", {}))

    if got_eip != (int(exp_regs["eip"]) & 0xFFFFFFFF):
        mismatches.append(f"eip: exp=0x{int(exp_regs['eip']):x} got=0x{got_eip:x}")
    for g in GPR_ORDER:
        ev = int(exp_regs[g]) & 0xFFFFFFFF
        if got_gprs[g] != ev:
            mismatches.append(f"{g}: exp=0x{ev:08x} got=0x{got_gprs[g]:08x}")

    exp_ef = (int(exp_regs["eflags"]) | 2) & EFLAGS_MASK
    got_ef = (got_eflags | 2) & EFLAGS_MASK
    if got_ef != exp_ef:
        mismatches.append(f"eflags: exp=0x{exp_ef:06x} got=0x{got_ef:06x} (diff=0x{exp_ef ^ got_ef:06x})")

    # 3. Segments (check every field present in final.segs, plus verify unchanged seg selectors)
    fin_segs = fin.get("segs", {})
    init_segs = dict(init["segs"])
    if init.get("tr"):
        init_segs["tr"] = init["tr"]
    for s in SEG_ORDER + (["tr"] if "tr" in fin_segs else []):
        exp_sd = dict(init_segs.get(s, {"sel": 0, "base": 0, "limit": 0, "flags": 0}))
        if s in fin_segs:
            exp_sd.update(fin_segs[s])
        # Only strictly check sel always; check base/limit/flags if present in final.segs or non-null
        if got_segs[s]["sel"] != int(exp_sd["sel"]):
            mismatches.append(f"{s}.sel: exp=0x{int(exp_sd['sel']):x} got=0x{got_segs[s]['sel']:x}")
        if s in fin_segs:
            for fld in ("base", "limit", "flags"):
                if fld in fin_segs[s]:
                    ev = int(fin_segs[s][fld])
                    gv = got_segs[s][fld]
                    if gv != ev:
                        if fld == "flags" and not strict_86box:
                            # Quirk A: 86Box writes Accessed=1 to GDT RAM (checked below!) while its internal
                            # hidden cache struct retains A=0 (diff == 0x1020: type[0] + A bit).
                            if (ev ^ gv) == 0x1020 and (gv & 0x1020) == 0x1020:
                                quirk_hits += 1
                                continue
                            # Quirk B: On INT into conforming CS from CPL=3, 86Box overwrites hidden cs.access
                            # DPL with CPL=3 (0xFFE0) while hardware retains descriptor DPL=0 (0xF9E0).
                            if s == "cs" and (ev ^ gv) == 0x0600 and (gv & 0xC000) == 0xC000 and got_cpl == 3:
                                quirk_hits += 1
                                continue
                            # Quirk C: On IRETD into V86 mode (EFLAGS.VM=1), 86Box uses internal access=0x62
                            # (0x2700, S=0/A=0) whereas Intel SDM sets S=1, DPL=3, P=1 (0x3F20 data / 0xBF20 CS).
                            if (exp_ef & 0x20000) and ev == 0x2700 and gv == (0xBF20 if s == "cs" else 0x3F20):
                                quirk_hits += 1
                                continue
                        mismatches.append(f"{s}.{fld}: exp=0x{ev:x} got=0x{gv:x}")

    # 4. RAM bytes
    ram_diffs = []
    # Quirk D: 86Box pushes RF = 0 for a fault; the manual (SDM volume 3, 17.3.1.1) wants 1 for every fault. Only this bit of the EFLAGS in the frame, and only when there was a fault
    rf_at = got_segs["ss"]["base"] + got_gprs["esp"] + (4 if fvec in (8, 10, 11, 12, 13, 14) else 0) + 8 + 2 if saw_fault else None
    for i, (addr, exp_b) in enumerate(chk_ram):
        if not strict_86box and rf_at is not None and int(addr) == rf_at and got_ram[i] == (int(exp_b) & 0xFF) ^ 1 and got_ram[i] & 1:
            quirk_hits += 1
            continue
        if got_ram[i] != (int(exp_b) & 0xFF):
            ram_diffs.append(f"[0x{int(addr):x}]:exp=0x{int(exp_b)&0xFF:02x}/got=0x{got_ram[i]:02x}")
    if ram_diffs:
        mismatches.append("ram(" + ", ".join(ram_diffs[:6]) + (f", +{len(ram_diffs)-6} more" if len(ram_diffs) > 6 else "") + ")")

    return ("; ".join(mismatches) if mismatches else None), (1 if quirk_hits else 0)


def run_file_batch(file_list, max_cases, max_cyc, strict_86box=False):
    proc = subprocess.Popen(
        [TB, "--pm-stdin"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
    )
    results = []
    for path in file_list:
        fname = os.path.basename(path)
        with open(path) as f:
            cases = json.load(f)
        if max_cases > 0:
            cases = cases[:max_cases]
        passed = 0
        quirk_cases = 0
        fails = []
        for t in cases:
            payload, chk_ram = build_case_input(t, max_cyc=max_cyc)
            proc.stdin.write(payload)
            proc.stdin.flush()
            res_line = proc.stdout.readline()
            err, qhit = check_case_result(t, res_line, chk_ram, strict_86box=strict_86box)
            if err is None:
                passed += 1
                quirk_cases += qhit
            else:
                fails.append((t.get("name", "?"), err))
        results.append((fname, passed, len(cases), quirk_cases, fails))
    proc.stdin.write("QUIT\n")
    proc.stdin.flush()
    proc.wait()
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--suite", default=DEFAULT_SUITE)
    ap.add_argument("--include-paging", action="store_true")
    ap.add_argument("--filter", default="", help="Substring filter on JSON filenames")
    ap.add_argument("--max-cases", type=int, default=0, help="Limit cases per file (0=all)")
    ap.add_argument("--max-cyc", type=int, default=20000)
    ap.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    ap.add_argument("--strict-86box", action="store_true", help="Disable documented 86Box quirk exemptions")
    ap.add_argument("--verbose", action="store_true")
    args = ap.parse_args()

    files = sorted(glob.glob(os.path.join(args.suite, "*.json")))
    if not args.include_paging:
        files = [f for f in files if not any(k in os.path.basename(f) for k in PG_KEYWORDS)]
    if args.filter:
        files = [f for f in files if args.filter.lower() in os.path.basename(f).lower()]
    if not files:
        print("No matching JSON files!")
        sys.exit(1)

    t0 = time.time()
    n_workers = max(1, min(args.jobs, len(files)))
    buckets = [files[i::n_workers] for i in range(n_workers)]

    all_res = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=n_workers) as ex:
        futs = [ex.submit(run_file_batch, b, args.max_cases, args.max_cyc, args.strict_86box) for b in buckets]
        for fut in futs:
            all_res.extend(fut.result())

    all_res.sort(key=lambda x: x[0])
    tot_files = len(all_res)
    pass_files = 0
    tot_cases = 0
    pass_cases = 0
    tot_quirks = 0

    for fname, p, n, q, fails in all_res:
        tot_cases += n
        pass_cases += p
        tot_quirks += q
        if not fails:
            pass_files += 1
            if args.verbose:
                qstr = f" [86Box-quirk:{q}]" if q else ""
                print(f"  PASS  {fname:<24s} ({p}/{n}){qstr}")
        else:
            print(f"  FAIL  {fname:<24s} ({p}/{n})  first: {fails[0][0]} -> {fails[0][1]}")
            if args.verbose:
                for nm, err in fails[1:4]:
                    print(f"        {nm} -> {err}")

    dt = time.time() - t0
    qnote = f" (incl. {tot_quirks} documented Intel-SDM vs 86Box-quirk cases)" if tot_quirks else ""
    print(f"\n=== 86Box Protected-Mode Suite: {pass_files}/{tot_files} files PASSED, {pass_cases}/{tot_cases} cases PASSED{qnote} ({dt:.1f}s) ===")
    sys.exit(0 if pass_files == tot_files else 1)


if __name__ == "__main__":
    main()
