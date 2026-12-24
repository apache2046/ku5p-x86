"""fliprunhd.py [ms] [again]: FLIPRUN on the board, every HDMI picture: is it of one colour? The number of the picture is in the colour (red + 31 * green), so skipped or repeated pictures are seen, too"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time, numpy as np
from collections import Counter
W = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/'; O = W + '.build/lab/hdmi/fliprun.rgb'; ms = next((int(x) for x in sys.argv[1:] if x.isdigit()), 1500)
if 'again' not in sys.argv:
    import run
    from bd import B
    b = B(); p = subprocess.Popen([W + '.build/bin/uvcrgb', 'rec', O, str(10 + 16 * (ms / 1000 + 1.6))]); run.start(f'd:\\fliprun {ms} d:\\fliprun.txt', b); p.wait(); time.sleep(2); print(b.snap('q5.png'))
    subprocess.run([sys.executable, '-B', 'gfile.py', 'FLIPRUN.TXT', '--to', 'resapps'], capture_output=True)
print(open('resapps/FLIPRUN.TXT').read())
T = [l.split() for l in open(O + '.txt')][1:]; n = len(T); a = np.memmap(O, np.uint8, 'r', shape=(n, 720, 1280, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]; R = {}; last = None; order = []
for i in range(n):
    q = np.asarray(a[i, ::2, ::4]) >> 3; nz = q[..., 2] > 0; c = np.flatnonzero(nz.any(0)); r = np.flatnonzero(nz.any(1))
    if len(c) < 40 or len(r) < 40: continue
    box = (int(c[-1] - c[0] + 1) * 4, int(r[-1] - r[0] + 1) * 2); p = q[r[0]:r[-1] + 1, c[0]:c[-1] + 1]
    if not (p[..., 2] == 31).all(): continue                                   # (desktop and the like)
    v = p[:, 0, 0].astype(int) - 1 + 31 * (p[:, 0, 1].astype(int) - 1); flat = bool((p[..., :2] == p[:, :1, :2]).all()); d = int((np.diff(v) != 0).sum()); key = box
    if not order or order[-1][0] != key: order.append((key, Counter(), []))
    C = order[-1][1]; C['one colour' if d == 0 and flat else 'TWO PARTS' if d == 1 and flat else 'MIXED'] += k[i + 1] - k[i]
    if d == 0: order[-1][2].append(int(v[0]))
    elif len(order[-1][2]): C[f'step {int(v[-1] - v[0])} at the cut'] += 1
for key, C, s in order: st = Counter(min(y - x, 9) for x, y in zip(s, s[1:]) if y != x); print('%4d x %3d' % key, dict(C), '; steps between pictures', dict(st.most_common(5)))
