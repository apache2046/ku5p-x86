"""around.py <tag> <game of newgames.py> [seconds=...]: what is on HDMI AROUND the picture of a game (every other tool cuts the black border off): newgames.py plays, meanwhile the whole 1280x720 picture is looked at about 8 times a second;
the frame around the picture has to be black. Prints when it is not, keeps the worst pictures as res64/<tag>_around_<n>.png. The size of the picture comes from the counters of the board (HDMI=640x480@1x+(320,120))"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
import numpy as np
from PIL import Image
tag, game = sys.argv[1:3]; PY = labpath.LAB + '/venv/bin/python'; RP = labpath.W + '/tools/hdmicap/rgbpng.py'; F = labpath.LAB + '/board/around_now.png'; bad = []; n = 0
p = subprocess.Popen([PY, '-B', 'newgames.py', tag, game], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True); t0 = time.time(); last = None


def border(a):
    """the smallest centred frame sizes the board can show: pixels that are not black outside of the picture; the picture is the largest standard size whose outside is black, else the one with the least outside"""
    best = None
    for w, h in ((640, 400), (720, 400), (640, 480), (800, 600), (1024, 720), (1280, 720)):
        x, y = (1280 - w) // 2, (720 - h) // 2; m = np.ones((720, 1280), bool); m[y:y + h, x:x + w] = False; k = int(((a.max(2) > 8) & m).sum())
        if best is None or k < best[1]: best = ((w, h), k)
        if k == 0: return (w, h), 0
    return best


S = []
while p.poll() is None:
    r = subprocess.run([PY, '-B', RP, F], capture_output=True, text=True); n += 1
    try: a = np.asarray(Image.open(F).convert('RGB')).copy()
    except Exception: continue
    t = round(time.time() - t0, 1); s, k = border(a); S.append((t, s))
    # inside the picture of the size before: a frame of rubbish shows as a jump to a larger size
    e = (int((a.max(2) > 8).any(1).nonzero()[0].min()) if a.any() else -1, int((a.max(2) > 8).any(1).nonzero()[0].max()) if a.any() else -1, int((a.max(2) > 8).any(0).nonzero()[0].min()) if a.any() else -1, int((a.max(2) > 8).any(0).nonzero()[0].max()) if a.any() else -1)
    if s != last or n % 40 == 1: print(f'{t:6.1f} s: picture {s[0]}x{s[1]}, lit rows {e[0]}..{e[1]}, columns {e[2]}..{e[3]}, outside {k}', flush=True); Image.fromarray(a).save(f'res64/{tag}_around_{n:03d}.png')
    last = s
    if k: bad.append((k, t, n)); Image.fromarray(a).save(f'res64/{tag}_around_{n:03d}.png')
print(p.stdout.read()); print(n, 'pictures;', len(bad), 'with something outside of every standard size'); [print('  ', x) for x in sorted(bad, reverse=True)[:8]]
