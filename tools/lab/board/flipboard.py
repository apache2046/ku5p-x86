"""flipboard.py <tag> [hold ms]: run FLIPCHK.EXE on the board, take screenshots all the time, fetch its log; every screenshot is matched exactly
against the two pictures of every mode; then the sequence of pictures shown is compared with what the program expects"""
import glob, os, re, subprocess, sys, time
import numpy as np
from PIL import Image
import run, sc
b = sc.b; tag = sys.argv[1]; hold = int(sys.argv[2]) if len(sys.argv) > 2 else 2500; D = f'frames/{tag}_flip'; os.makedirs(D, exist_ok=True); [os.remove(f) for f in glob.glob(D + '/*')]
run.start(f'd:\\era\\flipchk.exe {hold} d:\\FLIP.TXT', b); time.sleep(2); t0 = time.time(); n = 0; last = None; still = 0; T = []
while time.time() - t0 < 420 and still < 25:
    f = f'{D}/f{n:03d}.png'
    if not b.snap(f): continue
    a = np.asarray(Image.open(f).convert('RGB')); T.append((time.time() - t0, a.shape[1], a.shape[0])); still = still + 1 if last is not None and a.shape == last.shape and (a == last).all() else 0; last = a; n += 1; time.sleep(0.25)
time.sleep(2); env = dict(os.environ, P='8650', MTOOLS_SKIP_CHECK='1'); subprocess.run([sys.executable, '-B', 'pull.py', 'img/peek.img'], env=env, capture_output=True); subprocess.run(['mcopy', '-n', '-o', '-i', 'img/peek.img@@314572800', '::/FLIP.TXT', f'{D}/flip.txt'], env=env); os.remove('img/peek.img')
log = open(f'{D}/flip.txt').read(); print(log[:1500])
M = {int(k): (int(w), int(h), int(d)) for k, w, h, d in re.findall(r'^MODE (\d+): (\d+) x (\d+) x (\d+)$', log, re.M)}
def pic(w, h, m, p):
    y, x = np.mgrid[0:h, 0:w]; i = ((x + y) & 127) + 1 if p & 1 else ((x ^ y) & 127) + 1; k = np.clip((x - 32) >> 4, 0, 31); c = (x >= 32) & (x < 160)
    i = np.where(c & (y >= 32) & (y < 48), np.where((p >> k) & 1, 255, 0), i); i = np.where(c & (y >= 64) & (y < 80), np.where((m >> k) & 1, 255, 0), i); i = np.where((x == 0) | (y == 0) | (x == w - 1) | (y == h - 1), 255, i)
    v = np.stack([(i & 7) * 4 + 1, ((i >> 3) & 7) * 4 + 1, ((i >> 6) & 3) * 8 + 1], -1); v[i == 255] = 31; v[i == 0] = 0; return v
E = {(k, p): pic(M[k][0], M[k][1], k, p) for k in M for p in (0, 1)}; seq = {k: [] for k in M}
for f in sorted(glob.glob(D + '/*.png')):
    a = np.asarray(Image.open(f).convert('RGB')).astype(int) >> 3; H, W = a.shape[:2]; best = None
    for (k, p), e in E.items():
        h, w = e.shape[:2]
        for sy in (1, 2):
            for sx in (1, 2):
                if (H, W) == (h * sy, w * sx): d = int((np.abs(a[::sy, ::sx] - e).max(-1) > 0).sum()); best = min(best or (1 << 30, 0, 0), (d, k, p))
    if best and best[0] < W * H // 20: seq[best[1]].append((best[2], best[0]))
for k in M:
    s = []; [s.append(x) for x in seq[k] if not s or s[-1][0] != x[0]]; print(f'mode {k} {M[k][0]}x{M[k][1]}x{M[k][2]}: pictures seen in turn {[x[0] for x in s]}, wrong pixels {max([x[1] for x in seq[k]] or [-1])}, {len(seq[k])} screenshots', '' if len(s) >= 4 else '<== flips not visible')
