#!/usr/bin/env python3
"""Lockstep architectural trace comparator: x86_k62_ku5p (Verilator) vs Unicorn 2.1.4."""
import sys, subprocess, re
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
    UC_X86_REG_EIP, UC_X86_REG_EFLAGS
)

import os
SIM_DIR = os.path.dirname(os.path.abspath(__file__))
TB = os.path.join(SIM_DIR, "tb_k62")
REG_IDS = [UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
           UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI]
NAMES = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]

def run_rtl_trace(bin_path, limit=300000, extras=None):
    cmd = [TB, "--bin", bin_path, "--max-cycles", "5000000", "--trace", str(limit), "--trace-file", "/tmp/k62_diff.tr"]
    if extras:
        for addr, path in extras:
            cmd += ["--extra", f"{addr:x}:{path}"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    print("RTL:", " | ".join(r.stdout.strip().splitlines()))
    rows = []
    pat = re.compile(r"(\d+) pc=([0-9a-f]{8}) eax=([0-9a-f]{8}) ecx=([0-9a-f]{8}) edx=([0-9a-f]{8}) ebx=([0-9a-f]{8}) esp=([0-9a-f]{8}) ebp=([0-9a-f]{8}) esi=([0-9a-f]{8}) edi=([0-9a-f]{8})")
    with open("/tmp/k62_diff.tr") as f:
        for line in f:
            m = pat.match(line)
            if m:
                rows.append((int(m.group(2), 16), [int(m.group(i), 16) for i in range(3, 11)]))
    return rows

def run_unicorn_trace(bin_path, limit=300000, extras=None):
    mu = Uc(UC_ARCH_X86, UC_MODE_32)
    mu.mem_map(0, 32 * 1024 * 1024)
    with open(bin_path, "rb") as f:
        mu.mem_write(0x10000, f.read())
    if extras:
        for addr, path in extras:
            with open(path, "rb") as f:
                mu.mem_write(addr, f.read())
    mu.reg_write(UC_X86_REG_ESP, 0x90000)

    u_trace = []
    def hook(uc, addr, size, user):
        if len(u_trace) >= limit:
            uc.emu_stop()
            return
        uregs = [uc.reg_read(r) for r in REG_IDS]
        code = bytes(uc.mem_read(addr, min(size, 4)))
        u_trace.append((addr, uregs, code))
        if code[0] == 0xF4:
            uc.emu_stop()
        elif code[0] in (0xE4, 0xE5, 0xE6, 0xE7, 0xEC, 0xED, 0xEE, 0xEF):
            uc.reg_write(UC_X86_REG_EIP, addr + size)

    mu.hook_add(UC_HOOK_CODE, hook)
    try:
        mu.emu_start(0x10010, 0x200000)
    except Exception as e:
        print("Unicorn exc:", e)
    return u_trace

def compress_rep(rows, is_uni=False):
    out = []
    for r in rows:
        if out and out[-1][0] == r[0]:
            out[-1] = r # keep final state after REP loop finishes!
        else:
            out.append(r)
    return out

def diff(name, bin_path, limit=300000, extras=None):
    print(f"\n=== DIFF {name} (limit={limit}) ===")
    rtl = compress_rep(run_rtl_trace(bin_path, limit, extras))
    uni = compress_rep(run_unicorn_trace(bin_path, limit + 50, extras), True)
    print(f"Compressed trace lengths: RTL={len(rtl)} Unicorn={len(uni)}")
    n = min(len(rtl), len(uni))
    for i in range(n):
        rpc, rregs = rtl[i]
        upc, uregs, code = uni[i]
        if rpc != upc:
            print(f"PC DIVERGE at insn {i}: Unicorn={upc:08x} vs RTL={rpc:08x}")
            for j in range(max(0, i-6), min(n, i+3)):
                print(f"  [{j}] U={uni[j][0]:08x} ({uni[j][2].hex()}) R={rtl[j][0]:08x} | "
                      f"U_regs={' '.join(f'{NAMES[k]}={uni[j][1][k]:08x}' for k in range(8))}")
                print(f"       {' '*26} | R_regs={' '.join(f'{NAMES[k]}={rtl[j][1][k]:08x}' for k in range(8))}")
            return
        # Check persistent reg mismatch (mismatch at i AND does not match uni[i-1..i+1] — filters multi-retire same-cycle lag)
        if i >= 2 and not (0x1003b <= upc <= 0x10052):
            bad = []
            for k in range(8):
                rv = rregs[k]
                # RTL arch_regs is sampled right after posedge of retire cycle; on a 3-wide retire cycle
                # insns 0,1,2 all see the post-cycle regs (up to uni[i+3]) OR pre-cycle (uni[i-2..i+3]).
                window = [uni[m][1][k] for m in range(max(0, i-2), min(n, i+4))]
                if rv not in window:
                    bad.append((NAMES[k], uregs[k], rv))
            if bad:
                print(f"REG DIVERGE at insn {i} pc={upc:08x}: {[(nm, f'U={u:08x}', f'R={r:08x}') for nm,u,r in bad]}")
                for j in range(max(0, i-5), min(n, i+3)):
                    print(f"  [{j}] U={uni[j][0]:08x} ({uni[j][2].hex()}) | {' '.join(f'{NAMES[k]}={uni[j][1][k]:08x}' for k in range(8))}")
                    print(f"       R={rtl[j][0]:08x}             | {' '.join(f'{NAMES[k]}={rtl[j][1][k]:08x}' for k in range(8))}")
                return
    print(f"Matched all {n} traced instructions!")
    if len(rtl) < len(uni):
        print(f"RTL stopped early at insn {len(rtl)}, next Unicorn insns:")
        for j in range(max(0, len(rtl)-3), min(len(uni), len(rtl)+5)):
            print(f"  [{j}] U={uni[j][0]:08x} ({uni[j][2].hex()}) | {' '.join(f'{NAMES[k]}={uni[j][1][k]:08x}' for k in range(8))}")

if __name__ == "__main__":
    pdir = os.path.join(os.path.dirname(SIM_DIR), "benches", "payloads")
    targets = sys.argv[1:] or ["idea4000", "bits3", "sort8111", "huff5000"]
    paths = {
        "idea4000": f"{pdir}/idea4000.bin",
        "bits3":    f"{pdir}/bits3.bin",
        "sort8111": f"{pdir}/sort8111.bin",
        "huff5000": f"{pdir}/huff5000.bin",
    }
    for t in targets:
        diff(t, paths[t], limit=500000)
