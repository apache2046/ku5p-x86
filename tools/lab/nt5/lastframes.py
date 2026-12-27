"""lastframes.py SECONDS NAME: records the HDMI signal; prints the pictures (every single refresh that differs) before each time the picture goes from colourful to black, and stores those with much blue (blue screens) and the 9 before: board/nf_NAME.png"""
import os, sys, labpath; labpath.cd('board')
import subprocess
import numpy as np
from PIL import Image, ImageDraw
T, n = sys.argv[1], sys.argv[2]; O = labpath.LAB + '/hdmi/nf.rgb'
subprocess.run([labpath.W + '/.build/bin/uvcrgb', 'rec', O, T], capture_output=True); L = [l.split() for l in open(O + '.txt')][1:]; m = len(L); a = np.memmap(O, np.uint8, 'r', shape=(m, 720, 1280, 3)); k = [int(x[1]) for x in L] + [int(L[-1][1]) + 1]
M = np.array([np.asarray(a[i, ::8, ::8]).reshape(-1, 3).mean(0) for i in range(m)]); S = M.sum(1); P = []
for i in range(1, m):
    if S[i] < 12 and S[i - 1] >= 12: print(f'black at {k[i] / 60:.2f} s'); P += list(range(max(0, i - 9), min(m, i + 3)))
blue = [i for i in range(m) if M[i, 2] > 25 and M[i, 2] > 3 * M[i, 0] + 5 and M[i, 2] > 3 * M[i, 1] + 5]; print('blue pictures:', [(i, f'{k[i] / 60:.2f}s', k[i + 1] - k[i]) for i in blue][:20]); P = sorted(set(P + blue[:12]))[:60]
s = Image.new('RGB', (480 * 4, 270 * ((len(P) + 3) // 4)))
for j, i in enumerate(P): im = Image.fromarray(np.asarray(a[i])); im = im.resize((480, 270)); ImageDraw.Draw(im).text((4, 4), f'{i}: {k[i] / 60:.2f} s +{k[i + 1] - k[i]}', fill=(255, 255, 0)); s.paste(im, (j % 4 * 480, j // 4 * 270))
s.save(f'nf_{n}.png')
for j, i in enumerate(blue[:3]): Image.fromarray(np.asarray(a[i])).save(f'nf_{n}_blue{j}.png')
print(os.path.abspath(f'nf_{n}.png')); os.remove(O)
