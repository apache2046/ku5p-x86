#!/usr/bin/env python3
"""
test_probe_pmu.py: tools/ku5_jtag_probe.py --fps and --pmu without a board, and tools/lab/board/pmu.py, which reads what they print. The whole program runs; only the scan chain, the clock of the
computer and the counters behind the chain are made here: they are as wide as they like and show the probe their lowest 32 (18) bits, as soc/ku5p_pc_top.sv does.   [seed]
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
    computer sleeps; dead: from .. to nothing can be read; other: (second, MHz) from then on another bitstream; slow: longest time of a transfer in s; ppm: how far the clock of the board is off"""
    CLOCK_MONOTONIC = 6

    def __init__(w, hz=F167, rate=RATE, start=98765, fps=45.0, vs=60.0, resets=(), late={}, naps={}, dead=None, other=None, slow=0.0, ppm=0, seed=0, banks=(0, 4, 5, 6)):
        w.hz, w.rate, w.fps, w.vs, w.resets, w.late, w.naps, w.dead, w.other, w.slow, w.banks = hz * (1 + ppm / 1e6), {**RATE, **rate}, fps, vs, sorted(resets), late, naps, dead, other, slow, banks
        w.mhz = int(hz / 1e5); w.rnd = random.Random(seed); w.t = 0.0; w.off = 0.0; w.sleeps = w.shots = 0; w.log = {b: [] for b in range(8)}
        w.start = start if isinstance(start, dict) else dict.fromkeys(('cyc', 'uniq_tot', 'vs_tot', *w.rate), start)

    def clock_gettime(w, n): return 5000 + w.t
    def time(w): return 1.8e9 + w.t
    def monotonic(w): return 5000 + w.t - w.off                         # (stands still while the computer sleeps)
    def sleep(w, x): w.sleeps += 1; n = w.naps.get(w.sleeps, 0); w.off += n; w.t += x + w.late.get(w.sleeps, 0) + n + w.rnd.random() * w.slow

    def true(w):
        """all counters now"""
        t0, held = None, False
        for a, d in w.resets:
            if w.t >= a: t0, held = a + d, w.t < a + d
        if w.other and w.t >= w.other[0]: t0 = w.other[0]
        c = 0 if held else int(w.hz * (w.t - (t0 or 0))); s = w.start if t0 is None else dict.fromkeys(w.start, 0); n = {k: s[k] + c * round(r * 1e6) // 10 ** 6 for k, r in w.rate.items()}
        v = int(c / w.hz * w.vs); return {**n, 'cyc': s['cyc'] + c, 'flush': sum(n[k] for k in KINDS), 'uniq_tot': s['uniq_tot'] + int(v * w.fps / w.vs), 'vs_tot': s['vs_tot'] + v}

    def capture(w, bank):
        if w.dead and w.dead[0] <= w.t < w.dead[1]: return (1 << 256) - 1 if w.sleeps & 1 else 0
        if bank not in w.banks: return 0
        n = w.true(); w.log[bank].append(n); mhz = w.other[1] if w.other and w.t >= w.other[0] else w.mhz; q = lambda k: n[k] & 0xFFFFFFFF
        W = {0: [0] * 4 + [q('ins'), 0, 0, 0x55AA << 16], 4: [0] * 3 + [640 << 21 | 400 << 11 | 320, 640 << 21 | 400 << 11 | 1 << 9 | 160, q('uniq_tot'), 74 << 25 | 28 << 18 | n['vs_tot'] & 0x3FFFF, 0x55A4 << 16],
             5: [*map(q, ('cyc', 'l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush')), 0x55A5 << 16 | mhz], 6: [*map(q, KINDS), 0x55A6 << 16]}[bank]
        return sum(x << 32 * i for i, x in enumerate(W))

    def grown(w):
        """what the counters have really grown by between the first and the last snapshot"""
        d = lambda b, K: {k: w.log[b][-1][k] - w.log[b][0][k] for k in K if len(w.log[b]) > 1}
        return {**d(0, ['ins']), **d(4, ['uniq_tot', 'vs_tot']), **d(5, ['cyc', 'l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush']), **d(6, KINDS)}


class Board(J.FtdiJtag):
    """the scan chain of USER4: what is shifted in at the end chooses the bank of the next capture"""
    def __init__(s, *a): s.bank = 0
    def close(s): pass
    def reset_to_idle(s): s.bank = 0
    def shift_ir(s, ir, n=6): assert ir == J.IR_USER4
    def shift_dr(s, cmd, n):
        w = J.time; w.shots += s.bank == 5; v = w.capture(s.bank); w.t += 0.0004 + w.rnd.random() * w.slow
        if cmd >> 16 & 0xFFFF == 0xA55A: s.bank = cmd >> 4 & 7
        return v


def probe(w, *a):
    """ku5_jtag_probe.py with these arguments -> what it prints, PMU_JSON, what pmu.py makes of it"""
    J.time = w; J.FtdiJtag = Board; sys.argv = ['probe', *map(str, a)]; o = io.StringIO()
    with contextlib.redirect_stdout(o): J.main()
    o = o.getvalue(); L = o.rstrip('\n').split('\n'); check(L[-1].startswith('PMU_JSON {') and o.count('PMU_JSON') == 1, 'the last line is not PMU_JSON', a, L[-1][:80]); return o, json.loads(L[-1][9:]), pmu.read(o)


def old(o, k): m = re.findall(k + r'=([\d.]+)', o); return float(m[-1]) if m else None          # (as scripts did: the last one of the text)


def right(what, w, o, j, r):
    """a window that must be valid, against the true counters"""
    n = w.grown(); c = n['cyc']; check(j['valid'] and not j['reason'] and not j['fps_reason'] and r['valid'], what, 'must be valid:', j['reason'], j['fps_reason']); check(j['counters'] == n, what, 'counters', {k: (j['counters'].get(k), x) for k, x in n.items() if j['counters'].get(k) != x})
    if not j['valid']: return
    check(j['events_per_clock'] == round(n['ins'] / c, 3) == r['ipc'], what, 'IPC', j['events_per_clock'], n['ins'] / c); check(abs(r['mips'] - n['ins'] / j['seconds'] / 1e6) < 0.02 + r['mips'] * 0.002, what, 'MIPS', r['mips'])
    check(abs(r['fps'] - n['uniq_tot'] / j['seconds']) < 0.02 + r['fps'] * 0.002, what, 'fps', r['fps']); check(r['uc'] == round(100 * n['uc_hit'] / c, 1) == old(o, 'UC_hit') <= 100, what, 'UC_hit', r['uc']); check(r['l1d'] == round(100 * n['l1d_miss'] / c, 1), what, 'L1D')
    check(old(o, 'IPC') == round(n['ins'] / c, 3), what, 'IPC in the text', old(o, 'IPC')); T = re.search(r'FLUSH 7-WAY \(tot=([\d,]+), ([\d.]+)%cyc, ([\d.]+)/1kI\): (.*) ===', o); x = [int(y.replace(',', '')) for y in re.findall(r'=([\d,]+)\(', T[4])]
    check(x == [n[k] for k in KINDS] and sum(x) == int(T[1].replace(',', '')) and abs(sum(map(float, re.findall(r'\(([\d.]+)%\)', T[4]))) - 100) < 0.4, what, 'flush split', x); check(abs(sum(x) - n['flush']) < 20 + n['flush'] * 0.02, what, 'flushes', sum(x), n['flush']); check(r['fki'] == float(T[3]), what, 'flushes in 1000')


def steady():
    """constant rates: the numbers are known beforehand. Longer than the first round of the events (19 s) and of the clocks (26 s)"""
    for s in (5, 10, 18, 19, 20, 25, 26, 40, 60, 61):
        w = World(); o, j, r = probe(w, '--fps', s); right(f'--fps {s}', w, o, j, r); check((r['ipc'], r['uc'], r['mips']) == (1.35, 63.0, 225.0) and abs(r['fps'] - 45) < 2.1 / s, f'--fps {s}: not 1.350, 63.0 %, 225.00 MIPS, 45 fps:', r)
        check(w.shots == s + 1, f'--fps {s}: {w.shots} snapshots')
    w = World(rate={'ins': 3.0}); o, j, r = probe(w, '--fps', 9); right('three events in every clock', w, o, j, r); check((r['ipc'], r['mips']) == (3.0, 500.0), 'three events in every clock:', r)


def rounds():
    """any rates, starts and clocks, transfers that take long, a computer that is late: exact, and no line in between shows what cannot be"""
    rnd = random.Random(SEED); most = 0
    for i in range(60):
        hz = rnd.choice((100e6, 125e6, 160e6, 164383562, F167, 200e6)); a = rnd.random() * 3; k = [rnd.random() ** 3 * 0.1 for _ in KINDS]; s = rnd.choice((3, 12, 30, 90, 200)); start = {x: rnd.choice((0, rnd.getrandbits(32), 2 ** 32 - 1 - rnd.getrandbits(20))) for x in ('cyc', 'uniq_tot', 'vs_tot', *RATE)}
        rate = {**{x: rnd.choice((0, rnd.random(), 1)) for x in RATE}, 'ins': rnd.choice((a, 0.0, 3.0)), **dict(zip(KINDS, k))}
        w = World(hz, rate, start, fps=rnd.random() * 60, vs=rnd.choice((60, 75, 160)), slow=rnd.choice((0, 0.002, 0.05)), ppm=rnd.uniform(-400, 400), late={rnd.randrange(1, s + 1): rnd.random() * 2.5 for _ in range(3)}, seed=i)
        o, j, r = probe(w, '--fps', s); right(f'random {i}', w, o, j, r); most = max(most, max(j['counters'].values(), default=0) >> 32); L = re.findall(r'^  \[t\+(\d+)s\] .* mips= *([\d.]+) \| IPC=([\d.]+) L1Dm=([\d.]+)% L2m=([\d.]+)% TLBw=([\d.]+)%', o, re.M)
        check(len(L) == s, f'random {i}: {len(L)} lines in between for {s} s')
        for q, l in enumerate(L):
            c = w.log[5][q + 1]['cyc'] - w.log[5][0]['cyc']; e = (w.log[0][q + 1]['ins'] - w.log[0][0]['ins']) / c; x = [float(y) for y in l[1:]]; ok = abs(x[1] - e) < 0.0051 and x[1] <= 3.006 + 12 * w.slow / (q + 1) and x[0] <= 3 * 1.05 * hz / 1e6 and max(x[2:]) <= 100
            if not ok: check(False, f'random {i}, line {l[0]}: not possible or wrong: {l}, right is {e:.3f}'); break
    check(most >= 3, 'no counter went round often enough', most)
    w = World(start={**dict.fromkeys(('cyc', 'uniq_tot', *RATE), 5), 'vs_tot': 200000}, vs=75.0); o, j, r = probe(w, '--fps', 7300); right('two hours', w, o, j, r); check(j['counters']['vs_tot'] > 2 * 2 ** 18, 'two hours: the 18 bits have to go round twice', j['counters']['vs_tot'])


def windows():
    """--pmu reads long windows in parts, and not more often than necessary"""
    for s in (1, 4, 5, 25, 40, 120):
        w = World(slow=0.002); o, j, r = probe(w, '--pmu', s); right(f'--pmu {s}', w, o, j, r); check(w.shots <= s // 4 + 2 and (s > 4 or w.shots == 2), f'--pmu {s}: {w.shots} snapshots'); check(o.split('\n')[1].startswith('  IPC='), f'--pmu {s}: the second line has to be the values'); check(j['mode'] == 'pmu' and abs(j['seconds'] - s) < 0.1 + s / 100, f'--pmu {s}: seconds')
    w = World(rate={'ins': 3.0}, slow=0.002, late={2: 3.0}); o, j, r = probe(w, '--pmu', 20); right('--pmu 20, three events in every clock, late by 3 s', w, o, j, r)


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
        w = World(start=start, resets=[(t, rnd.choice((1e-6, 0.3, 4.0)))], slow=0.002, seed=i); o, j, r = probe(w, *(('--fps', 12) if i % 4 else ('--pmu', 12)))
        if w.log[5][-1]['cyc'] < w.log[5][0]['cyc'] or w.log[5][-1]['ins'] < w.log[5][0]['ins'] or t < 11: refused(f'reset {i} at {t:.2f} s', o, j, r, 'was reset', False)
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
GOLD = """  [t+01s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=44.93fps avg_vs=59.90Hz mips=225.00 | IPC=1.35 L1Dm=1.8% L2m=0.6% TLBw=1.2% HUM=200k/s
  [t+02s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=44.93fps avg_vs=59.90Hz mips=225.00 | IPC=1.35 L1Dm=1.8% L2m=0.6% TLBw=1.2% HUM=200k/s
  [t+03s] src=640x400 -> HDMI=640x400@1x(320,160) 1s_uniq=28fps 1s_vs=74Hz | avg_uniq=44.93fps avg_vs=59.90Hz mips=225.00 | IPC=1.35 L1Dm=1.8% L2m=0.6% TLBw=1.2% HUM=200k/s
=== SUMMARY (3.00s): avg_uniq_fps=44.93 fps  avg_vs=59.90 Hz  avg_mips=225.00 MIPS  HDMI=640x400@1x+(320,160) ===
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
    x = '\n'.join(SMAC.split('\n')[3:]); check(pmu.read(x)['ipc'] == 1.198, 'without the lines in between: only one number of events is possible'); r = pmu.read(x.replace('199.80', '35.00').replace('1.198', '0.210')); check(r['ipc'] is None and 'can have' in r['reason'], 'without the lines in between, 0.210 or 2.754:', r)
    r = pmu.read(SMAC.replace('IPC=1.198', 'IPC=1.360')); check(r['ipc'] is None and 'fit' in r['reason'], 'IPC and MIPS that do not fit', r)
    r = pmu.read(SMAC + SMAC); check(r['ipc'] is None and r['fps'] is None and 'more than one' in r['reason'], 'two windows', r); r = pmu.read(SMAC[:SMAC.index('===')]); check(r['ipc'] is None and r['fps'] is None and 'no summary' in r['reason'], 'the probe was stopped', r); check(pmu.read('')['fps'] is None, 'no text')
    o = probe(World(), '--fps', 3)[0]; r = pmu.read(o + o); check(r['ipc'] is None and 'more than one' in r['reason'], 'two PMU_JSON', r); r = pmu.read(o[:-9]); check(r['ipc'] is None and 'damaged' in r['reason'], 'half of PMU_JSON', r); check(math.isnan(pmu.row(RA160, 'fps', 'ipc')[1]) and pmu.row(SMAC, 'fps', 'ipc') == (18.92, 1.198), 'row')


def circuit():
    """the widths, the events a clock and the places in the banks, as the circuit has them"""
    s = open(ROOT + '/soc/ku5p_pc_top.sv').read(); N = dict(ins='ret_insn_cnt_q', cyc='pmu_cyc_cnt_q', uniq_tot='vid_uniq_total_q', vs_tot='vid_vs_total_q', **{k: f'pmu_{k}_q' for k in ('l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush')}, **{k: f'pmu_fl_{k}_q' for k in KINDS})
    W = {k: int(m[1]) + 1 if (m := re.search(rf'^  logic \[(\d+):0\]\s+{n}\s*=', s, re.M)) else None for k, n in N.items()}; check(W == {**{k: w for k, (w, _) in J.PMU_COUNTERS.items()}, **J.VID_COUNTERS}, 'widths: circuit', W)
    check(int(re.search(r'logic \[(\d+):0\]\s+dbg_ret_insn_v;', s)[1]) + 1 == J.PMU_COUNTERS['ins'][1], 'events a clock')
    for b, K in ((5, ['flush', 'uc_hit', 'tlb_walk', 'l2_miss', 'hum_hit', 'l1d_miss', 'cyc']), (6, KINDS[::-1])): L = re.search(rf'wire \[255:0\] jtag_bank{b} = \{{(.*?)\n  \}};', s, re.S)[1]; check(re.findall(r'\bpmu_\w+_q\b', L) == [N[k] for k in K], f'bank {b}')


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
    for f in (steady, rounds, windows, resets, gaps, unreadable, form, parser, circuit, scripts):
        n = len(bad)
        try: f()
        except AssertionError: raise
        except Exception as e: check(False, f.__name__, 'stopped:', repr(e)[:300])
        print(f'{"ok  " if len(bad) == n else "FAIL"} {f.__name__}')
    print(f'probe_pmu: {len(bad)} WRONG' if bad else 'probe_pmu: PASS (counters that go round, resets, gaps, the text and its parser)'); sys.exit(bool(bad))
