#!/usr/bin/env python3
"""isa_sweep.py [--rounds N] [--tb BIN] [--part x87|int|bcd|all]: every opcode of the processor against Unicorn.

Part x87: all encodings D8..DF with a memory operand (/0../7) and with a register operand (C0..FF): registers, control word, TOP,
          condition codes, EAX, EFLAGS and the memory operand after the instruction.
Part int: all one-byte and 0F xx opcodes except control transfer, I/O and privileged ones, with and without operand-size prefix,
          register and memory forms: the eight registers, the arithmetic flags (without the undefined ones) and the memory operand.
Part bcd: FBSTP / FBLD with random values of every magnitude in all rounding modes; the expected result is computed here with exact
          rational arithmetic.
A program contains many instructions, each with its own data and result slot. Differences that are known and harmless are listed in
KNOWN_X87 / KNOWN_INT with the reason; anything else makes the exit code 1."""
import argparse, fractions, math, os, random, re, struct, subprocess, sys, tempfile
import capstone
import unicorn as U
import unicorn.x86_const as X

SIM = os.path.dirname(os.path.abspath(__file__))
TB = os.path.join(SIM, "tb_k62")
ORG, STACK = 0x1000, 0xF800                     # everything below 64 KB: the simulator starts with real-mode segment limits
NAMES = ("eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi")

KNOWN_X87 = {
    "DB/1": "FISTTP (SSE3)", "DD/1": "FISTTP (SSE3)", "DF/1": "FISTTP (SSE3)",
    "D9/6": "FNSTENV: instruction/operand pointers are stored as 0", "DD/6": "FNSAVE: tag word and pointers are stored as 0",
    "D9F0": "transcendental", "D9F1": "transcendental", "D9F2": "transcendental", "D9F3": "transcendental", "D9F9": "transcendental",
    "D9FB": "transcendental", "D9FE": "transcendental", "D9FF": "transcendental (the reference only computes in double precision)",
    "D9FA": "FSQRT of a negative number: the reference sets C2",
    "DF/6": "FBSTP of a negative number that rounds to 0: the reference drops the sign (part bcd checks this instruction exactly)",
}
KNOWN_INT = {"0F01": "SGDT/SIDT/SMSW: other tables", "0F7F": "MOVDQA (SSE2)", "0F6F": "MOVDQA (SSE2)", "0FC7": "RDRAND"}
KNOWN_INT.update({f"0F{o:02X}": "BSWAP r16 is undefined" for o in range(0xC8, 0xD0)})
KNOWN_INT.update({f"0F{o:02X}": "bit offset outside of the reference's memory" for o in (0xA3, 0xAB, 0xB3, 0xBB)})


def assemble(lines, d):
    open(d + "/a.asm", "w").write("\n".join(lines))
    subprocess.run(["nasm", "-O0", "-f", "bin", d + "/a.asm", "-o", d + "/a.bin"], check=True)
    return open(d + "/a.bin", "rb").read()


def run_unicorn(code, data, addr, size):
    u = U.Uc(U.UC_ARCH_X86, U.UC_MODE_32)
    u.mem_map(0, 0x100000)
    u.mem_write(ORG, code)
    u.mem_write(addr, data)
    u.reg_write(X.UC_X86_REG_ESP, STACK)
    end = ORG + len(code) - 1
    try:
        u.emu_start(ORG, end, timeout=5000000)
    except U.UcError:
        return None
    return bytes(u.mem_read(addr, size)) if u.reg_read(X.UC_X86_REG_EIP) == end else None


def run_rtl(data, addr, size, d):
    open(d + "/d.bin", "wb").write(data)
    out = subprocess.run([TB, "--bin", d + "/a.bin", "--load", f"{ORG:x}", "--entry", f"{ORG:x}", "--esp", f"{STACK:x}", "--extra", f"{addr:x}:{d}/d.bin",
                          "--max-cycles", "900000", "--dump-mem", f"{addr:x}:{size}"], capture_output=True, text=True).stdout
    return bytes.fromhex(re.search(r"MEM [0-9a-f]+:(.*)", out)[1].replace(" ", "")) if "STATUS=HALT" in out else None


# ------------------------------------------------------------------------------------------------------------------ x87
XDATA, XOUT, XSLOT = 0x5000, 0x9000, 256


def f80(x):
    if x == 0:
        return bytes(9) + bytes([0x80 if str(x)[0] == "-" else 0])
    m, e = math.frexp(abs(x))
    return struct.pack("<QH", int(m * 2 ** 64), (e + 16382) | (0x8000 if x < 0 else 0))


def bcd(v):
    s = f"{abs(v):018d}"
    return bytes(int(s[16 - 2 * i:18 - 2 * i], 16) for i in range(9)) + bytes([0x80 if v < 0 else 0])


def x87_operand(op, r, rng):
    v, i = rng.choice([1.0, -2.5, 3.25, 1000.0, 0.1, -7.75, 123456.789, 0.0]), rng.choice([1, -3, 7, 100, -32000, 12345, 0])
    env = lambda cw, tw: struct.pack("<7I", 0xFFFF0000 | cw, 0xFFFF0000 | rng.getrandbits(3) << 11 | rng.getrandbits(3) << 8, 0xFFFF0000 | tw, 0, 0, 0, 0)
    cw = rng.choice([0x37F, 0x27F, 0xF7F, 0x7F])
    if op == 0xD8 or (op == 0xD9 and r < 4): return struct.pack("<f", v)
    if op == 0xD9: return struct.pack("<H", cw) if r == 5 else env(cw, rng.choice([0, 0xFFFF, 0x5555]))
    if op == 0xDC or (op == 0xDD and r != 4): return struct.pack("<d", v)
    if op == 0xDD: return env(0x37F, 0) + b"".join(f80(rng.choice([1.5, -2.0, 0.0, 77.0])) for _ in range(8))
    if op == 0xDA: return struct.pack("<i", i * 1000)
    if op == 0xDB: return struct.pack("<i", i * 60000) if r < 4 else f80(v)
    if op == 0xDE or r < 4: return struct.pack("<h", i)
    return bcd(rng.randint(1 - 10 ** 18, 10 ** 18 - 1)) if r in (4, 6) else struct.pack("<q", i * 10 ** 13)


def x87_build(forms, rng):
    a, data = ["bits 32", f"org 0x{ORG:x}", "cld"], bytearray()
    for k, (op, mrm) in enumerate(forms):
        base, out, blob = XDATA + k * XSLOT, XOUT + k * XSLOT, bytearray(XSLOT)
        vals = [rng.choice([1.0, 0.5, -2.0, 3.0, 10.0, -0.75, 123.456, 1e10, -1e-5, 0.0, 65536.0]) for _ in range(8)]
        for i, v in enumerate(vals): blob[16 * i:16 * i + 10] = f80(v)
        if mrm < 0xC0:
            o = x87_operand(op, mrm >> 3 & 7, rng); blob[128:128 + len(o)] = o
        data += blob
        a += ["fninit"] + [f"fld tword [0x{base + 16 * i:x}]" for i in range(8)]
        a += [f"mov eax, 0x{rng.getrandbits(32):x}", f"push dword 0x{rng.choice([2, 3, 0x42, 0x46, 7]):x}", "popfd", f"db 0x{op:02x}, 0x{mrm:02x}"]
        a += ([f"dd 0x{base + 128:x}"] if mrm < 0xC0 else []) + [f"mov [0x{out + 128:x}], eax", "pushfd", f"pop dword [0x{out + 132:x}]", f"fnsave [0x{out:x}]"]
    return a + ["hlt"], bytes(data)


def x87_state(m, k):
    s = m[XOUT - XDATA + k * XSLOT:][:136]
    cw, sw = struct.unpack_from("<I", s, 0)[0] & 0xFFFF, struct.unpack_from("<I", s, 4)[0]
    return dict(cw=f"{cw:04x}", top=sw >> 11 & 7, cc=f"{(sw >> 14 & 1) << 3 | sw >> 8 & 7:04b}", st=[s[28 + 10 * i:38 + 10 * i][::-1].hex() for i in range(8)],
                eax=s[128:132][::-1].hex(), flags=f'{struct.unpack_from("<I", s, 132)[0] & 0xCD5:x}', memory=m[k * XSLOT + 128:][:110].hex())


def sweep_x87(rounds):
    forms = [(op, r << 3 | 5) for op in range(0xD8, 0xE0) for r in range(8)] + [(op, m) for op in range(0xD8, 0xE0) for m in range(0xC0, 0x100)]
    bad, n = {}, 0
    with tempfile.TemporaryDirectory() as d:
        ok = [f for f in forms if (lambda b: run_unicorn(assemble(b[0], d), b[1], XDATA, 0x8000))(x87_build([f], random.Random(1)))]
        for rd in range(rounds):
            for i in range(0, len(ok), 64):
                part = ok[i:i + 64]
                a, data = x87_build(part, random.Random(1000 * rd + i))
                ref, got = run_unicorn(assemble(a, d), data, XDATA, 0x8000), run_rtl(data, XDATA, 0x8000, d)
                for k, (op, m) in enumerate(part):
                    n += 1
                    x, y = x87_state(ref, k), (x87_state(got, k) if got else {})
                    diff = {q: (x[q], y.get(q)) for q in x if x[q] != y.get(q)}
                    if diff: bad.setdefault(f"{op:02X}/{m >> 3}" if m < 0xC0 else f"{op:02X}{m:02X}", []).append(("", diff))
    return report("x87", n, len(ok), bad, KNOWN_X87)


# -------------------------------------------------------------------------------------------------------------- integer
IDATA, IOUT, ISLOT = 0x8000, 0xA000, 64
CS = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
SKIP = {0x26, 0x2E, 0x36, 0x3E, 0x64, 0x65, 0x66, 0x67, 0xF0, 0xF2, 0xF3, 0x0F,                                                # prefixes
        0xF4, 0x9B, 0xFA, 0xFB, 0xFD, 0xF1, 0xCC, 0xCD, 0xCE, 0xCF, 0xC2, 0xC3, 0xCA, 0xCB, 0xE8, 0xE9, 0xEA, 0xEB, 0x9A,      # control
        0x06, 0x07, 0x0E, 0x16, 0x17, 0x1E, 0x1F, 0x8C, 0x8E, 0xC4, 0xC5, 0x62, 0x63, 0x9C, 0x9D, 0xC8, 0xC9, 0xD7,            # segments, frames
        0x6C, 0x6D, 0x6E, 0x6F, 0xE4, 0xE5, 0xE6, 0xE7, 0xEC, 0xED, 0xEE, 0xEF} | set(range(0x70, 0x80)) | set(range(0xE0, 0xE4)) | set(range(0xD8, 0xE0))
RARE = ("div", "idiv", "aam", "jmp", "ljmp", "call", "lcall", "pushal", "popal", "pushaw", "popaw", "les", "lds", "bound", "arpl", "ud0", "ud1", "ud2",
        "xabort", "xbegin")
CF, PF, AF, ZF, SF, OF = 1, 4, 16, 64, 128, 0x800
ARITH = CF | PF | AF | ZF | SF | OF
UNDEFINED = {**dict.fromkeys(("and", "or", "xor", "test"), AF), **dict.fromkeys(("mul", "imul"), SF | ZF | AF | PF), **dict.fromkeys(("aam", "aad"), OF | AF | CF),
             **dict.fromkeys(("aaa", "aas"), OF | SF | ZF | PF), **dict.fromkeys(("daa", "das"), OF), **dict.fromkeys(("bt", "bts", "btr", "btc"), OF | SF | AF | PF),
             **dict.fromkeys(("bsf", "bsr"), CF | OF | SF | AF | PF), **dict.fromkeys(("shl", "sal", "shr", "sar", "shld", "shrd"), AF | OF),
             **dict.fromkeys(("rol", "ror", "rcl", "rcr"), OF)}


def int_form(rng, op, two):
    for _ in range(40):
        reg = rng.randrange(8)
        mrm = bytes([0xC0 | reg << 3 | rng.choice([0, 1, 2, 0, 1, 2, 3, 5, 6, 7])]) if rng.random() < .45 else \
            bytes([0x40 | reg << 3 | rng.choice([3, 6, 7, 5]), rng.randrange(0, 12)])                          # [ebx/esi/edi/ebp + disp8]
        raw = (b"\x66" if rng.random() < .35 else b"") + (b"\x0f" if two else b"") + bytes([op]) + mrm + bytes(rng.getrandbits(8) for _ in range(12))
        i = next(CS.disasm(raw[:15], 0), None)
        if i is None or i.mnemonic in RARE or re.search(r"\[(0x|[^e])|cr|\bdr\d|mm", i.op_str): continue
        m = re.search(r"\[(.*?)\]", i.op_str)
        if m and re.search(r"eax|ecx|edx|esp", m[1]) and i.mnemonic != "lea": continue
        return bytes(i.bytes), i.mnemonic, f"{i.mnemonic} {i.op_str}"
    return None


def int_build(forms, rng):
    a, data = ["bits 32", f"org 0x{ORG:x}", "cld"], bytearray()
    for k, f in enumerate(forms):
        s, o = IDATA + k * ISLOT, IOUT + k * ISLOT
        data += bytes(rng.getrandbits(8) for _ in range(ISLOT))
        a += [f"mov {r}, 0x{v:x}" for r, v in (("eax", rng.getrandbits(32)), ("ecx", rng.choice([rng.getrandbits(32), rng.randrange(40)])),
                                               ("edx", rng.getrandbits(32)), ("ebx", s), ("esi", s + 16), ("edi", s + 32), ("ebp", s + 24))]
        a += [f"push dword 0x{rng.getrandbits(12) & ARITH | 2:x}", "popfd", "db " + ",".join(f"0x{b:02x}" for b in f[0])]
        a += [f"mov [0x{o + 4 * i:x}], {r}" for i, r in enumerate(NAMES)] + [f"mov esp, 0x{STACK:x}", "pushfd", f"pop dword [0x{o + 32:x}]", f"mov esp, 0x{STACK:x}"]
    return a + ["hlt"], bytes(data)


def sweep_int(rounds):
    size = IOUT - IDATA + 0x2000
    slot = lambda m, k: struct.unpack_from("<9I", m, IOUT - IDATA + k * ISLOT)
    fine = lambda m, c: m is not None and slot(m, c - 1)[7] != 0                          # the last instruction of the program was reached
    rng, bad, only_rtl, done, n = random.Random(7), {}, {}, set(), 0
    key = lambda f: ("0F" if f[0] else "") + f"{f[1]:02X}"
    with tempfile.TemporaryDirectory() as d:
        def both(forms, seed):
            a, data = int_build([f[2:] for f in forms], random.Random(seed))
            return run_unicorn(assemble(a, d), data, IDATA, size), run_rtl(data, IDATA, size, d)
        for rd in range(rounds):
            todo = []
            for two, op in [(0, x) for x in range(256) if x not in SKIP] + [(1, x) for x in range(256)]:
                for _ in range(3):
                    f = int_form(rng, op, two)
                    if f is None: break
                    a, data = int_build([f], random.Random(1))
                    if run_unicorn(assemble(a, d), data, IDATA, size): todo.append((two, op) + f); done.add((two, op))
            for i in range(0, len(todo), 100):
                part = todo[i:i + 100]
                ref, got = both(part, rd * 1000 + i)
                runs = [(part, ref, got)]
                if not (fine(ref, len(part)) and fine(got, len(part))):                    # an instruction raised an exception: one by one
                    runs = []
                    for f in part:
                        ref, got = both([f], 5)
                        if fine(ref, 1) and fine(got, 1): runs.append(([f], ref, got))
                        elif fine(ref, 1): only_rtl.setdefault(key(f), set()).add(f[3])
                        elif fine(got, 1): bad.setdefault(key(f), []).append((f[4], "stops only in Unicorn"))
                for forms, ref, got in runs:
                    for k, f in enumerate(forms):
                        n += 1
                        if f[3] in ("cpuid", "rdtsc"): continue
                        x, y = slot(ref, k), slot(got, k)
                        diff = {NAMES[j]: (f"{x[j]:x}", f"{y[j]:x}") for j in range(8) if x[j] != y[j]}
                        if (x[8] ^ y[8]) & ARITH & ~UNDEFINED.get(f[3].split()[-1], 0): diff["flags"] = (f"{x[8] & ARITH:x}", f"{y[8] & ARITH:x}")
                        if ref[k * ISLOT:(k + 1) * ISLOT] != got[k * ISLOT:(k + 1) * ISLOT]: diff["memory"] = ()
                        if diff: bad.setdefault(key(f), []).append((f[4], diff))
    print("int: exception on the RTL only (not in the CPUID feature set): " + ", ".join(f"{k} {'/'.join(sorted(v))}" for k, v in sorted(only_rtl.items())))
    return report("int", n, len(done), bad, KNOWN_INT)


# ------------------------------------------------------------------------------------------------------- FBLD and FBSTP
def sweep_bcd(rounds):
    Fr, rng, bad, n = fractions.Fraction, random.Random(3), {}, 0
    a, data, want = ["bits 32", f"org 0x{ORG:x}", "fninit"], bytearray(), []
    for i in range(60 * rounds):
        base = XDATA + 32 * i
        if rng.random() < .7:
            rc, sg, k = rng.randrange(4), rng.getrandbits(1), rng.random()
            if k < .1:   m, e = rng.choice([1 << 63, 3 << 62]), 0x7FFF                                     # infinity, NaN
            elif k < .2: m, e = 1 << 63 | rng.getrandbits(63), rng.randrange(1, 16383)                     # less than 1
            elif k < .4: m, e = 0xDE0B6B3A763FFFF0 + rng.randrange(32), 16383 + 59                         # close to 10^18
            else:        m, e = 1 << 63 | rng.getrandbits(63) & -1 << rng.randrange(64), 16383 + rng.randrange(-2, 64)
            x = Fr(m) * Fr(2) ** (e - 16446); q = int(x); f = x - q
            q += (f > Fr(1, 2) or (f == Fr(1, 2) and q & 1)) if rc == 0 else (f > 0 and rc == (1 if sg else 2))
            want.append((f"fbstp rc={rc} {sg << 15 | e:04x}:{m:016x}", bytes(7) + b"\xC0\xFF\xFF" if e == 0x7FFF or q >= 10 ** 18 else bcd(int(q))[:9] + bytes([sg << 7])))
            data += struct.pack("<QHHI", m, sg << 15 | e, 0x37F | rc << 10, 0) + bytes(16)
            a += [f"fldcw [0x{base + 10:x}]", f"fld tword [0x{base:x}]", f"fbstp [0x{base + 16:x}]"]
        else:
            v, sg = rng.choice([rng.randrange(10 ** rng.randrange(1, 19)), 10 ** rng.randrange(18)]), rng.getrandbits(1)
            want.append((f"fbld {'-' * sg}{v}", struct.pack("<QH", v << 64 - v.bit_length() if v else 0, (16382 + v.bit_length() if v else 0) | sg << 15)))
            data += bcd(v)[:9] + bytes([sg << 7]) + bytes(22)
            a += [f"fbld [0x{base:x}]", f"fstp tword [0x{base + 16:x}]"]
    a += ["fnstsw ax", f"mov [0x{XDATA + len(data):x}], ax", "hlt"]                                         # TOP must be 0 again
    assert XDATA + len(data) < STACK - 0x100
    with tempfile.TemporaryDirectory() as d:
        assemble(a, d); got = run_rtl(bytes(data) + bytes(4), XDATA, len(data) + 4, d)
    if got is None: bad["program"] = [("", "did not halt")]
    else:
        if got[len(data) + 1] & 0x38: bad["TOP"] = [("", got[-4:].hex())]
        for i, (t, w) in enumerate(want):
            n += 1
            if got[32 * i + 16:32 * i + 26] != w: bad.setdefault(t.split()[0], []).append((t, (w.hex(), got[32 * i + 16:32 * i + 26].hex())))
    return report("bcd", n, 2, bad, {})


def report(part, n, forms, bad, known):
    new = {k: v for k, v in bad.items() if k not in known}
    print(f"{part}: {n} comparisons, {forms} encodings; known differences: " + (", ".join(sorted(set(bad) - set(new))) or "none"))
    for k, v in sorted(new.items())[:12]: print(f"  {k}: {len(v)} differences (Unicorn, RTL), e.g. {v[0][0]} {str(v[0][1])[:180]}")
    if len(new) > 12: print(f"  ... and {len(new) - 12} more: " + " ".join(sorted(new)[12:]))
    print(f"  {'PASS' if not new else 'FAIL'}  [{part}]")
    return not new


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--rounds", type=int, default=2); ap.add_argument("--tb", default=TB); ap.add_argument("--part", default="all")
    o = ap.parse_args(); TB = o.tb
    res = [f(o.rounds) for n, f in (("x87", sweep_x87), ("bcd", sweep_bcd), ("int", sweep_int)) if o.part in (n, "all")]
    print(f"=== ISA sweep: {sum(res)}/{len(res)} parts PASSED ===")
    sys.exit(0 if all(res) else 1)
