"""cuts.py <recording> <sheet.png> [share of changed pixels = 0.03] [max rows]: for each change of scene the five recorded pictures around it (two before, three after), with time and how long each stands"""
import os, sys, numpy as np
from PIL import Image, ImageDraw
f = sys.argv[1]; T = [l.split() for l in open(f + '.txt')]; w, h = int(T[0][0]), int(T[0][1]); t = np.array([float(x[0]) for x in T[1:]]); k = np.array([int(x[1]) for x in T[1:]]); n = min(len(t), os.path.getsize(f) // (w * h * 3)); a = np.memmap(f, np.uint8, 'r', shape=(n, h, w, 3)); q = float(sys.argv[3]) if len(sys.argv) > 3 else 0.03; M = int(sys.argv[4]) if len(sys.argv) > 4 else 9
s = np.stack([np.asarray(a[i, ::6, ::6]).astype(np.int16) for i in range(n)]); d = np.array([0.0] + [float((np.abs(s[i] - s[i - 1]).max(2) > 24).mean()) for i in range(1, n)]); dur = np.r_[k[1:n], k[n - 1] + 1] - k[:n]; C = []
for i in np.argsort(-d):
    if d[i] < q: break
    if all(abs(i - j) > 2 for j in C): C.append(int(i))
C = sorted(C[:M]); o = Image.new('RGB', (384 * 5, 216 * max(1, len(C)))); D = ImageDraw.Draw(o)
for r, i in enumerate(C):
    for c in range(5):
        j = i - 2 + c
        if 0 <= j < n: o.paste(Image.fromarray(np.asarray(a[j])).resize((384, 216)), (c * 384, r * 216)); D.text((c * 384 + 3, r * 216 + 2), f'{t[j]:.2f} s, stands {dur[j]}, change {100 * d[j]:.0f}%', fill=(255, 255, 0))
o.save(sys.argv[2]); print(len(C), 'changes of scene of', int((d >= q).sum()), 'pictures with a large change')
