#!/usr/bin/env python3
"""The two checkers with a list of exemptions, silicon386.py and x87_exact.py. The answers of the simulator are changed on their way to the checker, one bit at a time: each change has to be an error, also in the cases with
an exemption; without a change a case is right, or exempted under the name that is written here (an exemption that a repaired circuit no longer needs is an error, too: take it out of the checker and of this test).
Nothing tested, a simulator that cannot be started, a name that does not exist: no success, and no verdict about the circuit. No reference files are needed: the records of the 80386 are made here, by hand.
  python3 sim/test_checkers.py [--tb sim/tb_k62]"""
import collections, contextlib, gzip, io, os, random, re, struct, sys, tempfile, time
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, R + '/sim'); import regress, silicon386 as S, x87_exact as X
TB = os.path.abspath(sys.argv[sys.argv.index('--tb') + 1] if '--tb' in sys.argv else R + '/sim/tb_k62'); TMP = tempfile.TemporaryDirectory(prefix='test_checkers_'); D = TMP.name; t0 = time.time()
bad = n = 0


def check(name, got, want):
    global bad, n; n += 1
    if got != want: bad += 1; bad < 30 and print(f'WRONG {name}: {got!r} want {want!r}', flush=True)


# ---- records in the format of the public set
def chunk(t, b): return t + struct.pack('<I', len(b)) + b
def state(t, r, m, more=b''): return chunk(t, chunk(b'RG32', struct.pack('<I', sum(1 << i for i, x in enumerate(S.REGS) if x in r)) + b''.join(struct.pack('<I', r[x]) for x in S.REGS if x in r)) + chunk(b'RAM ', struct.pack('<I', len(m)) + b''.join(struct.pack('<IB', a, v) for a, v in m.items())) + more)
def at(a, b): return dict(zip(range(a, a + len(b)), b))


BASE = dict(cr0=0x10, cr3=0, eax=0x12345678, ebx=0x9ABC0300, ecx=0x01020304, edx=0x55AA55AA, esi=0x11112222, edi=0x33334444, ebp=0x77778888, esp=0x8000, cs=0x1000, ds=0x2000, es=0x3000, fs=0x5000, gs=0x6000, ss=0x4000, eip=0x100, eflags=0xFFFC0002, dr6=0, dr7=0)
Record = collections.namedtuple('Record', 'data modes end flags reg')     # modes in which it is a case; how it ends ('': exact); undefined flags; register whose lower half is undefined


def record(name, code, mem, regs, after, modes, end='', flags=0, reg='', exc=None, ea=None, **init):
    """mem: at the start; regs, after: registers and memory that the 80386 has changed; exc: (vector, IP in the frame), the handler is at 7000:0010"""
    r = {**BASE, **init}; c = bytes.fromhex(code) + b'\xF4'; m = {**at(0x10100, c), **mem}; f = {'eip': 0x100 + len(c), **regs}; x = b''
    if exc: m.update(at(4 * exc[0], struct.pack('<2H', 0x10, 0x7000))); f = dict(esp=0x7FFA, cs=0x7000, eip=0x11); after = at(0x47FFA, struct.pack('<3H', exc[1], 0x1000, 2)); x = chunk(b'EXCP', struct.pack('<BI', exc[0], 0x47FFE))
    return Record(chunk(b'NAME', bytes(4) + name.encode()) + chunk(b'BYTS', bytes(4) + c) + state(b'INIT', r, m, chunk(b'EA32', bytes(11) + struct.pack('<I', ea)) if ea is not None else b'') + state(b'FINA', f, after) + x, modes, end, flags, reg)


def file(name, L):
    with gzip.open(f'{D}/{name}.MOO.gz', 'wb', 1) as f: f.write(chunk(b'MOO ', bytes(12)) + b''.join(chunk(b'TEST', struct.pack('<I', i) + x.data) for i, x in enumerate(L)))


ALL = ('real', 'v86', 'pm16', 'pm32r3')
RECORDS = [
    record('add [ds:bx],ax', '0107', at(0x20300, b'\x34\x12'), dict(eflags=0xFFFC0006), at(0x20300, b'\xAC\x68'), (*ALL, 'limit'), ea=0x300),
    record('popad', '6661', at(0x48000, struct.pack('<8I', 1, 2, 3, 0xCAFE1234, 5, 6, 7, 8)), dict(edi=1, esi=2, ebp=3, esp=0xCAFE8020, ebx=5, edx=6, ecx=7, eax=8), {}, ALL, 'popad'),
    record('lock shl ax,4', 'F0C1E004', {}, {}, {}, ('real',), exc=(6, 0x100)),
    record('mov ax,[ds:FFFFh]', 'A1FFFF', {}, {}, {}, ('real',), exc=(13, 0x100), ea=0xFFFF),
    record('int 21h', 'CD21', {}, {}, {}, ('real',), exc=(0x21, 0x102)),
    record('shl ax,4', 'C1E004', {}, dict(eax=0x12346780, eflags=0xFFFC0013), {}, ALL, 'undefined', 0x810),
    record('shld ax,cx,14h', '0FA4C814', {}, dict(eax=0x1234DEAD), {}, ALL, 'undefined', 0x8D5, 'eax'),
    record('mov ax,[ds:ebx]', '678B0463', at(0x20600, b'\xCD\xAB'), dict(eax=0x1234ABCD), {}, ALL, 'sib', ea=0x300, ebx=0x300),                      # SIB 63h: EBX * 2 for the 80386
    record('add [ds:ebx],ax', '67010463', at(0x20600, b'\x34\x12'), dict(eflags=0xFFFC0006), at(0x20600, b'\xAC\x68'), ALL, 'sib', ea=0x300, ebx=0x300),
    record('lea eax,[ds:ebx+5]', '66678D446305', {}, dict(eax=0x605), {}, ALL, 'sib', ea=0x305, ebx=0x300),
    record('retfd', '66CB', at(0x48000, struct.pack('<2I', 0x12345, 0x1111)), {}, {}, ('real',), 'far_return', exc=(13, 0x100)),
    record('o32 pop es', '6607', at(0x4FFFE, b'\x34\x12'), dict(es=0x1234, esp=2), {}, ('real', 'v86'), 'pop_segment', esp=0xFFFE),
    record('pushf', '9C', {}, dict(esp=0x7FFE), at(0x47FFE, b'\x02\0'), ALL)]


def changes(q, mode):
    """every change of an answer that has to count: (place, xor or new text, name of what is changed, bit in it)"""
    ring3 = mode in ('v86', 'pm32r3', 'limit'); real = mode == 'real'; bits = range(32) if real else (0, 9, 15, 16, 31); low = range(16) if real else (0, 9, 15); flags = [b for b in range(16) if (0x7FD5 if real else 0xED5) >> b & 1]
    F = [(0, 'NIL', 'the answer', 0), (1, '0', 'end: hangs', 0), (1, '2', 'end: stops at an exception', 0), (2, 1, 'exception seen', 0)] + ([(3, 1, 'vector', 0), (3, 8, 'vector', 3), (4, 1, 'error code', 0), (4, 0x8000, 'error code', 15)] if real or ring3 else [])
    F += [(7 + i, 1 << b, g, b) for i, g in enumerate(S.GPR) for b in bits] + [(17 + 4 * i, 1 << b, g, b) for i, g in enumerate(S.SEG) if not ring3 or mode != 'v86' and g not in ('cs', 'ss') for b in low]
    if not ring3: F += [(5, 1 << b, 'eip', b) for b in bits] + [(6, 1 << b, 'flags', b) for b in flags]
    m = len(q) - 40 * (not real); F += [(i, 1 << b, f'byte {i - 49} of the memory', b) for i in range(49, m) for b in range(8)]
    x = ('error code', 'eip', 'cs', 'flags', 'esp', 'ss', 'es', 'ds', 'fs', 'gs')[:10 if mode == 'v86' else 6] if ring3 else ()                      # the frame of the exception that HLT raises, at the end of the memory
    return F + [(len(q) - 4 * len(x) + 4 * i + b // 8, 1 << b % 8, g, b) for i, g in enumerate(x) for b in (flags if g == 'flags' else low if len(g) == 2 else bits)]


class Wire(S.Simulator):
    """between the simulator and the checker: makes the change number k in every answer"""
    real = None; seen = {}; mode = ''; k = None; log = []
    def __init__(s, tb): Wire.real = Wire.real or SIMULATOR(tb)
    def quit(s): pass

    def ask(s, x):
        if x not in s.seen: s.seen[x] = s.real.ask(x)
        q = s.seen[x].split(); F = changes(q, s.mode); c = F[s.k] if s.k is not None and s.k < len(F) else None; s.log.append((c, len(F)))
        if c: q[c[0]] = c[1] if isinstance(c[1], str) else f'{int(q[c[0]], 16) ^ c[1]:x}'
        return ' '.join(q)


def run386(mode, k=None, opened=False): Wire.mode, Wire.k, Wire.log = mode, k, []; _, G, left = S.run((TB, D + '/records.MOO.gz', 0, 99, mode, opened)); return G, sum(left.values()), Wire.log


SIMULATOR = S.Simulator; S.Simulator = Wire; file('records', RECORDS); n386 = 0
try:
    for mode in (*ALL, 'limit'):
        A = [x for x in RECORDS if mode in x.modes for _ in range(4 if mode == 'limit' else 1)]
        for opened in (False, True):
            G, left, log = run386(mode, None, opened); check(f'{mode}: cases, records left out', (len(G), left), (len(A), sum(mode not in x.modes for x in RECORDS)))
            for (_, name, _, e, und, o), x in zip(G, A): check(f'{mode}, {name}, {"--open" if opened else "no change"}', 'wrong' if e else o or ('undefined' if und else ''), 'wrong' if opened and x.end in S.OPEN else x.end)
        for k in range(max(f for _, f in log)):
            G, _, log = run386(mode, k)
            for (_, name, _, e, *_), (c, _), x in zip(G, log, A):
                if c: n386 += 1; free = c[2] == 'flags' and x.flags >> c[3] & 1 or c[2] == x.reg and c[3] < 16; check(f'{mode}, {name}: bit {c[3]} of {c[2]} changed', 'an error' if e else 'no error', 'no error' if free else 'an error')
except S.NoSimulator as x: print(x); sys.exit(2)
finally: S.Simulator = SIMULATOR

# ---- x87: cases in which the core is known to give another result, chosen by the model, and others; the results of the simulator, each bit of them changed
r = random.Random(5); L = collections.defaultdict(list)
for names, m in ((X.MIX, 4000), (['fadd32', 'fdiv64', 'fsub64', 'fprem'], 6000), (['const', 'fscale', 'fmul', 'fdivp'], 2000)):
    for _ in range(m):
        s = r.getstate(); c = X.make(r, names); z = random.Random(); z.setstate(s); d = X.make(z, names, M=X.CORE); o = X.reason(c[0], c[-1], c[5]) if d[5:9] != c[5:9] else ''
        if len(L[o]) < (60 if not o else 12): L[o].append((c, s, names))
T = [(o, *x) for o, l in L.items() for x in l]; check('names of the exemptions that are found', sorted(L), sorted(['', 'constant', 'scale', 'nan', *X.KNOWN])); n87 = 0
try: M = X.execute(TB, [x[1] for x in T]); special = X.special_operands(); M2 = X.execute(TB, [(k, 0x37F, x, y, c, res, b'', b'', None, 0, ()) for k, c, x, y, res, _ in special])
except X.NoSimulator as x: print(x); sys.exit(2)
except X.Stuck as x: print(f'WRONG x87: {x}'); sys.exit(1)


def bits(q, k, out=b'', codes=0):
    """the slot with one bit changed: of the k results (80 bits each), the memory operand, the condition codes"""
    for i in [40 * 8 + 112 * j + b for j in range(k) for b in range(80)] + [68 * 8 + b for b in range(8 * len(out))] + [36 * 8 + b for b in range(16) if codes >> b & 1]: x = bytearray(q); x[i // 8] ^= 1 << i % 8; yield i, bytes(x)


for i, (o, c, s, names) in enumerate(T):
    q = M[i * X.SLOT:(i + 1) * X.SLOT]; e, k = X.judge(q, c, s, names); check(f'{c[0]}, no change', (bool(e), k), (bool(o), o))
    for b, x in bits(q, len(c[5]), c[7], c[9]): n87 += 1; e, k = X.judge(x, c, s, names); e and not k or o and X.results(x, len(c[5])) == c[5] or check(f'{c[0]} (exempted as {o or "nothing"}), bit {b} of the slot changed', 'no error', 'an error')
N = collections.Counter()
for i, (k, _, x, y, res, c2) in enumerate(special):
    q = M2[i * X.SLOT:(i + 1) * X.SLOT]; e, o = X.judge_special(q, k, x, y, res, c2); N[k, o] += 1; check(f'{k} st0={X.show(x)}, no change', bool(e), bool(o))
    for b, z in bits(q, len(res), codes=0x400): n87 += 1; e, o = X.judge_special(z, k, x, y, res, c2); e and not o or check(f'{k} st0={X.show(x)}, bit {b} of the slot changed', 'no error', 'an error')
check('special operands with an exemption', {k: v for k, v in N.items() if k[1]}, {('fptan', 'push'): 2, ('fsincos', 'push'): 2, ('fptan', 'tan'): 2})
# the constants: 1 ulp, and only for these rounding modes
for k in X.K:
    for rc in range(4):
        near = X.CORE.const(k, rc); right = X.RIGHT.const(k, rc); check(f'{k}, rounding {rc}: known difference', right[2] - near[2], (1 if rc == X.UP else 0) if k == 'fldl2t' else -1 if rc in (X.DOWN, X.ZERO) else 0)
        z = random.Random(1)
        while True:
            s = z.getstate(); c = X.make(z, ['const'], [k])
            if c[1] >> 10 & 3 == rc: break
        for v, want in ((right, ('', '')), (near, ('', 'constant') if near != right else ('', '')), *(((0, right[1], right[2] + d), 'an error') for d in (-3, -2, 2, 3)), ((0, 0, 0), 'an error'), ((1, *near[1:]), 'an error')):
            q = bytes(40) + struct.pack('<QH', v[2], v[1] | v[0] << 15) + bytes(X.SLOT - 50); e, o = X.judge(q, c, s, ['const'], [k]); got = 'an error' if e and not o else ('', o); n87 += 1; check(f'{k}, rounding {rc}, result {X.show(v)}', got, want)


# ---- the programs: exit codes and what they say. A verdict about the circuit is what regress.py takes for one
def call(m, *a):
    """main() of a checker: (exit code, output, 'wrong' if the output is a verdict)"""
    sys.argv = [m.__name__, *map(str, a)]; o = io.StringIO()
    with contextlib.redirect_stdout(o):
        try: c = m.main()
        except SystemExit as x: c = x.code
    return c or 0, o.getvalue(), regress.judged(o.getvalue())[0]


def program(name, text): p = f'{D}/{name}'; open(p, 'w').write(text); os.chmod(p, 0o755); return p


def made(o): return dict(x.split(' (') for x in re.search('^made: (.*)\\)$', o, re.M)[1].split('), '))


os.makedirs(D + '/a'); os.makedirs(D + '/b'); os.makedirs(D + '/empty'); file('a/61', RECORDS[1:2]); file('b/01', RECORDS[:1]); open(D + '/text', 'w').write('no program\n')
ERROR = "echo '%Error: x.sv:5: Verilog $stop' >&2; exit 134\n"; dies = program('dies', '#!/bin/sh\nread x\n' + ERROR); late = program('late', '#!/bin/sh\necho STATUS=TIMEOUT CYCLES=5\nexit 2\n'); nothing = [('is not there', D + '/absent'), ('is no program', D + '/text'), ('says nothing', program('nothing', '#!/bin/sh\nexit 1\n'))]
for name, m, a, want in (*((f'{m.__name__}, a simulator that {t}', m, (*a, '--tb', p), (2, 'broken')) for t, p in nothing for m, a in ((S, (D + '/a',)), (X, ('--n', 5)))), ('silicon386, a simulator that dies', S, (D + '/a', '--tb', dies), (1, 'wrong')), ('x87_exact, a simulator that dies', X, ('--n', 5, '--tb', dies), (1, 'wrong')),
                         ('x87_exact, a program without an end', X, ('--n', 5, '--tb', late), (1, 'wrong')), ('silicon386 --only of a name that does not exist', S, (D + '/a', '--only', '62', '--tb', TB), (2, 'broken')), ('silicon386, no case for the mode', S, (D + '/a', '--mode', 'limit', '--tb', TB), (2, 'broken')),
                         *((f'x87_exact --only {x}', X, ('--n', 5, '--only', x, '--tb', TB), (2, 'broken')) for x in ('x', 'fsinx', 'fad', '('))):
    c, o, v = call(m, *a); check(name + ': exit code, verdict', (c, v), want)
c, o, _ = call(S, D + '/empty', D + '/absent', '--tb', TB); check('silicon386 without reference files: exit code, says so', (c, 'SKIPPED' in o), (0, True))
c, o, _ = call(S, D + '/a', D + '/b', '--tb', TB); check('silicon386, two directories', (c, re.search('=== .*? cases: .*? wrong', o)[0]), (0, '=== real 80386, real: 2 files, 0 without a case; 2 cases: 1 exact, 0 with other undefined bits, 1 exempted (popad: 1), 0 wrong'))
for x, want in (('fldpi', {'fldpi': 'd9eb 40'}), ('^fadd$', {'fadd': 'd8c1 40'}), ('fxch', {'fxch': 'd9c9 40'}), ('fld(pi|1)', {'fld1': 'd9e8', 'fldpi': 'd9eb'}), ('fsin', {'fsin': 'd9fe'}), ('pow', {'pow': 'd9f1'}), ('const', {k: X.ENC[k].lower() for k in X.CONSTS})):
    c, o, _ = call(X, '--n', 40, '--only', x, '--tb', TB); check(f'x87_exact --only {x}: made', (c, {k: v[:len(want.get(k, v))] for k, v in made(o).items()}), (0, want))
for x in ('--strict', '--open'): c, o, _ = call(X, '--n', 400, '--only', 'fscale|fmul|const', x, '--tb', TB); ex = set(re.findall('^exempted, (\\w+)', o, re.M)); check(f'x87_exact {x}: exit code, exempted', (c, ex <= set(X.OPEN if x == '--strict' else X.KNOWN), len(ex) > 1), (1, True, True))
print(f'{n} checks, {n386} changed answers in silicon386.py, {n87} in x87_exact.py ({time.time() - t0:.0f} s):', f'{bad} WRONG' if bad else 'PASS'); sys.exit(bad != 0)
