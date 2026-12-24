"""film.py <key> <seconds> [interval]: hold a key and take pictures meanwhile: how many are different, sheet of them in sheet.png"""
import os, labpath; labpath.cd('board')
import subprocess, sys, threading, time
from bd import B
from PIL import Image, ImageChops
k, t, dt = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]) if len(sys.argv) > 3 else 0.1
b = B(); c = B(); th = threading.Thread(target=lambda: b.key(*k.split('+'), hold=t)); L = []; th.start(); t0 = time.time()
while time.time() - t0 < t:
    c.snap(f'film_{len(L)}.png'); L.append((time.time() - t0, f'film_{len(L)}.png')); time.sleep(max(0, len(L) * dt - (time.time() - t0)))
th.join(); P = [Image.open(f).convert('RGB') for _, f in L]; n = 1 + sum(ImageChops.difference(x, y).getbbox() is not None for x, y in zip(P, P[1:]) if x.size == y.size)
print(len(L), 'pictures at', [round(x, 2) for x, _ in L], '-', n, 'different'); subprocess.run([sys.executable, '-B', 'sheet.py', 'sheet.png', *[f for _, f in L[::max(1, len(L) // 9)]][:9]])
