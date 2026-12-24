"""glitch.py <recording of uvcrgb rec> <sheet.png> [max. pictures it may stay = 6]: short-lived pictures: a picture (or a run of pictures) that differs strongly from the one before AND the one after, and those before and after a long black phase.
For each scene change: how long, how many different pictures; a sheet of the pictures that stand for at most N frames between two scenes"""
import os, sys, numpy as np
from PIL import Image, ImageDraw
f = sys.argv[1]; T = [l.split() for l in open(f + '.txt')]; w, h = int(T[0][0]), int(T[0][1]); t = np.array([float(x[0]) for x in T[1:]]); k = np.array([int(x[1]) for x in T[1:]]); n = min(len(t), os.path.getsize(f) // (w * h * 3)); a = np.memmap(f, np.uint8, 'r', shape=(n, h, w, 3)); N = int(sys.argv[3]) if len(sys.argv) > 3 else 6
s = np.stack([np.asarray(a[i, ::8, ::8]).astype(np.int16) for i in range(n)]); d = np.array([0.0] + [float((np.abs(s[i] - s[i - 1]).max(2) > 24).mean()) for i in range(1, n)]); cut = [i for i in range(1, n) if d[i] > 0.12]; dur = np.r_[k[1:n], k[n - 1] + 1] - k[:n]
print(f'{n} different pictures in {t[n - 1]:.1f} s, {len(cut)} strong changes'); B = [0] + cut + [n]; S = []
for i, j in zip(B, B[1:]):
    life = int((k[j] if j < n else k[n - 1] + 1) - k[i]); black = float((s[i].max(2) < 8).mean()); S.append((i, life, black))
    if life <= N: print(f'   at {t[i]:7.2f} s: stands {life} frames, {100 * black:.0f} % black, change {100 * d[i]:.0f} %')
L = [x for x in S if x[1] <= N and x[2] < 0.995][:40]; c = 5; o = Image.new('RGB', (384 * c, 216 * max(1, (len(L) + c - 1) // c))); D = ImageDraw.Draw(o)
for q, (i, life, b) in enumerate(L): x, y = q % c * 384, q // c * 216; o.paste(Image.fromarray(np.asarray(a[i])).resize((384, 216)), (x, y)); D.text((x + 3, y + 2), f'{t[i]:.2f} s, {life} fr', fill=(255, 255, 0))
o.save(sys.argv[2]); print(len(L), 'short-lived pictures that are not black ->', sys.argv[2])
