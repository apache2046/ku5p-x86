"""vgamodes.py: the VGA BIOS modes on the HDMI output: VGAM.COM in a full-screen DOS box, every different picture recorded; for each mode the window the picture has on HDMI and a sheet"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time, numpy as np
from PIL import Image, ImageDraw
O = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/lab/hdmi/vgam.rgb'; U = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/bin/uvcrgb'
if 'again' not in sys.argv:
    from bd import B
    b = B(); s = b.snap('q5.png'); print(s)
    if s == ('800', '600'): b.key('AltLeft', 'Enter', delay=3); print('full screen', b.snap('q5.png'))
    b.type('d:\ncd \\\nvgam', 0.03); p = subprocess.Popen([U, 'rec', O, '30']); time.sleep(0.7); b.key('Enter'); p.wait(); print(b.snap('q5.png'))
T = [l.split() for l in open(O + '.txt')][1:]; n = len(T); a = np.memmap(O, np.uint8, 'r', shape=(n, 720, 1280, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]; R = []
for i in range(n):
    if k[i + 1] - k[i] < 25: continue                       # (a finished picture stands for a while)
    p = np.asarray(a[i]); nz = p.max(2) > 8
    if not nz.any(): continue
    r = np.flatnonzero(nz.any(1)); c = np.flatnonzero(nz.any(0)); R.append((i, (int(c[0]), int(r[0]), int(c[-1] - c[0] + 1), int(r[-1] - r[0] + 1)))); print(f'{float(T[i][0]):6.2f} s stands {k[i + 1] - k[i]:3}: x {R[-1][1][0]}, y {R[-1][1][1]}, {R[-1][1][2]} x {R[-1][1][3]}')
S = Image.new('RGB', (480 * 4, 270 * ((len(R) + 3) // 4)))
for q, (i, w) in enumerate(R): S.paste(Image.fromarray(np.asarray(a[i])).resize((480, 270), Image.BOX), (q % 4 * 480, q // 4 * 270))
S.save('vgam.png')
