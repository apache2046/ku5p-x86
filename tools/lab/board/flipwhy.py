"""flipwhy.py: the screenshots of flip60.py that differ from their picture: is every pixel that of picture 0, picture 1 or not drawn yet (black / previous mode)?"""
import os, labpath; labpath.cd('board')
import glob, re, sys
import multiprocessing as mp
import numpy as np
from PIL import Image
D = 'frames/flip60'; log = open('resapps/FLIP.TXT', errors='replace').read(); M = {int(k): (int(w), int(h), int(d)) for k, w, h, d in re.findall(r'^MODE (\d+): (\d+) x (\d+) x (\d+)', log, re.M)}
def pic(w, h, m, p):
    y, x = np.mgrid[0:h, 0:w]; i = ((x + y) & 127) + 1 if p & 1 else ((x ^ y) & 127) + 1; k = np.clip((x - 32) >> 4, 0, 31); c = (x >= 32) & (x < 160)
    i = np.where(c & (y >= 32) & (y < 48), np.where((p >> k) & 1, 255, 0), i); i = np.where(c & (y >= 64) & (y < 80), np.where((m >> k) & 1, 255, 0), i); i = np.where((x == 0) | (y == 0) | (x == w - 1) | (y == h - 1), 255, i)
    v = np.stack([(i & 7) * 4 + 1, ((i >> 3) & 7) * 4 + 1, ((i >> 6) & 3) * 8 + 1], -1); v[i == 255] = 31; v[i == 0] = 0; return v
E = {}
def look(f):
    a = np.asarray(Image.open(f).convert('RGB')).astype(int) >> 3; H, W = a.shape[:2]
    if (a.max(-1) == 0).mean() > 0.9: return 'black'
    for sy in (1, 2):
        for sx in (1, 2):
            if H % sy or W % sx: continue
            c = a[::sy, ::sx]; h, w = c.shape[:2]
            if h < 90 or w < 170: continue
            q = [c[Y, 40:168:16].max(-1) for Y in (40, 72)]
            if any(((x > 6) & (x < 25)).any() for x in q): continue
            p, m = (sum(int(v > 15) << k for k, v in enumerate(x)) for x in q)
            if m not in M or (min(M[m][0], 1024), M[m][1]) != (w, h) or p > 1: continue
            for z in (0, 1):
                if (m, z) not in E: E[m, z] = pic(M[m][0], M[m][1], m, z)[:, :1024]
            e0, e1 = (np.abs(c - E[m, z]).max(-1) > 0 for z in (p, p ^ 1)); black = c.max(-1) == 0; other = e0 & e1 & ~black; ys = np.nonzero(e0.any(1))[0]
            return m, p, int(e0.sum()), int((e0 & ~e1).sum()), int((e0 & e1 & black).sum()), int(other.sum()), (int(ys[0]), int(ys[-1])) if len(ys) else (), os.path.basename(f), [int(v) for v in np.argwhere(other)[0]] if other.any() else ''
    return (W, H, os.path.basename(f))
if __name__ == '__main__':
    with mp.get_context('fork').Pool(4) as P: R = P.map(look, sorted(glob.glob(D + '/*.png')), chunksize=40)
    print('black (mode change):', R.count('black'), 'not recognised:', sum(len(r) == 3 for r in R), 'of', len(R)); print('  sizes:', [r for r in R if len(r) == 3][-30:]); R = [r for r in R if r != 'black' and len(r) != 3]; tot = {}
    for r in R:
        if r: t = tot.setdefault(r[0], [0, 0, 0]); t[0] += 1; t[1] += r[2] > 0; t[2] += r[5] > 0
    print({m: tuple(t) for m, t in sorted(tot.items())}, '(pictures, with differences, with pixels of neither picture)')
    exact = {m: sum(1 for r in R if r[0] == m and r[2] == 0) for m in M}; print('pictures without any wrong pixel:', exact, '- modes without one:', [m for m in M if not exact[m]])
    for r in [r for r in R if r and r[2]][:int(sys.argv[1]) if len(sys.argv) > 1 else 40]: print(f'mode {r[0]:2} {M[r[0]]} shows {r[1]}: {r[2]} differ = {r[3]} of the other picture + {r[4]} black + {r[5]} else; lines {r[6]} {r[7]} {r[8]}')
