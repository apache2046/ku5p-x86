"""flipwatch.py <seconds>: when does the picture change (mode and picture number of FLIPCHK)"""
import sys, time
import numpy as np
from PIL import Image
import sc
b = sc.b; t0 = time.time(); last = None
while time.time() - t0 < float(sys.argv[1]):
    if not b.snap('fw.png'): continue
    a = np.asarray(Image.open('fw.png').convert('RGB')).astype(int); H, W = a.shape[:2]; best = None
    for sy in (1, 2):
        for sx in (1, 2):
            z = a[::sy, ::sx]
            if z.shape[0] < 90 or z.shape[1] < 170: continue
            f = lambda y: [z[y, 32 + 16 * k + 8].sum() for k in range(8)]
            p, m = f(40), f(72)
            if all(v < 40 or v > 700 for v in p + m): best = (W, H, sum(1 << k for k in range(8) if m[k] > 700), sum(1 << k for k in range(8) if p[k] > 700))
    if best is None: best = (W, H, 'other', '')
    if best != last: print(f'{time.time() - t0:7.1f} s  {best[0]}x{best[1]}  mode {best[2]}  picture {best[3]}', flush=True); last = best
    time.sleep(0.15)
