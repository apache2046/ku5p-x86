"""recsheet.py SECONDS NAME [least=20]: records the HDMI signal of the board and shows every picture that stood still for at least <least> refreshes: board/nt_NAME.png (a sheet), the last ones also in full (nt_NAME_<n>.png).
For screens that are there only for a moment, e.g. a blue one before a restart"""
import os, sys, labpath; labpath.cd('board')
import subprocess
import numpy as np
from PIL import Image, ImageDraw
T, n = sys.argv[1], sys.argv[2]; least = next((int(a[6:]) for a in sys.argv if a.startswith('least=')), 20); O = labpath.LAB + '/hdmi/nt.rgb'
subprocess.run([labpath.W + '/.build/bin/uvcrgb', 'rec', O, T], capture_output=True); L = [l.split() for l in open(O + '.txt')][1:]; m = len(L); a = np.memmap(O, np.uint8, 'r', shape=(m, 720, 1280, 3)); k = [int(x[1]) for x in L] + [int(L[-1][1]) + 1]; P = []
for i in range(m):
    if k[i + 1] - k[i] >= least: q = np.asarray(a[i]); P.append((i, k[i], k[i + 1] - k[i], q)); print(i, f'at {k[i] / 60:.1f} s for {(k[i + 1] - k[i]) / 60:.2f} s, mean colour', q.reshape(-1, 3).mean(0).round().astype(int))
s = Image.new('RGB', (480 * 4, 270 * ((len(P) + 3) // 4)))
for j, (i, t, d, q) in enumerate(P): im = Image.fromarray(q); im.save(f'nt_{n}_{j}.png') if j >= len(P) - 12 else None; im = im.resize((480, 270)); ImageDraw.Draw(im).text((4, 4), f'{j}: {t / 60:.1f} s +{d / 60:.1f}', fill=(255, 255, 0)); s.paste(im, (j % 4 * 480, j // 4 * 270))
s.save(f'nt_{n}.png'); print(os.path.abspath(f'nt_{n}.png'), m, 'different pictures'); os.remove(O)
