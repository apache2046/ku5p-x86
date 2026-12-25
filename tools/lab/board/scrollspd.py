"""scrollspd.py <tag>: how fast the map scrolls in the 2D games whose frame rate is set by their timer: Outpost 2 (GDI) and Caesar III. From the left border the mouse stays at the right edge for a fixed time; the way of
the frame in the small map is measured in its pixels. Five times each. Result res64/<tag>_scroll.txt, pictures frames/sp_<tag>_*.png"""
import os, labpath; labpath.cd('board')
import sys, time
import numpy as np
from PIL import Image
import dosbox
from bd import B
tag = sys.argv[1]; b = B(); OUT = open(f'res64/{tag}_scroll.txt', 'w', buffering=1); n = 0
def say(*a): s = ' '.join(map(str, a)); print(s, flush=True); OUT.write(s + '\n')
def frame(box, col):
    """left edge of the frame in the small map"""
    global n
    f = f'frames/sp_{tag}_{n}.png'; n += 1; s = b.snap(f); a = np.asarray(Image.open(f).convert('RGB')).astype(int)
    if a.shape[:2] != (600, 800): return None
    x0, y0, x1, y1 = box; m = (np.abs(a[y0:y1, x0:x1] - np.array(col)).max(axis=2) < 40).sum(axis=0); c = np.nonzero(m >= 18)[0]; return int(c[0]) if len(c) else None
def game(name, d, cmd, wait, steps, box, col, y, run, xr=798, xl=1):
    if not dosbox.open_box(b): say(name, 'no DOS box'); return
    T = int(wait + sum(x for x in steps if isinstance(x, (int, float))) + 5 * (run + 9) + 30); t0 = time.time(); b.type(f'cd \\{d}\ncls\n\\grun {T} {cmd}\n', 0.03); time.sleep(wait)
    for s in steps:
        if isinstance(s, (int, float)): time.sleep(s)
        elif s[0] == '@': b.click(*map(int, s[1:].split(',')))
        else: b.key(s, delay=0.4)
    R = []
    for i in range(5):
        b.move(xl, y); time.sleep(6); b.move(400, y); time.sleep(0.6); a = frame(box, col); b.move(xr, y); t = time.time(); time.sleep(run); b.move(400, y); dt = time.time() - t; time.sleep(0.6); z = frame(box, col); R.append((a, z, dt))
    say(name, 'from, to, seconds:', '; '.join(f'{a} {z} {t:.2f}' for a, z, t in R)); v = [(z - a) / t for a, z, t in R if a is not None and z is not None]
    say(name, f'speed: {sum(v) / len(v):.1f} pixels of the small map a second' if v else 'no frame found', ' '.join(f'{x:.1f}' for x in v))
    while time.time() - t0 < T + 10: time.sleep(2)
game('outpost2', 'outpost2', 'outpost2.exe', 18, ['@250,263', 18], (596, 12, 790, 152), (255, 255, 255), 240, 0.8)
game('caesar3', 'caesar3', 'c3.exe', 27, ['@400,300', 4, '@400,172', 4, 'Enter', 9, '@610,500', 7], (600, 50, 750, 160), (255, 255, 82), 300, 0.8, 799, 0)          # (scrolls only in the first and in the last column)
say('done')
