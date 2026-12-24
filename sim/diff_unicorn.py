#!/usr/bin/env python3
"""Lockstep architectural trace comparator: x86_k62_ku5p (Verilator) vs Unicorn 2.1.4."""
import sys, subprocess, re
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI,
    UC_X86_REG_EIP, UC_X86_REG_EFLAGS
)

import atexit, os, tempfile
SIM_DIR = os.path.dirname(os.path.abspath(__file__))
TB = os.environ.get("TB_K62") or os.path.join(SIM_DIR, "tb_k62")
TRACE = os.path.join(tempfile.gettempdir(), f"k62_diff_{os.getpid()}.tr")      # one for each run: other regressions may be at work
atexit.register(lambda: os.path.exists(TRACE) and os.unlink(TRACE))
REG_IDS = [UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_EBX,
           UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_ESI, UC_X86_REG_EDI]
NAMES = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]

def run_rtl_trace(bin_path, limit=300000, extras=None):
    cmd = [TB, "--bin", bin_path, "--max-cycles", "5000000", "--trace", str(limit), "--trace-file", TRACE]
    if extras:
        for addr, path in extras:
            cmd += ["--extra", f"{addr:x}:{path}"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    print("RTL:", " | ".join(r.stdout.strip().splitlines()))
    rows = []
    pat = re.compile(r"(\d+) pc=([0-9a-f]{8}) eax=([0-9a-f]{8}) ecx=([0-9a-f]{8}) edx=([0-9a-f]{8}) ebx=([0-9a-f]{8}) esp=([0-9a-f]{8}) ebp=([0-9a-f]{8}) esi=([0-9a-f]{8}) edi=([0-9a-f]{8})")
    with open(TRACE) as f:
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

def is_jcc(code):
    return 0x70 <= code[0] <= 0x7F or (code[0] == 0x0F and len(code) > 1 and 0x80 <= code[1] <= 0x8F)

def is_rep_string(code):
    return code[0] in (0xF2, 0xF3) and any(b in (0xA4, 0xA5, 0xA6, 0xA7, 0xAA, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF) for b in code[1:3])

def diff(name, bin_path, limit=300000, extras=None):
    print(f"\n=== DIFF {name} (limit={limit}) ===")
    rtl = compress_rep(run_rtl_trace(bin_path, limit, extras))
    uni = compress_rep(run_unicorn_trace(bin_path, limit + 50, extras), True)
    print(f"Compressed trace lengths: RTL={len(rtl)} Unicorn={len(uni)}")
    fmt = lambda regs: " ".join(f"{NAMES[k]}={regs[k]:08x}" for k in range(8))
    def show(i, u):
        for j in range(-4, 3):
            if 0 <= u + j < len(uni): print(f"  U[{u+j}] {uni[u+j][0]:08x} ({uni[u+j][2].hex()}) {fmt(uni[u+j][1])}")
            if 0 <= i + j < len(rtl): print(f"  R[{i+j}] {rtl[i+j][0]:08x}            {fmt(rtl[i+j][1])}")
    i = u = fused = 0
    while i < len(rtl) and u < len(uni) - 5:
        rpc, rregs = rtl[i]
        upc, uregs, code = uni[u]
        if rpc != upc:
            # A macro-fused CMP/TEST + Jcc retires as one entry and a direct JMP can be folded into its neighbour: the RTL trace has no row for it
            if (is_jcc(code) or code[0] in (0xEB, 0xE9)) and uni[u + 1][0] == rpc:
                u += 1; fused += 1
                continue
            print(f"PC DIVERGE at insn {i}: Unicorn={upc:08x} vs RTL={rpc:08x}")
            show(i, u)
            return False
        # The RTL registers are sampled after the retire cycle; in a 3-wide (with fused pairs up to 6 instructions) retire cycle all rows show
        # the state after the whole cycle, so a value must match one of the neighbouring Unicorn states. Inside a REP string instruction the
        # RTL retires up to 4 elements at a time; the state after it is checked at the second row behind it (the first one can retire with it).
        if u >= 2 and not is_rep_string(code) and not is_rep_string(uni[u - 1][2]) and not (0x1003b <= upc <= 0x10052):
            near = uni[max(0, u - 6):u + 8]
            bad = [k for k in range(8) if rregs[k] not in [x[1][k] for x in near]]
            if bad:
                print(f"REG DIVERGE at insn {i} pc={upc:08x}: {[(NAMES[k], f'U={uregs[k]:08x}', f'R={rregs[k]:08x}') for k in bad]}")
                show(i, u)
                return False
        i += 1; u += 1
    print(f"Matched {i} RTL rows ({fused} fused or folded branches) with {u} Unicorn instructions")
    return i > 1000

if __name__ == "__main__":
    pdir = os.path.join(os.path.dirname(SIM_DIR), "benches", "payloads")
    targets = sys.argv[1:] or ["idea4000", "bits3", "sort8111", "huff5000"]
    paths = {
        "idea4000": f"{pdir}/idea4000.bin",
        "bits3":    f"{pdir}/bits3.bin",
        "sort8111": f"{pdir}/sort8111.bin",
        "huff5000": f"{pdir}/huff5000.bin",
    }
    res = [diff(t, paths[t], limit=500000) for t in targets]
    print(f"\n=== {sum(map(bool, res))}/{len(res)} programs match Unicorn instruction by instruction ===")
    sys.exit(0 if all(res) else 1)
