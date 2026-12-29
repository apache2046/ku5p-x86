#!/usr/bin/env python3
"""
Every integer instruction in real mode against results of a real 80386 (public set SingleStepTests/80386: registers, flags and memory before and after one
instruction, with all operand / address size prefixes, segment overrides, LOCK, REP, accesses across offset FFFFh, exceptions through the vector table).

  python3 sim/silicon386.py DIR_WITH_MOO_FILES [DIR ...] [--per-file 60] [--only REGEX] [--skip N] [--jobs 3] [--tb sim/tb_k62] [--open] [-v]

  --mode v86 | pm16 | pm32 | pm32r3: the same results are valid for other modes, too (instructions without an exception): V86 mode with IOPL 3, a 16-bit code
  segment of protected mode, a 32-bit code segment (the prefixes 66h and 67h are exchanged for no prefix and the other way round; 16-bit stack), also in ring 3.
  --mode limit: 32-bit code in ring 3, the segment of the memory operand ends exactly behind the operand, or one byte earlier (exception 13 or 12, nothing changed);
  the same with an expand-down segment.

Every case is one of these, and they are counted: exact; with other undefined bits (flags that Intel leaves undefined, the result of a 16-bit SHLD / SHRD by more than 16); exempted; wrong.
Exempted is only what known() describes, bit by bit: KNOWN (a P6 differs from the 80386: the core has to do what a P6 does) and OPEN (defects that are not repaired yet; --open counts them as wrong).
In real mode the exception that the simulator reports (seen or not, vector, error code) is compared, too, not only the frame and the handler. Not for INT n, INT3, INTO: they are no faults.
Exit code: 0 nothing is wrong, or SKIPPED because there are no reference files; 1 something is wrong; 2 nothing has been judged (no case applies, the simulator cannot be started).
"""
import argparse, collections, concurrent.futures as cf, glob, gzip, os, re, struct, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REGS = ['cr0', 'cr3', 'eax', 'ebx', 'ecx', 'edx', 'esi', 'edi', 'ebp', 'esp', 'cs', 'ds', 'es', 'fs', 'gs', 'ss', 'eip', 'eflags', 'dr6', 'dr7']
GPR, SEG = ['eax', 'ecx', 'edx', 'ebx', 'esp', 'ebp', 'esi', 'edi'], ['es', 'cs', 'ss', 'ds', 'fs', 'gs']
CF, PF, AF, ZF, SF, OF = 1, 4, 16, 64, 128, 0x800


def chunks(b, i, e):
    while i + 8 <= e:
        l = struct.unpack_from('<I', b, i + 4)[0]; yield b[i:i + 4], i + 8, i + 8 + l; i += 8 + l


def state(b, i, e):
    r, m = {}, {}
    for t, x, y in chunks(b, i, e):
        if t == b'RG32':
            k = struct.unpack_from('<I', b, x)[0]; x += 4
            for n, name in enumerate(REGS):
                if k >> n & 1: r[name] = struct.unpack_from('<I', b, x)[0]; x += 4
        elif t == b'RAM ':
            n = struct.unpack_from('<I', b, x)[0]
            for j in range(n): a, v = struct.unpack_from('<IB', b, x + 4 + 5 * j); m[a] = v
    return r, m


def tests(path, skip, n):
    b = gzip.open(path).read(); k = 0
    for t, i, e in chunks(b, 0, len(b)):
        if t != b'TEST': continue
        k += 1
        if k <= skip: continue
        if k > skip + n: break
        T = dict(idx=struct.unpack_from('<I', b, i)[0])
        for t2, x, y in chunks(b, i + 4, e):
            if t2 == b'NAME': T['name'] = b[x + 4:y].decode('latin1')
            elif t2 == b'BYTS': T['bytes'] = b[x + 4:y]
            elif t2 == b'INIT':
                T['init'] = state(b, x, y)
                for t3, u, v in chunks(b, x, y):
                    if t3 == b'EA32': T['ea'] = struct.unpack_from('<I', b, u + 11)[0]
            elif t2 == b'FINA': T['final'] = state(b, x, y)
            elif t2 == b'EXCP': T['exc'] = b[x], struct.unpack_from('<I', b, x + 1)[0]
        yield T


SYS = 0x2000000                                                                    # tables, handler and ring 0 stack of the other modes: above everything the tests use
SEGLOAD = {0x07, 0x17, 0x1F, 0x8E, 0xC4, 0xC5, 0xFA1, 0xFA9, 0xFB2, 0xFB4, 0xFB5, 0x9A, 0xCA, 0xCB, 0xCF, 0xEA, 0x9D, 0xF06, 0xCC, 0xCD, 0xCE}
RELATIVE = set(range(0x70, 0x80)) | set(range(0xF80, 0xF90)) | {0xE0, 0xE1, 0xE2, 0xE3, 0xE9, 0xEB}
KNOWN = {'popad': 'POPAD: the 80386 loads the upper half of ESP from the stack, a P6 does not', 'sib': 'SIB byte with a scale but no index: the 80386 scales the base, a P6 does not'}
OPEN = {'far_return': 'RETF, IRET (32 bits) to an offset above FFFFh: exception 13 comes at the target, not at the return', 'pop_segment': 'POP of a segment register (32 bits) reads 4 bytes, the 80386 reads 2: exception 12 at the end of the stack'}


def operand(T):
    """(segment, offset, bytes) of the memory operand, None if there is none or it is not simple"""
    p, op, m = decode(T['bytes']); w = 4 if 0x66 in p else 2; g = m >> 3 & 7; q = re.search(r'\[([c-gs]s):', T['name'])
    if 'ea' not in T or not q or modrm(op) and m >= 0xC0: return None
    n = {**{x: (w if x & 1 else 1) for b in range(0, 0x40, 8) for x in range(b, b + 4)}, 0x62: 2 * w, 0x69: w, 0x6B: w, 0x80: 1, 0x81: w, 0x82: 1, 0x83: w, 0x84: 1, 0x85: w, 0x86: 1, 0x87: w, 0x88: 1, 0x89: w, 0x8A: 1, 0x8B: w, 0x8F: w, 0xA0: 1, 0xA1: w, 0xA2: 1, 0xA3: w,
         0xC0: 1, 0xC1: w, 0xC6: 1, 0xC7: w, 0xD0: 1, 0xD1: w, 0xD2: 1, 0xD3: w, 0xD7: 1, 0xF6: 1, 0xF7: w, 0xFE: 1, 0xFF: w, **{x: 1 for x in range(0xF90, 0xFA0)}, 0xFBA: w, 0xFA4: w, 0xFA5: w, 0xFAC: w, 0xFAD: w, 0xFAF: w, 0xFB6: 1, 0xFBE: 1, 0xFB7: 2, 0xFBF: 2, 0xFBC: w, 0xFBD: w}.get(op)
    if n is None or op == 0xFF and g in (3, 5) or q[1] == 'ss' and (op == 0x8F or op == 0xFF and g in (2, 6)): return None
    return q[1], T['ea'], n


def other_mode(T, mode, K=None, lim=None):
    """the test for another mode: (input line, addresses to compare, offset of the HLT behind it) or None. K: what known() says; its memory is there, too"""
    r, m = (K or T)['init']; f, mf = T['final']; want = {**r, **f}; p, op, mrm = decode(T['bytes']); b = T['bytes'][:-1]; e = want['eip'] - 1; g = mrm >> 3 & 7; seq = e == r['eip'] + len(b); mf = {**mf, **(K['final'][1] if K and 'exc' not in K else {})}
    faulted = not seq and op not in RELATIVE | {0xC2, 0xC3, 0xE8, 0xE9, 0xEA, 0xEB, 0xCA, 0xCB, 0xCF, 0x9A, 0xFF, 0xCD, 0xCC, 0xCE}
    if faulted or 0xF0 in p and not seq or (op == 0xFF and g in ((3, 5) if mode[:2] == 'pm' else ())): return None
    if not seq and (want['esp'] - r['esp']) & 0xFFFF == 0xFFFA and op not in (0x9A,): return None                     # (an exception of a transfer)
    if mode == 'v86' and op in (0xCC, 0xCD, 0xCE, 0xF06): return None
    if mode[:2] == 'pm' and (op in SEGLOAD | {0x06, 0x0E, 0x16, 0x1E, 0xFA0, 0xFA8, 0x8C} or [x for x in p if x in (0x26, 0x2E, 0x36, 0x3E, 0x64, 0x65)][-1:] == [0x2E]): return None      # (other selectors; writes through CS)
    if mode[:4] == 'pm32':
        if op in (0xE8,) or op == 0xFF and g in (2, 3): return None                                                  # (they push the address of the next instruction)
        q = [x for x in p if x not in (0x66, 0x67)] + [x for x in (0x66, 0x67) if x not in p]; n = bytes(q) + b[len(p):]; d = len(n) - len(b)
        if len(n) > 15 or r['eip'] + len(n) > 0xFFFF: return None
        if op in RELATIVE and not seq: e = e + d & (0xFFFFFFFF if 0x66 in p else 0xFFFF)
        elif seq: e += d
        if e > 0xFFFF: return None
        b = n
    cb = (r['cs'] & 0xFFFF) << 4; code = {cb + r['eip'] + i: x for i, x in enumerate(b)}; ce = ((want['cs'] & 0xFFFF) << 4) + e; old = {cb + r['eip'] + i for i in range(len(T['bytes']))}
    data = {a: v for a, v in m.items() if a not in old and a not in T['prefetch']}
    if any(a in code or a == ce for a in data if a in mf or not T['prefetch']) or ce in code or any(a in code or a == ce for a in mf): return None
    mem = {**{a: v for a, v in m.items() if a not in old}, **code, ce: 0xF4}; ring = 0 if mode in ('pm16', 'pm32') else 3; H = lambda *a: ' '.join(f'{x & 0xFFFFFFFF:x}' for x in a)
    put = lambda a, v, n: mem.update({a + i: v >> 8 * i & 0xFF for i in range(n)})
    put(SYS + 0x10, 0x00CF9A000000FFFF, 8); put(SYS + 0x18, 0x00CF92000000FFFF, 8)                                     # GDT: 10h code, 18h data (ring 0)
    for v in range(32): put(SYS + 0x100 + 8 * v, (SYS >> 16 << 48) | 0x8E00 << 32 | 0x10 << 16 | 0x800 + v, 8); mem[SYS + 0x800 + v] = 0xF4
    put(SYS + 0x4004, SYS + 0x2000, 4); put(SYS + 0x4008, 0x18, 4); put(SYS + 0x4066, 0x68, 2)      # TSS; the I/O permission map behind it is empty: every port is allowed
    fl = r['eflags'] & 0xFFFF & ~0x7000 | 0x3002 | (0x20000 if mode == 'v86' else 0)
    chk = sorted(mf); fr = [SYS + 0x2000 - 40 + i for i in range(40)]
    s = ['CASE', H(r['eip'], 0x11, 0, fl), H(*[r[x] for x in GPR]), H(SYS, 0xFF, SYS + 0x100, 0xFF), '0 0 0 0', H(0x28, SYS + 0x4000, 0x2FFF, 0xB100)]                    # (flags: type 15:12, S 11, DPL 10:9, P 8, D 7, G 6, A 5)
    for x in SEG:
        v = r[x] & 0xFFFF; s.append(H(v if mode == 'v86' else 0x40 | ring, v << 4, lim[1] if lim and x == lim[0] else 0xFFFF, (0xB920 if x == 'cs' else 0x7920 if lim and x == lim[0] and lim[2] else 0x3920) | ring << 9 | (0x80 if mode[:4] == 'pm32' and x == 'cs' else 0)))
    s.append(f'{len(mem)} {len(chk) + 40} 60000'); return ' '.join(s) + '\n' + ' '.join(f'{a:x} {v:x}' for a, v in mem.items()) + '\n' + ' '.join(f'{a:x}' for a in chk + fr) + '\n', chk, e


def frame(T):
    """real mode: the 6 bytes at the top of the stack at the end (after an exception: IP, CS, flags)"""
    w = {**T['init'][0], **T['final'][0]}; return [((w['ss'] & 0xFFFF) << 4) + (w['esp'] + i & 0xFFFF) for i in range(6)]


def known(T):
    """What the core is known to do instead of what the 80386 did: the same record with the other end, to be compared as exactly as the record itself ('as': the name in KNOWN or OPEN).
    None: nothing; a text: why this record says nothing about a P6"""
    p, op, m = decode(T['bytes']); r, m0 = T['init']; f, mf = T['final']; o32 = 0x66 in p; vec = T['exc'][0] if 'exc' in T else None; sp, up, ss = r['esp'] & 0xFFFF, r['esp'] & 0xFFFF0000, (r['ss'] & 0xFFFF) << 4
    def pop(o, n): return sum(m0.get(ss + (sp + o + i & 0xFFFF), 0) << 8 * i for i in range(n))
    def fault(name, vec, s, ip, cs, fl, regs, add={}):                              # an exception with the stack pointer s
        K = dict(T, init=(r, {**m0, **add}), final=({**regs, 'esp': up | s - 6 & 0xFFFF, 'eflags': fl & ~0x300}, {}), **{'as': name}); a = frame(K); K['exc'] = vec, a[4]; K['final'][1].update(zip(a, struct.pack('<3H', ip & 0xFFFF, cs & 0xFFFF, fl & 0x7FD5 | 2))); return K
    if op == 0x61 and o32 and vec is None: e = up | sp + 32 & 0xFFFF; return dict(T, final=({**f, 'esp': e}, mf), **{'as': 'popad'}) if e != f.get('esp', r['esp']) else None
    if op in (0xCA, 0xCB, 0xCF) and o32 and vec == 13 and pop(0, 4) > 0xFFFF: return fault('far_return', 13, sp + (12 if op == 0xCF else 8 + (op == 0xCA) * int.from_bytes(T['bytes'][-3:-1], 'little')), pop(0, 4), pop(4, 2), pop(8, 4) if op == 0xCF else r['eflags'], f)
    if op in (0x07, 0x17, 0x1F, 0xFA1, 0xFA9) and o32 and vec is None and sp in (0xFFFD, 0xFFFE):
        h = next(a for a in range(0x500, 0x1000, 16) if a not in m0 and a not in mf); return fault('pop_segment', 12, sp, r['eip'], r['cs'], r['eflags'], {'cs': h >> 4, 'eip': 1}, dict(zip(range(0x30, 0x34), struct.pack('<2H', 0, h >> 4))))      # (the record has no handler)
    s = T['bytes'][len(p) + (op > 255) + 2] if 0x67 in p and modrm(op) and m < 0xC0 and m & 7 == 4 else 0
    if not s >> 6 or s >> 3 & 7 != 4 or s & 7 == 5 and m < 0x40 or vec == 6: return None                              # (no base, nothing to scale; exception 6: no access)
    ea = T['ea']; T['ea'] = e = ea + r[GPR[s & 7]] * ((1 << (s >> 6)) - 1) & 0xFFFFFFFF                                 # (the record has the address of a P6)
    if op == 0x8D: g = GPR[m >> 3 & 7]; return dict(T, ea=ea, final=({**f, g: ea if o32 else r[g] & 0xFFFF0000 | ea & 0xFFFF}, mf), **{'as': 'sib'})
    o = operand(T)
    if not o or op == 0x8F and s & 7 == 4 or vec is not None or max(e, ea) + o[2] > 0x10000: return 'sib, another operand'      # (POP: the new ESP counts)
    b = (r[o[0]] & 0xFFFF) << 4; N = {b + e + i: b + ea + i for i in range(o[2])}                                       # the operand at the address of a P6, other bytes at the old one
    if any(a in m0 or a in mf for a in N.values()): return 'sib, the place is in use'
    return dict(T, ea=ea, init=(r, {**m0, **{n: m0.get(a, 0) for a, n in N.items()}, **{a: m0.get(a, 0) ^ 0xFF for a in N}}), final=(f, {N.get(a, a): v for a, v in mf.items()}), **{'as': 'sib'})


def ended(q):
    """how a run ended that did not come to the HLT; '': it did"""
    if not q or q[0] != 'RES': return 'no answer' + ' '.join([''] + q)[:200]
    return '' if q[1] == '1' else ('stops at an exception' if q[1] == '2' else 'hangs') + (f' (exception {int(q[3], 16)})' if q[2] == '1' else '')


def refused(T, line, chk, vec, v86=False):
    """V86 mode, ring 3: the instruction has to raise this exception with the error code 0 and to change nothing; what is wrong with it"""
    q = line.split(); r, m0 = T['init']
    if ended(q): return ended(q)
    ram = [int(x, 16) for x in q[49:]]; fr = struct.unpack('<10I', bytes(ram[-40:])); x = fr if v86 else fr[4:]; g = dict(zip(GPR, (int(v, 16) for v in q[7:15]))); g['esp'] = x[4]; sel = dict(zip(SEG, (int(v, 16) for v in q[17:41:4])), cs=x[2], ss=x[5], **(dict(zip(('es', 'ds', 'fs', 'gs'), x[6:])) if v86 else {}))
    if q[2:5] != ['1', f'{vec:x}', '0'] or x[0] or x[1] != r['eip'] or int(q[11], 16) != SYS + 0x2000 - 4 * len(x): return f'no exception {vec}: fault {q[2]} vector {q[3]} error {q[4]}, frame {" ".join(f"{v:x}" for v in x)}'
    return ' '.join([f'{v} {g[v]:x} was {r[v]:x}' for v in GPR if g[v] != r[v]] + [f'{v} {sel[v] & 0xFFFF:x} was {w:x}' for v in SEG for w in [r[v] & 0xFFFF if v86 else 0x43] if sel[v] & 0xFFFF != w] + ([f'flags {x[3]:x} was {r["eflags"] & 0xED5:x}'] if (x[3] ^ r['eflags']) & 0xED5 else []) + [f'[{a:x}] changed' for a, v in zip(chk, ram) if v != m0.get(a, 0)])


def check_other(T, line, chk, e, mode):
    """(what is wrong, undefined bits that differ)"""
    q = line.split(); v86 = mode == 'v86'; ring = 3 if mode in ('v86', 'pm32r3') else 0; r, m0 = T['init']; f, mf = T['final']; want = {**r, **f}
    if ended(q): return ended(q), 0
    if 'exc' in T: return refused(T, line, chk, T['exc'][0], v86), 0
    ram = bytes(int(x, 16) for x in q[49:49 + len(chk) + 40]); f = struct.unpack('<10I', ram[len(chk):]); got = dict(zip(['eip', 'eflags'] + GPR, (int(x, 16) for x in q[5:15])))
    for i, g in enumerate(SEG): got[g] = int(q[17 + 4 * i], 16); want[g] = want[g] & 0xFFFF if v86 else 0x40 | ring
    if ring:                                                                       # HLT raised exception 13; the frame on the ring 0 stack: error, eip, cs, eflags, esp, ss (es, ds, fs, gs)
        x = f if v86 else f[4:]
        if q[2:5] != ['1', 'd', '0'] or x[0] or got['esp'] != SYS + 0x2000 - (40 if v86 else 24): return f'exception {int(q[3], 16)} at eip {got["eip"]:x}, frame {" ".join(f"{v:x}" for v in f)}, want 13 at the HLT', 0
        got.update(eip=x[1], eflags=x[3], esp=x[4]); got.update(cs=x[2] & 0xFFFF, ss=x[5] & 0xFFFF)
        if v86: got.update(es=f[6], ds=f[7], fs=f[8], gs=f[9])
    elif q[2] != '0': return f'exception {int(q[3], 16)}, want none', 0
    want['eip'] = e + 1
    if decode(T['bytes'])[1] == 0x9C: a = frame(T)[1]; mf = {**mf, a: mf[a] & 0x8F | 0x30}                            # (PUSHF: IOPL 3 and NT 0 are those of the mode)
    return compare(T, got, want, {a: mf.get(a, m0.get(a, 0)) for a in chk}, ram, 0xED5)


def compare(T, got, want, mem, ram, mask):
    """registers, segment registers, flags (mask), memory {address: value}, against what was found: (what is wrong, undefined bits that differ; bit 16: an undefined result)"""
    U, dest = undefined(T); bad = []; und = 0; fl = dict(zip(frame(T)[4:], (0, 8))) if 'exc' in T else {}
    if got['eip'] != want['eip'] - 1 & 0xFFFFFFFF: bad.append(f"eip {got['eip']:x} want {want['eip'] - 1:x}")
    for g in GPR:
        if got[g] != want[g]:
            if g in dest and not (got[g] ^ want[g]) >> 16: und |= 0x10000
            else: bad.append(f'{g} {got[g]:x} want {want[g]:x}')
    for g in SEG:
        if (got[g] ^ want[g]) & 0xFFFF: bad.append(f'{g} {got[g]:x} want {want[g] & 0xFFFF:x}')
    d = (got['eflags'] ^ want['eflags']) & mask; und |= d & U
    if d & ~U: bad.append(f"flags {got['eflags'] & mask:x} want {want['eflags'] & mask:x} (differ {d & ~U:x})")
    for (a, w), v in zip(mem.items(), ram):
        if v == w: continue
        if a in dest: und |= 0x10000
        elif a in fl and not (v ^ w) << fl[a] & ~U: und |= (v ^ w) << fl[a]                                            # (undefined flags in the frame of an exception)
        else: bad.append(f'[{a:x}] {v:02x} want {w:02x}')
    return ' '.join(bad), und


def case(T, K=None):
    """the input line and the addresses to compare; None: the place of the HLT that ends the program is used by something else"""
    r, m = (K or T)['init']; m = dict(m); H = lambda *a: ' '.join(f'{x & 0xFFFFFFFF:x}' for x in a); chk = sorted(set(T['final'][1]) | set(K['final'][1] if K else ()))
    for t in (T, K) if K else (T,):
        f = {**r, **t['final'][0]}; hlt = ((f['cs'] & 0xFFFF) << 4) + f['eip'] - 1
        if t['final'][1].get(hlt, m.get(hlt, 0xF4)) != 0xF4: return None
        m[hlt] = 0xF4
    s = ['CASE', H(r['eip'], 0x10, 0, (r['eflags'] & 0xFFFF) | 2), H(*[r[g] for g in GPR]), H(0, 0xFFFF, 0, 0x3FF), '0 0 0 0', '0 0 0 0']
    for g in SEG: s.append(H(r[g] & 0xFFFF, (r[g] & 0xFFFF) << 4, 0xFFFF, 0xB920 if g == 'cs' else 0x3920))
    s.append(f'{len(m)} {len(chk)} 60000')
    return ' '.join(s) + '\n' + ''.join(x + '\n' for x in (' '.join(f'{a:x} {v:x}' for a, v in m.items()), ' '.join(f'{a:x}' for a in chk)) if x), chk


def decode(b):
    """prefixes, opcode, ModRM"""
    p = []; i = 0
    while i < len(b) - 1 and b[i] in (0x26, 0x2E, 0x36, 0x3E, 0x64, 0x65, 0x66, 0x67, 0xF0, 0xF2, 0xF3): p.append(b[i]); i += 1
    op = b[i]; i += 1
    if op == 0x0F: op = 0xF00 | b[i]; i += 1
    return p, op, b[i] if i < len(b) else 0


def prefetched(T):
    """bytes behind the instruction that the 80386 only fetched"""
    r, m = T['init']; a = ((r['cs'] & 0xFFFF) << 4) + r['eip'] + len(T['bytes']); s = set()
    while a in m and a not in T['final'][1] and len(s) < 20: s.add(a); a += 1
    return s


def modrm(op):
    o = op & 0xFF
    if op > 0xFF: return not (0x80 <= o < 0x90 or o in (0xA0, 0xA1, 0xA2, 0xA8, 0xA9, 0xAA, 6, 8, 9) or 0xC8 <= o < 0xD0)
    return o < 0x40 and o & 7 < 4 or o in (0x62, 0x63, 0x69, 0x6B, 0xC0, 0xC1, 0xC4, 0xC5, 0xC6, 0xC7, 0xF6, 0xF7, 0xFE, 0xFF) or 0x80 <= o < 0x90 or 0xD0 <= o < 0xD4 or 0xD8 <= o < 0xE0


def undefined(T):
    """(flags Intel leaves undefined for this instruction, registers and addresses whose contents are undefined)"""
    p, op, m = decode(T['bytes']); r, m0 = T['init']; w16 = 0x66 not in p; g = m >> 3 & 7
    if 'exc' in T and T['exc'][0] and all(T['final'][1].get(a, m0.get(a, 0)) == r['eip'] >> 8 * i & 0xFF for i, a in enumerate(frame(T)[:2])): return 0, ()          # it did not execute (exception 0: the flags are undefined, too; IP behind it: it did, the next one is beyond the limit)
    if op in (0xC0, 0xC1, 0xD0, 0xD1, 0xD2, 0xD3):
        w = 8 if op in (0xC0, 0xD0, 0xD2) else 16 if w16 else 32; n = {0xC0: T['bytes'][-2], 0xC1: T['bytes'][-2], 0xD0: 1, 0xD1: 1}.get(op, r['ecx'] & 0xFF) & 31
        if n == 0: return 0, ()
        if g < 4: return (0 if n == 1 else OF), ()
        return AF | (0 if n == 1 else OF) | (CF if n >= w and g != 7 else 0), ()
    if op in (0xFA4, 0xFA5, 0xFAC, 0xFAD):
        n = (r['ecx'] if op & 1 else T['bytes'][-2]) & 31
        if not w16 or n <= 16: return (0 if n == 0 else AF | (0 if n == 1 else OF)), ()
        if m >= 0xC0: return 0x8D5, (GPR[m & 7],)
        a = ((r[re.search(r'\[([c-gs]s):', T['name'])[1]] & 0xFFFF) << 4) + T['ea']; return 0x8D5, (a, a + 1)
    if op in (0xFA3, 0xFAB, 0xFB3, 0xFBB, 0xFBA): return OF | SF | AF | PF, ()
    if op in (0xFBC, 0xFBD): return CF | OF | SF | AF | PF, ()
    if op in (0xF6, 0xF7): return {0: AF, 1: AF, 4: SF | ZF | AF | PF, 5: SF | ZF | AF | PF, 6: 0x8D5, 7: 0x8D5}.get(g, 0), ()
    if op in (0x69, 0x6B, 0xFAF): return SF | ZF | AF | PF, ()
    if op in (0x27, 0x2F): return OF, ()
    if op in (0x37, 0x3F): return OF | SF | ZF | PF, ()
    if op in (0xD4, 0xD5): return OF | AF | CF, ()
    if op in (0x80, 0x81, 0x82, 0x83): return AF if g in (1, 4, 6) else 0, ()
    if op in (0x84, 0x85, 0xA8, 0xA9) or (op < 0x40 and op >> 3 & 7 in (1, 4, 6) and op & 7 < 6): return AF, ()
    return 0, ()


def check(T, line, chk):
    """real mode: (what is wrong, undefined bits that differ)"""
    q = line.split(); r, m0 = T['init']; f, mf = T['final']; p, op, _ = decode(T['bytes'])
    if ended(q): return ended(q), 0
    vec = T['exc'][0] if 'exc' in T and (op not in (0xCC, 0xCD, 0xCE) or 0xF0 in p) else None; want = ['0', '0', '0'] if vec is None else ['1', f'{vec:x}', '0']; got = dict(zip(['eip', 'eflags'] + GPR, (int(x, 16) for x in q[5:15])))
    for i, g in enumerate(SEG): got[g] = int(q[17 + 4 * i], 16)
    bad, und = compare(T, got, {**r, **f}, {a: mf.get(a, m0.get(a, 0)) for a in chk}, [int(x, 16) for x in q[49:49 + len(chk)]], 0x7FD5)
    return ' '.join(([f'exception reported: {" ".join(q[2:5])} want {" ".join(want)} (seen, vector, error code)'] if q[2:5] != want else []) + ([bad] if bad else [])), und


class NoSimulator(Exception): pass


class Simulator:
    """tb_k62 --pm-run. One that cannot be started, or ends without ever giving an answer, is no result (NoSimulator); one that ends later has failed in that case and is started again"""
    def __init__(s, tb): s.tb = tb; s.answers = 0; s.start()
    def start(s): s.err = tempfile.TemporaryFile('w+'); s.p = subprocess.Popen(['nice', '-n', '15', s.tb, '--pm-run'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=s.err, text=True, bufsize=1)

    def ask(s, x):
        try: s.p.stdin.write(x); s.p.stdin.flush(); a = s.p.stdout.readline()
        except OSError: a = ''
        if a: s.answers += 1; return a
        rc = s.p.wait(); s.err.seek(0); e = s.err.read().strip()[-300:].replace('\n', ' | ')
        if not s.answers and not re.search('%Error|%Fatal|Assertion', e): raise NoSimulator(f'cannot start the simulator {s.tb}, or it says nothing: {e} (exit code {rc})')
        s.start(); return f'(the simulator ended with the exit code {rc}: {e})'

    def quit(s):
        try: s.p.stdin.write('QUIT\n'); s.p.stdin.close()
        except OSError: pass
        s.p.wait()


def run(a):
    """one file: (name, [(number, instruction, bytes, what is wrong, undefined bits that differ, name in KNOWN or OPEN)], {why records were left out: how many})"""
    tb, path, skip, n, mode, opened = a; R = []; left = collections.Counter(); sim = Simulator(tb)
    for T in tests(path, skip, n):
        T['prefetch'] = prefetched(T); K = None if decode(T['bytes'])[1] == 0xF4 else known(T); o = None
        if isinstance(K, str): left[K] += 1; continue
        if mode == 'limit':
            o = None if K else operand(T)
            if not o or o[1] + o[2] > 0x10000 or not other_mode(T, 'pm32r3'): left['no simple memory operand, or not for this mode'] += 1; continue
            for t, l, down, ok in (('last byte at the limit', o[1] + o[2] - 1, 0, 1), ('one byte over the limit', o[1] + o[2] - 2, 0, 0), ('expand-down, first byte above the limit', o[1] - 1, 1, 1), ('expand-down, first byte at the limit', o[1], 1, 0)):
                if l < 0: continue
                x = other_mode(T, 'pm32r3', None, (o[0], l, down)); line = sim.ask(x[0]); bad, und = check_other(T, line, *x[1:], 'pm32r3') if ok else (refused(T, line, x[1], 12 if o[0] == 'ss' else 13), 0); R.append((T['idx'], T['name'] + ', ' + t, T['bytes'].hex(), bad, und, ''))
            continue
        if decode(T['bytes'])[1] != 0xF4: o = case(T, K) if mode == 'real' else other_mode(T, mode, K)
        if not o: left['not for this mode'] += 1; continue
        line = sim.ask(o[0]); look = lambda t: check(t, line, o[1]) if mode == 'real' else check_other(t, line, *o[1:], mode); p6 = K and K['as'] in KNOWN; bad, und = look(K if p6 else T); name = K['as'] if p6 and not bad else ''
        if bad and K and not p6 and not opened: b, u = look(K); bad, und, name = (f'{bad}; as {K["as"]} is known: {b}', und, '') if b else ('', u, K['as'])
        R.append((T['idx'], T['name'], T['bytes'].hex(), bad, und, name))
    sim.quit(); return os.path.basename(path).split('.MOO')[0], R, left


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('dir', nargs='+'); ap.add_argument('--per-file', type=int, default=60); ap.add_argument('--only', default=''); ap.add_argument('--mode', default='real', choices=['real', 'v86', 'pm16', 'pm32', 'pm32r3', 'limit'])
    ap.add_argument('--skip', type=int, default=0); ap.add_argument('--jobs', type=int, default=3); ap.add_argument('--tb', default=ROOT + '/sim/tb_k62'); ap.add_argument('-v', action='store_true'); ap.add_argument('--open', action='store_true'); a = ap.parse_args(); F = {}
    for d in a.dir:
        G = glob.glob(glob.escape(d) + '/*.MOO.gz'); [F.setdefault(os.path.basename(f).split('.MOO')[0], f) for f in G]
        if not G: print(f'SKIPPED {d}: no reference files (*.MOO.gz) there')
    if not F: print(f'SKIPPED: mode {a.mode}, nothing to compare with'); return 0
    F = [f for n, f in sorted(F.items()) if not a.only or re.fullmatch(a.only, n)]; n = nu = nb = empty = 0; ex, left = collections.Counter(), collections.Counter()
    if not F: print(f'nothing was tested: there is no reference file with a name like {a.only}'); return 2
    try:
        with cf.ThreadPoolExecutor(a.jobs) as pool:
            for name, R, l in pool.map(run, [(a.tb, f, a.skip, a.per_file, a.mode, a.open) for f in F]):
                bad = [x for x in R if x[3]]; und = [x for x in R if x[4] and not x[3]]; k = collections.Counter(x[5] for x in R if x[5]); nb += len(bad); nu += sum(not x[5] for x in und); ex += k; left += l; empty += not R; n += len(R); bits = 0
                if bad: print(f'{name:14s} {len(bad)}/{len(R)} WRONG', flush=True); [print(f'      #{i} {t} [{b}]: {m[:400]}', flush=True) for i, t, b, m, *_ in bad[:40 if a.v else 3]]
                for u in und: bits |= u[4]
                if a.v: [print(f'{name:14s} {v}/{len(R)} exempted: {({**KNOWN, **OPEN})[x]}') for x, v in k.items()]
                if a.v and und: print(f'{name:14s} {len(und)}/{len(R)} other undefined bits ({bits:x}), e.g. #{und[0][0]} {und[0][1]} [{und[0][2]}]')
    except NoSimulator as x: print(x); return 2
    ne = sum(ex.values()); L = lambda C: f' ({", ".join(f"{k}: {v}" for k, v in sorted(C.items()))})' if C else ''
    print(f'=== real 80386, {a.mode}: {len(F)} files, {empty} without a case; {n} cases: {n - nu - ne - nb} exact, {nu} with other undefined bits, {ne} exempted{L(ex)}, {nb} wrong; {sum(left.values())} records left out{L(left)} ===')
    if not n: print(f'nothing was tested: no record of these files is a case for the mode {a.mode}')
    return 1 if nb else 0 if n else 2


if __name__ == '__main__': sys.exit(main())
