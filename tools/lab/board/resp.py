"""resp.py [n]: time from Ctrl+Esc until the start menu is on the screen, and from Escape until it is gone"""
import os, labpath; labpath.cd('board')
import io, sys, time, urllib.request, numpy as np
from PIL import Image
from bd import B
b = B()
def im(): return np.asarray(Image.open(io.BytesIO(urllib.request.urlopen('http://127.0.0.1:8652/screenshot.png', timeout=15).read())).convert('RGB')).astype(int)
def menu(a): h = a.shape[0]; r = a[h - 330:h - 60, 6:24]; return ((r[..., 2] > 100) & (r[..., 0] < 40) & (r[..., 1] < 60)).mean() > 0.4
for i in range(int(sys.argv[1]) if len(sys.argv) > 1 else 3):
    r = []
    for k, w in ((('ControlLeft', 'Escape'), True), (('Escape',), False)):
        t = time.time(); b.key(*k, delay=0)
        while menu(im()) != w and time.time() - t < 15: pass
        r.append(time.time() - t); time.sleep(1.2)
    print(f'open {r[0]:.2f} s, close {r[1]:.2f} s', flush=True)
