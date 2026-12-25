#!/usr/bin/env python3
"""
Random x87 / MMX programs that look at the tag word: pushes, pops, FFREE, FINCSTP, MMX instructions, EMMS, FNINIT, then FNSTENV / FNSAVE (16 and 32 bit forms)
and FLDENV / FRSTOR with any tag word. The class of every register (valid, zero, special, empty) and TOP go into a checksum. Reference: Unicorn. Only legal
operations are generated (no stack overflow or underflow); the class of a register that MMX code wrote is not compared (Unicorn leaves its exponent alone),
nor that of a sum or product of extended-precision denormals and invalid encodings (the RTL takes them as zero).

  python3 sim/fuzz_tags.py [--tb sim/tb_k62] [--seeds 200] [--base 1] [--jobs 4]
"""
import argparse, multiprocessing as mp, os, random, re, subprocess, sys, tempfile
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import *
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fuzz_unicorn as F

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
T, B = 0x20000, 0x21000                                              # table of values, buffers
V80 = [0x3FFF8000000000000000, 0, 0x80000000000000000000, 0x7FFF8000000000000000, 0xFFFF8000000000000000, 0x7FFFC000000000000001, 0x7FFFA000000000000000, 0x00000000000000000001, 0x00004000000000000000, 0x00008000000000000000, 0x00018000000000000000,
       0x7FFEFFFFFFFFFFFFFFFF, 0xC000A000000000000000, 0x3FFF0000000000000001, 0x40003FFFFFFFFFFFFFFF]
V64 = [0, 1 << 63, 0x3FF0000000000000, 0x7FF0000000000000, 0x7FF8000000000001, 1, 0x000FFFFFFFFFFFFF, 0xC008000000000000]
V32 = [0, 1 << 31, 0x3F800000, 0x7F800000, 0x7FC00001, 1, 0x007FFFFF, 0xC0400000]


def gen(rng):
    o = ["bits 32", "org 0x10010", "cld", "fninit", "xor ebp, ebp", f"mov ebx, 0x{rng.getrandbits(32):08x}"]
    for i, v in enumerate(V80): o += [f"mov dword [0x{T + 16 * i:x}], 0x{v & 0xFFFFFFFF:x}", f"mov dword [0x{T + 16 * i + 4:x}], 0x{v >> 32 & 0xFFFFFFFF:x}", f"mov dword [0x{T + 16 * i + 8:x}], 0x{v >> 64:x}"]
    for i, v in enumerate(V64): o += [f"mov dword [0x{T + 0x200 + 8 * i:x}], 0x{v & 0xFFFFFFFF:x}", f"mov dword [0x{T + 0x204 + 8 * i:x}], 0x{v >> 32:x}"]
    for i, v in enumerate(V32): o += [f"mov dword [0x{T + 0x300 + 4 * i:x}], 0x{v:x}"]
    o += ["fld1"] * 8 + ["fninit"]                                   # every register has a known value
    st = dict(top=0, tag=[False] * 8, known=[True] * 8, odd=[False] * 8); nb = [0]      # odd: a denormal or an invalid encoding
    ph = lambda i: (st["top"] + i) & 7
    val = lambda i: st["tag"][ph(i)]
    def push(): st["top"] = (st["top"] - 1) & 7; st["tag"][st["top"]] = True; st["known"][st["top"]] = True; st["odd"][st["top"]] = False
    def pop(): st["tag"][st["top"]] = False; st["top"] = (st["top"] + 1) & 7
    def look(a, wide):                                               # the environment at a: tag word and TOP -> EBP
        m = sum((3 if k else 0) << (2 * i) for i, k in enumerate(st["known"])); s = 4 if wide else 2
        return [f"movzx eax, word [0x{a + 2 * s:x}]", "mov edx, eax", "shr edx, 1", "and edx, eax", "and edx, 0x5555", f"and eax, 0x{m:x}", "rol ebp, 5", "add ebp, eax", "rol ebp, 7", "xor ebp, edx", f"movzx eax, word [0x{a + s:x}]", "and eax, 0x3800", "add ebp, eax"]
    def op():
        k = rng.random(); full = val(7); v0, v1 = val(0), val(1); r = [i for i in range(8) if val(i)]
        if k < 0.26 and not full:
            x = rng.choice([lambda: rng.choice(["fld1", "fldz", "fldpi", "fldl2e"]), lambda: f"fld tword [0x{T + 16 * rng.randrange(len(V80)):x}]", lambda: f"fld qword [0x{T + 0x200 + 8 * rng.randrange(8):x}]", lambda: f"fld dword [0x{T + 0x300 + 4 * rng.randrange(8):x}]", lambda: f"fild dword [0x{T + 0x300 + 4 * rng.randrange(8):x}]"])()
            push(); st["odd"][st["top"]] = "tword" in x and (int(x.split("0x")[1][:-1], 16) - T) // 16 in (7, 8, 9, 10, 13, 14); return [x]
        if k < 0.30 and not full and r: i = rng.choice(r); x = f"fld st{i}"; kn, od = st["known"][ph(i)], st["odd"][ph(i)]; push(); st["known"][st["top"]] = kn; st["odd"][st["top"]] = od; return [x]
        if k < 0.40 and v0:
            i = rng.choice(r); kn, od = st["known"][st["top"]], st["odd"][st["top"]]; x = rng.choice([f"fstp st{i}", "fstp st0", f"fstp qword [0x{B + 0x200:x}]", f"fstp tword [0x{B + 0x210:x}]", f"fistp dword [0x{B + 0x220:x}]", "db 0xDF, 0xC0"])
            if x == f"fstp st{i}": st["known"][ph(i)] = kn; st["odd"][ph(i)] = od
            pop(); return [x]
        if k < 0.46 and v0 and v1: x = rng.choice(["fcompp", "fucompp", "fcomp st1", "fucomp st1", "faddp st1, st0", "fmulp st1, st0"]); two = x in ("fcompp", "fucompp"); st["known"][ph(1)] &= x[1] in "cu" or (st["known"][ph(0)] and not st["odd"][ph(0)] and not st["odd"][ph(1)]); pop(); two and pop(); return [x]
        if k < 0.52 and len(r) > 1 and v0: i = rng.choice(r); a, b = ph(0), ph(i); q = st["known"]; q[a], q[b] = q[b], q[a]; q = st["odd"]; q[a], q[b] = q[b], q[a]; return [f"fxch st{i}"]
        if k < 0.60 and v0: return [rng.choice(["fabs", "fchs", "ftst", "fxam", f"fst dword [0x{B + 0x228:x}]", f"fist word [0x{B + 0x22c:x}]"])]
        if k < 0.67: i = rng.randrange(8); st["tag"][ph(i)] = False; return [f"ffree st{i}"]
        if k < 0.73: d = rng.choice([1, -1]); st["top"] = (st["top"] + d) & 7; return ["fincstp" if d > 0 else "fdecstp"]
        if k < 0.75: st["top"] = 0; st["tag"] = [False] * 8; return ["fninit"]
        if k < 0.80:                                                 # MMX: everything valid, TOP 0
            i = rng.randrange(8); st["top"] = 0; st["tag"] = [True] * 8; st["known"][i] = False
            e = rng.random() < 0.6
            if e: st["tag"] = [False] * 8
            return [rng.choice([f"movd mm{i}, ebx", f"movq mm{i}, [0x{T:x}]", f"paddb mm{i}, mm{rng.randrange(8)}", f"psrlq mm{i}, 7", f"movq mm{i}, mm{rng.randrange(8)}"])] + (["emms"] if e else [])
        nb[0] = (nb[0] + 1) % 4; a = B + 0x80 * nb[0]; wide = rng.random() < 0.7; p = "" if wide else "o16 "
        if k < 0.90: return [f"{p}fnstenv [0x{a:x}]"] + look(a, wide)
        if k < 0.96:
            r = [f"{p}fnsave [0x{a:x}]"] + look(a, wide); sv = (st["top"], st["tag"][:], st["known"][:], st["odd"][:]); st["top"] = 0; st["tag"] = [False] * 8
            if rng.random() < 0.5: r += rng.choice([[], ["fld1", "fldz", "fninit"]]); r += [f"{p}frstor [0x{a:x}]"]; st["top"], st["tag"], st["known"], st["odd"] = sv
            return r
        # FLDENV: any tag word and TOP (the control word stays, all exceptions masked)
        t = rng.getrandbits(16); tp = rng.randrange(8); s = 4 if wide else 2; w = "dword" if wide else "word"; h = 0xFFFF0000 if wide else 0
        st["top"] = tp; st["tag"] = [(t >> 2 * i & 3) != 3 for i in range(8)]
        return [f"mov {w} [0x{a:x}], 0x{h | 0x37F:x}", f"mov {w} [0x{a + s:x}], 0x{h | tp << 11:x}", f"mov {w} [0x{a + 2 * s:x}], 0x{h | t:x}"] + [f"mov {w} [0x{a + i * s:x}], 0" for i in range(3, 7)] + [f"{p}fldenv [0x{a:x}]"]
    for _ in range(rng.randint(60, 220)):
        o += op()
        if rng.random() < 0.05: o += ["add ebx, 12345", f"test bl, {1 << rng.randrange(8)}", f"jz .s{len(o)}", "imul ebx, ebx, 3", f".s{len(o) - 3 + 0}:"] if False else ["add ebx, 12345"]
    o += [f"fnstenv [0x{B:x}]"] + look(B, True) + ["fninit", "xor eax, eax", "xor edx, edx", "cli", "out 0xF4, al", "hlt"]
    return "\n".join(o) + "\n"


def reference(code):
    mu = Uc(UC_ARCH_X86, UC_MODE_32); mu.mem_map(0, 0x100000); mu.mem_write(0x10010, code); mu.reg_write(UC_X86_REG_ESP, 0x90000); n = [0]
    def h(u, a, s, d):
        n[0] += 1
        if n[0] > 100000 or bytes(u.mem_read(a, 1)) == b'\xF4': u.emu_stop()
    mu.hook_add(UC_HOOK_CODE, h); mu.emu_start(0x10010, 0x20000); return [mu.reg_read(r) for r in F.REG_IDS], n[0]


def one(a, text=None, shell=None):
    tb, seed = a
    with tempfile.TemporaryDirectory() as td:
        t = text or gen(random.Random(seed))
        for k, s in (("prog", t), ("shim", shell or F.sys_shim(seed, irq=seed % 2 == 0))):
            open(f"{td}/{k}.asm", "w").write(s); p = subprocess.run(["nasm", "-f", "bin", f"{td}/{k}.asm", "-o", f"{td}/{k}.bin"], capture_output=True, text=True)
            if p.returncode: return seed, f"nasm: {p.stderr[:300]}", 0
        try: regs, n = reference(open(f"{td}/prog.bin", "rb").read())
        except Exception as e: return seed, f"reference: {e!r}", 0
        r = subprocess.run([tb, "--sys-mode", "--mode16", "--bin", f"{td}/shim.bin", "--load", "1000", "--entry", "1000", "--esp", "7000", "--extra", f"10010:{td}/prog.bin", "--max-cycles", "4000000"] + (["--pipe"] if seed % 4 else []), capture_output=True, text=True); o = r.stdout + r.stderr
        m = re.search(r"REGS eax=(\w+) ecx=(\w+) edx=(\w+) ebx=(\w+) esp=(\w+) ebp=(\w+) esi=(\w+) edi=(\w+)", o); st = re.search(r"STATUS=(\w+)", o)
        if not m or not st or st[1] != "HALT": bad = "no clean end: " + " ".join(l for l in o.split("\n") if "STATUS" in l or "DEADLOCK" in l or "atal" in l)[:300]
        else: q = [int(m[i], 16) for i in range(1, 9)]; bad = "; ".join(f"{F.RNAMES[i]} {q[i]:08x} expected {regs[i]:08x}" for i in range(8) if q[i] != regs[i])
        if bad: open(f"/tmp/fuzz_tags_{seed}.asm", "w").write(t)
        return seed, bad, n


if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--tb", default=os.path.join(ROOT, "sim", "tb_k62")); ap.add_argument("--seeds", type=int, default=200); ap.add_argument("--base", type=int, default=1); ap.add_argument("--jobs", type=int, default=4)
    a = ap.parse_args(); bad = tot = 0
    with mp.get_context('fork').Pool(a.jobs, maxtasksperchild=8) as ex:          # (new processes: every Unicorn instance makes fork slower)
        for s, b, n in ex.imap(one, [(a.tb, s) for s in range(a.base, a.base + a.seeds)], chunksize=2):
            tot += n
            if b: bad += 1; print(f"  FAIL seed {s} ({n} instructions): {b[:260]}", flush=True) if bad <= 12 else None
    print(f"=== x87 tag word: {a.seeds - bad}/{a.seeds} programs right, {tot:,} instructions ==="); sys.exit(bad != 0)
