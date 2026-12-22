#!/usr/bin/env python3
"""fuzz_seg.py: random protected-mode programs full of segment loads, run on two builds of the core; both must end in the same state.

usage: fuzz_seg.py <reference tb_k62> <new tb_k62> [--n 200] [--seed 1] [--jobs 4] [--keep DIR] [--len 90]

Loads of ES/DS/FS/GS/SS from registers, memory, the stack and far pointers; descriptors of every kind in a GDT and two LDTs (tables only
4-byte aligned as in Windows 98, too); descriptors rewritten just before they are loaded; faults that are skipped by the handler; stack size
changes (SS.B); REP strings and overlapping accesses through different segments; FLDCW between them; mispredicted branches and loops around
them; near and far calls; LLDT / LGDT; ring 0 or ring 3; optionally a storm of interrupts whose handler saves and reloads all segments.
The reference is an older build (segment loads one at a time in the system unit); descriptors and faults themselves are covered by
test_protected_mode.py."""
import argparse, concurrent.futures as cf, os, random, re, subprocess, sys, tempfile

GDT, LDTA, LDTB, GDT2, VARS, RES, STK = 0x10000, 0x11000, 0x12000, 0x15000, 0x14000, 0x14100, 0x1EF00
S0CS, S0DS, S0SB, S3CS, S3DS, S3SB, SLA, SLB, STSS, SNOP = 0x08, 0x10, 0x18, 0x28, 0x30, 0x40, 0x50, 0x58, 0x48, 0x60
FIRST, NG, NL = 16, 48, 64          # first random GDT entry, entries of the tables
DATA, SEGS = ['eax', 'ecx', 'edx', 'ebx'], ['es', 'ds', 'fs', 'gs']


def desc(base, limit, tp, s=1, dpl=0, p=1, db=1, g=0):
    lo = (limit & 0xFFFF) | (base & 0xFFFF) << 16
    hi = (base >> 16 & 0xFF) | tp << 8 | s << 12 | dpl << 13 | p << 15 | (limit >> 16 & 15) << 16 | db << 22 | g << 23 | (base >> 24) << 24
    return lo, hi


class Gen:
    def __init__(s, seed, length):
        s.r = r = random.Random(seed); s.seed = seed; s.len = length
        s.ring3 = r.random() < 0.45; s.irq = r.random() < 0.4; s.rpl = 3 if s.ring3 else 0
        al = lambda: r.choice([0, 4, 4, 4, 8, 12, 20, 28, 2, 1]); s.ag, s.al, s.ag2 = al(), al(), al()
        s.code, s.subs, s.n, s.lab, s.depth0 = [], [], 0, 0, True
        s.cs = S3CS | 3 if s.ring3 else S0CS; s.flat = S3DS | 3 if s.ring3 else S0DS; s.ssb1 = S3DS | 3 if s.ring3 else S0DS; s.ssb0 = S3SB | 3 if s.ring3 else S0SB
        s.b0 = False                              # stack segment with B = 0 (base 0x10000) at this point of the program
        s.G = [s.rdesc() for _ in range(NG)]; s.A = [s.rdesc() for _ in range(NL)]; s.B = [s.rdesc() for _ in range(NL)]; s.G2 = [s.rdesc() for _ in range(NG)]
        s.X = [r.randrange(NL) for _ in range(3)]    # LDT entries that lose their P bit now and then: never kept in a register
        for x in s.X: s.A[x] = s.vdesc(); s.B[x] = s.vdesc()
        ok = [('g', i) for i in range(FIRST, NG)] + [('l', i) for i in range(NL) if i not in s.X]
        s.hot = [s.sel(*r.choice(ok)) for _ in range(r.randint(4, 12))]; s.all = [s.sel(*x) for x in ok]

    def sel(s, t, i): return i << 3 | (4 if t == 'l' else 0) | (3 if s.ring3 else s.r.choice([0, 0, 3]))

    def vdesc(s): return list(desc(0x50000 + 0x800 * s.r.randrange(10) + s.r.randrange(16), 0xFFFF, 3, dpl=3, db=s.r.randrange(2)))

    def rdesc(s):
        r = s.r; b = 0x50000 + 0x800 * r.randrange(10) + r.choice([0, 0, r.randrange(16)]); a = r.random() < 0.7; k = r.random(); dpl = 3 if r.random() < 0.9 else r.choice([0, 1, 2]); db = r.randrange(2)
        if k < 0.74: d = desc(b, 0xFFFF, 2 | a, dpl=dpl, db=db)
        elif k < 0.82: d = desc(b, r.randrange(0x40, 0x800), 2 | a, dpl=dpl, db=db)
        elif k < 0.87: d = desc(b, r.randrange(0x10, 0x100), 6 | a, dpl=dpl, db=db)
        elif k < 0.90: d = desc(b, 0xFFFF, a, dpl=dpl, db=db)
        elif k < 0.93: d = desc(b, 0xFFFF, 10 | a | r.choice([0, 4]), dpl=dpl)
        elif k < 0.95: d = desc(b, r.randrange(1, 15), 2 | a, dpl=dpl, g=1)
        elif k < 0.97: d = desc(b, 0xFFFF, 2 | a, dpl=dpl, p=0)
        elif k < 0.985: d = desc(b, 0xFFFF, 8 | a, dpl=dpl)
        else: d = desc(b, 0xFFFF, 2, s=0, dpl=dpl)
        return list(d)

    # ---- emission
    def e(s, *L):
        for l in L: s.code.append(f'i{s.n}: {l}'); s.n += 1

    def label(s): s.lab += 1; return f'L{s.lab}'

    def anysel(s):
        r = s.r.random(); return s.r.choice(s.hot) if r < 0.8 else s.r.choice(s.all) if r < 0.95 else s.r.choice([0, 1, 3, s.flat, s.flat])

    def ss(s, a): return f'ss:0x{a - 0x10000:x}' if s.b0 else f'ss:0x{a:x}'     # 0x10000 .. 0x1FFFF through the stack segment

    def seg(s): return s.r.choice(SEGS)

    def addr(s, g=None):
        r = s.r; g = g or s.seg(); k = r.random(); d = r.randrange(0x3F0) if r.random() < 0.3 else r.randrange(0xFC) * 4
        return f'{g}:0x{d:x}' if k < 0.4 else f'{g}:{r.choice(["esi", "edi"])}+0x{d:x}' if k < 0.9 else f'{g}:esi+edi+0x{d & 0xFF:x}'

    def load_seg(s, g=None, sel=None):
        r = s.r; g = g or s.seg(); v = s.anysel() if sel is None else sel; k = r.random(); t = r.choice(DATA)
        if k < 0.35: s.e(f'mov {t}, 0x{v:x}', f'mov {g}, {t[1:]}')
        elif k < 0.5: s.e(f'mov word [{s.ss(VARS + 0x80)}], 0x{v:x}', f'mov {g}, [{s.ss(VARS + 0x80)}]')
        elif k < 0.75:
            s.e(f'push dword 0x{v:x}' if r.random() < 0.7 else f'push word 0x{v:x}'); s.e(f'pop {g}' if 'dword' in s.code[-1] else f'o16 pop {g}')
            if s.depth0: s.e(f'mov esp, 0x{STK:x}')
        else:
            o = r.randrange(0x100) * 4; p = r.choice(['esi', 'edi']); w = r.random() < 0.7; a = VARS + 0x90
            if w: s.e(f'mov dword [{s.ss(a)}], 0x{o:x}', f'mov word [{s.ss(a + 4)}], 0x{v:x}', f'l{g[0]}s {p}, [{s.ss(a)}]')
            else: s.e(f'mov dword [{s.ss(a)}], 0x{v << 16 | o:x}', f'l{g[0]}s {p[1:]}, [{s.ss(a)}]')

    def access(s, g=None):
        r = s.r; a = s.addr(g); t = r.choice(DATA); k = r.random(); w = r.choice(['dword', 'dword', 'dword', 'word', 'byte']); reg = {'dword': t, 'word': t[1:], 'byte': t[1] + 'l'}[w]
        if k < 0.42: s.e(f'mov {reg}, [{a}]')
        elif k < 0.75: s.e(f'mov [{a}], {reg}')
        elif k < 0.85: s.e(f'{r.choice(["add", "xor", "sub", "adc"])} [{a}], {reg}')
        elif k < 0.95: s.e(f'{r.choice(["add", "xor", "sub", "adc", "cmp"])} {reg}, [{a}]')
        else: s.e(f'mov {w} [{a}], 0x{r.randrange(128):x}')

    def noise(s):
        r = s.r; a, b = r.sample(DATA, 2); k = r.random()
        if k < 0.6: s.e(f'{r.choice(["add", "sub", "xor", "imul", "adc", "sbb", "lea"])} {a}, {b}'.replace(f'lea {a}, {b}', f'lea {a}, [{b}*4+{a}+0x{r.randrange(999):x}]'))
        elif k < 0.8: s.e(f'{r.choice(["rol", "shr", "shl", "ror"])} {a}, {r.randrange(1, 31)}')
        else: s.e(f'imul {a}, {b}, 0x{r.randrange(3, 99999):x}')

    def rep(s):
        r = s.r; n = r.choice([0, 1, 3, 4, 5, 8, 12, 16, 17, 23, 31]); std = r.random() < 0.15; k = r.random()
        if r.random() < 0.3: s.e('mov edi, esi', f'add edi, {r.choice([4, 8, 12, 16, 20, -4, -16, 2])}', 'and edi, 0x7fc') if r.random() < 0.8 else s.e('mov edi, esi')
        s.e(f'mov ecx, {n}')
        if std: s.e('add esi, 0x80', 'add edi, 0x80', 'std')
        op = 'movsd' if k < 0.55 else 'stosd' if k < 0.75 else r.choice(['movsb', 'movsw', 'stosb', 'stosw', 'lodsd'])
        pre = r.choice(['fs ', 'gs ', 'es ', 'cs ', 'ss ']) if op[0] in 'ml' and r.random() < 0.25 else ''
        s.e(f'{pre}rep {op}')
        if std: s.e('cld')
        s.e('and esi, 0x3fc', 'and edi, 0x3fc')

    def table(s, sel): return (LDTA + s.al, LDTB + s.al) if sel & 4 else (GDT + s.ag, GDT2 + s.ag2)

    def rewrite(s):
        """change base / limit of a descriptor and load it"""
        r = s.r; v = s.anysel()
        while v < FIRST << 3: v = s.anysel()
        for t in (s.table(v) if r.random() < 0.8 else s.table(v)[:1]):
            a = t + (v & ~7); k = r.random(); f = ('word', a + 2, 0x800 * r.randrange(10) + r.randrange(16)) if k < 0.7 else ('byte', a + 3, r.randrange(0x50)) if k < 0.85 else ('word', a, r.randrange(0x200, 0x10000))
            if r.random() < 0.5: s.e(f'mov {f[0]} [{s.ss(f[1])}], 0x{f[2]:x}')
            else:
                g = r.choice(['ds', 'es']); s.e(f'push {g}', f'push dword 0x{s.flat:x}', f'pop {g}', f'mov {f[0]} [{g}:0x{f[1]:x}], 0x{f[2]:x}', f'pop {g}')
                if s.depth0: s.e(f'mov esp, 0x{STK:x}')
        for _ in range(r.choice([0, 0, 0, 1, 2])): s.noise()
        g = s.seg(); s.load_seg(g, v)
        for _ in range(r.randint(1, 3)): s.access(g)

    def absent(s):
        """P := 0, load (fault), P := 1 and another base, load, use, load something else"""
        r = s.r; x = r.choice(s.X); v = x << 3 | 4 | s.rpl; g = s.seg(); T = [LDTA + s.al, LDTB + s.al]
        for t in T: s.e(f'and byte [{s.ss(t + x * 8 + 5)}], 0x7f')
        if r.random() < 0.8: s.load_seg(g, v)
        b = 0x800 * r.randrange(10)
        for t in T: s.e(f'or byte [{s.ss(t + x * 8 + 5)}], 0x80', f'mov word [{s.ss(t + x * 8 + 2)}], 0x{b:x}')
        s.load_seg(g, v); s.access(g); s.access(g); s.load_seg(g, s.flat)

    def stack(s):
        """other stack segment, then the instructions that are decoded by SS.B"""
        r = s.r; nb = r.random() < 0.5; v = s.ssb0 if nb else s.ssb1; k = r.random(); t = r.choice(DATA)
        if k < 0.4: s.e(f'mov {t}, 0x{v:x}', f'mov ss, {t[1:]}'); s.b0 = nb
        elif k < 0.6: s.e(f'push dword 0x{v:x}', 'pop ss'); s.b0 = nb; s.e(f'mov esp, 0x{STK:x}')
        elif k < 0.85: a = VARS + 0x98; s.e(f'mov dword [{s.ss(a)}], 0x{STK:x}', f'mov word [{s.ss(a + 4)}], 0x{v:x}', f'lss esp, [{s.ss(a)}]'); s.b0 = nb
        else: s.e(f'mov {t}, 0x{r.choice([0, 3, S0CS, s.r.choice(s.all) & ~3 | s.rpl ^ 1]):x}', f'mov ss, {t[1:]}')     # always a fault
        a, b = r.sample(DATA, 2)
        s.e(*r.choice([[f'push {a}', f'push {b}', f'pop {a}', f'pop {b}'], [f'push {a}', f'pop {b}'], ['pushfd', f'pop {a}'], [f'call sub{r.randrange(4)}'], ['pushad', 'popad'], [f'push {a}', f'call sub{r.randrange(4)}', f'pop {a}']]))
        if r.random() < 0.2: s.e(f'mov {a}, [esp+{4 * r.randrange(4)}]')     # beyond the limit of the 64 KB stack segment: #SS

    def misc(s):
        r = s.r; k = r.random(); t = r.choice(DATA); g = r.choice(SEGS + ['ss', 'cs'])
        if k < 0.2: s.e(f'mov {t}, {g}')
        elif k < 0.3: s.e(f'mov [{s.ss(VARS + 0xA0 + 4 * r.randrange(8))}], {g}')
        elif k < 0.45: s.e(f'push {g}', f'pop {t}')
        elif k < 0.55: a, b = r.sample(SEGS, 2); s.e(f'push {a}', f'pop {b}'); s.depth0 and s.e(f'mov esp, 0x{STK:x}')
        elif k < 0.65: s.e(f'call 0x{s.cs:x}:fsub')
        elif k < 0.72 and not s.ring3 and not s.irq: s.e(f'mov {t}, 0x{r.choice([SLA, SLB]):x}', f'lldt {t[1:]}')
        elif k < 0.76 and not s.ring3 and not s.irq: s.e(f'lgdt [cs:gdtr{r.choice([1, 2])}]')
        elif k < 0.84: s.e(f'mov {t}, 0x{s.anysel():x}', f'{r.choice(["lar", "lsl"])} {t}, {t}', f'setz {t[1]}l') if r.random() < 0.6 else s.e(f'mov {t}, 0x{s.anysel():x}', f'{r.choice(["verr", "verw"])} {t[1:]}', f'setz {t[1]}l')
        else:
            a = VARS + 0xC0 + 8 * r.randrange(6); s.e(f'fldcw [cs:cwtab+{2 * r.randrange(6)}]', f'fld dword [cs:fctab+{4 * r.randrange(6)}]')
            if r.random() < 0.5: s.load_seg()
            s.e(f'fistp dword [{s.ss(a)}]', f'fnstcw [{s.ss(a + 4)}]')

    def op(s, nest=0):
        r = s.r; k = r.random()
        if k < 0.24: s.load_seg()
        elif k < 0.52: s.access()
        elif k < 0.60: s.noise()
        elif k < 0.65: s.rep()
        elif k < 0.71: s.absent() if s.irq else s.rewrite()
        elif k < 0.74: s.absent()
        elif k < 0.82: s.misc()
        elif k < 0.86 and nest == 0: s.stack()
        elif k < 0.94 and nest < 2:
            l = s.label(); t = r.choice(DATA); s.e(f'imul {t}, {t}, 0x343fd', f'add {t}, 0x269ec3', f'test {t}, 0x{1 << r.randrange(13, 30):x}', f'j{r.choice(["z", "nz"])} {l}')
            for _ in range(r.randint(1, 4)): s.op(nest + 2)
            s.code.append(l + ':')
        elif nest == 0:
            l = s.label(); s.e(f'mov ebp, {r.randint(2, 9)}'); s.code.append(l + ':')
            for _ in range(r.randint(2, 6)): s.op(1)
            s.e('dec ebp', f'jnz near {l}')
        else: s.access()

    def text(s):
        r = s.r
        for a in SEGS: s.e(f'mov eax, 0x{r.choice(s.hot):x}', f'mov {a}, ax')
        for x in DATA: s.e(f'mov {x}, 0x{r.getrandbits(32):x}')
        s.e('mov esi, 0x40', 'mov edi, 0x100')
        if s.irq: s.e(f'mov al, {r.randrange(10, 250)}', 'out 0xf3, al', 'mov al, 0x30', 'out 0xf0, al', 'sti')
        while s.n < s.len * 5: s.op()
        s.e('jmp near done'); s.depth0 = False
        main = s.code; s.code = []
        for k in range(4):                         # near subroutines: only segments that cannot fault
            s.code.append(f'sub{k}:'); g = r.choice(SEGS)
            s.e(*r.choice([['push eax', f'mov ax, {g}', 'pop eax'], [f'push {g}', f'push dword 0x{s.flat:x}', f'pop {g}', f'mov ebx, [{g}:0x{0x50000 + 4 * r.randrange(512):x}]', f'push dword 0', f'pop {g}'] + ([f'add esp, 4'] if 1 else []),
                           ['push ecx', 'xor ecx, eax', f'mov [cs:0x50000+ecx*0], ecx' if 0 else 'rol ecx, 3', 'pop ecx'], ['push ds', 'push es', 'push dword 0', 'pop es', 'push dword 0', 'pop ds', 'add esp, 8']]), 'ret')
        s.code.append('fsub:'); s.e('push eax', 'mov eax, cs', 'xor edx, eax', 'pop eax', 'retf')
        gd = [(0, 0), desc(0, 0xFFFFF, 11, g=1), desc(0, 0xFFFFF, 3, g=1), desc(0x10000, 0xFFFF, 3, db=0), (0, 0), desc(0, 0xFFFFF, 11, dpl=3, g=1), desc(0, 0xFFFFF, 3, dpl=3, g=1), (0, 0), desc(0x10000, 0xFFFF, 3, dpl=3, db=0),
              desc(0x16000, 0x67, 9, s=0, db=0), desc(LDTA + s.al, NL * 8 - 1, 2, s=0, db=0), desc(LDTB + s.al, NL * 8 - 1, 2, s=0, db=0), (0, 0), (0, 0), (0, 0), (0, 0)]
        tab = lambda n, t: f'align 4\n{n}:\n' + ''.join(f'dd 0x{a:08x}, 0x{b:08x}\n' for a, b in t)
        cp = lambda n, a, k: f'mov esi, {n}\nmov edi, 0x{a:x}\nmov ecx, {k * 2}\nrep movsd\n'
        entry = f'push dword 0x{s.ssb1:x}\npush dword 0x{STK:x}\npush dword 2\npopfd\npushfd\npush dword 0x{s.cs:x}\npush dword i0\niretd' if s.ring3 else f'mov esp, 0x{STK:x}\njmp i0'
        return f"""BITS 16
ORG 0x1000
cli
xor ax, ax
mov ds, ax
mov ss, ax
lgdt [gdtr0]
mov eax, cr0
or al, 1
mov cr0, eax
jmp dword 0x{S0CS:x}:pm
BITS 32
%macro IDT 2
mov eax, %2
mov [0x20000+(%1)*8], ax
mov dword [0x20000+(%1)*8+2], 0x{0xEE00 << 16 | S0CS:x}
shr eax, 16
mov [0x20000+(%1)*8+6], ax
%endmacro
pm:
mov ax, 0x{S0DS:x}
mov ds, ax
mov es, ax
mov fs, ax
mov gs, ax
mov ss, ax
mov esp, 0x1D000
cld
xor eax, eax
mov edi, 0x10000
mov ecx, 0x4400
rep stosd
mov edi, 0x50000
mov ecx, 0x2000
mov eax, 0x{r.getrandbits(32):x}
fil: mov [edi], eax
imul eax, eax, 0x19660d
add eax, 0x3c6ef35f
add edi, 4
dec ecx
jnz fil
{cp('gdt', GDT + s.ag, 16 + NG - FIRST)}{cp('gdtb', GDT2 + s.ag2, 16 + NG - FIRST)}{cp('ldta', LDTA + s.al, NL)}{cp('ldtb', LDTB + s.al, NL)}
lgdt [gdtr1]
lidt [idtr]
IDT 10, f10
IDT 11, f11
IDT 12, f12
IDT 13, f13
IDT 14, f14
IDT 0x30, irq
IDT 0x31, leave
mov dword [0x16004], 0x1D000
mov dword [0x16008], 0x{S0DS:x}
mov word [0x16066], 0x68
mov ax, 0x{STSS:x}
ltr ax
mov ax, 0x{SLA:x}
lldt ax
fninit
{entry}
align 16
{chr(10).join(main)}
{chr(10).join(s.code)}
i{s.n}:
hlt
%macro FLT 1
f%1: push dword %1
jmp short flt
%endmacro
FLT 10
FLT 11
FLT 12
FLT 13
f14: mov edx, 0xdead0014
hlt
; a fault: log vector, error code and EIP, continue with the next instruction. No data segment register is touched.
flt: pushad
mov ebp, esp
and ebp, 0xffff
xor ebx, ebx
mov ax, ss
cmp ax, 0x{S0SB:x}
jne .flat
mov ebx, 0x10000
.flat: or ebp, 0x10000
sub ebp, ebx
mov edx, 0x{VARS:x}
sub edx, ebx
mov eax, [ss:ebp+40]
mov ecx, [ss:edx+4]
rol ecx, 5
xor ecx, eax
add ecx, [ss:ebp+36]
rol ecx, 3
xor ecx, [ss:ebp+32]
mov [ss:edx+4], ecx
inc dword [ss:edx]
cmp dword [ss:edx], 400
ja leave
mov esi, itab
mov edi, itab_end-4
.bs: lea ecx, [esi+edi]
shr ecx, 3
shl ecx, 2
cmp eax, [cs:ecx]
je .hit
jb .lo
lea esi, [ecx+4]
jmp short .nx
.lo: lea edi, [ecx-4]
.nx: cmp esi, edi
jbe .bs
mov edx, 0xdead0001
hlt
.hit: mov eax, [cs:ecx+4]
mov [ss:ebp+40], eax
popad
add esp, 8
iretd
irq: pushad
push ds
push es
push fs
push gs
mov ax, 0x{S0DS:x}
mov ds, ax
mov es, ax
mov fs, ax
inc dword [0x{VARS + 0x20:x}]
cmp dword [0x{VARS + 0x20:x}], {r.choice([40, 150, 400])}
ja .no
mov al, 0x30
out 0xf0, al
.no: pop gs
pop fs
pop es
pop ds
popad
iretd
done:
{'cli' if not s.ring3 else ''}
mov ax, ds
{'int 0x31' if s.ring3 else 'jmp leave'}
; results: selectors, registers, a dword behind every segment
leave: cli
mov [cs:0x7fffffff*0+0x{RES:x}+0*0], eax
""".replace(f'mov [cs:0x7fffffff*0+0x{RES:x}+0*0], eax\n', '') + f"""push dword 0x{S0DS:x}
pop ss
mov esp, 0x1C000
push ds
push es
push fs
push gs
push eax
push ecx
push edx
push ebx
push esi
push edi
push ebp
mov ax, 0x{S0DS:x}
mov ds, ax
mov es, ax
mov esi, 0x1C000-44
mov edi, 0x57000
mov ecx, 11
rep movsd
mov esi, 0x{VARS:x}
mov ecx, 8
rep movsd
mov esi, 0x{VARS + 0x40:x}
mov ecx, 0x60
rep movsd
mov eax, [0x57000]
out 0xf4, al
hlt
align 4
gdtr0: dw 0x{16 * 8 - 1:x}
dd gdt
gdtr1: dw 0x{(16 + NG - FIRST) * 8 - 1:x}
dd 0x{GDT + s.ag:x}
gdtr2: dw 0x{(16 + NG - FIRST) * 8 - 1:x}
dd 0x{GDT2 + s.ag2:x}
idtr: dw 0x7ff
dd 0x20000
cwtab: dw 0x037f, 0x077f, 0x0b7f, 0x0f7f, 0x027f, 0x007f
align 4
fctab: dd 0x3fc00000, 0xc0200000, 0x42f6e979, 0x3f000000, 0xbfc00000, 0x4b7fffff
{tab('gdt', gd + s.G[FIRST:])}{tab('gdtb', gd + s.G2[FIRST:])}{tab('ldta', s.A)}{tab('ldtb', s.B)}
align 4
itab:
{chr(10).join(f'dd i{k}' for k in range(s.n + 1))}
itab_end:
"""


def run(tb, binf, lat):
    try: p = subprocess.run([tb, '--sys-mode', '--bin', binf, '--load', '1000', '--entry', '1000', '--esp', '7000', '--ddr-lat', str(lat), '--max-cycles', '3000000', '--mode16', '--dump-mem', '50000:29184'], capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired: return 'TIMEOUT', ''
    o = p.stdout; m = re.search(r'MEM\s+[0-9a-fA-F]+:\s*(.*)', o); st = re.search(r'STATUS=(\w+)', o); return st[1] if st else f'rc{p.returncode} {(p.stdout + p.stderr)[-200:]}', m[1].split() if m else []


def one(a, seed):
    g = Gen(seed, a.len); t = g.text()
    with tempfile.TemporaryDirectory() as td:
        f = f'{td}/p{seed}'; open(f + '.asm', 'w').write(t); r = subprocess.run(['nasm', '-O1', '-f', 'bin', f + '.asm', '-o', f + '.bin'], capture_output=True, text=True)
        if r.returncode: return seed, 'ASM', r.stderr[:600], g, 0, 0
        lat = 4 + seed % 3 * 12; A, B = run(a.ref, f + '.bin', lat), run(a.new, f + '.bin', lat)
        flt = int(''.join(reversed(A[1][0x7000 + 44:0x7000 + 48])), 16) if len(A[1]) > 0x7040 else -1; msg = ''
        if A[0] != 'HALT' or B[0] != 'HALT': msg = f'status {A[0]} / {B[0]}'
        elif A[1] != B[1]:
            d = [i for i in range(len(A[1])) if A[1][i] != B[1][i]]; w = sorted({i & ~3 for i in d})[:8]
            msg = f'{len(d)} bytes differ: ' + ', '.join(f'{0x50000 + i:x}: {"".join(reversed(A[1][i:i + 4]))}/{"".join(reversed(B[1][i:i + 4]))}' for i in w)
        if msg and a.keep: os.makedirs(a.keep, exist_ok=True); open(f'{a.keep}/s{seed}.asm', 'w').write(t); open(f'{a.keep}/s{seed}.bin', 'wb').write(open(f + '.bin', 'rb').read())
        return seed, 'FAIL' if msg else 'ok', msg, g, flt, g.n


def main():
    p = argparse.ArgumentParser(); p.add_argument('ref'); p.add_argument('new'); p.add_argument('--n', type=int, default=200); p.add_argument('--seed', type=int, default=1); p.add_argument('--jobs', type=int, default=4); p.add_argument('--keep'); p.add_argument('--len', type=int, default=90)
    a = p.parse_args(); bad = flt = ins = r3 = irq = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for seed, st, msg, g, f, n in ex.map(lambda s: one(a, s), range(a.seed, a.seed + a.n)):
            flt += max(f, 0); ins += n; r3 += g.ring3; irq += g.irq
            if st != 'ok': bad += 1; print(f'seed {seed} {st} (ring {3 if g.ring3 else 0}, irq {int(g.irq)}, GDT +{g.ag}, LDT +{g.al}): {msg}', flush=True)
    print(f'{a.n - bad}/{a.n} programs equal ({ins} instructions, {flt} faults, {r3} in ring 3, {irq} with interrupts)')
    return 1 if bad else 0


if __name__ == '__main__': sys.exit(main())
