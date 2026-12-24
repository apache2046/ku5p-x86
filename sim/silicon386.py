#!/usr/bin/env python3
"""
Every integer instruction in real mode against results of a real 80386 (public set SingleStepTests/80386: registers, flags and memory before and after one
instruction, with all operand / address size prefixes, segment overrides, LOCK, REP, accesses across offset FFFFh, exceptions through the vector table).

  python3 sim/silicon386.py DIR_WITH_MOO_FILES [--per-file 60] [--only REGEX] [--skip N] [--jobs 3] [--tb sim/tb_k62] [--csv 80386.csv] [-v]

  --mode v86 | pm16 | pm32 | pm32r3: the same results are valid for other modes, too (instructions without an exception): V86 mode with IOPL 3, a 16-bit code
  segment of protected mode, a 32-bit code segment (the prefixes 66h and 67h are exchanged for no prefix and the other way round; 16-bit stack), also in ring 3.
  --mode limit: 32-bit code in ring 3, the segment of the memory operand ends exactly behind the operand, or one byte earlier (exception 13 or 12, nothing changed);
  the same with an expand-down segment.

OPEN: LOCK in front of instructions that cannot be locked raises no exception 6, and a far return / IRET (32 bits) to an offset above the segment limit faults at the target
instead of at the return; POP of a segment register with 32 bits reads 4 bytes (the 80386 reads 2). --open counts these as errors.

Flags that Intel leaves undefined are compared separately ("undefined flags"): a difference there is reported, not counted as wrong.
Differences between the 80386 and a P6 that are not errors are listed in p6_differs().
"""
import argparse, concurrent.futures as cf, csv, glob, gzip, os, re, struct, subprocess, sys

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


OPENED = False
SYS = 0x2000000                                                                    # tables, handler and ring 0 stack of the other modes: above everything the tests use
SEGLOAD = {0x07, 0x17, 0x1F, 0x8E, 0xC4, 0xC5, 0xFA1, 0xFA9, 0xFB2, 0xFB4, 0xFB5, 0x9A, 0xCA, 0xCB, 0xCF, 0xEA, 0x9D, 0xF06, 0xCC, 0xCD, 0xCE}
RELATIVE = set(range(0x70, 0x80)) | set(range(0xF80, 0xF90)) | {0xE0, 0xE1, 0xE2, 0xE3, 0xE9, 0xEB}


def operand(T):
    """(segment, offset, bytes) of the memory operand, None if there is none or it is not simple"""
    p, op, m = decode(T['bytes']); w = 4 if 0x66 in p else 2; g = m >> 3 & 7; q = re.search(r'\[([c-gs]s):', T['name'])
    if 'ea' not in T or not q or modrm(op) and m >= 0xC0: return None
    n = {**{x: (w if x & 1 else 1) for b in range(0, 0x40, 8) for x in range(b, b + 4)}, 0x62: 2 * w, 0x69: w, 0x6B: w, 0x80: 1, 0x81: w, 0x82: 1, 0x83: w, 0x84: 1, 0x85: w, 0x86: 1, 0x87: w, 0x88: 1, 0x89: w, 0x8A: 1, 0x8B: w, 0x8F: w, 0xA0: 1, 0xA1: w, 0xA2: 1, 0xA3: w,
         0xC0: 1, 0xC1: w, 0xC6: 1, 0xC7: w, 0xD0: 1, 0xD1: w, 0xD2: 1, 0xD3: w, 0xD7: 1, 0xF6: 1, 0xF7: w, 0xFE: 1, 0xFF: w, **{x: 1 for x in range(0xF90, 0xFA0)}, 0xFBA: w, 0xFA4: w, 0xFA5: w, 0xFAC: w, 0xFAD: w, 0xFAF: w, 0xFB6: 1, 0xFBE: 1, 0xFB7: 2, 0xFBF: 2, 0xFBC: w, 0xFBD: w}.get(op)
    if n is None or op == 0xFF and g in (3, 5) or q[1] == 'ss' and (op == 0x8F or op == 0xFF and g in (2, 6)): return None
    return q[1], T['ea'], n


def other_mode(T, mode, lim=None):
    """the test for another mode: (input line, addresses to compare, expected registers, expected memory) or None"""
    r, m = T['init']; f, mf = T['final']; want = {**r, **f}; p, op, mrm = decode(T['bytes']); b = T['bytes'][:-1]; e = want['eip'] - 1; g = mrm >> 3 & 7; seq = e == r['eip'] + len(b)
    faulted = not seq and op not in RELATIVE | {0xC2, 0xC3, 0xE8, 0xE9, 0xEA, 0xEB, 0xCA, 0xCB, 0xCF, 0x9A, 0xFF, 0xCD, 0xCC, 0xCE}
    if faulted or p6_differs(T) or 0xF0 in p or (op == 0xFF and g in ((3, 5) if mode[:2] == 'pm' else ())): return None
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
    s.append(f'{len(mem)} {len(chk) + 40} 60000'); return ' '.join(s) + '\n' + ' '.join(f'{a:x} {v:x}' for a, v in mem.items()) + '\n' + ' '.join(f'{a:x}' for a in chk + fr) + '\n', chk, e, want


def check_other(T, line, chk, e, want, mode):
    q = line.split(); U, whole = undefined(T); bad, und = [], []
    if not q or q[0] != 'RES' or q[1] != '1': return 'hangs', ''
    ram = bytes(int(x, 16) for x in q[49:49 + len(chk) + 40]); f = struct.unpack('<10I', ram[len(chk):]); got = dict(zip(['eip', 'eflags'] + GPR, (int(x, 16) for x in q[5:15])))
    for i, g in enumerate(SEG): got[g] = int(q[17 + 4 * i], 16)
    seg = SEG if mode == 'v86' else []
    if mode in ('v86', 'pm32r3'):                                                  # HLT raised exception 13; the frame on the ring 0 stack: error, eip, cs, eflags, esp, ss (es, ds, fs, gs)
        x = f if mode == 'v86' else f[4:]; esp = got['esp'] & 0xFFF
        if q[2] != '1' or q[3] != 'd' or got['esp'] != SYS + 0x2000 - (40 if mode == 'v86' else 24): return f'(exception {int(q[3], 16)}) at eip {got["eip"]:x}, frame {" ".join(f"{v:x}" for v in f)}', ''
        got.update(eip=x[1], eflags=x[3], esp=x[4]); got.update(cs=x[2] & 0xFFFF, ss=x[5] & 0xFFFF)
        if mode == 'v86': got.update(es=f[6], ds=f[7], fs=f[8], gs=f[9])
    elif q[2] == '1': return f'(exception {int(q[3], 16)})', ''
    if got['eip'] != e: bad.append(f"eip {got['eip']:x} want {e:x}")
    for g in GPR:
        if got[g] != want[g]: bad.append(f'{g} {got[g]:x} want {want[g]:x}')
    for g in seg:
        if got[g] & 0xFFFF != want[g] & 0xFFFF: bad.append(f'{g} {got[g]:x} want {want[g] & 0xFFFF:x}')
    d = (got['eflags'] ^ want['eflags']) & 0xCD5
    if d & ~U: bad.append(f"flags {got['eflags']:x} want {want['eflags'] & 0xCD5:x} (differ {d & ~U:x})")
    op = decode(T['bytes'])[1]
    for a, v in zip(chk, ram):
        w = T['final'][1][a]
        if v != w and not (op == 0x9C and v ^ w in (0x30, 0x10, 0x20, 0x40, 0x50, 0x60, 0x70, 2, 3)): bad.append(f'[{a:x}] {v:02x} want {w:02x}')
    return ('', 'whole' if bad else '') if whole else (' '.join(bad), und)


def case(T, more=()):
    """the input line; None: the place of the HLT that ends the program is used by something else"""
    r, m = T['init']; f = {**r, **T['final'][0]}; hlt = ((f['cs'] & 0xFFFF) << 4) + f['eip'] - 1
    if T['final'][1].get(hlt, m.get(hlt, 0xF4)) != 0xF4: return None, None
    m = {**m, hlt: 0xF4}; H = lambda *a: ' '.join(f'{x & 0xFFFFFFFF:x}' for x in a); chk = sorted(set(T['final'][1]) | set(more))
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
    """(flags Intel leaves undefined for this instruction, the operation is undefined as a whole)"""
    p, op, m = decode(T['bytes']); r = T['init'][0]; w16 = 0x66 not in p; g = m >> 3 & 7
    if op in (0xC0, 0xC1, 0xD0, 0xD1, 0xD2, 0xD3):
        w = 8 if op in (0xC0, 0xD0, 0xD2) else 16 if w16 else 32; n = {0xC0: T['bytes'][-2], 0xC1: T['bytes'][-2], 0xD0: 1, 0xD1: 1}.get(op, r['ecx'] & 0xFF) & 31
        if n == 0: return 0, False
        if g < 4: return (0 if n == 1 else OF), False
        return AF | (0 if n == 1 else OF) | (CF if n >= w and g != 7 else 0), False
    if op in (0xFA4, 0xFA5, 0xFAC, 0xFAD):
        n = (r['ecx'] if op & 1 else T['bytes'][-2]) & 31
        return (0 if n == 0 else AF | (0 if n == 1 else OF)), w16 and n > 16
    if op in (0xFA3, 0xFAB, 0xFB3, 0xFBB, 0xFBA): return OF | SF | AF | PF, False
    if op in (0xFBC, 0xFBD): return CF | OF | SF | AF | PF, False
    if op in (0xF6, 0xF7): return {0: AF, 1: AF, 4: SF | ZF | AF | PF, 5: SF | ZF | AF | PF, 6: 0x8D5, 7: 0x8D5}.get(g, 0), False
    if op in (0x69, 0x6B, 0xFAF): return SF | ZF | AF | PF, False
    if op in (0x27, 0x2F): return OF, False
    if op in (0x37, 0x3F): return OF | SF | ZF | PF, False
    if op in (0xD4, 0xD5): return OF | AF | CF, False
    if op in (0x80, 0x81, 0x82, 0x83): return AF if g in (1, 4, 6) else 0, False
    if op in (0x84, 0x85, 0xA8, 0xA9) or (op < 0x40 and op >> 3 & 7 in (1, 4, 6) and op & 7 < 6): return AF, False
    return 0, False


def open_defect(T):
    p, op, m = decode(T['bytes'])
    return 0xF0 in p or 0x66 in p and op in (0xCA, 0xCB, 0xCF, 0x07, 0x17, 0x1F, 0xFA1, 0xFA9)


def p6_differs(T):
    """instructions that a P6 executes in another way than the 80386"""
    p, op, m = decode(T['bytes']); b = T['bytes'][len(p) + (op > 255):]
    if 0xF0 in p and op in (0xFA3,) or (0xF0 in p and op == 0xFBA and m >> 3 & 7 == 4): return 'LOCK BT: the 80386 allows it'
    if op == 0x61 and 0x66 in p: return 'POPAD: the 80386 loads the upper half of ESP from the stack'
    if 0x67 in p and len(b) > 3 and m < 0xC0 and m & 7 == 4 and b[2] >> 3 & 7 == 4 and b[2] >> 6 and T['modrm']: return 'SIB without index: the 80386 scales the base'
    return ''


def check(T, line, chk):
    q = line.split(); r, m0 = T['init']; f, mf = T['final']
    if not q or q[0] != 'RES': return 'no answer', ''
    if q[1] != '1': return 'hangs', ''
    want = {**r, **f}; got = dict(zip(['eip', 'eflags'] + GPR, (int(x, 16) for x in q[5:15]))); bad, und = [], []
    exc = int(q[2]); U, whole = undefined(T)
    for i, g in enumerate(SEG): got[g] = int(q[17 + 4 * i], 16)
    if exc: bad.append(f'(exception {int(q[3], 16)})')
    if 0xF0 in decode(T['bytes'])[0] and want['eip'] - 1 != r['eip'] + len(T['bytes']) - 1 and not exc: bad.append('(LOCK: no exception 6)')
    n0 = len(bad)
    if got['eip'] != (want['eip'] - 1) & 0xFFFFFFFF: bad.append(f"eip {got['eip']:x} want {want['eip'] - 1:x}")
    for g in GPR:
        if got[g] != want[g]: bad.append(f'{g} {got[g]:x} want {want[g]:x}')
    for g in SEG:
        if got[g] != want[g] & 0xFFFF: bad.append(f'{g} {got[g]:x} want {want[g] & 0xFFFF:x}')
    d = (got['eflags'] ^ want['eflags']) & 0x7FD5
    if d & ~U: bad.append(f"flags {got['eflags'] & 0x7FD5:x} want {want['eflags'] & 0x7FD5:x} (differ {d & ~U:x})")
    if d & U: und.append(d & U)
    ram = [int(x, 16) for x in q[49:49 + len(chk)]]; base = (want['ss'] & 0xFFFF) << 4; fl = {base + ((want['esp'] + 4 + k) & 0xFFFF): k for k in (0, 1)}
    for a, v in zip(chk, ram):
        w = mf.get(a, m0.get(a, 0))
        if v != w:
            if a in fl and not (v ^ w) << 8 * fl[a] & ~U & 0xFFFF: und.append((v ^ w) << 8 * fl[a]); continue      # (undefined flags in the frame of an exception)
            bad.append(f'[{a:x}] {v:02x} want {w:02x}')
    if len(bad) == n0: bad = []
    if whole: return '', 'whole' if bad else ''
    return ' '.join(bad), und


def run(a):
    tb, path, skip, n, mode = a; R = []
    p = subprocess.Popen(['nice', '-n', '15', tb, '--pm-run'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1, env={**os.environ, 'PM_IDLE': '330'})
    for T in tests(path, skip, n):
        if decode(T['bytes'])[1] == 0xF4: continue
        T['modrm'] = modrm(decode(T['bytes'])[1]); T['prefetch'] = prefetched(T)
        if mode == 'limit':
            o = operand(T); f = o and other_mode(T, 'pm32r3')
            if not f or o[1] + o[2] > 0x10000: continue
            for t, l, down, ok in (('last byte at the limit', o[1] + o[2] - 1, 0, 1), ('one byte over the limit', o[1] + o[2] - 2, 0, 0), ('expand-down, first byte above the limit', o[1] - 1, 1, 1), ('expand-down, first byte at the limit', o[1], 1, 0)):
                if l < 0: continue
                x = other_mode(T, 'pm32r3', (o[0], l, down)); p.stdin.write(x[0]); p.stdin.flush(); q = p.stdout.readline(); bad = und = ''
                if ok: bad, und = check_other(T, q, *x[1:], 'pm32r3')
                else:
                    q = q.split(); r = T['init'][0]; ram = [int(v, 16) for v in q[49:]]; fr = struct.unpack('<10I', bytes(ram[-40:])) if len(ram) >= 40 else [0] * 10; g = dict(zip(GPR, (int(v, 16) for v in q[7:15])))
                    if q[1:5] != ['1', '1', 'c' if o[0] == 'ss' else 'd', '0'] or fr[4] or fr[5] != r['eip']: bad = f'no exception {12 if o[0] == "ss" else 13}: fault {q[2]} vector {q[3]} error {q[4]}, frame {" ".join(f"{v:x}" for v in fr[4:])}'
                    else: bad = ' '.join([f'{v} {g[v]:x} was {r[v]:x}' for v in GPR if v != 'esp' and g[v] != r[v]] + ([f'esp {fr[8]:x} was {r["esp"]:x}'] if fr[8] != r['esp'] else []) + ([f'flags {fr[7]:x} was {r["eflags"] & 0xCD5:x}'] if (fr[7] ^ r['eflags']) & 0xCD5 else []) +
                                       [f'[{a:x}] changed' for a, v in zip(x[1], ram) if v != T['init'][1].get(a, 0)])
                R.append((T['idx'], T['name'] + ', ' + t, T['bytes'].hex(), bad, und, ''))
            continue
        if mode != 'real':
            o = other_mode(T, mode)
            if o is None: continue
            p.stdin.write(o[0]); p.stdin.flush(); bad, und = check_other(T, p.stdout.readline(), *o[1:], mode); R.append((T['idx'], T['name'], T['bytes'].hex(), bad, und, open_defect(T) and not OPENED and bad and 'open defect')); continue
        s, chk = case(T)
        if s is None: continue
        p.stdin.write(s); p.stdin.flush(); bad, und = check(T, p.stdout.readline(), chk)
        R.append((T['idx'], T['name'], T['bytes'].hex(), bad, und, p6_differs(T) or (open_defect(T) and not OPENED and bad and 'open defect')))
    p.stdin.write('QUIT\n'); p.stdin.flush(); p.wait(); return os.path.basename(path).split('.MOO')[0], R


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('dir'); ap.add_argument('--per-file', type=int, default=60); ap.add_argument('--only', default=''); ap.add_argument('--mode', default='real', choices=['real', 'v86', 'pm16', 'pm32', 'pm32r3', 'limit'])
    ap.add_argument('--skip', type=int, default=0); ap.add_argument('--jobs', type=int, default=3); ap.add_argument('--tb', default=ROOT + '/sim/tb_k62'); ap.add_argument('-v', action='store_true'); ap.add_argument('--open', action='store_true'); a = ap.parse_args(); OPENED = a.open; no = 0
    F = [f for f in sorted(glob.glob(a.dir + '/*.MOO.gz')) if not a.only or re.fullmatch(a.only, os.path.basename(f).split('.MOO')[0])]; tot = nb = nu = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for name, R in ex.map(run, [(a.tb, f, a.skip, a.per_file, a.mode) for f in F]):
            bad = [x for x in R if x[3] and not x[5]]; known = [x for x in R if x[3] and x[5]]; no += sum(x[5] == 'open defect' for x in known); und = [x for x in R if x[4]]; tot += len(R); nb += len(bad); nu += len(und)
            if bad: print(f'{name:14s} {len(bad)}/{len(R)} WRONG', flush=True); [print(f'      #{i} {t} [{b}]: {m[:300]}', flush=True) for i, t, b, m, u, k in bad[:40 if a.v else 3]]
            if known and a.v: print(f'{name:14s} {len(known)} other than a 80386: {known[0][5]}')
            if und and a.v:
                x = 0
                for u in und: x |= sum(set(u[4])) if isinstance(u[4], list) else 0xFFFF
                print(f'{name:14s} {len(und)}/{len(R)} undefined flags or results differ (bits {x:x}), e.g. #{und[0][0]} {und[0][1]} [{und[0][2]}]')
    print(f'=== real 80386, {a.mode}: {tot - nb}/{tot} instructions right, {no} open (LOCK without exception 6, 32-bit far returns beyond the limit, POP of a segment register at the end of the stack), {len(F)} files; other undefined flags: {nu} ==='); sys.exit(nb != 0)
