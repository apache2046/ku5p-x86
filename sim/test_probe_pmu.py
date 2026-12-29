#!/usr/bin/env python3
"""
test_probe_pmu.py: tools/ku5_jtag_probe.py --fps and --pmu without a board, and tools/lab/board/pmu.py, which reads what they print. The whole program runs; only the scan chain, the clock of the
computer and the counters behind the chain are made here: they are as wide as they like and show the probe their lowest 32 (18) bits, as soc/ku5p_pc_top.sv does. Two kinds of bitstreams: up to vd16 (the
banks are read one after the other while they count) and those that copy all counters in one clock (sim/test_measure.py: the same probe with the circuit itself).   [seed]
"""
import argparse, contextlib, glob, io, json, math, os, random, re, sys
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE); sys.path[:0] = [ROOT + '/tools', ROOT + '/tools/lab/board']; sys.dont_write_bytecode = True
import ku5_jtag_probe as J
import pmu
SEED = int(sys.argv[1]) if len(sys.argv) > 1 else 1; KINDS = ('cond', 'ret', 'ind', 'rep', 'mmu', 'viol', 'sys'); F167 = 500e6 / 3; bad = []
RATE = dict(ins=1.35, l1d_miss=0.018, hum_hit=0.0012, l2_miss=0.006, tlb_walk=0.012, uc_hit=0.63, cond=0.002, ret=0.0002, ind=0.0005, rep=0.0001, mmu=0.0004, viol=0.00007, sys=0.0003)          # a clock


def check(ok, *what):
    if not ok: bad.append(what); print('FAIL', *what)


class World:
    """The board and the time. It is what the probe gets as the module time. start: counters at the beginning; resets: (second, seconds that it lasts); late: number of a sleep -> seconds more; naps: the same, the
    computer sleeps; dead: from .. to nothing can be read; other: (second, MHz) from then on another bitstream; slow: longest time of a transfer in s; ppm: how far the clock of the board is off; pause: (reading, bank)
    -> seconds, the program stops before this capture (bank + 0.5: behind it); burst: events are retired (three a clock) only while banks are read, or only when not; sampled: a bitstream that copies its counters, stuck: from this
    second on it does not any more; thief: another program takes a new sample before this capture (reading, bank)"""
    CLOCK_MONOTONIC = 6

    def __init__(w, hz=F167, rate=RATE, start=98765, fps=45.0, vs=60.0, resets=(), late={}, naps={}, dead=None, other=None, slow=0.0, ppm=0, seed=0, banks=(0, 4, 5, 6), pause={}, burst='', sampled=False, stuck=1e9, thief=(), rows=400):
        w.hz, w.rate, w.fps, w.vs, w.resets, w.late, w.naps, w.dead, w.other, w.slow, w.banks = hz * (1 + ppm / 1e6), {**RATE, **rate}, fps, vs, sorted(resets), late, naps, dead, other, slow, banks
        w.mhz = int(hz / 1e5); w.rnd = random.Random(seed); w.t = 0.0; w.off = 0.0; w.sleeps = 0; w.looks = []; w.used = []; w.pause, w.burst, w.sampled, w.stuck, w.thief = pause, burst, sampled, stuck, thief; w.extra = 0.0; w.n, w.late_s = 60, False; w.rows = rows
        w.start = start if isinstance(start, dict) else dict.fromkeys(('cyc', 'uniq_tot', 'vs_tot', *w.rate), start)
        w.held = dict.fromkeys((*w.start, 'flush'), 0)

    def clock_gettime(w, n): return 5000 + w.t
    def time(w): return 1.8e9 + w.t
    def monotonic(w): return 5000 + w.t - w.off                         # (stands still while the computer sleeps)
    def sleep(w, x): w.sleeps += 1; n = w.naps.get(w.sleeps, 0); w.off += n; w.go(x + w.late.get(w.sleeps, 0) + n + w.rnd.random() * w.slow, 'sleep')
    def go(w, x, what='read'): w.t += x; w.extra += (3 - w.rate['ins']) * w.hz * x * (w.burst == what)

    def true(w):
        """all counters now"""
        t0, held = None, False
        for a, d in w.resets:
            if w.t >= a: t0, held = a + d, w.t < a + d
        if w.other and w.t >= w.other[0]: t0 = w.other[0]
        c = 0 if held else int(w.hz * (w.t - (t0 or 0))); s = w.start if t0 is None else dict.fromkeys(w.start, 0); n = {k: s[k] + c * round(r * 1e6) // 10 ** 6 for k, r in w.rate.items()}; n['ins'] += int(w.extra)
        v = int(c / w.hz * w.vs); return {**n, 'cyc': s['cyc'] + c, 'flush': sum(n[k] for k in KINDS), 'uniq_tot': s['uniq_tot'] + int(v * w.fps / w.vs), 'vs_tot': s['vs_tot'] + v}

    def take(w):
        """a sample (when the circuit still does it)"""
        w.late_s = w.t >= w.stuck
        if not w.late_s: w.held, w.n = w.true(), (w.n + 1) % 64

    def capture(w, bank):
        w.go(w.pause.get((len(w.looks), bank), 0)); L = w.looks[-1]
        if w.sampled and (len(w.looks), bank) in w.thief: w.take()
        if w.dead and w.dead[0] <= w.t < w.dead[1]: return (1 << 256) - 1 if w.sleeps & 1 else 0
        if bank not in w.banks: return 0
        n = w.held if w.sampled else w.true(); L[bank] = n; L[bank, 't'] = w.t; mhz = w.other[1] if w.other and w.t >= w.other[0] else w.mhz; q = lambda k: n[k] & 0xFFFFFFFF; m = w.sampled * (0x8000 | w.late_s << 14 | w.n)
        W = {0: [w.sampled * (0x100 | w.late_s << 7 | w.n)] + [0] * 3 + [q('ins'), 0, 0, 0x55AA << 16], 4: [0] * 3 + [640 << 21 | 400 << 11 | 320, 640 << 21 | w.rows << 11 | 1 << 9 | 160, q('uniq_tot'), 74 << 25 | 28 << 18 | n['vs_tot'] & 0x3FFFF, 0x55A4 << 16 | m],
             5: [*map(q, ('cyc', 'l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush')), 0x55A5 << 16 | mhz], 6: [*map(q, KINDS), 0x55A6 << 16 | m]}[bank]
        return sum(x << 32 * i for i, x in enumerate(W))

    def grown(w):
        """what the counters have really grown by between the first and the last snapshot"""
        U = [u for u in w.used if len(u) == 10]; d = lambda b, K: {k: U[-1][b][k] - U[0][b][k] for k in K if len(U) > 1}
        return {**d(0, ['ins']), **d(4, ['uniq_tot', 'vs_tot']), **d(5, ['cyc', 'l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush']), **d(6, KINDS)}


class Board(J.FtdiJtag):
    """the scan chain of USER4: what is shifted in at the end chooses the bank of the next capture"""
    def __init__(s, *a): s.bank = 0
    def close(s): pass
    def reset_to_idle(s): w = J.time; w.looks.append({'t0': w.t, 'now': J.now()}); s.bank = 0; w.go(w.rnd.random() * w.slow); w.take()
    def shift_ir(s, ir, n=6): assert ir == J.IR_USER4
    def shift_dr(s, cmd, n):
        w = J.time; a = w.rnd.random() * (w.slow > 0); x = 0.0004 + w.rnd.random() * w.slow; w.go(a * x); v = w.capture(s.bank); w.go(x - a * x + w.pause.get((len(w.looks), s.bank + 0.5), 0))          # (when in this time the bank is captured, nobody knows)
        if cmd >> 16 & 0xFFFF == 0xA55A:
            s.bank = cmd >> 4 & 7
            if not cmd & 0x80: w.take()
        return v


SNAP = J.Window.snap
def snap(s): x = SNAP(s); w = J.time; w.used.append(next(l for l in w.looks if l['now'] == x.t0)); return x          # (which of its readings the probe has used)
J.Window.snap = snap


def probe(w, *a):
    """ku5_jtag_probe.py with these arguments -> what it prints, PMU_JSON, what pmu.py makes of it"""
    J.time = w; J.FtdiJtag = Board; sys.argv = ['probe', *map(str, a)]; o = io.StringIO()
    with contextlib.redirect_stdout(o): J.main()
    o = o.getvalue(); L = o.rstrip('\n').split('\n'); check(L[-1].startswith('PMU_JSON {') and o.count('PMU_JSON') == 1, 'the last line is not PMU_JSON', a, L[-1][:80]); return o, json.loads(L[-1][9:]), pmu.read(o)


def old(o, k): m = re.findall(k + r'=([\d.]+)', o); return float(m[-1]) if m else None          # (as scripts did: the last one of the text)


def right(what, w, o, j, r):
    """a window that must be valid, against the true counters"""
    n = w.grown(); c = max(n['cyc'], 1); check((j['snapshot'], j['fps_least'], r['fps_least']) == (w.sampled, not w.sampled, not w.sampled), what, 'the kind of the bitstream', j['snapshot'], j['fps_least'], r['fps_least']); check(j['valid'] and not j['reason'] and not j['fps_reason'] and r['valid'], what, 'must be valid:', j['reason'], j['fps_reason']); check(j['counters'] == n, what, 'counters', {k: (j['counters'].get(k), x) for k, x in n.items() if j['counters'].get(k) != x})
    if not j['valid']: return
    check(j['events_per_clock'] == round(n['ins'] / c, 3) == r['ipc'], what, 'IPC', j['events_per_clock'], n['ins'] / c); check(abs(r['mips'] - n['ins'] / j['seconds'] / 1e6) < 0.02 + r['mips'] * 0.002, what, 'MIPS', r['mips'])
    a, b = w.used[0], w.used[-1]; T = c / w.hz if w.sampled else b[4, 't'] - a[4, 't']; e = r['fps_err']; check(abs(r['fps'] - n['uniq_tot'] / T) <= e + 0.006 + 0.0012 * r['fps'] and e <= 0.0101 * r['fps'] + 0.001 and (e == 0 or not w.sampled), what, 'fps', r['fps'], '+-', e, 'right:', n['uniq_tot'] / T)
    x = n['ins'] / c if w.sampled else (b[5]['ins'] - a[5]['ins']) / c; e = r['ipc_err']; check(abs(r['ipc'] - x) <= e + 0.0006 and e <= max(0.0101 * r['ipc'], 0.0051) and (e == 0 or not w.sampled), what, 'IPC in the time of the clocks', r['ipc'], '+-', e, 'right:', x); check(r['uc'] == round(100 * n['uc_hit'] / c, 1) == old(o, 'UC_hit') <= 100, what, 'UC_hit', r['uc']); check(r['l1d'] == round(100 * n['l1d_miss'] / c, 1), what, 'L1D')
    check(old(o, 'IPC') == round(n['ins'] / c, 3), what, 'IPC in the text', old(o, 'IPC')); T = re.search(r'FLUSH 7-WAY \(tot=([\d,]+), ([\d.]+)%cyc, ([\d.]+)/1kI\): (.*) ===', o); x = [int(y.replace(',', '')) for y in re.findall(r'=([\d,]+)\(', T[4])]
    check(x == [n[k] for k in KINDS] and sum(x) == int(T[1].replace(',', '')) and abs(sum(map(float, re.findall(r'\(([\d.]+)%\)', T[4]))) - 100) < 0.4, what, 'flush split', x); check(abs(sum(x) - n['flush']) < 20 + n['flush'] * 0.02, what, 'flushes', sum(x), n['flush']); check(r['fki'] == float(T[3]), what, 'flushes in 1000')


def steady():
    """constant rates: the numbers are known beforehand. Longer than the first round of the events (19 s) and of the clocks (26 s)"""
    for q in (False, True):
        for s in (5, 10, 18, 19, 20, 25, 26, 40, 60, 61):
            w = World(sampled=q); o, j, r = probe(w, '--fps', s); right(f'--fps {s}', w, o, j, r); check((r['ipc'], r['uc']) == (1.35, 63.0) and abs(r['mips'] - 225) < 0.1 and abs(r['fps'] - 45) < 2.1 / s + 0.02, f'--fps {s}: not 1.350, 63.0 %, 225.00 MIPS, 45 fps:', r)
            check(len(w.looks) == s + 1, f'--fps {s}: {len(w.looks)} readings')
        w = World(rate={'ins': 3.0}, sampled=q); o, j, r = probe(w, '--fps', 9); right('three events in every clock', w, o, j, r); check(r['ipc'] == 3.0 and abs(r['mips'] - 500) < 0.21, 'three events in every clock:', r)


def rounds():
    """any rates, starts and clocks, transfers that take long, a computer that is late: exact, and no line in between shows what cannot be"""
    rnd = random.Random(SEED); most = busy = 0
    for i in range(120):
        q = i % 2 > 0; hz = rnd.choice((100e6, 125e6, 160e6, 164383562, F167, 200e6)); a = rnd.random() * 3; k = [rnd.random() ** 3 * 0.1 for _ in KINDS]; s = 3 if i < 2 else rnd.choice((3, 12, 30, 90, 200)); start = {x: rnd.choice((0, rnd.getrandbits(32), 2 ** 32 - 1 - rnd.getrandbits(20))) for x in ('cyc', 'uniq_tot', 'vs_tot', *RATE)}
        rate = {**{x: rnd.choice((0, rnd.random(), 1)) for x in RATE}, 'ins': rnd.choice((a, 0.0, 3.0)), **dict(zip(KINDS, k))}
        w = World(hz, rate, start, fps=rnd.random() * 60, vs=rnd.choice((60, 75, 160)), slow=0.05 if i < 2 else rnd.choice((0, 0.002, 0.05)), ppm=rnd.uniform(-400, 400), late={rnd.randrange(1, s + 1): rnd.random() * 2.5 for _ in range(3)}, seed=i, sampled=q)
        o, j, r = probe(w, '--fps', s); L = re.findall(r'^  \[t\+(\d+)s\] .* mips= *([\d.]+) \| IPC=([\d.]+) L1Dm=([\d.]+)% L2m=([\d.]+)% TLBw=([\d.]+)%', o, re.M); N = len(re.findall(r'^  \[t\+\d+s\] .* mips= *n/a \| NOT VALID: this bitstream', o, re.M))
        if j['valid'] or q or w.slow < 0.05 and s > 3: right(f'random {i}', w, o, j, r); most = max(most, max(j['counters'].values(), default=0) >> 32)
        else: busy += 1; refused(f'random {i}', o, j, r, 'one after the other', j['fps'] is not None); check(3 * max(sum(u[6, 't'] - u[0, 't'] for u in (v,)) + 0.12 for v in (w.used[0], w.used[-1])) / w.t > max(0.01 * w.rate['ins'], 0.005), f'random {i}: refused without need', j['reason'])
        check(len(L) + N == s and (not N or not q), f'random {i}: {len(L)} + {N} lines in between for {s} s')
        for l in L:
            u = w.used[int(l[0])]; c = max(u[5]['cyc'] - w.used[0][5]['cyc'], 1); e = (u[0]['ins'] - w.used[0][0]['ins']) / c; x = [float(y) for y in l[1:]]; ok = abs(x[1] - e) < 0.0051 and x[1] <= 3.036 and x[0] <= 3 * 1.05 * hz / 1e6 and max(x[2:]) <= 100
            if not ok: check(False, f'random {i}, line {l[0]}: not possible or wrong: {l}, right is {e:.3f}'); break
    check(most >= 3 and busy >= 1, 'no counter went round often enough, or no window was refused', most, busy)
    for q in (False, True):
        w = World(start={**dict.fromkeys(('cyc', 'uniq_tot', *RATE), 5), 'vs_tot': 200000}, vs=75.0, sampled=q); o, j, r = probe(w, '--fps', 7300); right('two hours', w, o, j, r); check(j['counters']['vs_tot'] > 2 * 2 ** 18, 'two hours: the 18 bits have to go round twice', j['counters']['vs_tot'])


def windows():
    """--pmu reads long windows in parts, and not more often than necessary"""
    for s in (1, 4, 5, 25, 40, 120):
        for q in (False, True):
            w = World(slow=0.0008, sampled=q); o, j, r = probe(w, '--pmu', s); right(f'--pmu {s}', w, o, j, r); check(len(w.used) <= s // 4 + 2 and (s > 4 or len(w.used) == 2), f'--pmu {s}: {len(w.used)} snapshots'); check(len(w.looks) <= 4 * len(w.used), f'--pmu {s}: {len(w.looks)} readings'); check(o.split('\n')[1].startswith('  IPC='), f'--pmu {s}: the second line has to be the values'); check(j['mode'] == 'pmu' and abs(j['seconds'] - s) < 0.1 + s / 100, f'--pmu {s}: seconds')
    w = World(rate={'ins': 3.0}, slow=0.002, late={2: 3.0}); o, j, r = probe(w, '--pmu', 20); right('--pmu 20, three events in every clock, late by 3 s', w, o, j, r)


def apart():
    """Bitstreams up to vd16: the four banks are from four moments. What the PC retires between them is not known, so the possible error is part of the answer; above 1 % the window is refused. The same program
    stops with a bitstream that copies its counters change nothing"""
    # the counterexample of the review: the program stops after bank 0 of the first reading. The probe reads again; when it is always as slow it refuses
    for x in (0.02, 0.2, 0.5):
        for b, what in ((4, 'after bank 0'), (5, 'after bank 4'), (6, 'after bank 5')):
            w = World(rate={'ins': 3.0}, pause={(1, b): x}); o, j, r = probe(w, '--fps', 1); right(f'{x} s {what}, once', w, o, j, r); check(abs(r['ipc'] - 3) < 0.005, f'{x} s {what}, once: IPC', r['ipc'])
            P = {(i, b): x for i in range(1, 99)}; o, j, r = probe(World(rate={'ins': 3.0}, pause=P), '--fps', 1); refused(f'{x} s {what}, always', o, j, r, 'one after the other', b > 4); check(b == 4 or abs(r['fps'] - 45) < 1.2, f'{x} s {what}, always: fps', r['fps'])          # (4: nobody knows either when the pictures were read)
            w = World(rate={'ins': 3.0}, pause=P, sampled=True); o, j, r = probe(w, '--fps', 1); right(f'{x} s {what}, one sample', w, o, j, r); check(r['ipc'] == 3.0 and abs(r['fps'] - 45) < 1.2, f'{x} s {what}, one sample', r)
    w = World(pause={(i, 4): 0.2 for i in range(1, 999)}); o, j, r = probe(w, '--fps', 60); right('0.2 s at each reading, but 60 s long', w, o, j, r); check(r['ipc_err'] > 0.005, 'the error of a long window', r['ipc_err'])
    o, j, r = probe(World(pause={(i, 0.5): 0.05 for i in range(1, 5)}, fps=900.0, vs=900.0), '--fps', 2); refused('0.05 s behind bank 0, only at the beginning', o, j, r, 'one after the other', True); check(abs(r['fps'] - 900) < 5, 'the pictures have their own time: 900 a second are', r['fps'])
    # the worst that the PC can do: it retires only while it is being read, or only when not
    for i in range(80):
        rnd = random.Random(SEED * 1000 + i); q = i % 4 == 3; w = World(rate={'ins': rnd.choice((0.0, 0.0, 0.7))}, burst=rnd.choice(('read', 'sleep')), slow=rnd.choice((0.0, 0.001, 0.004, 0.02)), seed=i, sampled=q); s = rnd.choice((1, 2, 5, 20, 60)); o, j, r = probe(w, *(('--fps', s) if i % 5 else ('--pmu', s)))
        if j['valid'] or q: right(f'bursts {i}', w, o, j, r)
        else: refused(f'bursts {i}', o, j, r, 'one after the other', j['fps'] is not None)


def interlaced():
    """1024x768 of the S3: up to vd16 both fields were always "new", so 86 pictures a second say nothing"""
    for fps, rows, q, want in ((86.0, 768, False, None), (30.0, 768, False, True), (86.0, 600, False, True), (43.0, 768, True, False)):
        o, j, r = probe(World(fps=fps, vs=86.0, rows=rows, sampled=q), '--fps', 5); check(j['valid'] and j['fps_least'] is want and r['fps_least'] is want and ('also when nothing moves' in o) == (want is None) and ('lower bound' in o) == (want is True), f'{fps} new pictures of 86, {rows} rows', j['fps_least'], r['fps_least'], o[-900:-700])


def mixed():
    """Bitstreams that copy their counters: banks of two samples, a sample that does not come"""
    for b in (4, 5, 6):
        w = World(sampled=True, thief=[(3, b)], start=10 ** 6); o, j, r = probe(w, '--fps', 5); right(f'another program takes a sample before bank {b}, once', w, o, j, r); check(len(w.looks) == 7, f'before bank {b}, once: {len(w.looks)} readings')
        o, j, r = probe(World(sampled=True, thief=[(i, b) for i in range(3, 99)]), '--fps', 5); refused(f'another program takes samples before bank {b}', o, j, r, 'not of the same sample', False)
    for t in (-1, 2.5): o, j, r = probe(World(sampled=True, stuck=t), '--fps', 5); refused(f'the clock of the PC stands still from {t} s on', o, j, r, 'stands still', False)
    o, j, r = probe(World(sampled=True, stuck=2.5), '--pmu', 5); refused('the same, --pmu', o, j, r, 'stands still', False)


def refused(what, o, j, r, reason, fps):
    """a window without performance counters; fps: does it have a frame rate?"""
    T = '\n'.join(l for l in o.split('\n') if l.startswith(('===', '  NOT', '  IPC'))); check(not j['valid'] and re.search(reason, j['reason']), what, f'the reason must be "{reason}":', j['reason']); check(j['events_per_clock'] is None and j['mips'] is None and not set(j['counters']) - {'uniq_tot', 'vs_tot'}, what, 'numbers in PMU_JSON that nobody knows', j)
    check('NOT VALID: ' + j['reason'] in T and not re.search(r'(IPC|MIPS|avg_mips|UC_hit|tot)=[\d.]', T), what, 'the text has to say NOT VALID and no numbers:', T[:300]); check(not r['valid'] and r['reason'] == j['reason'] and all(r[k] is None for k in ('ipc', 'mips', 'l1d', 'l2', 'tlb', 'uc', 'flush', 'hum', 'fki')), what, 'pmu.py', r)
    check((j['fps'] is not None and not j['fps_reason']) == fps and (r['fps'] is not None) == fps, what, 'frame rate', j['fps'], j['fps_reason'])
    if '=== SUMMARY' in o: check(bool(re.search(r'avg_uniq_fps=[\d.]+ fps', T)) == fps and ('=== PICTURES NOT VALID' in o) == (not fps), what, 'frame rate in the text', T[:200])


def resets():
    """The PC is reset, or the FPGA loaded again, in the window: the counters begin at 0. No such window may look like one in which they only went round, wherever they were"""
    rnd = random.Random(SEED + 1)
    for i in range(300):
        t = rnd.uniform(0.01, 11.9); start = {k: rnd.choice((0, rnd.randrange(10 ** 6), rnd.getrandbits(32))) for k in ('cyc', 'uniq_tot', 'vs_tot', *RATE)}
        w = World(start=start, resets=[(t, rnd.choice((1e-6, 0.3, 4.0)))], slow=0.0008, seed=i, sampled=i % 3 == 0); o, j, r = probe(w, *(('--fps', 12) if i % 4 else ('--pmu', 12)))
        if w.used[-1][5]['cyc'] < w.used[0][5]['cyc'] or w.used[-1][5]['ins'] < w.used[0][5]['ins'] or t < 11: refused(f'reset {i} at {t:.2f} s', o, j, r, 'was reset', False)
    # the worst moment: just when the clocks go round. The clocks fit the time then, the other counters do not
    w = World(start={**dict.fromkeys(('ins', *RATE), 3 * 10 ** 9), 'cyc': 2 ** 32 - int(5.5 * F167), 'uniq_tot': 5000, 'vs_tot': 6000}, resets=[(5.5, 1e-6)]); o, j, r = probe(w, '--fps', 10); refused('reset when the clocks go round', o, j, r, 'was reset', False)
    o, j, r = probe(World(start={**dict.fromkeys(('cyc', *RATE), 10 ** 9), 'uniq_tot': 0, 'vs_tot': 0}, resets=[(0.5, 1e-6)]), '--fps', 4); refused('reset that the pictures alone do not show', o, j, r, 'was reset', False)
    o, j, r = probe(World(resets=[(-1, 100.0)]), '--fps', 5); refused('the PC is held in reset', o, j, r, 'was reset', False)
    o, j, r = probe(World(other=(3.5, 1600)), '--fps', 8); refused('another clock', o, j, r, 'another bitstream', False)
    w = World(resets=[(3.5, 0.5)], start=10 ** 9); o, j, r = probe(w, '--fps', 8); L = [l for l in o.split('\n') if l.startswith('  [t+')]; check(len(L) == 8 and all('NOT VALID' in l and 'IPC=' not in l for l in L[4:]) and all('IPC=1.35' in l for l in L[:3]), 'the lines after a reset', L[4])


def gaps():
    """between two snapshots a counter can have gone round and nobody knows how often: 8.6 s at 166.7 MHz with three events a clock. The pictures do not mind"""
    w = World(late={4: 7.0}, slow=0.002); o, j, r = probe(w, '--fps', 10); right('late by 7 s', w, o, j, r)
    for n in (8.0, 24.9, 30.0, 60.0, 250.0):
        for k in ('late', 'naps'):
            w = World(**{k: {4: n}}, slow=0.002); o, j, r = probe(w, '--fps', 10); refused(f'{k} by {n} s', o, j, r, 'can go round', True); check(j['counters'] == {x: w.grown()[x] for x in ('uniq_tot', 'vs_tot')} and abs(r['fps'] - 45) < 0.3, f'{k} by {n} s: the pictures', j['counters'], r['fps'])
    o, j, r = probe(World(late={4: 300.0}), '--fps', 10); refused('late by 300 s', o, j, r, 'can go round', False)
    o, j, r = probe(World(late={1: 8.5}), '--pmu', 4); refused('--pmu late by 8.5 s', o, j, r, 'can go round', True)


def unreadable():
    for a in (0.5, 4.5, 9.5): o, j, r = probe(World(dead=(a, a + 1)), '--fps', 10); refused(f'nothing to read at {a} s', o, j, r, 'could not be read', False)
    o, j, r = probe(World(dead=(-1, 0.5)), '--fps', 10); refused('nothing to read at the beginning', o, j, r, 'could not be read', False); o, j, r = probe(World(dead=(-1, 99)), '--fps', 5); refused('nothing to read at all', o, j, r, 'could not be read', False); o, j, r = probe(World(dead=(-1, 99)), '--pmu', 5); refused('--pmu, nothing to read at all', o, j, r, 'could not be read', False)
    for b, x in (((0, 4), 'a bitstream without the counters'), ((4, 5, 6), 'bank 0 with the events cannot be read')): o, j, r = probe(World(banks=b), '--fps', 5); refused(x, o, j, r, 'could not be read', True)
    w = World(banks=(0, 4, 5)); o, j, r = probe(w, '--fps', 30); check(r['valid'] and r['ipc'] == 1.35 and r['fki'] is None and 'FLUSH' not in o, 'a bitstream without bank 6', r)


# What the probe printed before the counters were added up, for the first world of steady(), 3 s: scripts and stored results depend on this form
# (the line in brackets is new)
GOLD = """  [t+01s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=44.93fps avg_vs=59.90Hz mips=225.00 | IPC=1.35 L1Dm=1.8% L2m=0.6% TLBw=1.2% HUM=200k/s
  [t+02s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=44.93fps avg_vs=59.90Hz mips=225.00 | IPC=1.35 L1Dm=1.8% L2m=0.6% TLBw=1.2% HUM=200k/s
  [t+03s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=44.93fps avg_vs=59.90Hz mips=225.00 | IPC=1.35 L1Dm=1.8% L2m=0.6% TLBw=1.2% HUM=200k/s
=== SUMMARY (3.00s): avg_uniq_fps=44.93 fps  avg_vs=59.90 Hz  avg_mips=225.00 MIPS  HDMI=640x400@1x+(320,160) ===
=== (pictures: changes of the source picture's signature; this bitstream can miss some, so this is a lower bound) ===
=== PMU (166.6 MHz): IPC=1.350  L1D_miss=1.8%  L2_DDR4=0.6%  TLB_walk=1.2%  UC_hit=63.0%  Flush=0.4%  HUM_hits=600,960 (200.0k/s) ===
=== FLUSH 7-WAY (tot=1,787,849, 0.36%cyc, 2.64/1kI): cond=1,001,599(56.0%)  ret=100,159(5.6%)  ind=250,399(14.0%)  rep=50,079(2.8%)  mmu=200,319(11.2%)  viol=35,055(2.0%)  sys=150,239(8.4%) ===
"""


def form():
    o, j, r = probe(World(), '--fps', 3); t = o[:o.index('PMU_JSON')]; check(t == GOLD, 'the text is not as before:\n' + t + '--- before:\n' + GOLD)
    f = re.search(r'IPC=([\d.]+)\s+L1D_miss=([\d.]+)%\s+L2_DDR4=([\d.]+)%\s+TLB_walk=([\d.]+)%\s+UC_hit=([\d.]+)%', o); check(f and tuple(map(float, f.groups())) == (r['ipc'], r['l1d'], r['l2'], r['tlb'], r['uc']) == (1.35, 1.8, 0.6, 1.2, 63.0), 'the values that older scripts look for')


# Outputs of the board from before (excerpts: the lines in between are not all there). Alien Crossfire's first second and the whole window differ; Red Alert: the events went round after 20 and 40 s, the clocks after
# 27 s; Age of Empires II at 160 MHz: only the events, all shares look good; at 166.7 MHz the clocks just so
SMAC = """  [t+01s] src=800x600 -> HDMI=800x600@1x(240,60) 1s_uniq=22fps 1s_vs=61Hz | avg_uniq=23.63fps avg_vs=61.04Hz mips=227.59 | IPC=1.36 L1Dm=2.5% L2m=1.9% TLBw=0.6% HUM=505k/s
  [t+02s] src=800x600 -> HDMI=800x600@1x(240,60) 1s_uniq=19fps 1s_vs=60Hz | avg_uniq=16.75fps avg_vs=61.09Hz mips=190.63 | IPC=1.14 L1Dm=1.7% L2m=1.3% TLBw=0.6% HUM=330k/s
  [t+10s] src=800x600 -> HDMI=800x600@1x(240,60) 1s_uniq=22fps 1s_vs=61Hz | avg_uniq=18.92fps avg_vs=60.80Hz mips=199.80 | IPC=1.20 L1Dm=1.7% L2m=1.2% TLBw=0.5% HUM=329k/s
=== SUMMARY (10.15s): avg_uniq_fps=18.92 fps  avg_vs=60.80 Hz  avg_mips=199.80 MIPS  HDMI=800x600@1x+(240,60) ===
=== PMU (166.6 MHz): IPC=1.198  L1D_miss=1.7%  L2_DDR4=1.2%  TLB_walk=0.5%  UC_hit=56.5%  Flush=0.6%  HUM_hits=3,341,423 (329.3k/s) ===
=== FLUSH 7-WAY (tot=9,886,027, 0.58%cyc, 4.88/1kI): cond=1,439,602(14.6%)  ret=172,945(1.7%)  ind=69,673(0.7%)  rep=97,907(1.0%)  mmu=460,018(4.7%)  viol=162,829(1.6%)  sys=7,483,053(75.7%) ===
"""
RA160 = """  [t+01s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=27.57fps avg_vs=74.83Hz mips=217.54 | IPC=1.36 L1Dm=3.2% L2m=1.1% TLBw=0.6% HUM=991k/s
  [t+19s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=25fps 1s_vs=74Hz | avg_uniq=30.49fps avg_vs=74.11Hz mips=215.49 | IPC=1.35 L1Dm=3.6% L2m=1.2% TLBw=0.6% HUM=1083k/s
  [t+20s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=25fps 1s_vs=74Hz | avg_uniq=30.20fps avg_vs=74.11Hz mips=  3.45 | IPC=0.02 L1Dm=3.5% L2m=1.2% TLBw=0.6% HUM=1079k/s
  [t+27s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=42fps 1s_vs=74Hz | avg_uniq=30.45fps avg_vs=74.09Hz mips= 57.87 | IPC=19.28 L1Dm=187.8% L2m=62.1% TLBw=31.8% HUM=1069k/s
  [t+40s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=47fps 1s_vs=74Hz | avg_uniq=33.56fps avg_vs=74.09Hz mips=  3.20 | IPC=0.06 L1Dm=10.1% L2m=3.4% TLBw=1.8% HUM=1024k/s
=== SUMMARY (40.52s): avg_uniq_fps=33.56 fps  avg_vs=74.09 Hz  avg_mips=3.20 MIPS  HDMI=640x400@1x+(320,160) ===
=== PMU (160.0 MHz): IPC=0.059  L1D_miss=10.1%  L2_DDR4=3.4%  TLB_walk=1.8%  UC_hit=186.5%  Flush=1.2%  HUM_hits=41,479,525 (1023.7k/s) ===
=== FLUSH 7-WAY (tot=26,251,721, 1.20%cyc, 202.72/1kI): cond=17,030,774(64.9%)  ret=1,595,053(6.1%)  ind=2,530,280(9.6%)  rep=281,526(1.1%)  mmu=2,438,561(9.3%)  viol=731,754(2.8%)  sys=1,643,773(6.3%) ===
"""
AOE160 = """  [t+01s] src=1024x768 -> HDMI=1024x720@1x(128,0) 1s_uniq=86fps 1s_vs=86Hz | avg_uniq=86.11fps avg_vs=86.11Hz mips=181.38 | IPC=1.14 L1Dm=6.8% L2m=3.4% TLBw=0.6% HUM=2152k/s
  [t+23s] src=1024x768 -> HDMI=1024x720@1x(128,0) 1s_uniq=86fps 1s_vs=86Hz | avg_uniq=86.19fps avg_vs=86.19Hz mips=178.83 | IPC=1.12 L1Dm=6.4% L2m=3.6% TLBw=0.7% HUM=1979k/s
  [t+24s] src=1024x768 -> HDMI=1024x720@1x(128,0) 1s_uniq=86fps 1s_vs=86Hz | avg_uniq=86.21fps avg_vs=86.21Hz mips=  2.27 | IPC=0.01 L1Dm=6.4% L2m=3.6% TLBw=0.7% HUM=1974k/s
  [t+26s] src=1024x768 -> HDMI=1024x720@1x(128,0) 1s_uniq=87fps 1s_vs=87Hz | avg_uniq=86.18fps avg_vs=86.18Hz mips= 15.84 | IPC=0.10 L1Dm=6.4% L2m=3.5% TLBw=0.6% HUM=1968k/s
=== SUMMARY (26.35s): avg_uniq_fps=86.18 fps  avg_vs=86.18 Hz  avg_mips=15.84 MIPS  HDMI=1024x720@1x+(128,0) ===
=== PMU (160.0 MHz): IPC=0.099  L1D_miss=6.4%  L2_DDR4=3.5%  TLB_walk=0.6%  UC_hit=55.7%  Flush=0.5%  HUM_hits=51,868,444 (1968.4k/s) ===
"""
AOE167 = """=== SUMMARY (26.37s): avg_uniq_fps=86.20 fps  avg_vs=86.20 Hz  avg_mips=23.78 MIPS  HDMI=1024x720@1x+(128,0) ===
=== PMU (166.6 MHz): IPC=6.278  L1D_miss=282.1%  L2_DDR4=161.7%  TLB_walk=27.4%  UC_hit=2453.1%  Flush=21.8%  HUM_hits=54,217,687 (2056.1k/s) ===
"""


def parser():
    r = pmu.read(SMAC); check((r['ipc'], r['mips'], r['fps'], r['vs'], r['seconds'], r['mhz'], r['l1d'], r['uc'], r['fki'], r['hum'], r['valid']) == (1.198, 199.8, 18.92, 60.8, 10.15, 166.6, 1.7, 56.5, 4.88, 329.3, True), 'the whole window, not the first second:', r)
    for n, t, fps, why in (('Red Alert', RA160, 33.56, 'clocks'), ('Age of Empires II, 160 MHz', AOE160, 86.18, 'events'), ('Age of Empires II, 166.7 MHz', AOE167, 86.2, 'clocks')): r = pmu.read(t); check(not r['valid'] and why + ' went round' in r['reason'] and r['fps'] == fps and r['ipc'] is r['mips'] is r['uc'] is None, n, r)
    check(pmu.read(SMAC)['fps_least'] is True and pmu.read(AOE167)['fps_least'] is None, 'a lower bound; perhaps the fields of an interlaced mode')
    x = '\n'.join(SMAC.split('\n')[3:]); check(pmu.read(x)['ipc'] == 1.198, 'without the lines in between: only one number of events is possible'); r = pmu.read(x.replace('199.80', '35.00').replace('1.198', '0.210')); check(r['ipc'] is None and 'can have' in r['reason'], 'without the lines in between, 0.210 or 2.754:', r)
    r = pmu.read(SMAC.replace('IPC=1.198', 'IPC=1.360')); check(r['ipc'] is None and 'fit' in r['reason'], 'IPC and MIPS that do not fit', r)
    r = pmu.read(SMAC + SMAC); check(r['ipc'] is None and r['fps'] is None and 'more than one' in r['reason'], 'two windows', r); r = pmu.read(SMAC[:SMAC.index('===')]); check(r['ipc'] is None and r['fps'] is None and 'no summary' in r['reason'], 'the probe was stopped', r); check(pmu.read('')['fps'] is None, 'no text')
    o = probe(World(), '--fps', 3)[0]; r = pmu.read(o + o); check(r['ipc'] is None and 'more than one' in r['reason'], 'two PMU_JSON', r); r = pmu.read(o[:-9]); check(r['ipc'] is None and 'damaged' in r['reason'], 'half of PMU_JSON', r); check(math.isnan(pmu.row(RA160, 'fps', 'ipc')[1]) and pmu.row(SMAC, 'fps', 'ipc') == (18.92, 1.198), 'row')


def oldprobe(rnd, ipc, z, s, late):
    """what the probe printed up to vd16 for this IPC and clock (MHz) after s seconds -> lines in between, the lines at the end"""
    t = 0.0; L = []
    for i in range(s):
        t += 1.005 + rnd.random() * late; c = z * 1e6 * t; I = ipc * c % 2 ** 32; C = c % 2 ** 32; L.append(f'  [t+{i + 1:02d}s] src=640x400 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=27.57fps avg_vs=74.83Hz mips={I / t / 1e6:6.2f} | IPC={I / C:.2f} L1Dm=3.2%')
    return L, [f'=== SUMMARY ({t:.2f}s): avg_uniq_fps=27.57 fps  avg_vs=74.83 Hz  avg_mips={I / t / 1e6:.2f} MIPS  HDMI=640x400@1x+(320,160) ===', f'=== PMU ({z} MHz): IPC={I / C:.3f}  L1D_miss=6.4%  L2_DDR4=3.5%  TLB_walk=0.6%  UC_hit=55.7%  Flush=0.5%  HUM_hits=51,868,444 (1968.4k/s) ===']


def incomplete():
    """Texts with something missing, twice, or damaged: a reason, never a wrong number, never an exception"""
    for n in range(4):                                                    # the outputs of before with only the last lines: the events went round, 0.099 is not the IPC
        L = AOE160.split('\n'); t = '\n'.join(L[4 - n:]); r = pmu.read(t); check(r['ipc'] is None and r['mips'] is None and r['fps'] == 86.18 and r['fps_least'] is None and 'round' in r['reason'], f'Age of Empires II with {n} lines in between', r)
    rnd = random.Random(SEED + 5); told = gone = 0
    for i in range(1500):
        ipc = rnd.random() ** 2 * 3; z = rnd.choice((160.0, 166.6)); s = rnd.choice((3, 10, 20, 25, 25, 30)); L, E = oldprobe(rnd, ipc, z, s, rnd.choice((0, 0, 0.3, 3.0))); k = rnd.choice(('all', 'few', 'last', 'none', 'any'))
        L = {'all': L, 'few': sorted(rnd.sample(L, min(3, s))), 'last': L[-rnd.randrange(1, 4):], 'none': [], 'any': [l for l in L if rnd.random() < 0.9]}[k]; r = pmu.read('\n'.join(L + E)); told += r['ipc'] is not None; gone += r['ipc'] is None
        check(r['ipc'] is None and r['reason'] or r['ipc'] is not None and abs(r['ipc'] - ipc) < 0.0011 + 0.002 * ipc, f'old text {i}, {k} of the lines, {s} s: IPC', r['ipc'], 'for', round(ipc, 3), r['reason'])
        if bad: return
    check(told > 300 and gone > 300, 'too few of one kind', told, gone)
    N = [probe(World(sampled=q, slow=0.0005), *a)[0] for q in (False, True) for a in (('--fps', 3), ('--pmu', 3))]; T = [SMAC, AOE167, *N]
    for a in T:                                                           # two windows in one text, whatever they are from
        for b in T:
            r = pmu.read(a + b); check(r['ipc'] is None and r['fps'] is None and 'more than one window' in r['reason'], 'two windows in one text', a[:40], b[:40], r)
    r = pmu.read(SMAC + N[0].split('\n')[-2]); check(r['ipc'] is None and r['fps'] is None and 'more than one window' in r['reason'], 'the text of one window, PMU_JSON of another', r)
    for o in N:
        H = o[:o.index('PMU_JSON')]; j = json.loads(o[o.index('{'):]); good = pmu.read(o); check(good['valid'] and good['ipc'] == 1.35, 'the whole text', good); check(pmu.read('PMU_JSON ' + json.dumps(j))['ipc'] == 1.35, 'PMU_JSON alone')
        def bent(what, x):
            for t in (H, ''):
                try: r = pmu.read(t + 'PMU_JSON ' + (x if isinstance(x, str) else json.dumps(x)) + '\n')
                except Exception as e: check(False, what, 'pmu.py stops:', repr(e)); return
                check(not r['valid'] and r['reason'] and all(r[k] is None for k in ('ipc', 'mips', 'l1d', 'l2', 'tlb', 'uc', 'flush', 'hum', 'fki')), what, 'must have a reason and no numbers:', r)
        for k in ('mode', 'snapshot', 'fps_least', 'events_per_clock_error', 'fps_error'): r = pmu.read(H + 'PMU_JSON ' + json.dumps({a: b for a, b in j.items() if a != k})); check(r['valid'] and r['ipc'] == 1.35 and (k != 'fps_least' or r['fps_least']), f'without {k} (older probes do not say it)', r)
        for k in ('seconds', 'mhz', 'valid', 'reason', 'events_per_clock', 'mips', 'fps', 'vs', 'counters'): bent(f'without {k}', {a: b for a, b in j.items() if a != k})
        for k in ('cyc', 'ins', 'l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush', *KINDS):
            bent(f'without the counter {k}', {**j, 'counters': {a: b for a, b in j['counters'].items() if a != k}})
            for x in (None, 'many', -1, float('nan'), True, [1]): bent(f'counter {k} = {x}', {**j, 'counters': {**j['counters'], k: x}})
        for k, x in (('seconds', 0), ('seconds', None), ('seconds', '3'), ('valid', 1), ('valid', None), ('events_per_clock', None), ('events_per_clock', 1.2), ('events_per_clock', '1.35'), ('mips', None), ('mips', 100.0), ('counters', None), ('counters', [])): bent(f'{k} = {x!r}', {**j, k: x})
        bent('no clocks', {**j, 'counters': dict.fromkeys(j['counters'], 0)})
        for x in ('', 'null', '5', '[]', '{}', '"valid"', '{"valid": true}', json.dumps(j)[:-1], json.dumps(j)[: len(json.dumps(j)) // 2], json.dumps(j) + '}'): bent(f'PMU_JSON {x[:20]}', x)


def circuit():
    """the widths, the events a clock and the places in the banks, as the circuit has them"""
    s = open(ROOT + '/soc/ku5p_pc_top.sv').read(); N = dict(ins='ret_insn_cnt_q', cyc='pmu_cyc_cnt_q', uniq_tot='vid_uniq_total_q', vs_tot='vid_vs_total_q', **{k: f'pmu_{k}_q' for k in ('l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush')}, **{k: f'pmu_fl_{k}_q' for k in KINDS})
    W = {k: int(m[1]) + 1 if (m := re.search(rf'^  logic \[(\d+):0\]\s+{n}\s*=', s, re.M)) else None for k, n in N.items()}; check(W == {**{k: w for k, (w, _) in J.PMU_COUNTERS.items()}, **J.VID_COUNTERS}, 'widths: circuit', W)
    check(int(re.search(r'logic \[(\d+):0\]\s+dbg_ret_insn_v;', s)[1]) + 1 == J.PMU_COUNTERS['ins'][1], 'events a clock')
    L = re.search(r'u_snap \(.*?\.d\(\{\n(.*?)\}\)\);', s, re.S); check(L and re.findall(r'\b(?:pmu_\w+|vid_\w+_total|ret_insn_cnt)_q\b', L[1]) == [N[k] for k in (*KINDS[::-1], 'flush', 'uc_hit', 'tlb_walk', 'l2_miss', 'hum_hit', 'l1d_miss', 'cyc', 'vs_tot', 'uniq_tot', 'ins')], 'the counters in the sample')
    for b, x in ((4, 'held[2:1]'), (5, 'held[9:3]'), (6, 'held[16:10]')): L = re.search(rf'wire \[255:0\] jtag_bank{b} = \{{(.*?)\n  \}};', s, re.S)[1]; check(x in L and not re.search(r'\b(?:pmu|vid)_\w+_q\b', L), f'bank {b} has to show the sample')


def scripts():
    """no script looks for the numbers of the probe itself: the first IPC= in the text is that of the first second"""
    s = open(ROOT + '/tools/lab/board/qscript.py').read(); m = re.search(r'^    def out\(s\): (.*)$', s, re.M); E = {'json': json}; exec('def out(s): ' + m[1], E); r = pmu.read(E['out'](argparse.Namespace(n=91, k=200, dt=3.0))); check(r['fps'] == 30.0 and r['ipc'] is None and 'QEMU' in r['reason'], 'qscript.py: what it answers instead of the probe', r)
    n = 0
    for f in sorted(glob.glob(ROOT + '/tools/**/*.py', recursive=True)):
        t = open(f, errors='replace').read(); n += 'pmu.read(' in t or 'pmu.row(' in t
        if 'ku5_jtag_probe' in t and os.path.basename(f) not in ('ku5_jtag_probe.py', 'pmu.py', 'qscript.py'):
            for m in re.finditer(r'''(['"])((?:(?!\1).)*?\b(?:IPC|avg_uniq_fps|avg_mips|L1D_miss|UC_hit)(?:=\(.*?)?)\1''', t): check('[t' in m[2], os.path.relpath(f, ROOT), 'takes', m[2], 'from the text of the probe: use pmu.read')          # ([t+..s]: the lines in between)
    check(n >= 13, 'scripts that use pmu.py', n)


if __name__ == '__main__':
    for f in (steady, rounds, windows, apart, interlaced, mixed, resets, gaps, unreadable, form, parser, incomplete, circuit, scripts):
        n = len(bad)
        try: f()
        except AssertionError: raise
        except Exception as e: check(False, f.__name__, 'stopped:', repr(e)[:300])
        print(f'{"ok  " if len(bad) == n else "FAIL"} {f.__name__}')
    print(f'probe_pmu: {len(bad)} WRONG' if bad else 'probe_pmu: PASS (counters that go round, resets, gaps, banks apart, samples, the text and its parser)'); sys.exit(bool(bad))
