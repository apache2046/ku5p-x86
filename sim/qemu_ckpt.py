#!/usr/bin/env python3
"""
qemu_ckpt.py — grab a full-system checkpoint (128 MiB RAM + CPU state) of a running
QEMU Win98 guest for sim/tb_ckpt (RTL simulation of real game code).

  python3 sim/qemu_ckpt.py --sock /tmp/q_sc.sock --out ck/sc_mass200 [--eip 400000-530000] [--count 3 --gap 1.0]

Stops the guest at a ring-3, 32-bit flat point whose EIP lies in the given range, saves
<out>[_n].ram / .regs / .png and resumes the guest. If the x87 / MMX registers are in use, a
stub below the user stack loads them (FRSTOR) and jumps to the program; the checkpoint
starts there. --empty: only at points where they are empty.
"""
import argparse, json, os, re, socket, struct, sys, time, zlib


class Qmp:
    def __init__(s, path):
        s.s = socket.socket(socket.AF_UNIX); s.s.connect(path); s.f = s.s.makefile("rwb", buffering=0)
        s.f.readline(); s.q("qmp_capabilities")

    def q(s, ex, **a):
        s.f.write((json.dumps({"execute": ex, "arguments": a}) + "\n").encode())
        while True:
            d = json.loads(s.f.readline())
            if "return" in d: return d["return"]
            if "error" in d: raise RuntimeError(d["error"])

    def hmp(s, c): return s.q("human-monitor-command", **{"command-line": c})


def parse_regs(t):
    r = {}
    for k in ("EAX", "EBX", "ECX", "EDX", "ESI", "EDI", "EBP", "ESP", "EIP", "EFL", "CR0", "CR2", "CR3", "CR4"):
        r[k] = int(re.search(rf"\b{k}=([0-9a-f]+)", t)[1], 16)
    r["CPL"] = int(re.search(r"CPL=(\d)", t)[1]); r["HLT"] = int(re.search(r"HLT=(\d)", t)[1])
    for k in ("ES", "CS", "SS", "DS", "FS", "GS", "LDT", "TR"):
        r[k] = tuple(int(x, 16) for x in re.search(rf"^{k} ?=([0-9a-f]+) ([0-9a-f]+) ([0-9a-f]+) ([0-9a-f]+)", t, re.M).groups())
    for k in ("GDT", "IDT"):
        r[k] = tuple(int(x, 16) for x in re.search(rf"^{k}= +([0-9a-f]+) ([0-9a-f]+)", t, re.M).groups())
    m = re.search(r"FCW=([0-9a-f]+) FSW=([0-9a-f]+) \[ST=(\d)\] FTW=([0-9a-f]+)", t)
    r["FCW"], r["FSW"], r["FTW"] = int(m[1], 16), int(m[2], 16), int(m[4], 16)      # (FTW: a bit for every register in use)
    r["FPR"] = [(int(a, 16), int(b, 16)) for a, b in re.findall(r"FPR\d=([0-9a-f]{16}) ([0-9a-f]{4})", t)]
    return r


def seg_line(name, s):
    sel, base, lim, fl = s                       # fl = descriptor high dword (QEMU hidden flags)
    g = (fl >> 23) & 1; db = (fl >> 22) & 1; p = (fl >> 15) & 1; dpl = (fl >> 13) & 3; ss = (fl >> 12) & 1; tp = (fl >> 8) & 15
    raw = (lim >> 12) if g else lim
    f = (tp << 12) | (ss << 11) | (dpl << 9) | (p << 8) | (db << 7) | (g << 6) | ((tp & 1) << 5)
    return f"{name} {sel:x} {base:x} {raw & 0xFFFFF:x} {f:x}\n"


def png(q, path):
    ppm = path + ".ppm"; q.q("screendump", filename=ppm); time.sleep(0.4)
    with open(ppm, "rb") as f:
        assert f.readline().strip() == b"P6"; w, h = map(int, f.readline().split()); f.readline(); rgb = f.read()
    os.unlink(ppm)
    raw = b"".join(b"\0" + rgb[y * w * 3:(y + 1) * w * 3] for y in range(h))
    c = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + c(b"IDAT", zlib.compress(raw, 6)) + c(b"IEND", b""))


def linear(ram, cr3, cr4, a):
    """physical address of a user-writable linear address in the memory image, or None"""
    rd = lambda p: struct.unpack("<I", (ram.seek(p), ram.read(4))[1])[0]
    d = rd((cr3 & 0xFFFFF000) + (a >> 22) * 4)
    if (d & 7) != 7: return None
    if (d & 0x80) and (cr4 & 0x10): return (d & 0xFFC00000) | (a & 0x3FFFFF)
    e = rd((d & 0xFFFFF000) + (a >> 12 & 1023) * 4)
    return (e & 0xFFFFF000) | (a & 4095) if (e & 7) == 7 else None


def fpu_stub(path, r):
    """FRSTOR [image]; JMP eip below the stack; returns its address, or None if there is no memory for it"""
    a = (r["ESP"] - 0x400) & ~0xF
    if (a ^ (a + 127)) >> 12: a = (a - 128) & ~0xF
    top = r["FSW"] >> 11 & 7; tw = sum((0 if r["FTW"] >> i & 1 else 3) << (2 * i) for i in range(8))
    img = struct.pack("<7I", 0xFFFF0000 | r["FCW"], 0xFFFF0000 | r["FSW"], 0xFFFF0000 | tw, 0, 0, 0, 0xFFFF0000) + b"".join(struct.pack("<QH", *r["FPR"][(top + i) & 7]) for i in range(8))
    code = b"\xDD\x25" + struct.pack("<I", a + 16) + b"\xE9" + struct.pack("<I", (r["EIP"] - (a + 11)) & 0xFFFFFFFF) + b"\x90" * 5 + img
    with open(path, "r+b") as f:
        p = linear(f, r["CR3"], r["CR4"], a)
        if p is None or p + 128 > 128 << 20: return None
        f.seek(p); f.write(code)
    return a


def grab(q, out, lo, hi, tries=4000, empty=False):
    for n in range(tries):
        q.q("stop"); t = q.hmp("info registers"); r = parse_regs(t)
        ok = r["CPL"] == 3 and not (r["EFL"] & (1 << 17)) and (r["CR0"] >> 31) and lo <= r["EIP"] < hi and r["CS"][1] == 0 and (r["FTW"] == 0 or (not empty and r["DS"][1] == 0 and len(r["FPR"]) == 8)) and (r["EFL"] & 0x200)
        if ok: break
        q.q("cont"); time.sleep(0.0007 * (1 + n % 7))
    else:
        raise SystemExit("no suitable stop point found")
    pic = q.hmp("info pic"); i0 = q.hmp("info irq")
    q.q("pmemsave", val=0, size=128 << 20, filename=os.path.abspath(out + ".ram")); png(q, out + ".png")
    if r["FTW"]:
        a = fpu_stub(out + ".ram", r)
        if a is None: raise SystemExit("no memory for the stub that loads the x87 registers")
        r["EIP"], r["FSW"] = a, 0
    with open(out + ".regs", "w") as f:
        f.write(f"# QEMU checkpoint, stop attempt {n}\n")
        for a, b in (("eax", "EAX"), ("ebx", "EBX"), ("ecx", "ECX"), ("edx", "EDX"), ("esi", "ESI"), ("edi", "EDI"), ("ebp", "EBP"), ("esp", "ESP"), ("eip", "EIP"), ("eflags", "EFL"), ("cr0", "CR0"), ("cr2", "CR2"), ("cr3", "CR3"), ("cr4", "CR4"), ("fcw", "FCW"), ("fsw", "FSW")):
            f.write(f"{a} {r[b]:x}\n")
        f.write(f"gdt {r['GDT'][0]:x} {r['GDT'][1]:x}\nidt {r['IDT'][0]:x} {r['IDT'][1]:x}\n")
        for s in ("ES", "CS", "SS", "DS", "FS", "GS", "LDT", "TR"): f.write(seg_line(s.lower(), r[s]))
        for k in ("pic0", "pic1"):
            m = re.search(rf"{k}: irr=([0-9a-f]+) imr=([0-9a-f]+) isr=([0-9a-f]+) .*irq_base=([0-9a-f]+)", pic)
            f.write(f"{k} {m[1]} {m[2]} {m[3]} {m[4]}\n")
    q.q("cont")
    # timer rate over 1 s of guest time -> PIT ch0 reload estimate
    def irq0(s): return int(re.search(r"i8259[^\n]*\n\s*0: (\d+)", s)[1]) if re.search(r"i8259[^\n]*\n\s*0: (\d+)", s) else int(re.search(r"\b0: (\d+)", s)[1])
    a = irq0(q.hmp("info irq")); time.sleep(1.0); b = irq0(q.hmp("info irq")); hz = max(1, b - a)
    with open(out + ".regs", "a") as f: f.write(f"pit {min(65536, int(1193182 / hz)):x}\n")
    print(f"{out}: eip={r['EIP']:08x} esp={r['ESP']:08x} cr3={r['CR3']:08x} cr4={r['CR4']:x} irq0={hz}Hz tries={n}", flush=True)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--sock", required=True); ap.add_argument("--out", required=True)
    ap.add_argument("--eip", default="400000-7fffffff"); ap.add_argument("--count", type=int, default=1); ap.add_argument("--gap", type=float, default=1.0); ap.add_argument("--empty", action="store_true")
    a = ap.parse_args(); lo, hi = (int(x, 16) for x in a.eip.split("-")); q = Qmp(a.sock)
    for i in range(a.count):
        grab(q, a.out + (f"_{i}" if a.count > 1 else ""), lo, hi, empty=a.empty)
        if i + 1 < a.count: time.sleep(a.gap)
