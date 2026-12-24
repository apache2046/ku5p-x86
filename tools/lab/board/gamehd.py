"""gamehd.py <name> <seconds to wait> <seconds to record> <x y w h or 0> <command...>: a game through GRUN (ended after the time), all different HDMI pictures recorded (.build/lab/hdmi/g_<name>.rgb); prints pictures a second
(each second), short-lived pictures (glitch.py) and makes a sheet of 24 pictures. Keys after 'keys=' are pressed one by one while waiting (KeyA,Enter,...)"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time, numpy as np
from collections import Counter
from PIL import Image
import run
from bd import B
A = [x for x in sys.argv[1:] if not x.startswith('keys=')]; K = [x[5:].split(',') for x in sys.argv[1:] if x.startswith('keys=')]; name, w0, sec = A[0], float(A[1]), float(A[2]); i = 3; rect = []
if A[3] == '0': i = 4
else: rect = A[3:7]; i = 7
cmd = ' '.join(A[i:]); b = B(); W = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/'; O = f'{W}.build/lab/hdmi/g_{name}.rgb'
if cmd != 'again':
    if b.snap('q5.png') == ('720', '400'): b.key('Escape', delay=3)
    run.start(f'd:\\grun {int(w0 + sec + 6)} {cmd}', b); t0 = time.time(); Q = K[0] if K else []; time.sleep(min(6, w0))
    for k in Q: b.key(k, delay=1.2)
    time.sleep(max(0, w0 - (time.time() - t0))); print(subprocess.run([W + '.build/bin/uvcrgb', 'rec', O, str(sec), *rect], capture_output=True, text=True).stderr.strip()[-200:]); print('picture', b.snap('g_' + name + '.png'))
T = [l.split() for l in open(O + '.txt')]; w, h = int(T[0][0]), int(T[0][1]); T = T[1:]; n = len(T); a = np.memmap(O, np.uint8, 'r', shape=(n, h, w, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]
c = Counter(int(float(x[0])) for x in T); print(n, 'different pictures; each second:', ' '.join(str(c[s]) for s in range(int(sec)))); d = Counter(k[j + 1] - k[j] for j in range(n)); print('a picture stands for (frames: how often):', dict(sorted(d.items())[:12]))
L = np.linspace(0, n - 1, 24).astype(int); ys, xs = np.nonzero(np.asarray(a[n // 2]).max(2) > 0); x0, x1, y0, y1 = (xs.min(), xs.max() + 1, ys.min(), ys.max() + 1) if len(xs) else (0, w, 0, h); S = Image.new('RGB', (6 * 320, 4 * 240))
for q, j in enumerate(L): S.paste(Image.fromarray(np.asarray(a[j])[y0:y1, x0:x1]).resize((320, 240), Image.BOX), (q % 6 * 320, q // 6 * 240))
S.save(f'gs_{name}.png'); print(subprocess.run([sys.executable, '-B', W + 'tools/hdmicap/glitch.py', O, f'gg_{name}.png', '2'], capture_output=True, text=True).stdout[-1500:])
