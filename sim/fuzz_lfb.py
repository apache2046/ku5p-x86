#!/usr/bin/env python3
"""
Random programs that read and write a linear frame buffer (lfb_rbuf, reads ahead of the commit) next to device accesses that change the same
memory: a drawing engine started by a register or a port and polled, registers and ports whose reads and writes have an effect in the frame buffer
at once, a second window onto it at A0000h. Addresses that are known late (older device access, older store: the reads that ran ahead have to be
repeated), branches on the data read, interrupts, paging, every size and alignment. Reference: Unicorn with the same devices, which act at once.
The registers and the first 64 KB of the frame buffer have to agree.

  python3 sim/fuzz_lfb.py [--tb sim/tb_k62] [--seeds 200] [--base 1] [--jobs 4]
"""
import argparse, concurrent.futures as cf, os, random, re, subprocess, sys, tempfile, zlib
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE, UC_HOOK_INSN
from unicorn.x86_const import *
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fuzz_unicorn as F

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
L, D, W, S = 0xE0000000, 0xE1000000, 0xA0000, 0x20000            # frame buffer, device registers, window, scratch RAM


def shim(seed):
    """the paging shim of fuzz_unicorn, with the frame buffer and the registers mapped; interrupts in half of the programs"""
    t = F.sys_shim(seed, irq=seed % 2 == 0)
    a = "    mov eax, PD\n    mov cr3, eax\n"; assert t.count(a) == 1
    return t.replace(a, """    mov dword [PD+0x380*4], 0x705007
    mov dword [PD+0x384*4], 0x706007
    mov edi, 0x705000
    mov eax, 0xE0000007
    mov ecx, 1024
.q1: stosd
    add eax, 0x1000
    dec ecx
    jnz .q1
    mov eax, 0xE1000007
    mov ecx, 1024
.q2: stosd
    add eax, 0x1000
    dec ecx
    jnz .q2
""" + a)


def gen(rng):
    o = ["bits 32", "org 0x10010", "cld", "fninit", f"mov eax, 0x{rng.getrandbits(32):08x}", f"mov edi, 0x{L:x}", "mov ecx, 1024", ".i: mov [edi], eax", "lea eax, [eax*4+eax+0x3039]", "add edi, 4", "dec ecx", "jnz .i",
         f"mov edi, 0x{S:x}", "mov ecx, 256", ".j: mov [edi], eax", "lea eax, [eax*4+eax+0x3039]", "add edi, 4", "dec ecx", "jnz .j", f"mov ebx, 0x{rng.getrandbits(32) | 1:08x}", "xor ebp, ebp"]
    # the hot part of the frame buffer: a few lines, in one page or across a page boundary
    hot = rng.choice([0x100, 0x200, 0xFC0, 0x7F0]); span = rng.choice([32, 64, 64, 128, 256]); lab = [0]
    def lbl(): lab[0] += 1; return f".x{lab[0]}"
    def off(k=4):
        q = rng.randrange(span // k) * k + (rng.randrange(k) if rng.random() < 0.2 else 0); return hot + q
    def ptr(k=4): return rng.choice([f"[0x{L + off(k):x}]"] * 3 + [f"[esi+{rng.randrange(0, 32)}]", f"[edi+{rng.randrange(0, 32)}]"])
    def chain(r, a, n): return [f"mov {r}, 0x{a:x}"] + [f"lea {r}, [{r}+4]", f"lea {r}, [{r}-4]"] * n                          # an address known 2n steps later
    def slow(r, n): return [f"imul {r}, {r}, 0x01000193"] * n                                                                # data known 3n clocks later
    def load():
        k = rng.random()
        if k < 0.35: return [f"movzx eax, byte {ptr(1)}", "add ebp, eax"]
        if k < 0.45: return [f"movzx eax, word {ptr(2)}", "xor ebp, eax"]
        if k < 0.75: return [f"{rng.choice(['add', 'xor', 'sub'])} ebp, {ptr(4)}"]
        if k < 0.87: return [f"fild qword {ptr(8)}", f"fistp qword [0x{S + 0x200:x}]", f"add ebp, [0x{S + 0x200:x}]", f"xor ebp, [0x{S + 0x204:x}]"]
        return [f"movq mm0, {ptr(8)}", f"movd eax, mm0", "add ebp, eax", "psrlq mm0, 32", "movd eax, mm0", "xor ebp, eax", "emms"]
    def store():
        k = rng.random(); p = slow("ebx", rng.randrange(3)) + ["add ebx, 12345"]
        if k < 0.35: return p + [f"mov {ptr(1)}, bl"]
        if k < 0.45: return p + [f"mov {ptr(2)}, bx"]
        if k < 0.80: return p + [f"mov {ptr(4)}, {rng.choice(['ebx', 'ebp'])}"]
        if k < 0.90: return p + [f"mov [0x{S + 0x210:x}], ebx", f"mov [0x{S + 0x214:x}], ebp", f"fild qword [0x{S + 0x210:x}]", f"fistp qword {ptr(8)}"]
        return p + [f"movd mm1, ebx", f"punpckldq mm1, mm1", f"movq {ptr(8)}, mm1", "emms"]
    def op():
        k = rng.choice(["ld"] * 6 + ["st"] * 5 + ["rmw", "shade", "shade", "dep", "late_st", "late_st", "late_win", "late_win", "late_reg", "late_reg", "port", "engine", "engine", "movs", "stos", "ram", "ram", "br", "br", "win"])
        if k == "ld": return load()
        if k == "st": return store()
        if k == "rmw": return [f"{rng.choice(['add', 'xor'])} {rng.choice(['byte ' + ptr(1) + ', bl', 'dword ' + ptr(4) + ', ebx'])}"]
        if k == "shade":                                           # read a pixel, a table, write it back
            x = lbl(); return ["push ecx", f"mov edx, 0x{L + off(1):x}", f"mov ecx, {rng.randint(2, 14)}", f"{x}: movzx eax, byte [edx]", f"mov al, [0x{S:x}+eax]", "mov [edx], al", f"add edx, {rng.choice([1, 1, 1, 2, 4])}", "dec ecx", f"jnz {x}", "pop ecx"]
        if k == "dep": return [f"movzx eax, byte {ptr(1)}", f"and eax, 0x{(span - 4) & ~3:x}", f"add ebp, [0x{L + hot:x}+eax]"]
        if k == "late_st":                                         # an older store with an address known late, then reads of the same place
            a = L + off(4); return chain("edx", a, rng.randint(1, 6)) + [f"mov {rng.choice(['[edx], ebx', '[edx], bl', '[edx], bx'])}"] + [f"add ebp, [0x{(a & ~3) + rng.choice([0, 0, 0, 4]):x}]"] + load()
        if k == "win": return [rng.choice([f"mov [0x{W + off(4) % 0x1000:x}], ebx", f"add ebp, [0x{W + off(4) % 0x1000:x}]"])]
        if k == "late_win":                                        # ... through the other window
            q = off(4); return chain("edx", W + q, rng.randint(0, 6)) + [f"mov {rng.choice(['[edx], ebx', '[edx], bl'])}", f"add ebp, [0x{L + (q & ~3):x}]"] + (load() if rng.random() < 0.5 else [])
        if k == "late_reg":                                        # a register whose read changes the frame buffer
            return chain("edx", D + 0x8200, rng.randint(0, 6)) + [rng.choice(["add ebp, [edx]", "mov [edx], ebx"]), f"add ebp, [0x{L + 0x40:x}]"]
        if k == "port": return ["push edx", "mov edx, 0x304", rng.choice(["in eax, dx", "out dx, eax" if False else "mov eax, ebx\nout dx, eax"]), "add ebp, eax", f"xor ebp, [0x{L + 0x48:x}]", "pop edx"]
        if k == "engine":                                          # writes, a command, other reads, wait, look at the result
            a = off(8) & ~7; n = rng.randint(1, 6); c = (rng.randrange(1, 256) << 24) | ((n - 1) << 16) | (a >> 3); x = lbl()
            r = store() + [f"mov eax, 0x{c:x}"] + rng.choice([["mov edx, 0x300", "out dx, eax"], [f"mov [0x{D + 0x8118:x}], eax"], chain("edx", D + 0x8118, rng.randint(1, 4)) + ["mov [edx], eax"]])
            r += [f"add ebp, [0x{L + 0x2000 + rng.randrange(8) * 4:x}]"] * rng.randrange(3)
            r += rng.choice([["mov edx, 0x302", f"{x}: in eax, dx", "test eax, eax", f"jnz {x}"], [f"{x}: mov eax, [0x{D + 0x9AE8:x}]", "test eax, eax", f"jnz {x}"]])
            return r + [f"add ebp, [0x{L + a + rng.randrange(n * 2) * 4:x}]"] * rng.randint(1, 3)
        if k == "movs":
            n = rng.randint(1, 20); s, d = rng.choice([(L + off(4), S + 0x300), (S + rng.randrange(64) * 4, L + off(4)), (L + off(4), L + 0x3000)]); return ["push esi", "push edi", "push ecx", f"mov esi, 0x{s:x}", f"mov edi, 0x{d:x}", f"mov ecx, {n}", rng.choice(["rep movsd", "rep movsd", "rep movsb"]), "pop ecx", "pop edi", "pop esi", f"add ebp, [0x{S + 0x300:x}]"]
        if k == "stos": return ["push edi", "push ecx", f"mov edi, 0x{L + off(4):x}", f"mov ecx, {rng.randint(1, 12)}", "mov eax, ebx", "rep stosd", "pop ecx", "pop edi"]
        if k == "ram": return [rng.choice([f"add ebp, [0x{S + rng.randrange(128) * 4:x}]", f"mov [0x{S + 0x100 + rng.randrange(32) * 4:x}], ebp", "push ebp\npop eax\nxor eax, ebx"])]
        x = lbl(); return [f"test byte {ptr(1)}, {1 << rng.randrange(8)}", f"jz {x}"] + (load() + (store() if rng.random() < 0.5 else [])) + [f"{x}:"]
    for lp in range(rng.randint(3, 6)):
        o += [f"mov ecx, {rng.randint(6, 40)}", f"mov esi, 0x{L + off(1):x}", f"mov edi, 0x{L + off(1):x}", f".l{lp}:"]
        for _ in range(rng.randint(2, 9)): o += op()
        if rng.random() < 0.5: o += [f"add {rng.choice(['esi', 'edi'])}, 1", "and esi, 0xE0000FFF", "and edi, 0xE0000FFF"]
        o += ["dec ecx", f"jnz .l{lp}"]
    x = lbl()
    o += ["mov edx, 0x302", f"{x}: in eax, dx", "test eax, eax", f"jnz {x}", f"mov esi, 0x{L:x}", "mov ecx, 1200", ".h: xor ebp, [esi]", "imul ebp, ebp, 0x01000193", "add esi, 4", "dec ecx", "jnz .h", "xor eax, eax", "xor edx, edx", "emms", "cli", "out 0xF4, al", "hlt"]
    return "\n".join(o) + "\n"


def reference(code):
    mu = Uc(UC_ARCH_X86, UC_MODE_32); mu.mem_map(0, W); mu.mem_map(W + 0x10000, 0x400000 - W - 0x10000); mu.mem_map(L, 0x400000); mu.mem_write(0x10010, code); mu.reg_write(UC_X86_REG_ESP, 0x90000); n = [0, 0]
    r32 = lambda a: int.from_bytes(mu.mem_read(L + a, 4), 'little'); w32 = lambda a, v: mu.mem_write(L + a, (v & 0xFFFFFFFF).to_bytes(4, 'little'))
    def cmd(c):
        a, k, x = (c & 0xFFFF) * 8, (c >> 16 & 255) + 1, c >> 24; mu.mem_write(L + a, bytes(b ^ x for b in mu.mem_read(L + a, 8 * k)))
    def win_r(u, a, s, d): return int.from_bytes(mu.mem_read(L + a, s), 'little')
    def win_w(u, a, s, v, d): mu.mem_write(L + a, (v & ((1 << 8 * s) - 1)).to_bytes(s, 'little'))
    def reg_r(u, a, s, d):
        if a == 0x8200: v = r32(0x40); w32(0x40, v + 1); n[1] += 1; return v
        return 0
    def reg_w(u, a, s, v, d):
        if a == 0x8118: cmd(v)
        elif a == 0x8200: w32(0x40, r32(0x40) + 1); n[1] += 1
    mu.mmio_map(W, 0x10000, win_r, None, win_w, None); mu.mmio_map(D, 0x10000, reg_r, None, reg_w, None)
    def pin(u, p, s, d):
        if p == 0x304: v = r32(0x48); w32(0x48, v + 1); return v
        return 0
    def pout(u, p, s, v, d):
        if p == 0x300: cmd(v)
        elif p == 0x304: w32(0x48, r32(0x48) ^ v)
    mu.hook_add(UC_HOOK_INSN, pin, None, 1, 0, UC_X86_INS_IN); mu.hook_add(UC_HOOK_INSN, pout, None, 1, 0, UC_X86_INS_OUT)
    def h(u, a, s, d):
        n[0] += 1
        if n[0] > 400000 or bytes(u.mem_read(a, 1)) == b'\xF4': u.emu_stop()
    mu.hook_add(UC_HOOK_CODE, h); mu.emu_start(0x10010, 0x20000)
    return [mu.reg_read(r) for r in F.REG_IDS], zlib.crc32(bytes(mu.mem_read(L, 0x10000))), n


def one(a):
    tb, seed, opt = a
    with tempfile.TemporaryDirectory() as td:
        t = gen(random.Random(seed)); f = {}
        for k, s in (("prog", t), ("shim", shim(seed))):
            open(f"{td}/{k}.asm", "w").write(s); p = subprocess.run(["nasm", "-f", "bin", f"{td}/{k}.asm", "-o", f"{td}/{k}.bin"], capture_output=True, text=True)
            if p.returncode: return seed, f"nasm: {p.stderr[:300]}", 0, ""
        try: regs, crc, (n, efx) = reference(open(f"{td}/prog.bin", "rb").read())
        except Exception as e: return seed, f"reference: {e!r}", 0, ""
        r = subprocess.run([tb, "--sys-mode", "--mode16", "--bin", f"{td}/shim.bin", "--load", "1000", "--entry", "1000", "--esp", "7000", "--extra", f"10010:{td}/prog.bin", "--max-cycles", "8000000",
                            "--card", str(seed), "--ddr-lat", str(6 + seed % 31)] + (["--pipe"] if seed % 4 else []) + opt, capture_output=True, text=True); o = r.stdout + r.stderr
        m = re.search(r"REGS eax=(\w+) ecx=(\w+) edx=(\w+) ebx=(\w+) esp=(\w+) ebp=(\w+) esi=(\w+) edi=(\w+)", o); c = re.search(r"CARD crc=(\w+)(.*)", o); st = re.search(r"STATUS=(\w+)", o)
        bad = ""
        if "CARD ERROR" in o: bad = re.search(r"CARD ERROR.*", o)[0]
        elif not m or not c or not st or st[1] != "HALT": bad = "no clean end: " + " ".join(l for l in o.split("\n") if "STATUS" in l or "DEADLOCK" in l or "atal" in l)[:300]
        else:
            q = [int(m[i], 16) for i in range(1, 9)]; d = [f"{F.RNAMES[i]} {q[i]:08x} expected {regs[i]:08x}" for i in range(8) if q[i] != regs[i]]
            if int(c[1], 16) != crc: d.append(f"frame buffer {c[1]} expected {crc:08x}")
            e = int(re.search(r"effects=(\d+)", o)[1])
            if e != efx: d.append(f"register accesses with an effect: {e}, expected {efx}")
            bad = "; ".join(d)
        if bad: open(f"/tmp/fuzz_lfb_{seed}.asm", "w").write(t)
        return seed, bad, n, c[2] if c else ""


if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--tb", default=os.path.join(ROOT, "sim", "tb_k62")); ap.add_argument("--seeds", type=int, default=200); ap.add_argument("--base", type=int, default=1); ap.add_argument("--jobs", type=int, default=4); ap.add_argument("--noline", action="store_true", help="without the read buffer")
    a = ap.parse_args(); bad = tot = 0; T = [0, 0, 0]
    with cf.ProcessPoolExecutor(a.jobs) as ex:
        for s, b, n, c in ex.map(one, [(a.tb, s, ["--card-noline"] if a.noline else []) for s in range(a.base, a.base + a.seeds)], chunksize=2):
            tot += n; x = re.findall(r"=(\d+)", c)
            for i, v in enumerate(x[:3]): T[i] += int(v)
            if b: bad += 1; print(f"  FAIL seed {s} ({n} instructions): {b[:260]}", flush=True) if bad <= 12 else None
    print(f"=== frame buffer programs: {a.seeds - bad}/{a.seeds} right, {tot:,} instructions; posted writes {T[0]:,}, line reads {T[1]:,}, device accesses {T[2]:,} ==="); sys.exit(bad != 0)
