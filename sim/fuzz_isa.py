#!/usr/bin/env python3
"""
Random programs from the instruction forms that sim/fuzz_unicorn.py never makes, and a shell around any random program that takes page faults everywhere.

  python3 sim/fuzz_isa.py [--cat forms|x87|<category of fuzz_unicorn>|all] [--mode plain|sys|tf|pf] [--n 100] [--seed 1] [--jobs 3] [--tb sim/tb_k62] [--keep DIR]

plain is not for forms: the simulator without --sys-mode has segment limits of 64 KB in the system unit.

forms  every integer operation with every operand size, register / memory / immediate form, 32-bit and 16-bit addressing, segment and useless prefixes, unusual
       encodings: string instructions with DF and all REP forms, BCD, XLAT, SALC, LOOP / JCXZ, ENTER / LEAVE, PUSHA / POPA, PUSHF / POPF, LAHF / SAHF, BOUND, BSWAP,
       RCL / RCR, SHLD / SHRD, CMPXCHG(8B), XADD, bit strings, LOCK, stack operations with 16 bits. The generator knows which flags are undefined and does not look at them.
pf     the program runs in ring 3 (IOPL 3); its pages (code, data, stack) are absent or read-only at first and again whenever an interrupt likes: the page fault
       handler repairs one page and returns. The result has to be the one of Unicorn without any fault: every instruction can be repeated after a fault.
"""
import argparse, gc, multiprocessing as mp, os, random, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, ROOT + '/sim')
import fuzz_unicorn as F
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE, UcError
from unicorn.x86_const import UC_X86_REG_ESP, UC_X86_REG_EIP

CF, PF, AF, ZF, SF, OF = 1, 4, 16, 64, 128, 0x800; ALL = CF | PF | AF | ZF | SF | OF
CC = {'o': OF, 'no': OF, 'b': CF, 'ae': CF, 'e': ZF, 'ne': ZF, 'be': CF | ZF, 'a': CF | ZF, 's': SF, 'ns': SF, 'p': PF, 'np': PF, 'l': SF | OF, 'ge': SF | OF, 'le': SF | OF | ZF, 'g': SF | OF | ZF}
LOW, HIGH, PAGE = 0xA000, 0x20000, 0x1000                          # scratch for 16-bit addresses, scratch for 32-bit ones (two pages each)
R = {8: ['al', 'cl', 'dl', 'bl', 'ah', 'ch', 'dh', 'bh'], 16: ['ax', 'cx', 'dx', 'bx', 'sp', 'bp', 'si', 'di'], 32: ['eax', 'ecx', 'edx', 'ebx', 'esp', 'ebp', 'esi', 'edi']}
SZ = {8: 'byte', 16: 'word', 32: 'dword', 48: '', 64: 'qword'}


# (Unicorn 2.1.4 takes the flags of LOCK NEG from the old value; silicon386.py has LOCK NEG)
LOCKABLE = re.compile(r'((add|or|adc|sbb|and|sub|xor|inc|dec|not|xchg|xadd|cmpxchg|bts|btr|btc) (byte |word |dword )?|cmpxchg8b )\[')


class Forms:
    def __init__(s, r, below=False): s.below = below; s.r = r; s.L = []; s.U = 0; s.n = 0

    def e(s, *l): s.L += ['lock ' + x if LOCKABLE.match(x) and s.r.random() < 0.15 else x for x in l]
    def flags(s, d=0, u=0): s.U = s.U & ~d | u                      # defined / undefined after the instruction
    def lab(s): s.n += 1; return f'.q{s.n}'
    def reg(s, w, no=()): return s.r.choice([x for i, x in enumerate(R[w]) if (w == 8 or i != 4) and x not in no])
    def imm(s, w): r = s.r; return r.choice([0, 1, (1 << w) - 1, 1 << w - 1, (1 << w - 1) - 1, 0x7F, 0x80, r.getrandbits(w), r.getrandbits(w)]) & (1 << w) - 1

    def off(s, n):
        r = s.r; k = r.random()
        return PAGE - r.randrange(1, n) if k < 0.2 and n > 1 else r.randrange(0, 0x200) if k < 0.6 else r.choice([32, 64, 0x400, 0xFE0]) - r.randrange(0, n + 1) if k < 0.8 else r.randrange(0, 2 * PAGE - n)

    def mem(s, w, keep=(), base=None):
        """a memory operand of w bits; the registers of the address are set first; keep: registers the instruction needs"""
        r = s.r; n = w // 8; o = s.off(n); free = lambda l: [x for x in l if x not in keep and R[16][R[32].index(x)] not in keep and (R[32].index(x) > 3 or not {R[8][R[32].index(x)], R[8][R[32].index(x) + 4]} & set(keep))]
        pre = r.choice(['', '', '', '', 'es:', 'ds:', 'fs:', 'gs:', 'ss:', 'cs:' if base == 'read' else ''])
        if r.random() < 0.25:                                                  # 16-bit address
            f = r.choice([('bx', 'si'), ('bx', 'di'), ('bp', 'si'), ('bp', 'di'), ('si',), ('di',), ('bp',), ('bx',), ()]); f = f if all(free([{'bx': 'ebx', 'bp': 'ebp', 'si': 'esi', 'di': 'edi'}[x]]) for x in f) else (); a = LOW + o; v = []
            for i, x in enumerate(f): v.append(r.getrandbits(16) if i else r.choice([a, a, r.getrandbits(16)]))
            for x, y in zip(f, v): s.e(f"mov e{x}, 0x{r.getrandbits(16) << 16 | y:x}")                              # (the upper half does not count)
            d = (a - sum(v)) & 0xFFFF; return f"[{pre}a16 {'+'.join(f)}{'+' if f else ''}0x{d:x}]" if d or not f else f"[{pre}a16 {'+'.join(f)}]"
        a = HIGH + o; b = free(['eax', 'ecx', 'edx', 'ebx', 'ebp', 'esi', 'edi']); k = r.random()
        if k < 0.2 or not b: return f'[{pre}0x{a:x}]'
        x = r.choice(b); v = r.choice([a, a, a - r.randrange(128), a + r.randrange(128), r.getrandbits(32)])
        if k < 0.6: s.e(f'mov {x}, 0x{v:x}'); d = (a - v) & 0xFFFFFFFF; return f'[{pre}{x}+0x{d:x}]' if d else f'[{pre}{x}]'
        y = r.choice(b); sc = r.choice([1, 2, 4, 8]); i = r.choice([r.randrange(64), r.getrandbits(32), 0xFFFFFFFF]); s.e(f'mov {x}, 0x{v:x}'); s.e(f'mov {y}, 0x{i:x}')
        t = (i if x == y else v) + sc * i & 0xFFFFFFFF; d = (a - t) & 0xFFFFFFFF; return f'[{pre}{x}+{y}*{sc}+0x{d:x}]'

    def rm(s, w, keep=(), pm=0.5, base=None):
        return f'{SZ[w]} {s.mem(w, keep, base)}' if s.r.random() < pm else s.reg(w)

    def w(s): return s.r.choice([8, 16, 32, 32])

    # ---- one operation
    def alu(s):
        r = s.r; w = s.w(); op = r.choice(['add', 'or', 'adc', 'sbb', 'and', 'sub', 'xor', 'cmp', 'test'])
        if op in ('adc', 'sbb') and s.U & CF: op = 'add'
        k = r.random()
        if k < 0.35: g = s.reg(w); s.e(f'{op} {s.rm(w, (g,))}, {g}')
        elif k < 0.6 and op != 'test': g = s.reg(w); m = s.mem(w, (g,), 'read'); s.e(f'{op} {g}, {m}')
        elif k < 0.7: s.e(f"{op} {R[w][0]}, 0x{s.imm(w):x}")
        elif k < 0.8 and w == 8: d = {'add': 0, 'or': 1, 'adc': 2, 'sbb': 3, 'and': 4, 'sub': 5, 'xor': 6, 'cmp': 7}.get(op, 0); op = op if op != 'test' else 'add'; s.e(f'db 0x82, 0x{0xC0 | d << 3 | r.randrange(8):x}, 0x{s.imm(8):x}')     # 82h = 80h
        elif k < 0.86 and op != 'test' and w != 8: g, h = s.reg(w), s.reg(w); s.e(('db 0x66\n' if w == 16 else '') + f"db 0x{['add', 'or', 'adc', 'sbb', 'and', 'sub', 'xor', 'cmp'].index(op) * 8 + 3:x}, 0x{0xC0 | R[w].index(g) << 3 | R[w].index(h):x}")
        else: s.e(f'{op} {s.rm(w)}, {"strict " + SZ[w] if r.random() < .3 and w > 8 else ""} 0x{s.imm(w):x}')
        s.flags(ALL, AF if op in ('and', 'or', 'xor', 'test') else 0)

    def unary(s):
        op = s.r.choice(['inc', 'dec', 'neg', 'not']); w = s.w(); s.e(f'{op} {s.rm(w, (), 0.7)}')
        if op != 'not': s.flags(ALL if op == 'neg' else ALL & ~CF)

    def shift(s):
        r = s.r; op = r.choice(['shl', 'shr', 'sar', 'rol', 'ror', 'rcl', 'rcr', 'sal6']); w = s.w(); n = r.choice([0, 1, 1, 2, 7, 8, 9, 15, 16, 17, 18, 31, 32, 33, r.randrange(256)]); by = r.choice(['i', 'c', '1'])
        if s.U & CF and op[:2] == 'rc': op = 'rol'
        n = 1 if by == '1' else n; c = n & 31
        if by == 'c': s.e(f'mov cl, {n}'); t = s.rm(w, ('cl', 'ecx')); a = 'cl'
        else: t = s.rm(w); a = str(n)
        if op == 'sal6':                                                       # /6 is SHL
            g = s.reg(w); s.e(('db 0x66\n' if w == 16 else '') + (f'db 0x{0xD2 | (w > 8):x}, 0x{0xF0 | R[w].index(g):x}' if by == 'c' else f'db 0x{0xC0 | (w > 8):x}, 0x{0xF0 | R[w].index(g):x}, {n}' if by == 'i' else f'db 0x{0xD0 | (w > 8):x}, 0x{0xF0 | R[w].index(g):x}')); op = 'shl'
        else: s.e(f'{op} {t}, {a}')
        if c == 0: return
        if op[0] == 'r': s.flags(CF | (OF if c == 1 else 0), 0 if c == 1 else OF); s.flags(0, CF if op[:2] == 'rc' and s.U & CF else 0)
        else: s.flags(ALL, AF | (0 if c == 1 else OF) | (CF if c >= w and op != 'sar' else 0))

    def shxd(s):
        r = s.r; w = r.choice([16, 32]); n = r.choice([0, 1, 1, 4, 8, 15, 16, 17, 31, 32, 35]); n = n if w == 32 or n & 31 <= 16 else 5; c = n & 31; g = s.reg(w); by = r.random() < 0.5
        if by: s.e(f'mov cl, {n}'); g = s.reg(w, ('cx', 'ecx'))
        s.e(f"{r.choice(['shld', 'shrd'])} {s.rm(w, (g, 'cl', 'ecx') if by else (g,))}, {g}, {'cl' if by else n}")
        if c: s.flags(ALL, AF | (0 if c == 1 else OF))

    def move(s):
        r = s.r; w = s.w(); k = r.random(); g = s.reg(w)
        if k < 0.2: s.e(f'mov {g}, {s.mem(w, (), "read")}')
        elif k < 0.4: s.e(f'mov {s.mem(w, (g,))}, {g}')
        elif k < 0.5: s.e(f'mov {s.rm(w)}, 0x{s.imm(w):x}')
        elif k < 0.6: o = (HIGH if r.random() < 0.6 else LOW) + s.off(w // 8); p = 'a16 ' if o < 0x10000 and r.random() < 0.7 else ''; q = r.choice(['', '', 'es:', 'fs:', 'gs:', 'ss:']); s.e(r.choice([f'mov {R[w][0]}, [{q}{p}0x{o:x}]', f'mov [{q}{p}0x{o:x}], {R[w][0]}']))
        elif k < 0.75: w2 = r.choice([16, 32]); w1 = 8 if w2 == 16 else r.choice([8, 16]); s.e(f"{r.choice(['movzx', 'movsx'])} {s.reg(w2)}, {s.rm(w1, (), 0.6, 'read')}")
        elif k < 0.85: s.e(f'xchg {s.rm(w, (g,), 0.6)}, {g}')
        elif k < 0.9: h = s.reg(16); s.e(f'xchg {h}, ax' if r.random() < 0.5 else 'db 0x66, 0x90')
        elif k < 0.95: s.e(f'db 0x{0x8A if w == 8 else 0x8B:x}, 0x{0xC0 | r.choice([0, 1, 2, 3, 5, 6, 7]) << 3 | r.randrange(4):x}')
        else:
            w = r.choice([16, 32]); m = s.mem(8); s.e(f"lea {s.reg(w)}, {m}")

    def misc(s):
        r = s.r; k = r.randrange(17); w = r.choice([16, 32])
        if k == 0: s.e(r.choice(['cbw', 'cwde', 'cwd', 'cdq']))
        elif k == 1: s.e(f'bswap {s.reg(32)}')
        elif k == 2 and not s.U & ~OF: s.e('lahf')
        elif k == 3: s.e('sahf'); s.flags(ALL & ~OF)
        elif k == 4: c = r.choice(list(CC)); s.U & CC[c] or s.e(f'set{c} {s.rm(8, (), 0.6)}')
        elif k == 5: c = r.choice(list(CC)); s.U & CC[c] or s.e(f'cmov{c} {s.reg(w)}, {s.rm(w, (), 0.6, "read")}')
        elif k == 6: op = r.choice(['clc', 'stc', 'cmc']); (op == 'cmc' and s.U & CF) or (s.e(op), s.flags(CF))
        elif k == 7: s.U & CF or s.e('salc')
        elif k == 8:                                                           # BCD
            op = r.choice(['daa', 'das', 'aaa', 'aas', 'aam', 'aad'])
            if op[0] == 'a' and op[2] in 'md': s.e(f"db 0x{0xD4 | (op == 'aad'):x}, {r.choice([10, 10, 16, 1, 7, 255, 100])}"); s.flags(ALL, OF | AF | CF)
            elif s.U & (CF | AF): s.e(f'add {s.reg(8)}, {s.reg(8)}'); s.flags(ALL)
            else: s.e(op); s.flags(ALL, OF if op[0] == 'd' else OF | SF | ZF | PF)
        elif k == 9: o = LOW + r.randrange(0x1000); p = r.choice(['', '', 'es ', 'fs ', 'gs ', 'ss ']); a = r.random() < 0.5; s.e(f"mov {'bx' if a else 'ebx'}, 0x{o:x}", f"{p}{'a16 ' if a else ''}xlatb")
        elif k == 10: a = r.randrange(-50, 50); m = s.mem(2 * w, (R[w][1], 'ecx')); s.e(f'mov ecx, 0x{(a + 100) & (1 << w) - 1:x}'); s.bound(w, m)
        elif k == 11: s.e(f"db {r.choice(['0xF3, 0x90', '0x3E, 0x90', '0x66, 0x66, 0x90', '0x26, 0x2E, 0x36, 0x3E, 0x64, 0x65, 0x90', '0x67, 0x90', '0xF2, 0x90', '0x0F, 0x18, 0x00', '0x0F, 0x1F, 0x44, 0x00, 0x00'])}")
        elif k == 12: s.e(f"db {', '.join(['0x' + r.choice(['2E', '3E', '26', '36', '64', '65', '66', '66']) for _ in range(r.randrange(1, 9))])}, 0x{0x40 + r.choice([0, 1, 2, 3, 5, 6, 7]):x}"); s.flags(ALL & ~CF)      # INC with many prefixes
        elif k == 13: w = r.choice([16, 32]); s.e(f"{r.choice(['mul', 'imul'])} {s.rm(w, (), 0.6)}"); s.flags(ALL, SF | ZF | AF | PF)
        elif k == 14:
            w = r.choice([16, 32]); q = r.random(); g = s.reg(w); s.e(f'imul {g}, {s.rm(w, (g,), 0.6)}' + (f", 0x{s.imm(w if q < 0.6 else 8) if q < 0.6 else r.randrange(128):x}" if q > 0.3 else '')); s.flags(ALL, SF | ZF | AF | PF)
        elif k == 15:
            w = s.w(); d = r.randrange(1, 1 << w - 1); m = s.mem(w, ('eax', 'ax', 'al', 'ah', 'edx', 'dx', 'dl', 'dh')) if r.random() < 0.5 else None; q = r.choice(['div', 'idiv'])
            hi = r.randrange(d) if q == 'div' else r.choice([0, r.randrange(max(1, d // 2))]); lo = r.getrandbits(w) >> (q == 'idiv' and d == 1)          # (128 / 1 does not fit into a signed byte: a divide error)
            if m: s.e(f'mov {SZ[w]} {m}, 0x{d:x}'); t = f'{SZ[w]} {m}'
            else: t = {8: 'bl', 16: 'bx', 32: 'ebx'}[w]; s.e(f'mov {t}, 0x{d:x}')
            s.e(f'mov ax, 0x{hi << 8 | lo:x}' if w == 8 else f'mov {R[w][2]}, 0x{hi:x}\nmov {R[w][0]}, 0x{lo:x}', f'{q} {t}'); s.flags(0, ALL)
        elif k == 16: s.e(f'test {s.rm(8, (), .6)}, 0x{s.imm(8):x}'); s.flags(ALL, AF)     # (F6 /1, the second code of TEST, is unknown to the reference; silicon386.py has it)

    def bound(s, w, m):
        m2 = re.sub(r'\]$', f'+{w // 8}]', m); s.e(f'mov {SZ[w]} {m}, 0', f'mov {SZ[w]} {m2}, 0x7FF', f'bound {R[w][1]}, {m}') if 'a16' not in m else None

    def bits(s):
        r = s.r; w = r.choice([16, 32]); k = r.random(); op = r.choice(['bt', 'bts', 'btr', 'btc'])
        if k < 0.3: s.e(f'{op} {s.rm(w, (), 0.6)}, {r.randrange(256)}'); s.flags(CF, OF | SF | AF | PF)
        elif k < 0.6:
            g = s.reg(w, ('sp', 'esp')); o = r.randrange(0x400, 0x1C00); b = r.choice([r.randrange(w), r.randrange(-0x1000, 0x1000)]); s.e(f'mov {g}, 0x{b & (1 << w) - 1:x}', f'{op} {SZ[w]} [0x{HIGH + o:x}], {g}'); s.flags(CF, OF | SF | AF | PF)
        elif k < 0.8:
            g = s.reg(w); t = s.rm(w, (), 0.6); s.e(f"{r.choice(['bsf', 'bsr'])} {g}, {t}"); s.flags(ZF, CF | OF | SF | AF | PF)
        elif k < 0.9: g = s.reg(s.w()); w = {v: k for k in R for v in R[k]}[g]; s.e(f'xadd {s.rm(w, (g,), 0.7)}, {g}'); s.flags(ALL)
        elif k < 0.97:
            w = s.w(); g = s.reg(w); t = s.rm(w, (g, 'eax', 'ax', 'al'), 0.7)
            if r.random() < 0.5: s.e(f'mov {R[w][0]}, {t}')
            s.e(f'cmpxchg {t}, {g}'); s.flags(ALL)
        else:
            m = s.mem(64, ('eax', 'edx', 'ebx', 'ecx')); m2 = re.sub(r'\]$', '+4]', m)
            if 'a16' in m: return
            if r.random() < 0.6: s.e(f'mov eax, {m}', f'mov edx, {m2}')
            s.e(f'cmpxchg8b {m}'); s.flags(ZF)
            s.e(*[f'set{c} byte [0x{HIGH + 0x1FE8 + i:x}]' for i, (c, x) in enumerate((('b', CF), ('p', PF), ('e', ZF), ('s', SF), ('o', OF))) if not s.U & x])      # (what follows seldom looks at CF, which has to be the old one; SETcc leaves the flags to it)

    def stack(s):
        r = s.r; k = r.randrange(11); w = r.choice([16, 32, 32]); o = 'o16 ' if w == 16 else ''; g = s.reg(w)
        sync = lambda n: s.e(f'mov esp, 0x{0x90000 - n:x}')
        if r.random() < 0.3: s.e(f'mov esp, 0x{r.choice([0x8F000 + r.randrange(0, 60), 0x8F800 + r.randrange(64), 0x90000 - r.randrange(64)]):x}')
        if k == 0: s.e(f'push {g}', f'pop {s.reg(w)}')
        elif k == 1: s.e(f'push {SZ[w]} {s.mem(w)}'); s.e(f'pop {SZ[w]} {s.mem(w)}')
        elif k == 2: s.e(f'push {SZ[w]} 0x{s.imm(w):x}', f'push {SZ[w]} {r.randrange(-128, 128)}', f'pop {g}', f'pop {s.reg(w)}')
        elif k == 3: s.e(o + 'pusha' if w == 32 else 'pushaw', r.choice(['nop', f'mov eax, [esp+{r.randrange(4)}]', f'xor [esp+{r.randrange(12)}], eax']), 'popad' if w == 32 else 'popaw')
        elif k == 4 and not s.U: s.e('pushfd' if w == 32 else 'pushfw', f'and {SZ[w]} [esp], 0x8D5', f'pop {g}')
        elif k == 5: s.e(f'push {SZ[w]} 0x{r.getrandbits(12) & ALL | 0x3002:x}', 'popfd' if w == 32 else 'popfw'); s.flags(ALL)
        elif k == 6:
            n = r.choice([0, 0, 1, 1, 2, 3, 5]); a = r.choice([0, 4, 8, 12, 100, 1000]); s.e(f'mov ebp, 0x{HIGH + 0x800 + r.randrange(64):x}', f'{o}enter {a}, {n}', f'xor eax, [ebp-{4 * r.randrange(4) if s.below else 0}]')
            if w == 16: s.L.pop()                                              # ENTER with 16 bits changes BP only (Bochs, manual); the reference writes EBP
            s.e(r.choice([f'{o}leave', 'mov esp, ebp', 'nop'][w == 16:])); s.e('mov esp, 0x8FF00', f'mov ebp, 0x{r.getrandbits(32):x}')
        elif k == 7: l = s.lab(); s.e(f'call {l}', 'nop', f'jmp short {l}x', f'{l}:', f'mov {s.reg(32, ("ebp",))}, [esp]', r.choice(['ret', 'db 0xF3\nret', 'ret 8', 'ret 0']), f'{l}x:')
        elif k == 8: l = s.lab(); q = r.choice(['eax', 'edx', 'ebx']); s.e(f'mov {q}, {l}', f'call {q}' if r.random() < 0.5 else f'mov [0x20600], {q}\ncall [0x20600]', f'jmp {l}x', f'{l}:', 'xor ecx, [esp]', 'ret', f'{l}x:'); s.flags(ALL, AF)
        elif k == 9: s.e('push esp', f'pop {s.reg(32)}', 'push esp', 'pop esp')
        elif k == 10 and s.below: s.e(f'mov [esp-{r.randrange(4, 64)}], {s.reg(32)}', f'sub esp, {r.randrange(64)}', f'pop {SZ[w]} [esp+{r.randrange(8)}]'); s.flags(ALL)

    def string(s):
        r = s.r; a16 = r.random() < 0.35; std = r.random() < 0.35; op = r.choice(['movs', 'stos', 'lods', 'scas', 'cmps']); w = r.choice([8, 16, 32]); rep = r.choice(['', 'rep', 'rep', 'repe', 'repne']); n = r.choice([0, 1, 2, 3, 4, 5, 8, 9, 16, 17, 31, 33, 40, 77])
        base = LOW if a16 else HIGH; step = w // 8; span = (n if rep else 1) * step; P = lambda: base + r.choice([PAGE - r.randrange(0, span + 1), r.randrange(0x100, 0x1C00 - span), 0x200 + r.randrange(40)]); a, b = P(), P()
        if r.random() < 0.3: b = a + r.choice([step, -step, 1, 2, 3, 4, 8, 16, 32, 0]); b = max(base, b)
        if std: a += span - step; b += span - step
        if r.random() < 0.4 and op in ('scas', 'cmps', 'lods', 'movs'):                                          # equal parts, so that REPE has something to do
            v = r.choice([0, 0x01010101 * r.randrange(256)]); s.e(f'mov eax, 0x{v:x}', 'cld', f'mov edi, 0x{min(a, b) & ~3:x}', 'mov ecx, 12', 'rep stosd', f'mov edi, 0x{(max(a, b) - 24) & ~3:x}', 'mov ecx, 12', 'rep stosd')
        hi = r.getrandbits(16) << 16 if a16 else 0; s.e('std' if std else 'cld', f'mov esi, 0x{hi | a:x}', f'mov edi, 0x{hi | b:x}', f'mov ecx, 0x{(r.getrandbits(16) << 16 if a16 else 0) | n:x}')
        if op == 'movs' and rep in ('repe', 'repne'): rep = 'rep' if r.random() < 0.7 else rep
        if op in ('scas', 'cmps') and rep == 'rep': rep = 'repe'
        seg = r.choice(['', '', '', 'es ', 'fs ', 'gs ', 'ss ', 'ds ']) if op in ('movs', 'lods', 'cmps') else ''
        s.e(f"{rep} {'a16 ' if a16 else ''}{seg}{op}{'bwd'[(8, 16, 32).index(w)]}"); s.e('cld') if r.random() < 0.8 or std else None
        if op in ('scas', 'cmps'): (s.flags(ALL) if not rep or n else None)

    def branch(s):
        r = s.r; l = s.lab(); k = r.random(); a = 'a16 ' if r.random() < 0.4 else ''
        if k < 0.35: c = r.choice(list(CC)); s.U & CC[c] or (s.e(f"j{c} {r.choice(['short', 'near'])} {l}"), s.body(l))
        elif k < 0.55:
            s.e(f"mov ecx, 0x{r.choice([0, 1, 0x10000, 0xFFFF0000, 2, r.getrandbits(32)]):x}", f"{'jcxz' if a else 'jecxz'} {l}"); s.body(l)
        elif k < 0.85:
            o = r.choice(['loop', 'loope', 'loopne']); n = r.randrange(1, 12); s.e(f"mov ecx, 0x{(r.getrandbits(16) << 16 if a else 0) | n:x}", f'{l}:'); s.e(r.choice(['add eax, ecx', 'xor edx, ecx', 'ror ebx, 1\nadd ebx, eax', 'test al, 4', 'cmp cl, 3'])); s.flags(ALL)
            s.e(f"{o} {l}, {'cx' if a else 'ecx'}"); s.flags(0, AF if o == 'loop' else ALL)      # (Unicorn 2.1.4 loses the flags behind LOOPE / LOOPNE)
        elif k < 0.95: s.e(f"{r.choice(['jmp short', 'jmp near', 'jmp'])} {l}", *[f'xor {s.reg(32)}, 0x{r.getrandbits(32):x}' for _ in range(r.randrange(1, 4))], f'{l}:')
        else: q = r.choice(['eax', 'edx', 'ebx', 'esi']); s.e(f'mov {q}, {l}', f'jmp {q}', 'int3', f'{l}:')

    def body(s, l):
        u = s.U; s.alu(); s.move() if s.r.random() < 0.3 else None; s.e(f'{l}:'); s.U |= u                       # (either way)

    def program(s, n):
        """below: the stack below ESP keeps its contents (no interrupt handler uses the same stack): it is read and added up, too"""
        r = s.r; stack = s.below; s.e('bits 32', 'org 0x10010', 'cli', 'cld')                                           # (no interrupts while the memory is filled and added up: faster)
        s.e(*[f'mov dword [0x{HIGH + 4 * i:x}], 0x{r.getrandbits(32):x}' for i in range(61)], f'mov esi, 0x{HIGH:x}', f'mov edi, 0x{HIGH + 244:x}', f'mov ecx, {0x800 - 61}', 'rep movsd', f'mov esi, 0x{HIGH + 20:x}', f'mov edi, 0x{LOW:x}', 'mov ecx, 0x7F0', 'rep movsd')
        s.e(*[f'mov {x}, 0x{r.getrandbits(32):x}' for x in ('eax', 'ecx', 'edx', 'ebx', 'ebp', 'esi', 'edi')], 'mov esp, 0x8FF80', 'sti'); loop = r.random() < 0.5; s.flags(ALL)
        if loop: s.e(f'mov dword [0x23F00], {r.randrange(2, 6)}', '.top:')
        s.U = ALL if loop else s.U
        s.marks = [len(s.L)]
        for _ in range(n): s.marks.append(len(s.L)); r.choices([s.alu, s.unary, s.shift, s.shxd, s.move, s.misc, s.bits, s.stack, s.string, s.branch], [18, 6, 12, 5, 14, 16, 9, 12, 9, 9])[0]()
        s.marks.append(len(s.L))
        if loop: s.e('dec dword [0x23F00]', 'jnz near .top')
        s.e('cli', 'mov [0x23F10], esp', 'mov esp, 0x8FF80', 'push esi', 'push edi', 'push ecx', 'push edx')
        for b, n in ((LOW, 0x800), (HIGH, 0x800)) + (((0x8F000 - 0x100, 0x3C0),) if stack else ()):
            s.e(f'mov esi, 0x{b:x}', f'mov ecx, 0x{n // 4:x}', f'.h{b}:', 'xor eax, [esi]', 'rol eax, 5', 'add eax, [esi+4]', 'rol eax, 7', 'xor eax, [esi+8]', 'imul eax, eax, 0x01000193', 'sub eax, [esi+12]', 'add esi, 16', 'dec ecx', f'jnz .h{b}')
        s.e('xor eax, [0x23F10]', 'pop edx', 'pop ecx', 'pop edi', 'pop esi', 'hlt'); return '\n'.join(s.L)


def gen_forms(r, below=False): return Forms(r, below).program(r.choice([25, 60, 110]))


# ---- the shell with page faults
PF_SHIM = F.SYS_SHIM
def sub(a, b, n=1):
    global PF_SHIM
    assert PF_SHIM.count(a) == n, (PF_SHIM.count(a), a); PF_SHIM = PF_SHIM.replace(a, b)
sub("    lidt [idtr]\n", """    mov eax, isr_pf
    mov word [IDT+14*8], ax
    mov word [IDT+14*8+2], 8
    mov word [IDT+14*8+4], 0x8E00
    shr eax, 16
    mov word [IDT+14*8+6], ax
    lidt [idtr]
    mov ax, 0x28
    ltr ax
""")
sub("    mov esp, 0x90000\n", "")
sub("""    push dword IFLAGS
    popfd
    jmp dword 0x08:0x10010
""", """    mov ax, 0x23
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    xor eax, eax
    push dword 0x23
    push dword 0x90000
    push dword IFLAGS | 0x3000
    push dword 0x1B
    push dword 0x10010
    iretd

isr_pf:                              ; error code on the stack: repair one page
    push eax
    push ecx
    push ds
    mov ax, 0x10
    mov ds, ax
    inc dword [npf]
    mov eax, cr2
    mov [lastcr2], eax
    shr eax, 12
    cmp eax, 0x1000
    jae .bad
    test byte [esp+12], 1
    jnz .prot
    test byte [PT+eax*4], 1          ; it is present now: nobody else can have repaired it
    jnz .bad
    or  byte [PT+eax*4], 1
    jmp .ok
.prot:
    test byte [esp+12], 2            ; a read of a present page must not fault
    jz  .bad
    test byte [PT+eax*4], 2
    jnz .bad
    or  byte [PT+eax*4], 2
.ok:
    mov ecx, cr2
    invlpg [ecx]
    pop ds
    pop ecx
    pop eax
    add esp, 4
    iretd
.bad:
    mov eax, 0xBADBAD00
    out 0xF4, al
    hlt
npf: dd 0
lastcr2: dd 0
tss: dd 0, 0x7000, 0x10
    times 22 dd 0
    dd 0x680000
""")
sub("    jmp [act+ecx*4]\n", """    push ecx                         ; take a page away: absent or read-only
    mov ecx, eax
    shr ecx, 20
    and ecx, 0x1F
    test eax, 0x80000
    jz  .np
    mov ecx, [pages+ecx*4]
    test eax, 0x40000
    jz  .ro
    and byte [PT+ecx*4], 0xFE
    jmp .iv
.ro:
    and byte [PT+ecx*4], 0xFD
.iv:
    shl ecx, 12
    invlpg [ecx]
.np:
    pop ecx
    jmp [act+ecx*4]
""")
sub("""gdtr: dw 23
    dd gdt
""", """    dq 0x00CFFA000000FFFF
    dq 0x00CFF2000000FFFF
    dw 0x67, tss, 0x8900, 0
gdtr: dw 47
    dd gdt
""")
sub("act: dd a_none", "pages: dd PAGES\nact: dd a_none")
sub(".mx:\n", """.mx:
    mov esi, absent                  ; pages that are absent or read-only at first
.a: lodsd
    cmp eax, -1
    je .ax
    mov edx, eax
    shr edx, 16
    and eax, 0xFFFF
    and byte [PT+eax*4], dl
    jmp .a
.ax:
""")


def pf_shim(seed, irq=True):
    r = random.Random(seed ^ 0x9F9F); user = [0x0A, 0x0B] + list(range(0x10, 0x18)) + list(range(0x20, 0x24)) + [0x8E, 0x8F]; h = f"%define RSEED 0x{r.getrandbits(32) | 1:08x}\n%define DMIN {r.choice([32, 64, 128])}\n%define IFLAGS {0x202 if irq else 2}\n"
    h += '%define PAGES ' + ', '.join(str(r.choice([0x0A, 0x0B, 0x20, 0x21, 0x20, 0x21, 0x8E, 0x8F, 0x8F, 0x10, 0x11, 0x23])) for _ in range(32)) + '\n'
    m = [(a, b) for a, b in zip([0x0A, 0x0B] + list(range(0x20, 0x30)) + [0x8E, 0x8F], r.sample(range(0x900, 0x1000), 20))] if r.random() < 0.75 else []
    a = [f"    dd 0x{r.choice([0xFE, 0xFE, 0xFD, 0xFC]) << 16 | p:x}" for p in user if r.random() < 0.8]
    return h + PF_SHIM + '\n'.join(f'    dd 0x{x:x}, 0x{y << 12:x}' for x, y in m) + '\n    dd -1\nabsent:\n' + '\n'.join(a) + '\n    dd -1\n'


# ---- run
def reference(u, size, cx8):
    """The program in Unicorn. Version 2.1.4 gives CMPXCHG8B flags that are not the ones of the instruction in front of it (the flags are computed only when somebody asks for them, and here it asks with the kind of
    operation of an earlier block): CF, PF, AF, SF and OF are wrong afterwards. So a block has to end in front of each of them (cx8: their addresses), and it is executed by itself. The processor gets the same program as ever."""
    end = 0x10010 + size; pc = 0x10010
    if cx8: u.ctl_exits_enabled(True); u.ctl_set_exits([end, *sorted(cx8)])
    while True:
        u.emu_start(pc, end); at = u.reg_read(UC_X86_REG_EIP)
        if at not in cx8: return
        u.ctl_exits_enabled(False); u.emu_start(at, end, count=1); u.ctl_exits_enabled(True); u.ctl_remove_cache(at, at + 1); pc = u.reg_read(UC_X86_REG_EIP)
        if pc == at: raise RuntimeError(f'reference: CMPXCHG8B at {at:x} is not executed')


def one(a, text=None):
    tb, cat, mode, seed, keep = a; F.TB = tb; r = random.Random(seed); t = text or (gen_forms(r, mode == 'pf') if cat == 'forms' else F.CATEGORIES[cat][0](r))
    with tempfile.TemporaryDirectory() as td:
        def asm(n, s):
            open(f'{td}/{n}.asm', 'w').write(s + '\n'); p = subprocess.run(['nasm', '-f', 'bin', '-w-all', f'{td}/{n}.asm', '-l', f'{td}/{n}.lst', '-o', f'{td}/{n}'], capture_output=True, text=True); return p.stderr[:400] if p.returncode else None
        e = asm('u', t) or asm('p', t.rstrip()[:-3] + 'cli\nout 0xF4, al\nhlt\n' if mode != 'plain' else t)
        if e: return seed, 'nasm: ' + e, 0
        c = open(f'{td}/u', 'rb').read(); u = Uc(UC_ARCH_X86, UC_MODE_32); u.mem_map(0, 0x1000000); u.mem_write(0x10010, c); u.reg_write(UC_X86_REG_ESP, 0x90000); n = [0]
        def h(m, x, z, d):
            n[0] += 1
            if n[0] > 300000 or bytes(m.mem_read(x, 1)) == b'\xF4': m.emu_stop()
        u.hook_add(UC_HOOK_CODE, h)
        try: reference(u, len(c), {0x10010 + int(l.split()[1], 16) for l in open(f'{td}/u.lst') if re.search(r'\bcmpxchg8b\b', l)})
        except UcError as x: return seed, f'reference: {x} at {u.reg_read(UC_X86_REG_EIP):x}', n[0]
        if n[0] > 300000: return seed, 'reference: too long', n[0]
        want = [u.reg_read(x) for x in F.REG_IDS]; del u; gc.collect(); lat = str(5 if mode == 'plain' else 6 + seed % 37)
        if mode == 'plain': cmd = [tb, '--bin', f'{td}/u', '--load', '10010', '--entry', '10010', '--max-cycles', str(n[0] * 12 + 60000), '--ddr-lat', lat]
        else:
            s = pf_shim(seed, seed % 4 != 0) if mode == 'pf' else F.sys_shim(seed, True, tf=mode == 'tf'); e = asm('s', s)
            if e: return seed, 'nasm (shell): ' + e, 0
            cmd = [tb, '--sys-mode', '--mode16', '--bin', f'{td}/s', '--load', '1000', '--entry', '1000', '--esp', '7000', '--extra', f'10010:{td}/p', '--max-cycles', str(200000 + n[0] * (2500 if mode == 'tf' else 200)), '--ddr-lat', lat] + (['--pipe'] if seed % 4 else [])
        o = subprocess.run(['nice', '-n', '15'] + cmd, capture_output=True, text=True).stdout; m = re.search(r'REGS eax=(\w+) ecx=(\w+) edx=(\w+) ebx=(\w+) esp=(\w+) ebp=(\w+) esi=(\w+) edi=(\w+)', o); st = re.search(r'STATUS=(\w+)', o); bad = ''
        if not m or not st or st[1] != 'HALT': bad = 'no clean end: ' + ' '.join(l for l in o.split('\n') if 'STATUS' in l or 'DEADLOCK' in l)[:200]
        else: g = [int(m[i], 16) for i in range(1, 9)]; bad = '; '.join(f'{F.RNAMES[i]} {g[i]:08x} want {want[i]:08x}' for i in range(8) if g[i] != want[i])
        if bad and keep: open(f'{keep}/{cat}_{mode}_{seed}.asm', 'w').write(t); mode != 'plain' and open(f'{keep}/{cat}_{mode}_{seed}.shell', 'w').write(s)
        return seed, bad, n[0]


def shrink(tb, mode, seed, lines=False):
    """the smallest program of the same random choices that still differs: whole operations are left out, then single lines"""
    r = random.Random(seed); g = Forms(r, mode == 'pf'); g.program(r.choice([25, 60, 110])); m = g.marks; head, tail = g.L[:m[0]], g.L[m[-1]:]; C = [g.L[a:b] for a, b in zip(m, m[1:]) if b > a]
    def bad(C): x = one((tb, 'forms', mode, seed, ''), '\n'.join(head + sum(C, []) + tail))[1]; return x if x and not x.startswith(('nasm', 'reference')) else ''
    for unit in range(2 if lines else 1):                              # (single lines: can leave a program that is wrong in another way)
        n = max(1, len(C) // 2)
        while True:
            i = 0; hit = False
            while i < len(C):
                T = C[:i] + C[i + n:]
                if bad(T): C = T; hit = True
                else: i += n
            if n == 1 and not hit: break
            n = max(1, n // 2) if not hit else n
            if n > len(C): n = max(1, len(C) // 2)
        C = [[l] for c in C for l in c]
    print(f'seed {seed}, {mode}: {bad(C)}'); print('\n'.join('    ' + l for c in C for l in c))


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('--cat', default='forms'); ap.add_argument('--mode', default='sys', choices=['plain', 'sys', 'tf', 'pf']); ap.add_argument('--n', type=int, default=100)
    ap.add_argument('--seed', type=int, default=1); ap.add_argument('--jobs', type=int, default=3); ap.add_argument('--tb', default=ROOT + '/sim/tb_k62'); ap.add_argument('--keep', default=''); ap.add_argument('--lines', action='store_true', help='--shrink: leave out single lines, too'); ap.add_argument('--shrink', action='store_true', help='make the program of --seed small'); a = ap.parse_args(); nb = tot = 0
    if a.shrink: shrink(a.tb, a.mode, a.seed, a.lines); sys.exit()
    cats = ['forms'] + [c for c in F.CATEGORIES if c not in ('mem_conflict', 'tlb_ways', 'tlb_storm', 'smc_hot')] if a.cat == 'all' else a.cat.split(',')
    with mp.get_context('fork').Pool(a.jobs, maxtasksperchild=8) as ex:
        for c in cats:
            bad = 0
            for s, b, n in ex.imap(one, [(a.tb, c, a.mode, s, a.keep) for s in range(a.seed, a.seed + a.n)], chunksize=2):
                tot += n
                if b: bad += 1; print(f'  {c} seed {s} ({n} instructions): {b[:230]}', flush=True) if bad <= 12 else None
            nb += bad; print(f'{c} {a.mode}: {a.n - bad}/{a.n} right', flush=True)
    print(f'=== {tot:,} instructions, {nb} programs wrong ==='); sys.exit(nb != 0)
