"""creep.py: StarCraft is left completely, started again, and LONG is the first replay: is the end picture that of round 0 of the soak test (creep tiles) and are the scores those of the later rounds?"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time, numpy as np
from PIL import Image
import run, sc
b = sc.b; im = lambda f: np.asarray(Image.open(f).convert('RGB')).astype(int); b.snap('q3.png'); score = 'q0.png'
for k, d in (('KeyC', 3), ('KeyC', 3), ('KeyX', 4)): b.key(k, delay=d); print(k, b.snap('q4.png'))
time.sleep(4); s = b.snap('q5.png'); print('desktop' if s == ('800', '600') else 'NOT at the desktop', s)
if s != ('800', '600'): sys.exit(1)
subprocess.run([sys.executable, '-B', 'scall.py', 's26c', 'none']); print(sc.state()); r = subprocess.run([sys.executable, '-B', 'screplay.py', '0', 's26c'], capture_output=True, text=True); print(r.stdout[-200:], r.stderr[-300:]); time.sleep(2); b.snap('creep_end.png'); a = im('creep_end.png')
for n in ('soak_s26_0_ref.png', 'soak_s26_0_odd1.png'): print(n, '%.2f %% equal' % (100 * (np.abs(a - im(n)).max(2) < 8)[:300].mean()))
b.key('KeyX', delay=5); b.snap('creep_score.png'); print('score page: %.3f %% equal' % (100 * (np.abs(im('creep_score.png') - im(score)).max(2) < 8)[40:130].mean()))
