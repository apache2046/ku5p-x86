"""pmu.py <file>...: what ku5_jtag_probe.py --fps N or --pmu N has printed -> the values of the WHOLE window, all of the same window. In a script: pmu.read(text)['ipc'].
Never take the first "IPC=" of the text: the lines [t+01s] are the window up to there. A value that is missing, ambiguous or not valid is None, 'reason' says why. Outputs without the line PMU_JSON are from the
time when the probe took the last snapshot minus the first: the counters have 32 bits and went round, the events after about 20 s. Such a window has a frame rate, but no IPC"""
import json, re, sys
KEYS = ('fps', 'vs', 'seconds', 'mhz', 'ipc', 'mips', 'l1d', 'l2', 'tlb', 'uc', 'flush', 'hum', 'fki')          # l1d ... flush: % of the clocks; hum: thousands a second; fki: flushes in 1000 events. (ipc: retired events a clock, not the IPC of the simulator)


def read(o):
    r = dict.fromkeys(KEYS); r.update(valid=False, reason=''); J = re.findall(r'^PMU_JSON (.*)', o, re.M); S = re.findall(r'^=== SUMMARY \(([\d.]+)s\): (.*)', o, re.M); P = re.findall(r'^=== PMU \(([\d.]+) MHz\): (.*)', o, re.M)
    if len(J) > 1 or not J and (len(S) > 1 or len(P) > 1): r['reason'] = 'more than one window in this text'; return r
    if J:
        try: j = json.loads(J[0]); c = j['counters']; r.update({k: j[k] for k in ('fps', 'vs', 'seconds', 'mhz', 'mips', 'valid', 'reason')}, ipc=j['events_per_clock'])
        except (ValueError, KeyError) as e: r['reason'] = f'PMU_JSON is damaged: {e!r}'[:120]; return r
        if r['valid']:
            for k, n in (('l1d', 'l1d_miss'), ('l2', 'l2_miss'), ('tlb', 'tlb_walk'), ('uc', 'uc_hit'), ('flush', 'flush')): r[k] = round(100 * c[n] / max(1, c['cyc']), 1)
            r['hum'] = round(c['hum_hit'] / j['seconds'] / 1e3, 1); r['fki'] = round(1000 * sum(c[k] for k in ('cond', 'ret', 'ind', 'rep', 'mmu', 'viol', 'sys')) / max(1, c['ins']), 2) if 'cond' in c else None
        return r
    if not S: r['reason'] = 'no summary: the probe did not reach its end'; return r
    g = lambda k, t: float(m[1]) if (m := re.search(k + r'=([\d.]+)', t)) else None
    s = r['seconds'] = float(S[0][0]); r['fps'], r['vs'] = g('avg_uniq_fps', S[0][1]), g('avg_vs', S[0][1]); mips = g('avg_mips', S[0][1])
    if not P or mips is None or g('IPC', P[0][1]) is None: r['reason'] = 'no counters in this text'; return r
    z = r['mhz'] = float(P[0][0]); ipc = g('IPC', P[0][1]); L = [(int(a), float(x)) for a, x in re.findall(r'^\s*\[t\+(\d+)s\].* mips=\s*([\d.]+)', o, re.M)]; E = [x * a * s / L[-1][0] for a, x in L]; T = 2 ** 32 / 1e6          # (E: million events up to each line)
    if 1.002 * z * s >= T: r['reason'] = f'old probe: the clocks went round in these {s} s'
    elif any(b < a - T / 2 for a, b in zip(E, E[1:])): r['reason'] = f'old probe: the retired events went round in these {s} s'
    elif not L and mips * s + T <= 3 * z * s: r['reason'] = f'old probe: the retired events can have gone round in these {s} s'
    elif abs(mips / z - ipc) > ipc * (0.01 + 0.15 / s) + 0.005: r['reason'] = 'IPC, MIPS and clock do not fit together'
    else:
        r.update(valid=True, ipc=ipc, mips=mips, l1d=g('L1D_miss', P[0][1]), l2=g('L2_DDR4', P[0][1]), tlb=g('TLB_walk', P[0][1]), uc=g('UC_hit', P[0][1]), flush=g('Flush', P[0][1]))
        if m := re.search(r'\(([\d.]+)k/s\)', P[0][1]): r['hum'] = float(m[1])
        if m := re.search(r'^=== FLUSH .*?([\d.]+)/1kI', o, re.M): r['fki'] = float(m[1])
    return r


def row(o, *K): r = read(o); return tuple(float('nan') if r[k] is None else r[k] for k in K)          # for tables and means: what is not valid is nan


if __name__ == '__main__':
    for f in sys.argv[1:]: r = read(open(f, errors='replace').read()); print(f + ':', '  '.join(f'{k} {r[k]}' for k in KEYS if r[k] is not None), '' if r['valid'] else 'NOT VALID: ' + r['reason'])
