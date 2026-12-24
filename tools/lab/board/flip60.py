"""flip60.py [hold ms]: FLIPCHK.EXE (in D:\\) from an open DOS prompt; screenshots as fast as possible; every one is identified by the numbers drawn into it and compared pixel by pixel"""
import os, labpath; labpath.cd('board')
import glob, re, subprocess, sys, time
import numpy as np
from PIL import Image
from bd import B
again = 'again' in sys.argv; hold = int(sys.argv[1]) if len(sys.argv) > 1 and not again else 450; D = 'frames/flip60'; os.makedirs(D, exist_ok=True); again or [os.remove(f) for f in glob.glob(D + '/*')]
b = B(); again or b.click(400, 250); again or b.type(f'd:\\flipchk {hold} d:\\flip.txt\n', 0.02); t0 = time.time(); n = 0; first = None; T = []
again or time.sleep(1.0)
while time.time() - t0 < 75 and not again:
    f = f'{D}/f{n:03d}.png'
    try:
        if not b.snap(f): continue
    except Exception as e: print('no picture', e); time.sleep(0.2); continue
    T.append(time.time() - t0); n += 1; s = Image.open(f).size
    if s == (800, 600) and time.time() - t0 > 15:                       # (the desktop again: twice the same picture without numbers)
        a = np.asarray(Image.open(f).convert('RGB')).astype(int); d = abs(a[300:500, 500:760].reshape(-1, 3).mean(0) - (0, 128, 128)).max() < 6; first = (first or 0) + 1 if d else 0
        if first and first > 6: break
again or print(n, 'screenshots in', round(T[-1], 1), 's'); r = subprocess.run([sys.executable, '-B', 'peek.py', 'FLIP.TXT'], capture_output=True, text=True).stdout; log = open('resapps/FLIP.TXT', errors='replace').read()
M = {int(k): (int(w), int(h), int(d)) for k, w, h, d in re.findall(r'^MODE (\d+): (\d+) x (\d+) x (\d+)', log, re.M)}
def pic(w, h, m, p):
    y, x = np.mgrid[0:h, 0:w]; i = ((x + y) & 127) + 1 if p & 1 else ((x ^ y) & 127) + 1; k = np.clip((x - 32) >> 4, 0, 31); c = (x >= 32) & (x < 160)
    i = np.where(c & (y >= 32) & (y < 48), np.where((p >> k) & 1, 255, 0), i); i = np.where(c & (y >= 64) & (y < 80), np.where((m >> k) & 1, 255, 0), i); i = np.where((x == 0) | (y == 0) | (x == w - 1) | (y == h - 1), 255, i)
    v = np.stack([(i & 7) * 4 + 1, ((i >> 3) & 7) * 4 + 1, ((i >> 6) & 3) * 8 + 1], -1); v[i == 255] = 31; v[i == 0] = 0; return v
E = {}
def look(f):
    a = np.asarray(Image.open(f).convert('RGB')).astype(int) >> 3; H, W = a.shape[:2]
    if (a.max(-1) == 0).mean() > 0.9: return None
    for sy in (1, 2):
        for sx in (1, 2):
            c = a[::sy, ::sx]
            if H % sy or W % sx: continue
            if c.shape[0] < 90 or c.shape[1] < 170: continue
            q = [c[Y, 40:168:16].max(-1) for Y in (40, 72)]
            if any(((x > 6) & (x < 25)).any() for x in q): continue
            p, m = (sum(int(v > 15) << k for k, v in enumerate(x)) for x in q)
            if m in M and (min(M[m][0], 1024), M[m][1]) == (W // sx, H // sy):
                if (m, p & 1, p) not in E: E[m, p & 1, p] = pic(M[m][0], M[m][1], m, p)[:, :1024]
                return m, p, int((np.abs(c - E[m, p & 1, p]).max(-1) > 0).sum()), f
import multiprocessing as mp
seq = {k: [] for k in M}
with mp.get_context('fork').Pool(4) as P:
    for x in P.map(look, sorted(glob.glob(D + '/*.png')), chunksize=40):
        if x: seq[x[0]].append(x[1:])
bad = 0
for k in M:
    s = []; [s.append(x[0]) for x in seq[k] if not s or s[-1] != x[0]]; w = [x[1] for x in seq[k]]; e = 0 if w and max(w) == 0 and len(s) >= 2 else 1; bad += e
    print(f'mode {k:2} {M[k][0]}x{M[k][1]}x{M[k][2]}: pictures in turn {s}, {len(w)} screenshots, wrong pixels {max(w) if w else "-"}', '<<<' if e else '', next((x[2] for x in seq[k] if x[1]), ''))
print('modes to look at:', bad, 'of', len(M)); print('\n'.join(l for l in log.split('\n') if re.search('back|fail|error|overlay|no room|caps', l, re.I))[:1500])
