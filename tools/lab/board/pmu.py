"""pmu.py <file>...: what ku5_jtag_probe.py --fps N or --pmu N has printed -> the values of the WHOLE window, all of the same window. In a script: pmu.read(text)['ipc'].
Never take the first "IPC=" of the text: the lines [t+01s] are the window up to there. A value that is missing, ambiguous or not valid is None, 'reason' says why. Outputs without the line PMU_JSON are from the
time when the probe took the last snapshot minus the first: the counters have 32 bits and went round, the events after about 20 s. Such a window has a frame rate, but no IPC.
fps: changes of the source picture a second. fps_least True: only a lower bound (bitstreams up to vd16 miss some changes, see ku5_jtag_probe.py), None: perhaps only the fields of an interlaced mode. ipc_err, fps_err: how far the value can be off at most, None: not known"""
import json, re, sys
KEYS = ('fps', 'vs', 'seconds', 'mhz', 'ipc', 'mips', 'l1d', 'l2', 'tlb', 'uc', 'flush', 'hum', 'fki')          # l1d ... flush: % of the clocks; hum: thousands a second; fki: flushes in 1000 events. (ipc: retired events a clock, not the IPC of the simulator)
FL = ('cond', 'ret', 'ind', 'rep', 'mmu', 'viol', 'sys'); num = lambda x: type(x) in (int, float) and 0 <= x < 1e18          # (not NaN, not True, no text)


def least(fps, vs, o): return None if fps is None or fps == vs and 'x720@' in o else True          # up to vd16; more than 720 rows on the screen and every vertical sync a new picture: perhaps an interlaced mode


def new(j, W, o):
    """the object behind PMU_JSON, seconds of the windows in the text around it, the text -> values, or a text: why it cannot be used"""
    if not isinstance(j, dict) or not isinstance(j.get('counters'), dict): return 'PMU_JSON is damaged: no counters'
    c = j['counters']; m = [k for k in ('seconds', 'fps', 'vs', 'mhz', 'mips', 'events_per_clock', 'valid', 'reason') if k not in j]
    if m: return f'PMU_JSON is damaged: no {", ".join(m)}'
    if type(j['valid']) is not bool or not num(j['seconds']) or any(j[k] is not None and not num(j[k]) for k in ('fps', 'vs', 'mhz', 'mips', 'events_per_clock')): return 'PMU_JSON is damaged: something is not a number'
    if any(abs(w - j['seconds']) > 0.006 for w in W): return f'more than one window: the text is of {W[0]} s, PMU_JSON of {j["seconds"]} s'
    r = {k: j[k] for k in ('fps', 'vs', 'seconds', 'mhz', 'valid', 'reason')}; r.update(reason=j['reason'] or (j.get('fps_reason') or 'no pictures') * (j['fps'] is None), fps_least=j['fps_least'] if 'fps_least' in j and j['fps'] is not None else least(j['fps'], j['vs'], o), fps_err=j.get('fps_error'), ipc_err=j.get('events_per_clock_error'))
    if not j['valid']: return r
    m = [k for k in ('cyc', 'ins', 'l1d_miss', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush', 'hum_hit', *(FL if set(FL) & set(c) else ())) if not num(c.get(k))]
    if m: return f'PMU_JSON is damaged: no counter {", ".join(m)}'
    if not c['cyc'] or not j['seconds'] or not num(j['events_per_clock']) or not num(j['mips']) or abs(j['events_per_clock'] - c['ins'] / c['cyc']) > 0.0006 or abs(j['mips'] - c['ins'] / j['seconds'] / 1e6) > 0.02 + 0.002 * j['mips']: return 'PMU_JSON is damaged: its values do not fit its counters'
    r.update(ipc=j['events_per_clock'], mips=j['mips'], hum=round(c['hum_hit'] / j['seconds'] / 1e3, 1), fki=round(1000 * sum(c[k] for k in FL) / max(1, c['ins']), 2) if 'cond' in c else None)
    r.update({k: round(100 * c[n] / c['cyc'], 1) for k, n in (('l1d', 'l1d_miss'), ('l2', 'l2_miss'), ('tlb', 'tlb_walk'), ('uc', 'uc_hit'), ('flush', 'flush'))}); return r


def read(o):
    r = dict.fromkeys((*KEYS, 'fps_least', 'fps_err', 'ipc_err')); r.update(valid=False, reason=''); J = re.findall(r'^PMU_JSON (.*)', o, re.M); S = re.findall(r'^=== SUMMARY \(([\d.]+)s\): (.*)', o, re.M); P = re.findall(r'^=== PMU \(([\d.]+) MHz\): (.*)', o, re.M)
    W = [float(s[0]) for s in S] + [float(s) for s in re.findall(r'^=== KU5P-X86 Hardware PMU \(([\d.]+)s @', o, re.M)]
    if max(len(J), len(W), len(P), len(re.findall(r'^\s*\[t\+0*1s\]', o, re.M))) > 1: r['reason'] = 'more than one window in this text'; return r
    if J:
        try: j = json.loads(J[0])
        except ValueError as e: r['reason'] = f'PMU_JSON is damaged: {e!r}'[:120]; return r
        x = new(j, W, o); r.update(x if isinstance(x, dict) else {'reason': x}); return r
    if not S: r['reason'] = 'no summary: the probe did not reach its end'; return r
    g = lambda k, t: float(m[1]) if (m := re.search(k + r'=([\d.]+)', t)) else None
    s = r['seconds'] = float(S[0][0]); r['fps'], r['vs'] = g('avg_uniq_fps', S[0][1]), g('avg_vs', S[0][1]); r['fps_least'] = least(r['fps'], r['vs'], o); mips = g('avg_mips', S[0][1])
    if not P or mips is None or g('IPC', P[0][1]) is None: r['reason'] = 'no counters in this text'; return r
    z = r['mhz'] = float(P[0][0]); ipc = g('IPC', P[0][1]); L = [(int(a), float(x)) for a, x in re.findall(r'^\s*\[t\+(\d+)s\].* mips=\s*([\d.]+)', o, re.M)]; T = 2 ** 32 / 1e6; E = [x * a for a, x in L] + [mips * s]          # (E: million events up to each line and to the end)
    one = mips * s + T > 3 * z * s; every = [a for a, x in L] == list(range(1, len(L) + 1)) and 3 * z * (s - len(L) + 1) < T / 2          # only one number of events is possible; every second has its line, so none can hide that the events went round
    if 1.002 * z * s >= T: r['reason'] = f'old probe: the clocks went round in these {s} s'
    elif any(b < a - T / 2 for a, b in zip(E, E[1:])): r['reason'] = f'old probe: the retired events went round in these {s} s'
    elif not one and not every: r['reason'] = f'old probe: the retired events can have gone round in these {s} s' + ' (lines are missing)' * bool(L)
    elif abs(mips / z - ipc) > ipc * (0.01 + 0.15 / s) + 0.005: r['reason'] = 'IPC, MIPS and clock do not fit together'
    else:
        r.update(valid=True, ipc=ipc, mips=mips, l1d=g('L1D_miss', P[0][1]), l2=g('L2_DDR4', P[0][1]), tlb=g('TLB_walk', P[0][1]), uc=g('UC_hit', P[0][1]), flush=g('Flush', P[0][1]))
        if m := re.search(r'\(([\d.]+)k/s\)', P[0][1]): r['hum'] = float(m[1])
        if m := re.search(r'^=== FLUSH .*?([\d.]+)/1kI', o, re.M): r['fki'] = float(m[1])
    return r


def row(o, *K): r = read(o); return tuple(float('nan') if r[k] is None else r[k] for k in K)          # for tables and means: what is not valid is nan


if __name__ == '__main__':
    for f in sys.argv[1:]: r = read(open(f, errors='replace').read()); print(f + ':', '  '.join(f'{k} {">= " * bool(k == "fps" and r["fps_least"])}{r[k]}' for k in KEYS if r[k] is not None), '' if r['valid'] else 'NOT VALID: ' + r['reason'])
