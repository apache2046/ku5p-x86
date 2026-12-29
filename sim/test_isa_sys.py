#!/usr/bin/env python3
"""
System side of the instruction set, one short program for each case, run by `tb_k62 --pm-run` from any state (protected mode, V86, ring 0 or 3, paging, own GDT / IDT /
TSS): the expected result is written down from the manual, or is that of the same program without the fault.

  python3 sim/test_isa_sys.py [--only REGEX] [--full] [--open] [--tb sim/tb_k62]

  lock      every opcode with LOCK: #UD if it cannot be locked                 length   more than 15 bytes: #GP
  tasks     IRET with NT, task gates, JMP to a TSS                             gates    16 / 32-bit gates, parameters, 16-bit TSS, RETF / IRET to outer rings and V86
  strings   REP strings that reach the segment limit halfway (both directions) stack    every stack instruction at the end of the stack: #SS, nothing changed
  flags     POPF for every CPL and IOPL                                        priv     privileged instructions in ring 3 and V86, V86-only #UD, IOPL
  restart   every instruction that writes memory on read-only and absent pages (inside one page and across two), repaired by the handler (--full: all 2,814, else 230: every form once, and those that take CF, or compare, with both outcomes)
  whole     FBSTP, FNSTENV, FNSAVE, SGDT, SIDT (several stores) into a page that cannot be written: nothing has changed when the handler starts; repaired while both addresses have one page behind them
  smc       every kind of store changes the next instruction of its own line   ud       undefined opcodes raise #UD, defined ones do not
  order     segment before page: an instruction that may not write its segment raises #GP whatever the page is, warm or cold
  rf        RF in the frames of faults, traps and interrupts and behind IRETD; FNSTENV masks the exceptions when everything is stored
  alias     one physical page at three linear addresses: REP MOVSD over every small distance, random loads, stores and string instructions against a model
  x87       #NM / #UD by CR0, control word through FLDENV / FRSTOR / FNSAVE    debug    INT1, breakpoints in DR0..DR3

  ends      how a program ends is told apart: HLT behind long REP OUTS, an exception, a stop, no end at all; and the record of the exception that is delivered last (#DF, #PF)

OPEN: known defects, printed but not counted as errors (--open: counted). Take an entry out when the RTL is repaired.
"""
import argparse, os, random, re, struct, subprocess, sys, tempfile, zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); SYS = 0x2000000; D = 0x30000
GPR, SEG = ['eax', 'ecx', 'edx', 'ebx', 'esp', 'ebp', 'esi', 'edi'], ['es', 'cs', 'ss', 'ds', 'fs', 'gs']
OPEN = {                                                                 # why: {case: exactly what is wrong}. Anything else that is wrong in such a case is an error, and so is a case that is right again
    'no hardware task switches: IRET ignores NT, task gates and JMP / CALL to a TSS raise #GP (rtl/sys_unit.sv S_VEC_IDT_CHK, S_FAR_DESC_CHK, SYS_IRET)':
        {'tasks IRETD with NT = 1 and no task to return to': 'vec None want 10', 'tasks JMP to a TSS': 'eax 0 want 1234; vec 13 want None', 'tasks INT through a task gate': 'eax 0 want 1234; vec 13 want None'},
    'ENTER does not check the final ESP': {'stack enter 0x20,0': 'vec d want c; f2 fec want 1010; f5 10004 want 10000; ebp 100c want 1800'},
    'breakpoints in DR0..DR3 never fire': {'debug execution breakpoint': 'vec None want 1; eax 9 want 5', 'debug data breakpoint': 'vec None want 1; eax 9 want 5'},
    'CR0 with NW = 1 and CD = 0, and reserved bits of CR4, are taken without #GP (no program is known that tries it)': {'limits CR0 NW = 1, CD = 0': 'vec None want 13', 'limits CR4 bit 31': 'vec None want 13'},
    'DR4 and DR5 are registers of their own, not DR6 and DR7, and no #UD with CR4.DE = 1': {'limits DR4 is DR6': 'ebx 0 want 1', 'limits DR5, DE = 1': 'vec None want 6'},
    'a single step or an interrupt between two elements of REP stores RF = 0 (the manual: 1). RF only holds back breakpoints at instructions, which are not there': {'limits RF of a single step inside REP': 'ebx 102 want 10102'},
    'ARPL reports a read, not a write, when its page is absent (it reads first, and writes only when RPL changes)': {'limits ARPL on an absent page': 'err 4 want 6'},
    'FXAM of an empty register looks at the old value instead of reporting "empty": the tags exist only where instructions retire':
        {'limits FXAM behind ffree st0': 'eax 400 want 4100', 'limits FXAM behind fninit': 'eax 4000 want 4100', 'limits FXAM behind emms': 'eax 4000 want 4100'}}


class Tb:
    def __init__(s, tb): s.p = subprocess.Popen(['nice', '-n', '15', tb, '--pm-run'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

    def run(s, code, eip=0x10000, cpl=0, fl=2, regs={}, mem={}, segs={}, cr0=0x11, cr3=0, chk=(), gdt={}, idt={}, tr=(0x28, SYS + 0x400, 0x67, 0xB100), maxc=60000):
        """the state at the HLT (also the HLT of the handlers of all vectors); frame: the last 12 words of the ring 0 stack that the TSS names"""
        m = {}; put = lambda a, v, n: m.update({a + i: v >> 8 * i & 0xFF for i in range(n)})
        for v in range(64): put(SYS + 0x1000 + 8 * v, (SYS >> 16) << 48 | 0x8E00 << 32 | 0x10 << 16 | 0x800 + v, 8); m[SYS + 0x800 + v] = 0xF4
        G = {2: 0x00CF9A000000FFFF, 3: 0x00CF92000000FFFF, 4: 0x00CFFA000000FFFF, 5: 0x0000890000000067 | (SYS + 0x400 & 0xFFFFFF) << 16 | (SYS + 0x400 >> 24) << 56, 6: 0x00CFF2000000FFFF}; G.update(gdt)
        for i, v in G.items(): put(SYS + 8 * i, v, 8)
        for i, v in idt.items(): put(SYS + 0x1000 + 8 * i, v, 8)
        put(SYS + 0x404, SYS + 0x4000, 4); put(SYS + 0x408, 0x18, 4); put(SYS + 0x466, 0x68, 2)
        for i, x in enumerate(code + b'\xF4'): m[eip + i] = x
        for a, v in mem.items():
            if isinstance(v, int): put(a, v, 4)
            else: m.update({a + i: x for i, x in enumerate(v)})
        R = dict.fromkeys(GPR, 0); R['esp'] = 0x80000; R.update(regs); H = lambda *a: ' '.join(f'{x & 0xFFFFFFFF:x}' for x in a)          # (segment flags: type 15:12, S 11, DPL 10:9, P 8, D 7, G 6, A 5)
        S = {x: (0x33 if cpl else 0x18, 0, 0xFFFFF, 0x39E0 | cpl << 9) for x in SEG}; S['cs'] = (0x23 if cpl else 0x10, 0, 0xFFFFF, 0xB9E0 | cpl << 9); S.update(segs); addr = list(chk) + [SYS + 0x4000 - 48 + i for i in range(48)]
        s.p.stdin.write(' '.join(['CASE', H(eip, cr0, cr3, fl), H(*[R[g] for g in GPR]), H(SYS, 0x3FF, SYS + 0x1000, 0x7FF), '0 0 0 0', H(*tr)] + [H(*S[x]) for x in SEG] + [f'{len(m)} {len(addr)} {maxc}']) + '\n' +
                        ' '.join(f'{a:x} {v:x}' for a, v in m.items()) + '\n' + ' '.join(f'{a:x}' for a in addr) + '\n'); s.p.stdin.flush(); q = s.p.stdout.readline().split()
        o = dict(ok=q[1] == '1', end={'1': 'HLT', '0': 'out of time', '2': 'stopped by an exception'}[q[1]], vec=int(q[3], 16) if q[2] == '1' else None, err=int(q[4], 16), cr0=int(q[15], 16), cpl=int(q[16], 16)); o.update(zip(['eip', 'eflags'] + GPR, (int(x, 16) for x in q[5:15]))); o.update({x: int(q[17 + 4 * i], 16) for i, x in enumerate(SEG)})
        b = bytes(int(x, 16) for x in q[49:]); o['mem'] = b[:len(chk)]; o['frame'] = struct.unpack('<12I', b[len(chk):]); return o


CACHE = {}
def asm(s, b=32, org=0x10000):
    if (s, b, org) not in CACHE:
        with tempfile.TemporaryDirectory() as d:
            open(d + '/a.asm', 'w').write(f'bits {b}\norg 0x{org:x}\n{s}\n'); r = subprocess.run(['nasm', '-f', 'bin', d + '/a.asm', '-o', d + '/a'], capture_output=True, text=True)
            if r.returncode: raise SystemExit(s + '\n' + r.stderr)
            CACHE[s, b, org] = open(d + '/a', 'rb').read()
    return CACHE[s, b, org]


class Suite:
    def __init__(s, a): s.a = a; s.t = Tb(a.tb); s.n = s.bad = 0; s.opened = {}

    def check(s, name, o, **want):
        """want: vec (default: no exception), registers, fN: word N from the top of the ring 0 stack"""
        e = [] if o['ok'] else [f'no end: {o["end"]}']; want.setdefault('vec', None); s.n += 1
        for k, v in want.items():
            g = o['frame'][-int(k[1:])] if re.fullmatch(r'f\d+', k) else o[k]
            if g != v: e.append(f'{k} {g:x} want {v:x}' if isinstance(g, int) and isinstance(v, int) else f'{k} {g} want {v}')
        s.report(name, e)

    def report(s, name, e):
        why, was = next(((k, L[name]) for k, L in OPEN.items() if name in L), (None, None)); t = '; '.join(e)
        if why and not s.a.open:
            if t == was: s.opened.setdefault(why, []).append(name); return
            t = f'{t or "right"}, but registered in OPEN with: {was}'
        if t: s.bad += 1; print(f'  WRONG {name}: {t[:300]}')

    def many(s, group, L, **kw):
        """one program with all instructions of L = [(name, bytes, vector or None, offset of the instruction in the bytes)], run twice, 0..4 bytes of another instruction in front of
        each: the handler of a fault notes its address and goes on behind it; EBX -> memory"""
        A, H, d, F = 0x100000, SYS + 0x3000, lambda v: struct.pack('<I', v & 0xFFFFFFFF), (b'', b'\x40', b'\x8B\xC1', b'\x8B\x43\x04', b'\x8B\x44\x23\x08'); c = b'\xC7\x05' + d(A - 4) + d(2); W = []
        for i, (n, b, v, o) in enumerate(L):
            x = 0x10000 + len(c) + 20 + len(F[i % 5]); W.append(2 if v is None else 2 * (x + o + (v << 24)) & 0xFFFFFFFF)
            c += b'\xBC' + d(0x80000) + b'\xBB' + d(D) + b'\xB9' + d(i) + b'\xBA' + d(x + len(b) + 7) + F[i % 5] + b + b'\x83\x05' + d(A + 4 * i) + b'\x01'
        c += b'\xFF\x0D' + d(A - 4); c += b'\x0F\x85' + d(10 - len(c) - 6); assert len(c) < 0x20000; h = {v: H + 0x40 * v for v in (6, 7, 13)}
        o = s.t.run(c, maxc=3000000, **kw, chk=[A + i for i in range(4 * len(L))], idt={v: a & 0xFFFF | 0x10 << 16 | 0x8E << 40 | a >> 16 << 48 for v, a in h.items()},
                    mem={a: (b'\x83\xC4\x04' if v == 13 else b'') + b'\x8B\x04\x24\x05' + d(v << 24) + b'\x01\x04\x8D' + d(A) + b'\x89\x14\x24\xCF' for v, a in h.items()})
        if not o['ok'] or o['eip'] != 0x10000 + len(c): s.n += 1; s.report(f'{group} program', [f'does not get to its end: eip {o["eip"]:x}, vector {o["vec"]}'])
        for (n, b, v, _), w, g in zip(L, W, struct.unpack(f'<{len(L)}I', o['mem'])): s.n += 1; s.report(f'{group} {n} {b.hex()}', [] if g == w else [f'noted {g:x} want {w:x} (vector {v})'])

    # ---- groups
    def lock(s):
        mrm = lambda o: o & 7 < 4 if o < 0x40 else o in {0x62, 0x63, 0x69, 0x6B, *range(0x80, 0x90), 0xC0, 0xC1, *range(0xC4, 0xC8), *range(0xD0, 0xD4), *range(0xD8, 0xE0), 0xF6, 0xF7, 0xFE, 0xFF} if o < 256 else o & 0xF0 not in (0xF80, 0xF30) and o not in range(0xFC8, 0xFD0); L = []
        grp = {*range(0x80, 0x84), 0x8F, 0xC0, 0xC1, 0xC6, 0xC7, *range(0xD0, 0xD4), *range(0xD8, 0xE0), 0xF6, 0xF7, 0xFE, 0xFF, 0xF00, 0xF01, 0xF18, 0xF71, 0xF72, 0xF73, 0xFBA, 0xFC7}; imm = {0x80: 1, 0x81: 4, 0x82: 1, 0x83: 1, 0xFBA: 1}
        ok = lambda o, g: o < 0x38 and o & 6 == 0 or o in (0x86, 0x87, 0xFAB, 0xFB3, 0xFBB, 0xFB0, 0xFB1, 0xFC0, 0xFC1) or o in range(0x80, 0x84) and g < 7 or o in (0xF6, 0xF7) and g in (2, 3) or o in (0xFE, 0xFF) and g < 2 or o == 0xFBA and g > 4 or o == 0xFC7 and g == 1
        for o in [*range(256), *range(0xF00, 0x1000)]:
            if o in (0x0F, 0x26, 0x2E, 0x36, 0x3E, 0x64, 0x65, 0x66, 0x67, 0xF0, 0xF2, 0xF3): continue
            for g in range(8) if mrm(o) and (o in grp or s.a.full) else (o % 8,):
                for m in (3, 0xC1) if mrm(o) else (3,): L.append(('every opcode', b'\xF0' + (b'\x0F' if o > 255 else b'') + bytes([o & 255, m | g << 3]) + b'\x05' * imm.get(o, 0), None if ok(o, g) and m == 3 else 6, 0))
        for p in ('66F0', 'F066', '26F0', 'F03E66', '66F03E', '663EF0', 'F0F0', 'F0663E66', '663EF066', '663E66F0', 'F02E663E66', '662E663EF0', '67F0', 'F067', 'F3F0', 'F0F2'): L += [('prefixes', bytes.fromhex(p + c), v, 0) for c, v in (('0103', None), ('8B03', 6), ('F71B', None), ('90', 6), ('A5', 6), ('AB', 6), ('60', 6), ('C3', 6))]
        L += [('behind a jump over it', b'\x39\xC9' + bytes([j, len(c)]) + c, v, 4) for c in (b'\xF0\x89\xC8', b'\xF0\x40', b'\xF0\xB0\x05') for j, v in ((0x75, 6), (0x74, None))]
        for i in range(0, len(L), 1500): s.many('lock', L[i:i + 1500])                                                 # (a program has room for about 3,900)

    def length(s):
        r = random.Random(15); L = []; S = b'\x26\x36\x3E\x64\x65\xF2\xF3'                                                    # (body, whether LOCK is allowed, whether 66h / 67h leave its length)
        B = [(bytes.fromhex(b), k, w) for b, k, w in (('40', 0, 1), ('8B03', 0, 1), ('0FAF03', 0, 1), ('0103', 1, 1), ('A905050505', 0, 0), ('810305050505', 1, 0), ('0FBAAC230500000005', 1, 0), ('81830500000005050505', 1, 0), ('8184230500000005050505', 1, 0), ('90', 0, 1), ('E800000000', 0, 0), ('60', 0, 1), ('AC', 0, 1))]
        for n in [*range(1, 21)] * 3 + [30, 31, 47, 64, 100]:
            for b, k, w in B:
                if n < len(b): continue
                p = bytes(r.choice(S + b'\x66' * w + b'\xF0' * k * (n < 60)) for _ in range(n - len(b))); L.append((f'{n}', p + b, None if n < 16 else 13, 0))
                if n - len(b) > 1 and not k: i = r.randrange(n - len(b)); L.append((f'{n} with LOCK', p[:i] + b'\xF0' + p[i + 1:] + b, 6 if n < 16 else 13, 0))
        s.many('length', L)

    def tasks(s):
        d = lambda base, lim, tp: lim | (base & 0xFFFFFF) << 16 | (tp | 0x80) << 40 | (base >> 24) << 56; T = SYS + 0x3400; g = {7: d(T, 0x67, 9)}; F4 = b'\xF4'
        m = {T + 0x20: 0x10200, T + 0x24: 2, T + 0x28: 0x1234, T + 0x38: 0x7F000, T + 0x4C: 0x10, T + 0x48: 0x18, T + 0x50: 0x18, T + 0x54: 0x18, T + 0x58: 0x18, T + 0x5C: 0x18, T + 0x60: 0, T + 0x64: 0x680000, 0x10200: F4}
        s.check('tasks IRETD with NT = 1 and no task to return to', s.t.run(asm('iretd'), fl=0x4002, mem={0x80000: 0x10100, 0x80004: 0x10, 0x80008: 2, 0x10100: F4}), vec=10)
        s.check('tasks JMP to a TSS', s.t.run(asm('jmp 0x38:0'), gdt=g, mem=m), eax=0x1234); s.check('tasks INT through a task gate', s.t.run(asm('int 0x30'), gdt=g, idt={0x30: 0x0000E50000380000}, mem=m), eax=0x1234)

    def gates(s):
        gate = lambda sel, off, tp, pc=0: off & 0xFFFF | sel << 16 | pc << 32 | (tp | 0xE0) << 40 | off >> 16 << 48; dsc = lambda tp: 0xFFFF | (tp | 0xF0) << 40; F4 = b'\xF4'; r = s.t.run
        s.check('gates INT, 16-bit gate', r(asm('int 0x30'), cpl=3, idt={0x30: gate(0x10, 0x4000, 6)}, fl=0x202, mem={0x4000: F4}), eip=0x4000, cs=0x10, esp=SYS + 0x4000 - 10, cpl=0)
        s.check('gates INT, 16-bit TSS', r(asm('int 0x30'), cpl=3, tr=(0x28, SYS + 0x3800, 0x2B, 0x3100), idt={0x30: gate(0x10, 0x10800, 14)}, mem={0x10800: F4, SYS + 0x3802: 0x00189000}), eip=0x10800, esp=0x9000 - 20, ss=0x18)
        s.check('gates CALL, 16-bit gate, 2 parameters', r(asm('call 0x40:0'), cpl=3, gdt={8: gate(0x10, 0x4000, 4, 2)}, mem={0x4000: F4, 0x80000: 0x22221111}), eip=0x4000, cs=0x10, esp=SYS + 0x4000 - 12, f1=0x00330000, f2=0x22221111, f3=0x00230007)
        s.check('gates CALL, 32-bit gate, 3 parameters', r(asm('call 0x40:0'), cpl=3, gdt={8: gate(0x10, 0x10800, 12, 3)}, mem={0x10800: F4, 0x80000: 1, 0x80004: 2, 0x80008: 3}), eip=0x10800, esp=SYS + 0x4000 - 28, f1=0x33, f2=0x80000, f3=3, f4=2, f5=1, f6=0x23, f7=0x10007)
        s.check('gates IRETD to V86', r(asm('iretd'), mem={0x80000 + 4 * i: v for i, v in enumerate((0x100, 0x1000, 0x23202, 0xFFF0, 0x2000, 0x3000, 0x4000, 0x5000, 0x6000))} | {0x10100: F4}), vec=13, f1=0x6000, f2=0x5000, f3=0x4000, f4=0x3000, f5=0x2000, f6=0xFFF0, f7=0x33202, f8=0x1000, f9=0x100, f10=0)
        s.check('gates IRETD to V86, the upper half of EIP is dropped', r(asm('iretd'), mem={0x80000 + 4 * i: v for i, v in enumerate((0xC0000100, 0x1000, 0x23202, 0xFFF0, 0x2000, 0x3000, 0x4000, 0x5000, 0x6000))} | {0x10100: F4}), vec=13, f5=0x2000, f6=0xFFF0, f7=0x33202, f8=0x1000, f9=0x100, f10=0)
        s.check('gates RETF 4 with 16 bits to ring 3, stack with B = 0', r(asm('o16 retf 4'), gdt={9: dsc(2), 10: dsc(10)}, mem={0x80000: 0x00534000, 0x80004: 0, 0x80008: 0x004B9000, 0x4000: b'\xCD\x30', 0x10800: F4}, idt={0x30: gate(0x10, 0x10800, 14)}), eip=0x10800, f1=0x4B, f2=0x89004, f4=0x53, f5=0x4002)

    def strings(s):
        S = {k: (0x3B, 0x40000, 0xFFF, 0x3FA0) for k in ('ds', 'es')}
        for w, k in (('b', 1), ('w', 2), ('d', 4)):
            for a, b in ((0x1000 - 3 * k, 0x100), (0x100, 0x1000 - 3 * k), (0x1000 - 3 * k - (k > 1), 0x100), (0x100, 0x1000 - 3 * k - (k > 1))):
                m = (0x1000 - max(a, b)) // k; s.check(f'strings REP MOVS{w} {a:x} {b:x}', s.t.run(asm(f'rep movs{w}'), cpl=3, segs=S, regs=dict(ecx=9, esi=a, edi=b)), vec=13, ecx=9 - m, esi=a + m * k, edi=b + m * k, f5=0x10000)
                s.check(f'strings STD REP MOVS{w} {a:x}', s.t.run(asm(f'std\nrep movs{w}'), cpl=3, segs=S, regs=dict(ecx=9, esi=2 * k + (0 if a > b else 0x100), edi=2 * k + (0 if a < b else 0x100))), vec=13, ecx=6)
            for op, r, w2 in (('rep stos', dict(edi=0x1000 - 3 * k), dict(edi=0x1000)), ('rep lods', dict(esi=0x1000 - 3 * k), dict(esi=0x1000)), ('repne scas', dict(eax=0x5A5A5A5A, edi=0x1000 - 3 * k), dict(edi=0x1000)), ('repe cmps', dict(esi=0x1000 - 3 * k, edi=0x200), dict(esi=0x1000, edi=0x200 + 3 * k))):
                s.check(f'strings {op}{w}', s.t.run(asm(op + w), cpl=3, segs=S, regs=dict(ecx=9, **r)), vec=13, ecx=6, **w2)

    def stack(s):
        R = dict(ebp=0x1800, eax=7, ebx=1, ecx=2, edx=3, esi=4, edi=5)                                                                              # expand-down: valid from 1000h; then a stack that ends at FFFh
        for c, e in (('push eax', 0x1002), ('pushad', 0x101C), ('pushfd', 0x1003), ('call $+5', 0x1001), ('enter 0,0', 0x1001), ('enter 0x20,0', 0x1010), ('enter 4,3', 0x100C), ('push dword [0x30000]', 0x1002), ('o16 push ax', 0x1001), ('o16 pusha', 0x100E), ('push ds', 0x1002), ('enter 16,1', 0x1004)):
            s.check('stack ' + c, s.t.run(asm(c), cpl=3, segs=dict(ss=(0x3B, 0x40000, 0xFFF, 0x7FA0)), regs=dict(R, esp=e)), vec=12, f2=e, f5=0x10000, **R)
        R['ebp'] = 0x800
        for c, e in (('pop eax', 0xFFD), ('popad', 0xFE4), ('popfd', 0xFFE), ('ret', 0xFFD), ('o16 popa', 0xFF2), ('pop dword [0x30000]', 0xFFE), ('pop ds', 0xFFD), ('iretd', 0xFF6), ('ret 8', 0xFFD)):
            s.check('stack ' + c, s.t.run(asm(c), cpl=3, segs=dict(ss=(0x3B, 0x40000, 0xFFF, 0x3FA0)), regs=dict(R, esp=e)), vec=12, f2=e, f5=0x10000, **R)
        R['ebp'] = 0xFFE; s.check('stack leave', s.t.run(asm('leave'), cpl=3, segs=dict(ss=(0x3B, 0x40000, 0xFFF, 0x3FA0)), regs=dict(R, esp=0x100)), vec=12, f2=0x100, **R)

    def flags(s):
        for cpl in (0, 3):
            for iopl in (0, 3):
                for op32 in (0, 1):
                    for v, old in ((0xFFFFFFFF & ~0x4100, 2 | iopl << 12), (0, 0x240CD5 | 0x200 | iopl << 12 | 2)):
                        m = 0x247ED5 & ~0x4000 if op32 else 0x7ED5 & ~0x4000; new = old & ~m | v & m                                       # (TF and NT are left out)
                        if cpl: new = new & ~0x3000 | old & 0x3000
                        if cpl > iopl: new = new & ~0x200 | old & 0x200
                        o = s.t.run((b'' if op32 else b'\x66') + b'\x9D', cpl=cpl, fl=old, mem={0x80000: v}); o['fl'] = (o['frame'][-3] & ~0x10000) if cpl else o['eflags']; s.check(f'flags POPF cpl={cpl} iopl={iopl} op32={op32} {v:x} over {old:x}', o, vec=13 if cpl else None, fl=new)

    def priv(s):
        P = ['hlt', 'clts', 'lgdt [X]', 'lidt [X]', 'lldt ax', 'ltr ax', 'lmsw ax', 'mov eax, cr0', 'mov cr0, eax', 'mov eax, cr2', 'mov cr3, eax', 'mov eax, cr4', 'mov cr4, eax', 'mov eax, dr7', 'mov dr0, eax', 'mov dr6, eax', 'invd', 'wbinvd', 'invlpg [X]', 'rdmsr', 'wrmsr']
        V = {x: (0x3000, 0x30000, 0xFFFF, 0x3F20) for x in SEG}; V.update(ss=(0x7000, 0x70000, 0xFFFF, 0x3F20), cs=(0x1000, 0x10000, 0xFFFF, 0xBF20))
        def v86(c, iopl=3): c = asm(c.replace('X', '0x100'), 16, 0); return s.t.run(c, eip=0, segs=V, fl=0x20002 | iopl << 12, regs=dict(esp=0x8000), mem={0x10000: c + b'\xF4'})
        for c in P: s.check('priv ring 3 ' + c, s.t.run(asm(c.replace('X', '0x30000')), cpl=3, fl=0x3002), vec=13, err=0, f5=0x10000); s.check('priv V86 ' + c, v86(c), vec=6 if c[:4] in ('lldt', 'ltr ') else 13)
        for c in ('sldt ax', 'str ax', 'lar ax, bx', 'lsl ax, bx', 'verr ax', 'verw ax', 'arpl ax, bx'): s.check('priv V86 ' + c, v86(c), vec=6)
        for c in ('cli', 'sti', 'pushf', 'popf', 'int 0x30', 'iret'): s.check('priv V86 IOPL 0 ' + c, v86(c, 0), vec=13, err=0)
        s.check('priv LMSW keeps PE', s.t.run(asm('xor eax, eax\nlmsw ax')), cr0=0x11); s.check('priv SMSW writes 16 bits', s.t.run(asm('smsw [0x30000]\nmov eax, [0x30000]'), mem={0x30000: 0xAAAAAAAA}), eax=0xAAAA0011)

    def debug(s):
        gate = lambda off, tp=0x8E: off & 0xFFFF | 0x10 << 16 | tp << 40 | off >> 16 << 48; H = asm('inc dword [0x30000]\nmov edx, dr6\niretd', org=0x10800); h = SYS + 0x801; r = s.t.run      # F1h: vector 1 like a trap of the
        s.check('debug INT1, ring 0', r(b'\xF1'), eip=h, esp=0x80000 - 12); s.check('debug INT1, ring 3, gate for ring 0', r(b'\xF1', cpl=3), eip=h, cpl=0, f5=0x10001, f4=0x23)     # hardware: next address, no DPL, no IOPL
        s.check('debug INT1, two prefixes', r(b'\x66\x2E\xF1', cpl=3), eip=h, f5=0x10003); s.check('debug INT1, four prefixes', r(b'\x66\x2E\x66\x3E\xF1', cpl=3), eip=h, f5=0x10005)
        s.check('debug CD 01, ring 3, gate for ring 0', r(b'\xCD\x01', cpl=3), vec=13, err=0x0A, f5=0x10000); s.check('debug INT3, ring 3, gate for ring 0', r(b'\xCC', cpl=3), vec=13, err=0x1A, f5=0x10000)
        s.check('debug INT1, gate not present', r(b'\xF1', cpl=3, idt={1: gate(0x10800, 0x0E)}), vec=11, err=0x0B, f5=0x10000); s.check('debug INT3, gate not present', r(b'\xCC', cpl=3, idt={3: gate(0x10800, 0x6E)}), vec=11, err=0x1A, f5=0x10000)
        V = {x: (0x3000, 0x30000, 0xFFFF, 0x3F20) for x in SEG}; V.update(ss=(0x7000, 0x70000, 0xFFFF, 0x3F20), cs=(0x1000, 0x10000, 0xFFFF, 0xBF20)); s.check('debug INT1, V86, IOPL 0', r(b'\xF1', eip=0, segs=V, fl=0x20002, regs=dict(esp=0x8000), mem={0x10000: b'\xF1\xF4'}), eip=h, f9=1, f8=0x1000)
        s.check('debug INT1 while single steps are on', r(asm('pushfd\nor dword [esp], 0x100\npopfd\ndb 0xF1\nnop'), idt={1: gate(0x10800)}, mem={0x10800: asm('mov eax, [esp]\nmov edx, dr6', org=0x10800) + b'\xF4'}), eax=0x1000A, edx=0xFFFF0FF0)
        for off in range(17):                                                                                                                            # (three times: decoded, then perhaps from the micro-op cache; behind and in front of an instruction that could share its clock)
            o = r(asm(f'times {off} nop\nmov ecx, 3\nx: inc eax\ndb 0xF1\nadd ebx, 2\ndb 0xF1\ndec ecx\njnz x'), idt={1: gate(0x10800)}, mem={0x10800: H, 0x30000: 0}, chk=[0x30000]); o['n'] = o['mem'][0]; s.check(f'debug INT1 in a loop at +{off}', o, n=6, eax=3, ebx=6, edx=0xFFFF0FF0)
        s.check('debug execution breakpoint', s.t.run(asm('mov eax, b1\nmov dr0, eax\nmov eax, 0x403\nmov dr7, eax\nmov eax, 5\nb1: nop\nmov eax, 9')), vec=1, eax=5)
        s.check('debug data breakpoint', s.t.run(asm('mov eax, 0x30000\nmov dr1, eax\nmov eax, 0xD0040C\nmov dr7, eax\nmov eax, 5\nmov [0x30000], eax\nmov eax, 9')), vec=1, eax=5)

    def x87(s):
        for ts in (0, 8): s.many(f'x87 EM=1 TS={ts >> 3}', [('MMX', bytes([0x0F, o, m, 5]), 6, 0) for o in (*range(0x60, 0x80), *range(0xD0, 0x100)) for m in (3, 0xC1)] + [('x87', bytes([o, m]), 7, 0) for o in range(0xD8, 0xE0) for m in (3, 0xC1)], cr0=0x15 | ts)
        for n, c, cr0, v in (('x87, EM=1', 'fld1', 0x15, 7), ('x87, TS=1', 'fld1', 0x19, 7), ('MMX, EM=1', 'movd mm0, eax', 0x15, 6), ('MMX, TS=1', 'movd mm0, eax', 0x19, 7), ('FWAIT, TS=1 MP=0', 'fwait', 0x19, None), ('FWAIT, TS=1 MP=1', 'fwait', 0x1B, 7), ('EMMS, TS=1', 'emms', 0x19, 7), ('FNINIT, TS=1', 'fninit', 0x19, 7)): s.check('x87 ' + n, s.t.run(asm(c), cr0=cr0), vec=v)
        third = {(3, 0): 'abaaaaaaaaaaaaaafd3f', (2, 0): '00a8aaaaaaaaaaaafd3f', (0, 0): '0000000000abaaaafd3f', (3, 3): 'aaaaaaaaaaaaaaaafd3f', (2, 2): '00b0aaaaaaaaaaaafd3f', (0, 3): '0000000000aaaaaafd3f'}; div = '\nfld1\npush dword 3\nfidiv dword [esp]\nfstp tword [0x30100]'
        for (pc, rc), w in third.items():
            cw = 0x7F | pc << 8 | rc << 10
            for n, c, x in (('FLDCW', 'fldcw [0x30000]', w), ('FLDENV', 'fnstenv [0x30000]\nmov word [0x30000], CW\nfldenv [0x30000]', w), ('FLDENV 16', 'o16 fnstenv [0x30000]\nmov word [0x30000], CW\no16 fldenv [0x30000]', w), ('FRSTOR', 'fnsave [0x30000]\nmov word [0x30000], CW\nfrstor [0x30000]', w), ('FNSAVE', 'fldcw [0x30000]\nfnsave [0x30010]', third[3, 0]), ('FNINIT', 'fldcw [0x30000]\nfninit', third[3, 0])):
                o = s.t.run(asm(('fninit\nmov word [0x30000], CW\n' + c + div).replace('CW', str(cw))), chk=[0x30100 + i for i in range(10)]); o['r'] = o['mem'].hex(); s.check(f'x87 {n} {cw:x}, then 1/3', o, r=x)

    def smc(s):
        for off in range(0, 33, 3):
            for n, c in (('mov', 'mov byte [x+1], 7'), ('movsb', 'mov esi, v\nmov edi, x+1\nmovsb'), ('stosb', 'mov al, 7\nmov edi, x+1\nstosb'), ('rep movsb', 'mov esi, v\nmov edi, x+1\nmov ecx, 1\nrep movsb'), ('xchg', 'mov al, 7\nxchg [x+1], al'), ('push', 'mov esp, x+5\npush dword 0x90900007\nmov esp, 0x80000'), ('movq', 'movq mm0, [q]\nmovq [x], mm0\nemms'), ('cmpxchg', 'mov al, 1\nmov dl, 7\ncmpxchg [x+1], dl'), ('bts', 'bts dword [x+1], 1\nbts dword [x+1], 2')):
                s.check(f'smc {n} at +{off}', s.t.run(asm(f'times {off} nop\n{c}\nx: db 0xB3, 1\ntimes 6 nop\njmp e\nv: db 7\nalign 8\nq: db 0xB3, 7, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90\ne: nop')), ebx=7)

    def ud(s):
        r = lambda b: s.t.run(bytes(b) + b'\x90' * 8, regs=dict(eax=D, ecx=1, edx=0x80, ebx=D, ebp=D, esi=D, edi=D + 0x100))
        U = [[0x8C, 0xC1 | g << 3] for g in (6, 7)] + [[0x8E, 0xC1 | g << 3] for g in (1, 6, 7)] + [[0x8F, 0xC1 | g << 3] for g in range(1, 8)] + [[o, g << 3 | 0xC1] for o in (0xC6, 0xC7) for g in range(1, 8)] + [[0xFE, g << 3 | 7] for g in range(2, 8)] + [[0xFF, 0x3F], [0xFF, 0xD9], [0xFF, 0xE9], [0x8D, 0xC1], [0x62, 0xC1], [0xC4, 0xC1], [0xC5, 0xC1]]
        U += [[0x0F, 0x00, g << 3 | 7] for g in (6, 7)] + [[0x0F, 0x01, 0xC1 | g << 3] for g in (0, 1, 2, 3, 5, 7)] + [[0x0F, o, 0xC1 | g << 3] for o in (0x20, 0x22) for g in (1, 5, 6, 7)] + [[0x0F, 0xBA, 0xC1 | g << 3, 1] for g in range(4)] + [[0x0F, 0xC7, 0xC9], [0x0F, 0xC7, 0x07]] + [[0x0F, o, 0xC1] for o in (0xB2, 0xB4, 0xB5)]
        U += [[0x0F, o, 0xC1] for o in [4, 5, 7, 0xA, 0xB, 0xC, 0xE, 0xF] + list(range(0x10, 0x18)) + list(range(0x24, 0x30)) + list(range(0x34, 0x40)) + list(range(0x50, 0x60)) + [0x6C, 0x6D, 0x70, 0xA6, 0xA7, 0xAE, 0xB8, 0xB9, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xD0, 0xD4, 0xD6, 0xD7, 0xDA, 0xDE, 0xE0, 0xE3, 0xE4, 0xE6, 0xE7, 0xEA, 0xEE, 0xF0, 0xF4, 0xF6, 0xF7, 0xFB, 0xFF]]
        for b in U: s.check('ud ' + bytes(b).hex(), r(b), vec=6)
        for b in ([0x82, 0xC1, 5], [0xD6], [0xF6, 0xC9, 5], [0xF7, 0xC9, 1, 2, 3, 4], [0xD1, 0xF1], [0x0F, 0x18, 0x07], [0x0F, 0x1F, 0x07], [0x0F, 0x20, 0x07]): s.check('ud not ' + bytes(b).hex(), r(b))

    def restart(s):
        PD, PT = 0x2100000, 0x2101000; W = [(w, k, g) for w, k, g in (('byte', 1, 'dl'), ('word', 2, 'dx'), ('dword', 4, 'edx'))]; O = []
        def pages(p):
            m = {PD: PT | 7, PD + 32: PT + 0x1007}
            for i in range(0x90): m[PT + 4 * i] = i << 12 | p.get(i, 7)
            for i in range(0x110): m[PT + 0x1000 + 4 * i] = 0x2000 + i << 12 | 7
            return m
        H = asm(f'''push eax\npush ds\nmov ax, 0x18\nmov ds, ax\nmov dword [0x{PT + 0xC0:x}], 0x30007\nmov dword [0x{PT + 0xC4:x}], 0x31007\nmov eax, cr3\nmov cr3, eax\ninc dword [0x{SYS + 0x3F00:x}]\nmov eax, [esp + 8]\nmov [0x{SYS + 0x3F04:x}], eax\npop ds\npop eax\nadd esp, 4\niretd''', org=SYS + 0x3000); gate = (SYS + 0x3000 >> 16) << 48 | 0x8E00 << 32 | 0x10 << 16 | SYS + 0x3000 & 0xFFFF
        data = bytes((i * 73 + 41) & 0xFF for i in range(128))
        for w, k, g in W:
            O += [(f'{o} {w} [X], {v}', k) for o in ('add', 'or', 'adc', 'sbb', 'and', 'sub', 'xor') for v in (g, '0x35')] + [(f'{o} {w} [X]', k) for o in ('inc', 'dec', 'neg', 'not')] + [(f'{o} {w} [X], {v}', k) for o in ('rol', 'ror', 'rcl', 'rcr', 'shl', 'shr', 'sar') for v in ('1', '5', 'cl')] + [(f'{o} {w} [X], {g}', k) for o in ('xchg', 'xadd', 'cmpxchg', 'mov')]
            if k > 1: O += [(f'{o} {w} [X], {g}, {v}', k) for o in ('shld', 'shrd') for v in ('5', 'cl')] + [(f'{o} {w} [X], {v}', k) for o in ('bts', 'btr', 'btc') for v in ('3', g.replace('d', 'c', 1) if k == 2 else 'ecx')] + [(f'pop {w} [X]', k), (f'push {w} [X]', k)]
            O += [(p + o + w[0], k) for o in ('stos', 'movs') for p in ('', 'rep ', 'std\n')]
        O += [('setc [X]', 1), ('seta [X]', 1), ('cmpxchg8b [X]', 8), ('fst dword [X]', 4), ('fst qword [X]', 8), ('fstp tword [X]', 10), ('fistp dword [X]', 4), ('fistp qword [X]', 8), ('fistp word [X]', 2), ('fbstp [X]', 10), ('fnstcw [X]', 2), ('fnstsw [X]', 2), ('fnstenv [X]', 28), ('fnsave [X]', 108), ('movq [X], mm0', 8), ('movd [X], mm0', 4), ('mov [X], ds', 2), ('smsw [X]', 2), ('sgdt [X]', 6), ('sidt [X]', 6)]; C = []
        for o, k in O:
            for a in ((0x1000 - k, 0x1000 - (k + 1) // 2) if k > 1 else (0xFFF,)):
                if a == 0x1000 - k and k > 16: continue
                for p in ({0x30: 5, 0x31: 5}, {0x30: 6, 0x31: 6}, {0x30: 3, 0x31: 3}) + (({0x31: 5}, {0x31: 6}, {0x30: 5, 0x31: 6}) if a != 0x1000 - k else ()):                  # (5: read-only, 6: absent, 3: for the system only)
                    C += [(o, a, tuple(sorted(p.items())), cf) for cf in (0, 1)]
        if not s.a.full:                                                                                                                    # every form once, then with the other carry: first those that take it
            h = lambda x: zlib.crc32(repr(x).encode()); F = {}
            for c in C: F.setdefault(c[0], []).append(c)
            one = [min(L, key=h) for L in F.values()]; two = sorted((c[:3] + (1 - c[3],) for c in one), key=lambda c: (c[0].split()[0] not in ('adc', 'sbb', 'rcl', 'rcr', 'setc', 'seta', 'cmpxchg', 'cmpxchg8b'), h(c))); C = one + two[:230 - len(one)]
            if len(F) != 191 or len(set(C)) != 230: s.n += 1; s.report('restart the choice of the cases', [f'{len(F)} forms, {len(set(C))} cases'])
        took = {}
        for o, a, p, cf in C:
            p = dict(p); A = D + a; fl = 0x3002 | (0x811 if cf else 0 if 'seta' in o else 0x40); c = o.replace('X', f'0x{A:x}'); f87 = o[0] == 'f' and o[1] != 'n'; c = ('fninit\nfld1\nfldpi\n' if o[0] == 'f' else 'movd mm0, edx\n' if 'mm0' in o else '') + c
            dat = bytes(255 - x for x in data) if o[:3] == 'btr' else data; same = cf and 'cmpxchg' in o; at = lambda i: int.from_bytes(data[a - 0xFC0 + i:][:4], 'little')                               # (with one of the two carries: equal, so that the new value is stored)
            run = lambda p: s.t.run(asm(c), cpl=3, cr0=0x80010011, cr3=PD, fl=fl, mem=pages(p) | {SYS + 0x3000: H, SYS + 0x3F00: 0, SYS + 0x3F04: 0, D + 0xFC0: dat}, regs=dict(eax=at(0) if same else 0x12345678, ecx=3, edx=at(4) if same and '8b' in o else 0x9ABCDEF1, ebx=0x55667788, edi=A, esi=D + 0xFD0, ebp=7), idt={14: gate}, chk=[D + 0xFC0 + i for i in range(128)] + [SYS + 0x3F00, SYS + 0x3F04])
            x, y = run({}), run(p); s.n += 1; took[o.split()[0]] = took.get(o.split()[0], set()) | {x['mem'][:128] != dat}; e = [] if x['ok'] and y['ok'] and y['vec'] == 13 else ['no clean end']; e += [f'{r} {y[r]:x} want {x[r]:x}' for r in GPR if x[r] != y[r]] + [f'frame {[hex(v) for v in y["frame"][-6:]]} want {[hex(v) for v in x["frame"][-6:]]}'] * (x['frame'][-6:] != y['frame'][-6:]) + ['memory'] * (x['mem'][:128] != y['mem'][:128])
            if 'push' not in o: e += ['no page fault'] * (not y['mem'][128]); w = 6 | p.get(0x30, p[0x31]) & 1; g = y['mem'][129]; s.report(f'restart code {o!r} at {A:x}, pages {p}', [f'{g} want {w}'] * ('movs' not in o and g != w))      # (MOVS may stop at its source, PUSH only reads here)
            s.report(f'restart {o!r} at {A:x}, pages {p}, CF={cf}', e)
        bad = [o for o in took if o not in ('push',) and True not in took[o]]; s.n += 1; s.report('restart instructions that never changed the memory', [' '.join(bad)] * bool(bad))

    def whole(s):
        PT = 0x2101000; data = bytes(17 + 73 * i & 255 for i in range(240)); R = SYS + 0x3E10; G = lambda h: (h >> 16) << 48 | 0x8E00 << 32 | 0x10 << 16 | h & 0xFFFF; H = SYS + 0x3000; fr = {5: 7, 6: 6, 3: 7}
        see = asm(f'mov ecx, cr2\nmov [0x{R:x}], ecx\nfnstsw [0x{R + 4:x}]\nhlt'); O = [(o, k) for o, k in (('fbstp', 10), ('sgdt', 6), ('sidt', 6), ('fnstenv', 28), ('o16 fnstenv', 14), ('fnsave', 108), ('o16 fnsave', 94), ('fstp tword', 10), ('fistp qword', 8), ('fstp qword', 8))]
        for o, k in O:
            c = ('fninit\nfld1\nfldpi\n' if 'f' in o else '') + f'{o} [X]'
            for n in sorted({*range(1, k)} if k < 12 or s.a.full else {1, 2, 3, 4, 7, 12, 13, k // 2, k - 5, k - 4, k - 3, k - 2, k - 1}):               # n bytes in front of the end of the page
                A = D + 0x1000 - n; x = c.replace('X', f'0x{A:x}')
                for p in (5, 6, 3) if s.a.full else ((5, 6, 3)[n % 3],):
                    q = s.t.run(asm(x), cpl=3, cr0=0x80010011, cr3=0x2100000, fl=0x3002, mem=s.flat() | {PT + 4 * 0x31: 0x31000 | p, D + 0x1000 - 120: data, SYS + 0x80E: see}, chk=[*range(D + 0x1000 - 120, D + 0x1000 + 120), *range(R, R + 6)]); m = q['mem']
                    q.update(changed=sum(a != b for a, b in zip(data, m)), cr2=int.from_bytes(m[240:244], 'little'), top=m[245] >> 3 & 7); s.check(f'whole {o}, {n} of {k} bytes in the first page, second page {p}', q, vec=14, err=fr[p], changed=0, cr2=0x31000, **(dict(top=6) if 'f' in o else {}))
        for o, k in O:                                                                                                                       # the handler copies the page; both addresses had the same one behind them, so it must not find a part of the operand in it
            c = ('fninit\nfild dword [0x25000]\n' if 'f' in o else '') + f'{o} [0x{D + 0xFFC:x}]\nfnstsw ax\nmov ebx, [0x{D + 0xFFC:x}]\nmov edx, [0x{D + 0x1FFC:x}]\nint 0x30'
            h = asm(f'pushad\ncld\nmov esi, 0x31000\nmov edi, 0x40000\nmov ecx, 1024\nrep movsd\nmov dword [0x{PT + 4 * 0x31:x}], 0x40007\nmov eax, cr3\nmov cr3, eax\nmov eax, [esp + 32]\nmov [0x{R:x}], eax\npopad\nadd esp, 4\niretd', org=H); X = []
            for p in (0x30005, 0x31007): X.append(s.t.run(asm(c), cpl=3, cr0=0x80010011, cr3=0x2100000, fl=0x3002, idt={14: G(H), 48: G(SYS + 0x830) | 0x6000 << 32}, mem=s.flat() | {PT + 4 * 0x31: p, H: h, R: 0, 0x25000: 90909090, D: b'\x5A' * 0x2000}, chk=[*range(D + 0xFF8, D + 0x1000), *range(0x40000 if p & 2 == 0 else 0x31000, (0x40000 if p & 2 == 0 else 0x31000) + 112), *range(R, R + 4)]))
            y, w = X; g = y['mem'][-4:]; y.update(mem=y['mem'][:-4].hex()); s.check(f'whole {o} through two addresses of one page, repaired', y, vec=14, err=y['err'], eip=SYS + 0x830, eax=w['eax'], ebx=w['ebx'], edx=0x5A5A5A5A, mem=w['mem'][:-4].hex()); s.n += 1; s.report(f'whole {o} through two addresses of one page: page faults', [f'error code {g[0]}'] * (g[0] != 7))

    def rf(s):
        r = s.t.run; g = SYS >> 16 << 48 | 0xEE00 << 32 | 0x10 << 16 | 0x830; hs = SYS + 0x801
        for n, c, v in (('UD2', '0f0b', 6), ('CLI', 'fa', 13), ('MOV EAX, CR0', '0f20c0', 13), ('DIV', 'f7f1', 0), ('a write to an absent page', 'a300000090', 14)):                      # a fault: RF = 1 in the frame; TF and the others as they were
            for fl in (0x297, 0x3246): s.check(f'rf {n}, flags {fl:x}', r(bytes.fromhex(c), cpl=3, fl=fl if n != 'CLI' else fl & ~0x3000, cr0=0x80010011, cr3=0x2100000, mem=s.flat()), vec=v, f3=fl & (~0x3000 if n == 'CLI' else ~0) | 0x10000)
        s.check('rf INT 30h', r(b'\xCD\x30', cpl=3, fl=0x297, idt={0x30: g}), f3=0x297, f5=0x10002); s.check('rf INT3', r(b'\xCC', cpl=3, fl=0x297, idt={3: g}), f3=0x297, f5=0x10001)
        s.check('rf single step', r(asm('pushfd\nor dword [esp], 0x100\npopfd\nnop\nnop'), cpl=3, fl=0x216), vec=1, f3=0x316, f5=0x1000A)
        for f0 in range(0, 64):                                                                                                            # CMPXCHG8B changes ZF only
            fl = (f0 & 1) | (f0 >> 1 & 1) << 2 | (f0 >> 2 & 1) << 4 | (f0 >> 3 & 1) << 6 | (f0 >> 4 & 1) << 7 | (f0 >> 5 & 1) << 11
            for eq in (0, 1): s.check(f'rf flags {fl:x} over CMPXCHG8B, equal {eq}', r(asm('cmpxchg8b [0x30000]\npushfd\npop esi'), fl=fl | 2, mem={0x30000: 5, 0x30004: 6}, regs=dict(eax=4 + eq, edx=6)), esi=fl & ~0x40 | 0x40 * eq | 2)
        for v in (0x202, 0x10202):
            for c, w in (('90cd30', 0x10103), ('cd30', 0x10102)): s.check(f'rf IRETD with flags {v:x}, {c}', r(b'\xCF', idt={0x30: g}, mem={0x80000: 0x10100, 0x80004: 0x23, 0x80008: v, 0x8000C: 0x7C000, 0x80010: 0x33, 0x10100: bytes.fromhex(c)}), f3=0x202, f5=w)
        for n in ('fnstenv', 'fstenv', 'o16 fnstenv'):                                                                                    # the old control word is stored, then every exception is masked; not when the last word cannot be stored
            for cw in (0x37F, 0x37B, 0x740):
                for gap in ('', 'nop\nnop\n', 'fld1\nfstp st0\n'):
                    o = r(asm(f'fninit\nmov word [0x30000], {cw}\nfldcw [0x30000]\n{n} [0x30020]\n{gap}fnstcw [0x30060]\n{"o16 " if "16" in n else ""}fldenv [0x30020]\nfnstcw [0x30064]'), chk=[0x30020, 0x30021, 0x30060, 0x30061, 0x30064, 0x30065]); o['cw'] = o['mem'].hex(); le = lambda x: struct.pack('<H', x).hex(); s.check(f'rf {n} {cw:x} {gap!r}', o, cw=le(cw) + le(cw | 0x3F) + le(cw))
        H = asm('mov ax, 0x18\nmov ds, ax\nfnstcw [0x30070]\nhlt', org=SYS + 0x3000); G14 = (SYS + 0x3000 >> 16) << 48 | 0x8E00 << 32 | 0x10 << 16 | SYS + 0x3000 & 0xFFFF
        for a in (0x30FE4, 0x30FE8, 0x30FFE): o = r(asm(f'fninit\nmov word [0x30000], 0x340\nfldcw [0x30000]\nfnstenv [{a}]\nnop'), cr0=0x80010011, cr3=0x2100000, mem=s.flat() | {0x2101000 + 4 * 0x31: 0x31006, SYS + 0x3000: H}, idt={14: G14}, chk=[0x30070, 0x30071]); o['cw'] = o['mem'].hex(); s.check(f'rf FNSTENV at {a:x}, the next page is absent', o, vec=14 if a > 0x30FE4 else None, cw='4003' if a > 0x30FE4 else '0000')
        o = r(asm('fninit\nfld1\nmov word [0x30000], 0x340\nfldcw [0x30000]\nfnsave [0x30020]\nfnstcw [0x30000]'), chk=[0x30000, 0x30001]); o['cw'] = o['mem'].hex(); s.check('rf FNSAVE', o, cw='7f03')

    def order(s):
        """an instruction that writes looks at its segment before the page: #GP, no page fault, no D or A bit; the same whether the page is in the TLB or not"""
        PT = 0x2101000; O = ['mov {S}[X], edx', 'mov {S}[X], dl', 'xchg {S}[X], edx', 'lock inc dword {S}[X]', 'cmpxchg8b {S}[X]', 'cmpxchg {S}[X], edx', 'xadd {S}[X], edx', 'bts dword {S}[X], 3', 'btc {S}[X], edx', 'shld {S}[X], edx, 4', 'rol dword {S}[X], 1', 'neg byte {S}[X]', 'dec word {S}[X]'] + [x + ' dword {S}[X], 5' for x in ('add', 'or', 'adc', 'sbb', 'and', 'sub', 'xor')]
        for o in O:
            for seg, S in (('cs', 'cs:'), ('ds', '')):                                                                                       # a code segment that may be read, a data segment that may not be written
                for a in (0x100, 0xFFE) if not o.startswith(('neg', 'mov {S}[X], dl')) else (0x100, 0xFFF):
                    for p in (7, 5, 6, 3):
                        for warm in (0, 1):
                            if warm and p in (6, 3): continue
                            if not s.a.full and zlib.crc32(f'{o} {seg} {a} {p} {warm}'.encode()) % 3: continue
                            c = f'mov eax, {S}[{0x30000 + a & ~3}]\n' * warm + 'mov eax, 1\nmov edx, 0x25\n' + ('@:\n' + o).replace('{S}', S).replace('X', f'0x{0x30000 + a:x}').replace('@', 'here'); code = asm(c); at = 0x10000 + len(asm(c[:c.index('here:')]))
                            z = s.t.run(code, cpl=3, cr0=0x80010011, cr3=0x2100000, mem=s.flat() | {PT + 4 * v: v << 12 | p for v in (0x30, 0x31)}, segs={'ds': (0x33, 0, 0xFFFFF, 0x1FE0)} if seg == 'ds' else {}, chk=[PT + 4 * v for v in (0x30, 0x31)])
                            z['bits'] = z['mem'].hex(); want = {7: 0x07, 5: 5, 6: 6, 3: 3}[p]; acc = lambda v: want | 0x20 * (warm and (v == 0x30)); s.check(f'order {o} {S or "read-only ds"} at {a:x}, page {p}, {"warm" if warm else "cold"}', z, vec=13, err=0, f5=at, bits=bytes([acc(0x30), acc(0x31)]).hex())

    def flat(s):
        PD, PT = 0x2100000, 0x2101000; return {PD: PT | 7, PD + 32: PT + 0x1007, **{PT + 4 * i: i << 12 | 7 for i in range(0x90)}, **{PT + 0x1000 + 4 * i: 0x2000 + i << 12 | 7 for i in range(0x110)}}

    def limits(s):
        o = s.t.run(b'\x0F\x0B', idt={6: 0, 8: 0, 13: 0}); s.n += 1; s.report('limits an exception that cannot be delivered', [f'end: {o["end"]}'] * (o['end'] != 'stopped by an exception'))
        o = s.t.run(asm('pushfd\nor dword [esp], 0x100\npopfd\nmov esi, 0x30000\nmov edi, 0x30100\nmov ecx, 3\nrep movsd'), idt={1: SYS >> 16 << 48 | 0x8E00 << 32 | 0x10 << 16 | 0x3000}, mem={SYS + 0x3000: b'\x81\xF9\x02\x00\x00\x00\x74\x01\xCF\x8B\x5C\x24\x08\xF4'}); s.check('limits RF of a single step inside REP', o, vec=1, ecx=2, ebx=0x10102)
        s.check('limits ARPL on an absent page', s.t.run(asm('arpl [0x30010], ax'), cpl=3, cr0=0x80010011, cr3=0x2100000, regs=dict(eax=2), mem=s.flat() | {0x2101000 + 4 * 0x30: 0}), vec=14, err=6)
        r = s.t.run; s.check('limits CR0 NW = 1, CD = 0', r(asm('mov eax, 0x20000011\nmov cr0, eax')), vec=13); s.check('limits CR4 bit 31', r(asm('mov eax, 0x80000000\nmov cr4, eax')), vec=13)
        s.check('limits DR4 is DR6', r(asm('mov eax, 1\nmov dr6, eax\nmov ebx, dr4\nand ebx, 1')), ebx=1); s.check('limits DR5, DE = 1', r(asm('mov eax, 8\nmov cr4, eax\nmov eax, dr5')), vec=6)
        for c in ('ffree st0', 'fninit', 'emms'): s.check(f'limits FXAM behind {c}', r(asm(f'fninit\nfld1\n{c}\nfxam\nfnstsw ax\nand eax, 0x4500')), eax=0x4100)
        for c, w in (('fldz', 0x4000), ('fld1', 0x400), ('fld1\nfchs', 0x400)): s.check(f'limit-free FXAM of {c}', r(asm(f'fninit\n{c}\nfxam\nfnstsw ax\nand eax, 0x4500')), eax=w)
        for t, v in ((0x9120, 13), (0x9320, None)):                                                                                       # (CMPXCHG8B writes also when the values differ)
            for e in (0, 1): o = r(asm('cmpxchg8b [0x100]'), segs=dict(ds=(0x3B, 0x30000, 0xFFF, 0x1FA0 if v else 0x3FA0)), mem={0x30100: 5, 0x30104: 6}, regs=dict(eax=4 + e, edx=6, ebx=1, ecx=2)); s.check(f'limit-free CMPXCHG8B, {"read-only" if v else "writable"} segment, equal {e}', o, vec=v, eax=4 + e if v else 5)

    def ends(s):
        r = s.t.run; warm = 'mov edx, 0x30000\n.l: movzx eax, byte [edx]\nadd edx, 32\ncmp edx, 0x31000\njb .l\n'; stop = {6: 0, 8: 0, 13: 0}
        for op in ('outsb', 'outsw', 'insb'):
            for w in ('', warm):
                for n in (16, 512) + (2048,) * (op == 'outsb'):                                                                              # (nothing retires for thousands of clocks when the data are in the cache)
                    for end in ('hlt', 'ud2', 'stop', 'jmp $'):
                        c = asm(f'{w}mov eax, 0x111\nmov edx, 0x160\nmov ecx, {n}\nmov esi, 0x30000\nmov edi, 0x38000\nrep {op}\nmov eax, 0x12345\n{dict(hlt="", stop="ud2").get(end, end)}'); o = r(c, maxc=30000, idt=stop if end == 'stop' else {})
                        o['at'] = o['end']; s.n += 1; e = [f'{k} {o[k]} want {v}' for k, v in dict(at={'hlt': 'HLT', 'ud2': 'HLT', 'stop': 'stopped by an exception', 'jmp $': 'out of time'}[end], eax=0x12345, ecx=0).items() if o[k] != v]
                        e += [f'eip {o["eip"]:x}'] * (end == 'hlt' and o['eip'] != 0x10000 + len(c)) + [f'vec {o["vec"]}'] * (o['vec'] != {'ud2': 6}.get(end) and end != 'stop'); s.report(f'ends REP {op.upper()} of {n}, {"warm" if w else "cold"}, then {end}', e)
        s.check('ends HLT with TF = 1', r(b'', fl=0x102), vec=1, eip=SYS + 0x801)
        for n, c, i, v, q in (('#GP', 'mov ss, ax', {}, 13, 0), ('#GP, then #GP', 'mov ss, ax', {13: 0}, 8, 0), ('#DE', 'div ebx', {}, 0, 0), ('#DE, then #GP', 'div ebx', {0: 0}, 8, 0), ('#UD, then #GP', 'ud2', {6: 0}, 13, 0x33)):
            o = r(asm(c), idt=i); s.check(f'ends {n}', o, vec=v, err=q, eip=SYS + 0x800 + v)
        for n, c, v in (('#UD', 'ud2', 6), ('#GP(1230)', 'mov ss, dx', 13), ('#DE', 'div ebx', 0), ('INT 2', 'int 2', 2)):                        # the page with the gate is absent
            gate = lambda i: (SYS >> 16) << 48 | 0x8E00 << 32 | 0x10 << 16 | 0x800 + i; o = r(asm('lidt [0x25000]\n' + c), cr0=0x80010011, cr3=0x2100000, regs=dict(edx=0x1230), mem=s.flat() | {0x25000: struct.pack('<HI', 0x7FF, 0x31000 - 112), 0x2101000 + 4 * 0x30: 0x30006, 0x31000 - 112 + 8 * v: struct.pack('<Q', gate(v)), 0x31000: struct.pack('<Q', gate(14))})
            s.check(f'ends {n}, then #PF at its gate', o, vec=14, err=0, eip=SYS + 0x80E)
        S = {x: (0, 0, 0xFFFF, 0xB900 if x == 'cs' else 0x3900) for x in SEG}; M = {4 * v: 0x1800 + v for v in (8, 13, 48)} | {0x1800 + v: b'\xF4' for v in (8, 13, 48)}
        for l, v, q in ((1023, 48, 0), (195, 48, 0), (194, 13, 0x182), (55, 13, 0x182), (54, 8, 0), (35, 8, 0), (34, None, 0)):                 # real mode: the table ends before the vector
            o = r(asm(f'lidt [d]\nint 0x30\nhlt\nd: dw {l}\ndd 0', 16, 0x1000), eip=0x1000, cr0=0x10, segs=S, regs=dict(esp=0x7000), mem=M); w = dict(vec=None if v == 48 else v, eip=0x1800 + (v or 0))
            if v is None: s.n += 1; s.report(f'ends real mode, table of {l + 1} bytes', [f'end: {o["end"]}'] * (o['end'] != 'stopped by an exception'))
            else: s.check(f'ends real mode, table of {l + 1} bytes', o, **w, **(dict(err=q) if v != 48 else {}))

    def alias(s):
        PD, PT = 0x2100000, 0x2101000; V = {0x50: 0x30, 0x51: 0x31, 0x5F: 0x30, 0x60: 0x31, 0x61: 0x30, 0x62: 0x31, 0x70: 0x30, 0x71: 0x30}; M = {PD: PT | 7, PD + 32: PT + 0x1007, **{PT + 4 * i: V.get(i, i) << 12 | 7 for i in range(0x90)}, **{PT + 0x1000 + 4 * i: 0x2000 + i << 12 | 7 for i in range(0x110)}}
        P = lambda a: V.get(a >> 12, a >> 12) << 12 | a & 0xFFF
        data = random.Random(5).randbytes(0x2000); lo, hi = 0xF40, 0x10C0; chk = [D + i for i in range(lo, hi)] + [D + i for i in range(0xC0)] + [D + 0x1F40 + i for i in range(0xC0)]

        def copy(m, src, dst, k, n, df):                                                                                                 # as the manual says it: one element after the other
            for _ in range(n):
                for i, b in enumerate([m[P(src + i)] for i in range(k)]): m[P(dst + i)] = b
                src += -k if df else k; dst += -k if df else k
            return src & 0xFFFFFFFF, dst & 0xFFFFFFFF

        def run(name, c, m, want):
            o = s.t.run(asm(c), cr0=0x80010011, cr3=PD, fl=2, mem=M | {D: data}, chk=chk); e = [] if o['ok'] and o['vec'] is None else [f'no clean end, vector {o["vec"]}']; s.n += 1
            bad = [f'{a:x}: {g:02x} want {m[a]:02x}' for a, g in zip(chk, o['mem']) if g != m[a]]; s.report(name, e + [f'{r} {o[r]:x} want {v:x}' for r, v in want.items() if o[r] != v] + bad[:3])

        fresh = lambda: {D + i: b for i, b in enumerate(data)}; far = (0x30F80, 0x30FF0); W = (range(-20, 21) if s.a.full else (-17, -16, -15, -12, -8, -4, -1, 0, 1, 2, 4, 7, 8, 12, 15, 16, 17))
        for src in far:                                                                                                                      # inside one page, and across two that are not neighbours in memory
            for b in (0x30000, 0x50000, 0x60000, 0x70000):
                for x in W:
                    for n in (3, 4, 5, 8, 13):
                        for df in (0, 1):
                            if (x + n + df + (src >> 4)) % 3 and not s.a.full: continue
                            q = src + 4 * n * df; o = q - 0x30000; t = b + (o ^ 0x1000 if b == 0x60000 else o) + x; m = fresh(); e = copy(m, q, t, 4, n, df); run(f'alias REP MOVSD {q:x} to {t:x}, {n}, DF={df}', f'mov esi, {q}\nmov edi, {t}\nmov ecx, {n}\n{"std" if df else "cld"}\nrep movsd\ncld', m, dict(esi=e[0], edi=e[1], ecx=0))
        for seed in range(1500 if s.a.full else 60):
            r = random.Random(seed); m = fresh(); R = dict(eax=0, ebx=0, edx=0, ebp=0); c = ['fninit']; mid = r.choice((0xFA0, 0xFF0, 0xFFC, 0x1030)); lo8 = dict(eax='al', ebx='bl', edx='dl'); w16 = dict(eax='ax', ebx='bx', edx='dx', ebp='bp')
            def at(): o = mid + r.randrange(-20, 24); v = r.choice((0x30, 0x50, 0x60, 0x70)); return (v << 12) + (o ^ 0x1000 if v == 0x60 else o)
            get = lambda a, k: int.from_bytes(bytes(m[P(a + i)] for i in range(k)), 'little')
            def put(a, v, k):
                for i in range(k): m[P(a + i)] = v >> 8 * i & 255
            for _ in range(40):
                a, b, g, op = at(), at(), r.choice(list(R)), r.randrange(11); k = r.choice((1, 2, 4)) if g != 'ebp' else r.choice((2, 4)); n = {1: lo8.get(g), 2: w16[g], 4: g}[k]; F = (1 << 8 * k) - 1
                if op < 3: c.append(f'mov [{a}], {n}'); put(a, R[g] & F, k)
                elif op < 6: c.append(f'mov {n}, [{a}]'); R[g] = R[g] & ~F | get(a, k)
                elif op == 6: v = r.getrandbits(32); c.append(f'mov {g}, {v}'); R[g] = v
                elif op == 7: c.append(f'add [{a}], {n}'); put(a, get(a, k) + R[g] & F, k)
                elif op == 8: c.append(f'fild qword [{a}]\nfistp qword [{b}]'); put(b, get(a, 8), 8)
                elif op == 9: c.append(f'movq mm1, [{a}]\nmovq [{b}], mm1\nemms'); put(b, get(a, 8), 8)
                else: n, df = r.randrange(10), r.randrange(2); c.append(f'mov esi, {a}\nmov edi, {b}\nmov ecx, {n}\n{"std" if df else "cld"}\nrep movs{"b w d"[k // 2 * 2]}'); copy(m, a, b, k, n, df)
            run(f'alias random program {seed}', '\n'.join(c + ['cld']), m, R)


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('--tb', default=ROOT + '/sim/tb_k62'); ap.add_argument('--only', default=''); ap.add_argument('--full', action='store_true'); ap.add_argument('--open', action='store_true'); a = ap.parse_args(); s = Suite(a)
    for g in ('lock', 'length', 'tasks', 'gates', 'strings', 'stack', 'flags', 'priv', 'debug', 'x87', 'smc', 'ud', 'restart', 'whole', 'order', 'rf', 'limits', 'ends', 'alias'):
        if not a.only or re.search(a.only, g): n, b = s.n, s.bad; getattr(s, g)(); print(f'{g}: {s.n - n} cases, {s.bad - b} wrong', flush=True)
    for k, L in s.opened.items(): print(f'open defect ({len(L)} cases): {k}')
    print(f'=== system side of the instruction set: {s.n - s.bad - sum(map(len, s.opened.values()))}/{s.n} right, {sum(map(len, s.opened.values()))} open ==='); sys.exit(s.bad != 0)
