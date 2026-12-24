"""curhd.py [seconds] [again]: the hardware cursor on the HDMI output: the mouse moves in circles over the empty part of the desktop; EVERY HDMI picture must be the background plus one whole cursor at one place.
A picture whose upper part shows the cursor at one place and the lower part at another one is counted apart (position changed while the cursor was being displayed)"""
import os; os.chdir('/tmp/ku5/board/')
import math, subprocess, sys, time, numpy as np
from PIL import Image
O = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/lab/hdmi/cur.rgb'; U = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/bin/uvcrgb'; T = float(next((x for x in sys.argv[1:] if x.replace('.', '').isdigit()), 12))
if 'again' not in sys.argv:
    from bd import B
    b = B(); print(b.snap('q5.png')); b.move(560, 200); time.sleep(0.5); p = subprocess.Popen([U, 'rec', O, str(T + 1), '400', '66', '632', '560']); time.sleep(0.8); t0 = time.time(); n = 0
    while time.time() - t0 < T: w = (time.time() - t0) * 4; b.mouse(int(round(6 * math.cos(w))), int(round(5 * math.sin(w)))); n += 1; time.sleep(0.004)
    p.wait(); print(n, 'mouse messages')
L = [l.split() for l in open(O + '.txt')][1:]; n = len(L); a = np.memmap(O, np.uint8, 'r', shape=(n, 560, 632, 3)); k = [int(x[1]) for x in L] + [int(L[-1][1]) + 1]
s = np.stack([np.asarray(a[i]) for i in range(0, n, max(1, n // 41))]); bg = np.median(s, 0).astype(np.uint8); d0 = (np.asarray(a[0]) != bg).any(2); r = np.flatnonzero(d0.any(1)); c = np.flatnonzero(d0.any(0)); cur = np.asarray(a[0])[r[0]:r[-1] + 1, c[0]:c[-1] + 1]; m = d0[r[0]:r[-1] + 1, c[0]:c[-1] + 1]; h, w = m.shape; print('cursor', w, 'x', h, int(m.sum()), 'dots')
R = {'whole': 0, 'none': 0, 'in two parts': 0, 'WRONG': 0}; bad = []; pos = []
for i in range(n):
    q = np.asarray(a[i]); d = (q != bg).any(2); life = k[i + 1] - k[i]
    if not d.any(): R['none'] += life; continue
    r = np.flatnonzero(d.any(1)); c = np.flatnonzero(d.any(0)); y, x = int(r[0]), int(c[0])
    if (len(r), int(c[-1]) - x + 1) == (h, w) and (d[y:y + h, x:x + w] == m).all() and (q[y:y + h, x:x + w][m] == cur[m]).all(): R['whole'] += life; pos.append((x, y)); continue
    e = bg.copy(); bad.append((i, life, x, y, int(d.sum()))); R['WRONG'] += life
print('HDMI frames:', R, '; places', len(set(pos)), '; largest step', max(max(abs(u - v) for u, v in zip(p, q)) for p, q in zip(pos, pos[1:])) if len(pos) > 1 else 0)
S = Image.new('RGB', (1920, 200 * max(1, (len(bad[:24]) + 7) // 8)))
for j, (i, life, x, y, z) in enumerate(bad[:24]): print(i, life, x, y, z, 'dots'); S.paste(Image.fromarray(np.asarray(a[i])[max(0, y - 8):y + 40, max(0, x - 8):x + 50]).resize((232, 192), Image.NEAREST), (j % 8 * 240, j // 8 * 200))
S.save('cur.png')
