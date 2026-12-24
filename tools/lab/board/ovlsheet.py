"""ovlsheet.py: the different pictures of the last overlay run, by size; one sheet; summary of the log for the streams modes"""
import os, labpath; labpath.cd('board')
import glob, re, subprocess, sys
import numpy as np
from PIL import Image
L = [l for l in open('resapps/PROBE.TXT', errors='replace').read().split('\n') if not l.startswith(('mode', '  picture'))]; k = next(i for i, l in enumerate(L) if 'in mode 15' in l)
print('\n'.join(l[:190] for l in L[k:k + 60] if 'create' in l or 'OVERLAY' in l or 'show' in l or 'wrong' in l or 'read' in l)[:3800])
last = None; P = []
for f in sorted(glob.glob('frames/ovl60/*.png')):
    a = np.asarray(Image.open(f).convert('RGB')).astype(int)
    if a.max() == 0 or a.shape[0] < 470: continue
    if last is None or a.shape != last.shape or (np.abs(a - last).max(-1) > 24).mean() > 0.01: P.append((f, a.shape)); last = a
print(len(P), 'different pictures', [(os.path.basename(f)[1:4], s[1], s[0]) for f, s in P][:60])
subprocess.run([sys.executable, '-B', 'sheet.py', 'sheet.png', *[f for f, _ in P][int(sys.argv[1]) if len(sys.argv) > 1 else 0:][:12]])
