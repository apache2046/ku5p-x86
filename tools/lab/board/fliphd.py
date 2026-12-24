"""fliphd.py [hold ms] [again]: FLIPCHK (all DirectDraw modes, page flips) with the capture card as the witness: EVERY HDMI picture is recorded (60 a second), identified by the numbers drawn into it and compared pixel by pixel.
A picture must be one of the two drawn pictures (whole), black (mode switch), or - for one frame at a flip - upper part one, lower part the other. A DOS box is open; the scaler: 3x up to 426x240, 2x up to 640x360, 1:1 up to 720 rows, 768 rows: one in 16 left out"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time, numpy as np
from collections import Counter
hold = next((int(x) for x in sys.argv[1:] if x.isdigit()), 200); O = (labpath.W + '/.build/lab/hdmi/flip.rgb'); U = (labpath.W + '/.build/bin/uvcrgb')
if 'again' not in sys.argv:
    from bd import B
    b = B(); b.click(400, 250); p = subprocess.Popen([U, 'rec', O, str(20 + 28 * (hold * 4 / 1000 + 1.6))]); time.sleep(1); b.type(f'd:\\flipchk {hold} d:\\flip.txt\n', 0.02); p.wait(); time.sleep(2); subprocess.run([sys.executable, '-B', 'gfile.py', 'FLIP.TXT', '--to', 'resapps'])
log = open('resapps/FLIP.TXT', errors='replace').read(); M = {int(k): (int(w), int(h), int(d)) for k, w, h, d in re.findall(r'^MODE (\d+): (\d+) x (\d+) x (\d+)', log, re.M)}
def pic(w, h, m, p):
    y, x = np.mgrid[0:h, 0:w]; i = ((x + y) & 127) + 1 if p & 1 else ((x ^ y) & 127) + 1; k = np.clip((x - 32) >> 4, 0, 31); c = (x >= 32) & (x < 160)
    i = np.where(c & (y >= 32) & (y < 48), np.where((p >> k) & 1, 255, 0), i); i = np.where(c & (y >= 64) & (y < 80), np.where((m >> k) & 1, 255, 0), i); i = np.where((x == 0) | (y == 0) | (x == w - 1) | (y == h - 1), 255, i)
    v = np.stack([(i & 7) * 4 + 1, ((i >> 3) & 7) * 4 + 1, ((i >> 6) & 3) * 8 + 1], -1); v[i == 255] = 31; v[i == 0] = 0; return v.astype(np.uint8)
OLD = 'old' in sys.argv                                         # (bitstreams up to s27: modes with doubled lines are shown 1:1, half as wide as they should be)
def shown(w, h, m, p):                                          # the whole HDMI picture, 5 bits a colour
    v = pic(w, h, m, p)[:768, :1024]; v = v.repeat(2, 0) if OLD and w <= 400 else v; H, W = v.shape[:2]; z = 2 if W <= 640 and H <= 360 else 1; v = v.repeat(z, 0).repeat(z, 1)      # (the card doubles the lines of the modes up to 400 x 300: the scaler sees 320 x 400 and doubles the columns)
    if v.shape[0] > 720: v = v[[r for r in range(v.shape[0]) if r % 16 != 15]]
    H, W = v.shape[:2]; o = np.zeros((720, 1280, 3), np.uint8); y, x = (720 - H) // 2, (1280 - W) // 2; o[y:y + H, x:x + W] = v; return o, (y, x, H, W, z)
T = [l.split() for l in open(O + '.txt')][1:]; n = len(T); t = [float(x[0]) for x in T]; k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]; a = np.memmap(O, np.uint8, 'r', shape=(n, 720, 1280, 3)); E = {}; R = {m: Counter() for m in M}; bad = []; other = 0; cur = None
for m, (w, h, d) in M.items(): E[m] = [shown(w, h, m, p) for p in (0, 1)]
geo = {m: E[m][0][1] for m in M}; seq = {m: [] for m in M}
for i in range(n):
    q = np.asarray(a[i]) >> 3; life = k[i + 1] - k[i]
    if not q.any(): other += life; continue
    best = None; nz = q.any(2); rr = np.flatnonzero(nz.any(1)); cc = np.flatnonzero(nz.any(0)); box = (int(rr[0]), int(cc[0]), int(rr[-1] - rr[0] + 1), int(cc[-1] - cc[0] + 1))
    for m in M:
        y, x, H, W, z = geo[m]
        if box != (y, x, H, W): continue
        zy = z * 2 if OLD and M[m][0] <= 400 else z; b0 = (y + 72 * zy - (72 * zy // 16 if H == 720 and M[m][1] == 768 else 0)); num = [int(q[b0, x + (40 + 16 * k) * z, 0]) for k in range(8)]
        if sum(int(v > 15) << k for k, v in enumerate(num)) != m: continue
        e = [E[m][p][0] for p in (0, 1)]
        r = [(q == e[p]).all((1, 2)) for p in (0, 1)]
        if r[0].all() or r[1].all(): best = (m, 'whole'); seq[m].append(int(r[1].all())); break
        if (r[0] | r[1]).all(): best = (m, 'two halves' if (np.diff(r[0][y + z:y + H - z].astype(int)) != 0).sum() <= 2 else 'mixed rows'); break
        s = float((q == e[0]).all(2).mean()), float((q == e[1]).all(2).mean())
        if best is None or max(s) > best[2]: best = (m, 'WRONG', max(s), (i, m, life, round(100 * max(s), 2), int(min((q != e[p]).any(2).sum() for p in (0, 1)))))      # (another mode of the same size may fit better)
    if best is None: other += life; continue
    cur = best[0]; R[cur][best[1]] += life
    if best[1] == 'WRONG': bad.append(best[3])
for m in M:
    s = seq[m]; c = sum(x != y for x, y in zip(s, s[1:])); print(f'mode {m:2} {"%dx%dx%d" % M[m]:13} HDMI frames: {dict(R[m])}, changes of the picture {c}{"   <<<" if R[m]["WRONG"] or not R[m]["whole"] or c < 3 or R[m]["mixed rows"] else ""}')
print(f'{k[-1]} frames, {other} black or not a test picture; wrong (index, mode, frames, % right, pixels):', bad[:24])
if 'list' in sys.argv:
    for m in map(int, sys.argv[sys.argv.index('list') + 1].split(',')):
        y, x, H, W, z = geo[m]; print('mode', m, M[m]); prev = None; c = 0
        for i in range(n):
            q = np.asarray(a[i]) >> 3
            if not q.any(): continue
            r = [(q[y:y + H, x:x + W] == E[m][p][0][y:y + H, x:x + W]).all(2) for p in (0, 1)]; s = [float(v.mean()) for v in r]
            if max(s) < 0.35 or int(q[y + 68, x + 40 + 0, 0] > 15) != (m & 1): continue
            if c < 40: rows = r[0].all(1).astype(int) * 1 + r[1].all(1) * 2; print(f'   {t[i]:.3f} s frame {k[i]} stands {k[i + 1] - k[i]}: picture 0 {100 * s[0]:.1f} %, picture 1 {100 * s[1]:.1f} %; whole rows of 0: {int((rows == 1).sum())}, of 1: {int((rows == 2).sum())}, neither {int((rows == 0).sum())}'); c += 1
