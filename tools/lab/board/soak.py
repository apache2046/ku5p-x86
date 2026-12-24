"""soak.py <tag> <minutes> [numbers of the replays in the list, default 0,7]: long test: the replays BOTA and LONG at x16 again and again, from the desktop. A replay is computed again by the game itself: one wrong result of the processor and the units go other ways. So
the picture at its end is compared with that of the first round (upper part, without the panel), and the time with the median. Stops with an X-ray when a replay does not end. Log res64/<tag>_soak.txt"""
import os; os.chdir('/tmp/ku5/board/')
import json, statistics, subprocess, sys, time
import numpy as np
from PIL import Image
tag, mins = sys.argv[1], float(sys.argv[2]); IX = tuple(map(int, sys.argv[3].split(','))) if len(sys.argv) > 3 else (0, 7); PY = [sys.executable, '-B']; OUT = open(f'res64/{tag}_soak.txt', 'a', buffering=1); P = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py'
def say(*a): s = time.strftime('%H:%M:%S ') + ' '.join(map(str, a)); print(s, flush=True); OUT.write(s + '\n')
r = subprocess.run(PY + ['scall.py', tag + 'soak', 'none'], capture_output=True, text=True); say(r.stdout.strip().replace('\n', ' | ')[-200:])
import sc
b = sc.b; t0 = time.time(); T = {i: [] for i in IX}; REF = {}; n = bad = 0
while time.time() - t0 < mins * 60:
    for i in IX:
        t = f'{tag}_soak'; f = f'res_{t}_{i}.json'
        if os.path.exists(f): os.remove(f)
        try: r = subprocess.run(PY + ['screplay.py', str(i), t], capture_output=True, text=True, timeout=1000)
        except subprocess.TimeoutExpired: r = None
        if not os.path.exists(f): bad += 1; say(f'round {n} replay {i}: NOT FINISHED', (r.stderr[-300:] if r else 'timeout')); say(subprocess.run(['python3', '-B', P, '--xray'], capture_output=True, text=True).stdout[-1500:]); b.snap(f'soak_{tag}_stop.png'); sys.exit(1)
        d = json.load(open(f)); m = max(p for _, p in d['prog']); end = next(x for x, p in d['prog'] if p >= m - 1e-6); time.sleep(1.5); b.snap(f'soak_{tag}_{i}.png'); a = np.asarray(Image.open(f'soak_{tag}_{i}.png').convert('RGB')).astype(int)[:300]
        if i not in REF: REF[i] = a; b.snap(f'soak_{tag}_{i}_ref.png')
        same = float((np.abs(a - REF[i]).max(axis=2) < 8).mean()) if a.shape == REF[i].shape else 0.0; T[i].append(end); w = abs(end / statistics.median(T[i]) - 1) > 0.05 or m < 0.99 or same < 0.80; bad += w
        if w: b.snap(f'soak_{tag}_{i}_odd{n}.png')
        say(f'round {n} replay {i}: {end:.1f} s, progress {100 * m:.0f}%, picture at the end {100 * same:.1f}% as in round 0' + ('   <-- LOOK' if w else '')); time.sleep(2)
    n += 1
say(f'{n} rounds, {time.time() - t0:.0f} s, {bad} to look at; medians {' / '.join('%.1f' % statistics.median(v) for v in T.values())} s'); sys.exit(bad > 0)
