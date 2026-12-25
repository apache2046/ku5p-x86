"""deskwait.py [max_s]: wait until the board shows the 800x600 desktop (teal), then 5 s more"""
import os, labpath; labpath.cd('board')
import sys, time
import numpy as np
from PIL import Image
from bd import B
b = B(); t0 = time.time(); mx = float(sys.argv[1]) if len(sys.argv) > 1 else 120
while time.time() - t0 < mx:
    s = b.snap('dw.png')
    if s and s[0] == '800':
        a = np.asarray(Image.open('dw.png').convert('RGB')).astype(int)
        if (np.abs(a - [0, 128, 128]).max(2) < 10).mean() > 0.35: time.sleep(5); b.snap('dw.png'); print(f'desktop after {time.time() - t0:.0f} s'); break
    time.sleep(2)
else:
    f = time.strftime('frames/nodesk_%d%H%M%S.png'); os.makedirs('frames', exist_ok=True); b.snap(f); print('no desktop, last screen', s, f); sys.exit(1)          # (the picture stays: a start that failed must be explained)
