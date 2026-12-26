#!/usr/bin/env python3
"""
Random programs that read and write a linear frame buffer (lfb_rbuf, reads ahead of the commit) next to device accesses that change the same
memory: a drawing engine started by a register or a port and polled, registers and ports whose reads and writes have an effect in the frame buffer
at once, a second window onto it at A0000h. A second card (E4000000h, the Voodoo) makes a checksum of the writes in their order. Addresses that are known late (older device access, older store: the reads that ran ahead have to be
repeated), branches on the data read, interrupts, paging, every size and alignment. Reference: Unicorn with the same devices, which act at once.
The registers and the first 64 KB of the frame buffer have to agree.
With --soc the programs run in the SoC simulator (built with SOC_VFLAGS=-GS3_MB=4), booted from a disk, on the S3 core in mode 105h with its own drawing
engine (rectangles with XOR); the program itself makes a checksum of the memory.

  python3 sim/fuzz_lfb.py [--soc] [--tb sim/tb_k62] [--seeds 200] [--base 1] [--jobs 4]
"""
import argparse, multiprocessing as mp, os, random, re, subprocess, sys, tempfile, zlib
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE, UC_HOOK_INSN
from unicorn.x86_const import *
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fuzz_unicorn as F

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
L, D, W, S = 0xE0000000, 0xE1000000, 0xA0000, 0x20000            # frame buffer, device registers, window, scratch RAM
V = 0xE4000000                                                  # the second card


def shim(seed):
    """the paging shim of fuzz_unicorn, with the frame buffer and the registers mapped; interrupts in half of the programs"""
    t = F.sys_shim(seed, irq=seed % 2 == 0 and not NOIRQ)
    a = "    mov eax, PD\n    mov cr3, eax\n"; assert t.count(a) == 1
    return t.replace(a, """    mov dword [PD+0x380*4], 0x705007
    mov dword [PD+0x384*4], 0x706007
    mov dword [PD+0x390*4], 0x709007
    mov dword [PD+0x391*4], 0x70A007
    mov dword [PD+0x392*4], 0x70B007
    mov dword [PD+0x393*4], 0x70C007
    mov edi, 0x707000               ; RAM directly below the frame buffer and behind it
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov dword [PD+0x37F*4], 0x707007
    mov dword [PD+0x381*4], 0x708007
    mov dword [0x707FFC], 0x30007
    mov dword [0x708000], 0x31007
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
    mov edi, 0x709000
    mov eax, 0xE4000007
    mov ecx, 4096
.q3: stosd
    add eax, 0x1000
    dec ecx
    jnz .q3
""" + a)


ONLY, NOIRQ, VLOG = [], [], []


def gen(rng, soc=False):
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
        k = rng.choice(ONLY or ["ld"] * 6 + ["st"] * 5 + ["rmw", "shade", "shade", "dep", "late_st", "late_st", "late_q", "late_q", "late_dev", "late_dev", "late_win", "late_win", "late_reg", "late_reg", "port", "engine", "engine", "movs", "edge", "stos", "ram", "ram", "br", "br", "win", "win", "winb", "winb"] + ([] if soc else ["vd", "vd", "vd", "vd"]))
        if k == "ld": return load()
        if k == "vd":                                              # registers of the second card: a run of writes as a driver makes them, other work in between, sometimes a read behind them
            r = []
            for _ in range(rng.randint(1, 24)):
                a = V + rng.choice([0, 0x80, 0x100, 0x400000, 0x800000 - 64]) + rng.randrange(32) * 4; z = rng.random()
                if z < 0.6: r += [f"mov [0x{a:x}], {rng.choice(['ebx', 'ebp', 'esi'])}"]
                elif z < 0.7: r += [f"mov [0x{a + rng.choice([0, 2]):x}], bx" if rng.random() < 0.5 else f"mov [0x{a + rng.randrange(4):x}], bl"]
                elif z < 0.8: r += [f"mov [0x{S + 0x210:x}], ebx", f"mov [0x{S + 0x214:x}], ebp", f"fild qword [0x{S + 0x210:x}]", f"fistp qword [0x{a & ~7:x}]"]
                elif z < 0.9: r += chain("edx", a, rng.randint(1, 5)) + ["mov [edx], ebx"]
                else: r += ["push edi", "push ecx", f"mov edi, 0x{a:x}", f"mov ecx, {rng.randint(1, 9)}", "mov eax, ebp", "rep stosd", "pop ecx", "pop edi"]
                if rng.random() < 0.3: r += rng.choice([["add ebx, 12345"], slow("ebx", 2), [f"mov [0x{S + 0x240:x}], ebx"], store(), load()])
            return r + ([f"xor ebp, [0x{V + rng.randrange(8) * 4:x}]"] if rng.random() < 0.6 else [])
        if k == "st": return store()
        if k == "rmw": return [f"{rng.choice(['add', 'xor'])} {rng.choice(['byte ' + ptr(1) + ', bl', 'dword ' + ptr(4) + ', ebx'])}"]
        if k == "shade":                                           # read a pixel, a table, write it back
            x = lbl(); return ["push ecx", f"mov edx, 0x{L + off(1):x}", f"mov ecx, {rng.randint(2, 14)}", f"{x}: movzx eax, byte [edx]", f"mov al, [0x{S:x}+eax]", "mov [edx], al", f"add edx, {rng.choice([1, 1, 1, 2, 4])}", "dec ecx", f"jnz {x}", "pop ecx"]
        if k == "dep": return [f"movzx eax, byte {ptr(1)}", f"and eax, 0x{(span - 4) & ~3:x}", f"add ebp, [0x{L + hot:x}+eax]"]
        if k == "late_st":                                         # an older store with an address known late, then reads of the same place
            a = L + off(4); return chain("edx", a, rng.randint(1, 6)) + [f"mov {rng.choice(['[edx], ebx', '[edx], bl', '[edx], bx'])}"] + [f"add ebp, [0x{(a & ~3) + rng.choice([0, 0, 0, 4]):x}]"] + load()
        if k == "late_q":                                          # a read of 8 bytes, mostly from two lines (the second one may have to be fetched), behind such a store
            a = L + ((off(4) & ~31) + 28 if rng.random() < 0.7 else off(4) & ~3); t = a + rng.choice([0, 0, 4])
            q = [f"movq mm0, [0x{a:x}]", "movd eax, mm0", "add ebp, eax", "psrlq mm0, 32", "movd eax, mm0", "xor ebp, eax", "emms"] if rng.random() < 0.5 else [f"fild qword [0x{a:x}]", f"fistp qword [0x{S + 0x200:x}]", f"add ebp, [0x{S + 0x200:x}]", f"xor ebp, [0x{S + 0x204:x}]"]
            return (load() if rng.random() < 0.5 else []) + chain("edx", t, rng.randint(1, 14)) + slow("ebx", 1) + ["add ebx, 12345", f"mov {rng.choice(['[edx], ebx', '[edx], ebx', '[edx], bl'])}"] + q
        if k == "late_dev":                                        # ... and a device write whose address is known late: the read has begun when the write starts (a device access empties the read
            # buffer, so its line has to be fetched: 2 to 80 clocks of delay)
            a = L + ((off(4) & ~31) + 28 if rng.random() < 0.5 else off(4) & ~3) + rng.choice([0, 0, 0, 1, 2])
            q = [f"movq mm0, [0x{a:x}]", "movd eax, mm0", "add ebp, eax", "psrlq mm0, 32", "movd eax, mm0", "xor ebp, eax", "emms"] if rng.random() < 0.5 else [f"fild qword [0x{a:x}]", f"fistp qword [0x{S + 0x200:x}]", f"add ebp, [0x{S + 0x200:x}]", f"xor ebp, [0x{S + 0x204:x}]"]
            return (load() if rng.random() < 0.5 else []) + chain("edx", D + 0x8200, rng.randrange(4)) + ["imul edx, edx, 0x01000193", f"imul edx, edx, 0x{pow(0x01000193, -1, 1 << 32):x}"] * rng.randint(0, 13) + ["mov [edx], ebx"] + ["nop"] * rng.randrange(4) + q
        if soc and k in ("late_reg", "port", "win", "winb", "late_win"): return store() + load()      # (the linear frame buffer switches the window off)
        if k == "edge":                                            # a store over the border between RAM and frame buffer: each part to its own side
            if soc: return store()
            b = rng.choice([L, L, L + 0x400000]); z = rng.random(); a = b - rng.randint(1, 7 if z < 0.8 else 3); n = rng.randrange(5); m = "[edx]" if n else f"[0x{a:x}]"
            p = slow("ebx", rng.randrange(3)) + ["add ebx, 12345"] + (chain("edx", a, n) if n else [])
            p += (["movd mm1, ebx", "punpckldq mm1, mm1", f"movq {m}, mm1", "emms"] if z < 0.4 else
                  [f"mov [0x{S + 0x210:x}], ebx", f"mov [0x{S + 0x214:x}], ebp", f"fild qword [0x{S + 0x210:x}]", f"fistp qword {m}"] if z < 0.8 else [f"mov {m}, {rng.choice(['ebx', 'ebx', 'bx'])}"])
            for q in rng.sample([-8, -4, 0, 4], rng.randint(1, 4)): p += [f"add ebp, [0x{b + q:x}]", "rol ebp, 3"]
            return p
        if k == "win": return [rng.choice([f"mov [0x{W + off(4) % 0x1000:x}], ebx", f"add ebp, [0x{W + off(4) % 0x1000:x}]"])]
        if k == "winb":                                            # a burst into the window, then the other way to the same memory
            q = off(4) & ~3; n = rng.randint(2, 24); return ["push edi", "push ecx", f"mov edi, 0x{W + q % 0x1000:x}", f"mov ecx, {n}", "lea eax, [ebx+7]", rng.choice(["rep stosd", "rep stosd", "rep stosw", "rep stosb"]), "pop ecx", "pop edi"] + ([f"add ebp, [0x{L + q % 0x1000 + rng.randrange(n) * 4:x}]"] if rng.random() < 0.8 else []) + (load() if rng.random() < 0.5 else [])
        if k == "late_win":                                        # ... through the other window
            q = off(4); return chain("edx", W + q, rng.randint(0, 6)) + [f"mov {rng.choice(['[edx], ebx', '[edx], bl'])}", f"add ebp, [0x{L + (q & ~3):x}]"] + (load() if rng.random() < 0.5 else [])
        if soc and k == "engine":                                  # the same with the registers of the S3: a rectangle one line high, XOR with a colour
            a = off(8) & ~7; n = min(rng.randint(1, 6), (1024 - a % 1024) // 8); v = rng.randrange(1, 256); x = lbl(); r = store() + ["push edx"]
            for p, w in ((0x86E8, a % 1024), (0x82E8, a >> 10), (0x96E8, 8 * n - 1), (0xBEE8, 0), (0xA6E8, v * 0x101), (0x9AE8, 0x40B1)):
                r += [f"mov ax, 0x{w:x}"] + ([f"mov dx, 0x{p:x}", "out dx, ax"] if rng.random() < 0.5 else [f"mov [0x{D + p:x}], ax"])
            r += [f"add ebp, [0x{L + 0x2000 + rng.randrange(8) * 4:x}]"] * rng.randrange(3)
            r += rng.choice([["mov dx, 0x9AE8", f"{x}: in ax, dx", "test ah, 2", f"jnz {x}"], [f"{x}: mov ax, [0x{D + 0x9AE8:x}]", "test ah, 2", f"jnz {x}"]])
            return r + ["pop edx"] + [f"add ebp, [0x{L + a + rng.randrange(n * 2) * 4:x}]"] * rng.randint(1, 3)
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
    if soc: return "\n".join(o + [f"mov esi, 0x{L:x}", "mov ecx, 1200", ".h: xor ebp, [esi]", "imul ebp, ebp, 0x01000193", "add esi, 4", "dec ecx", "jnz .h", "mov eax, 0x7D80", "jmp eax", "hlt"]) + "\n"
    o += ["mov edx, 0x302", f"{x}: in eax, dx", "test eax, eax", f"jnz {x}", f"xor ebp, [0x{V:x}]", f"mov esi, 0x{L:x}", "mov ecx, 1200", ".h: xor ebp, [esi]", "imul ebp, ebp, 0x01000193", "add esi, 4", "dec ecx", "jnz .h", "xor eax, eax", "xor edx, edx", "emms", "cli", "out 0xF4, al", "hlt"]
    return "\n".join(o) + "\n"


BOOT = r"""
BITS 16
ORG 0x7C00
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    sti
    mov si, dap
    mov ah, 0x42
    mov dl, 0x80
    int 0x13
    mov ax, 0x4F02
    mov bx, 0x105
    int 0x10
    cli
    mov dx, 0x3D4
    mov ax, 0x4838                  ; unlock
    out dx, ax
    mov ax, 0xA539
    out dx, ax
    mov ax, 0x1358                  ; 4 MB of linear frame buffer
    out dx, ax
    mov ax, 0x0853                  ; registers in the memory behind it
    out dx, ax
    mov al, 0x40                    ; registers of the engine
    out dx, al
    inc dx
    in al, dx
    or al, 1
    out dx, al
    mov si, regs
.r: lodsw
    test ax, ax
    jz .e
    mov dx, ax
    lodsw
    out dx, ax
    jmp .r
.e: lgdt [gdtr]
    mov eax, cr0
    or al, 1
    mov cr0, eax
    jmp dword 8:pm
BITS 32
pm: mov ax, 16
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov fs, ax
    mov gs, ax
    mov esp, 0x90000
    mov eax, 0x10010
    jmp eax
align 4
dap: dw 16, 80, 0, 0x1000
    dq 1
regs: dw 0x4AE8, 1, 0xBEE8, 0x1000, 0xBEE8, 0x2000, 0xBEE8, 0x3FFF, 0xBEE8, 0x4FFF, 0xBEE8, 0xA000, 0xBEE8, 0xE000, 0xAAE8, 0xFFFF, 0xBAE8, 0x0025, 0xB6E8, 0x0005, 0
gdt: dq 0, 0x00CF9A000000FFFF, 0x00CF92000000FFFF
gdtr: dw 23
    dd gdt
times 0x180-($-$$) db 0
    mov ecx, 8                      ; the end: EBP to the debug port
    mov dx, 0xE9
.o: rol ebp, 4
    mov eax, ebp
    and al, 15
    cmp al, 10
    jb .d
    add al, 7
.d: add al, '0'
    out dx, al
    dec ecx
    jnz .o
    mov al, 10
    out dx, al
    mov al, '#'
    out dx, al
    mov al, 10
    out dx, al
    cli
    hlt
times 510-($-$$) db 0
dw 0xAA55
"""


def reference(code, soc=False):
    mu = Uc(UC_ARCH_X86, UC_MODE_32); mu.mem_map(0, W); mu.mem_map(W + 0x10000, 0x400000 - W - 0x10000); mu.mem_map(L, 0x400000); mu.mem_map(L - 0x1000, 0x1000); mu.mem_map(L + 0x400000, 0x1000); mu.mem_write(0x10010, code); mu.reg_write(UC_X86_REG_ESP, 0x90000); n = [0, 0]
    r32 = lambda a: int.from_bytes(mu.mem_read(L + a, 4), 'little'); w32 = lambda a, v: mu.mem_write(L + a, (v & 0xFFFFFFFF).to_bytes(4, 'little'))
    def cmd(c):
        a, k, x = (c & 0xFFFF) * 8, (c >> 16 & 255) + 1, c >> 24; mu.mem_write(L + a, bytes(b ^ x for b in mu.mem_read(L + a, 8 * k)))
    def win_r(u, a, s, d): return int.from_bytes(mu.mem_read(L + a, s), 'little')
    def win_w(u, a, s, v, d): mu.mem_write(L + a, (v & ((1 << 8 * s) - 1)).to_bytes(s, 'little'))
    def reg_r(u, a, s, d):
        if a == 0x8200: v = r32(0x40); w32(0x40, v + 1); n[1] += 1; return v
        return 0
    s3 = {}
    def s3reg(p, v):                                                # the engine of the S3, as far as the programs use it
        s3[p] = v & 0xFFFF
        if p == 0x9AE8: cmd((s3[0xA6E8] & 255) << 24 | ((s3[0x96E8] + 1) // 8 - 1) << 16 | (s3[0x82E8] * 1024 + s3[0x86E8]) >> 3)
    def reg_w(u, a, s, v, d):
        if soc: s3reg(a, v)
        elif a == 0x8118: cmd(v)
        elif a == 0x8200: w32(0x40, r32(0x40) + 1); n[1] += 1
    vh = [0]
    def vd_w(u, a, s, v, d):
        while s:
            q = min(s, 4 - a % 4); be = ((1 << q) - 1) << a % 4; x = (v & ((1 << 8 * q) - 1)) << 8 * (a % 4); VLOG.append((a & 0xFFFFFC, be, x)); vh[0] = ((vh[0] ^ (a & 0xFFFFFC | be << 24)) * 0x01000193) & 0xFFFFFFFF; vh[0] = ((vh[0] ^ x) * 0x01000193 + 1) & 0xFFFFFFFF; a += q; v >>= 8 * q; s -= q
    mu.mmio_map(V, 0x1000000, lambda u, a, s, d: vh[0] ^ (a & 0xFFFFFC), None, vd_w, None)
    mu.mmio_map(W, 0x10000, win_r, None, win_w, None); mu.mmio_map(D, 0x10000, reg_r, None, reg_w, None)
    def pin(u, p, s, d):
        if p == 0x304: v = r32(0x48); w32(0x48, v + 1); return v
        return 0
    def pout(u, p, s, v, d):
        if soc: s3reg(p, v)
        elif p == 0x300: cmd(v)
        elif p == 0x304: w32(0x48, r32(0x48) ^ v)
    mu.hook_add(UC_HOOK_INSN, pin, None, 1, 0, UC_X86_INS_IN); mu.hook_add(UC_HOOK_INSN, pout, None, 1, 0, UC_X86_INS_OUT)
    def h(u, a, s, d):
        n[0] += 1
        if n[0] > 400000 or a == 0x7D80 or bytes(u.mem_read(a, 1)) == b'\xF4': u.emu_stop()
    mu.hook_add(UC_HOOK_CODE, h); mu.emu_start(0x10010, 0x20000)
    return [mu.reg_read(r) for r in F.REG_IDS], zlib.crc32(bytes(mu.mem_read(L, 0x10000))), n


def one_soc(a):
    tb, seed, opt = a
    with tempfile.TemporaryDirectory() as td:
        t = gen(random.Random(seed), True)
        for k, s in (("prog", t), ("boot", BOOT)):
            open(f"{td}/{k}.asm", "w").write(s); p = subprocess.run(["nasm", "-f", "bin", f"{td}/{k}.asm", "-o", f"{td}/{k}.bin"], capture_output=True, text=True)
            if p.returncode: return seed, f"nasm: {p.stderr[:300]}", 0, ""
        code = open(f"{td}/prog.bin", "rb").read(); assert len(code) < 80 * 512 - 16
        try: regs, crc, (n, efx) = reference(code, True)
        except Exception as e: return seed, f"reference: {e!r}", 0, ""
        open(f"{td}/d.img", "wb").write((open(f"{td}/boot.bin", "rb").read() + bytes(16) + code).ljust(1 << 20, b"\0"))
        r = subprocess.run([tb, "--disk", f"{td}/d.img", "--no-post", "--stop-on", "#", "--max-cycles", "60000000"] + opt, capture_output=True, text=True, cwd=ROOT); o = r.stdout + r.stderr
        m = re.search(r"^\[CON\] ([0-9A-F]{8})$", r.stdout, re.M); e = regs[F.RNAMES.index("EBP") if "EBP" in F.RNAMES else F.RNAMES.index("ebp")]
        bad = ("no answer: " + " ".join(o.split("\n")[-6:])[:300]) if not m else "" if int(m[1], 16) == e else f"ebp {m[1]} expected {e:08X}"
        if bad: open(f"/tmp/fuzz_lfb_soc_{seed}.asm", "w").write(t)
        return seed, bad, n, ""


def one(a, text=None, shell=None):
    tb, seed, opt = a                                       # text, shell: a stored program (tests/corpus) and the code around it instead of new ones
    with tempfile.TemporaryDirectory() as td:
        t = text or gen(random.Random(seed))
        for k, s in (("prog", t), ("shim", shell or shim(seed))):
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
    ap = argparse.ArgumentParser(); ap.add_argument("--tb", default=os.path.join(ROOT, "sim", "tb_k62")); ap.add_argument("--seeds", type=int, default=200); ap.add_argument("--base", type=int, default=1); ap.add_argument("--jobs", type=int, default=4); ap.add_argument("--noline", action="store_true", help="without the read buffer"); ap.add_argument("--soc", action="store_true", help="in the SoC simulator"); ap.add_argument("--only", default="", help="only these operations")
    ap.add_argument('--no-irq', action='store_true', help='no interrupts (with them a program takes 20 times longer)')
    a = ap.parse_args(); bad = tot = 0; T = [0, 0, 0, 0, 0, 0]; ONLY += [x for x in a.only.split(',') if x]; NOIRQ += [1] * a.no_irq
    if a.soc and a.tb.endswith('tb_k62'): a.tb = os.path.join(ROOT, 'soc', 'sim', 'tb_pc_soc')
    with mp.get_context('fork').Pool(a.jobs, maxtasksperchild=8) as ex:          # (new processes: every Unicorn instance makes fork slower)
        for s, b, n, c in ex.imap(one_soc if a.soc else one, [(a.tb, s, ["--card-noline"] if a.noline else []) for s in range(a.base, a.base + a.seeds)], chunksize=2):
            tot += n; x = re.findall(r"=(\d+)", c)
            for i, v in enumerate(x[:3] + x[5:8]): T[i] += int(v)
            if b: bad += 1; print(f"  FAIL seed {s} ({n} instructions): {b[:260]}", flush=True) if bad <= 12 else None
    print(f"=== frame buffer programs{' in the SoC' if a.soc else ''}: {a.seeds - bad}/{a.seeds} right, {tot:,} instructions" + ("" if a.soc else f"; posted writes {T[0]:,}, line reads {T[1]:,}, device accesses {T[2]:,}, window writes posted {T[3]:,}, register writes {T[4]:,}, second card {T[5]:,}") + " ==="); sys.exit(bad != 0)
