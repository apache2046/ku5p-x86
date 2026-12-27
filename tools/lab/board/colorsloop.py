"""colorsloop.py <n>: colorshd.py again and again on the Windows that runs, until a mode is not exact; then the palette that was really shown is worked out from the picture (8 bits: every index 0..255 has its own place) and kept: hdmi/colors_bad.json
(December 27th: once in five runs 800x600x8 showed another palette than the program had set, geometry right.)"""
import os, sys, labpath; labpath.cd('board')
import json, re, shutil, subprocess, time
import numpy as np
O = labpath.LAB + '/hdmi/colors.rgb'
def palette(w, h):
    """the colour shown for each index, from the steady picture that belongs to a mode of 8 bits: list of (picture, colours, how many dots of an index disagree)"""
    T = [l.split() for l in open(O + '.txt')][1:]; n = len(T); a = np.memmap(O, np.uint8, 'r', shape=(n, 720, 1280, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]; R = []
    y, x = np.mgrid[0:h, 0:w]; i = ((x + 3 * y) & 255).ravel()
    for j in range(n):
        if k[j + 1] - k[j] < 60: continue
        q = np.asarray(a[j])[(720 - h) // 2:(720 + h) // 2, (1280 - w) // 2:(1280 + w) // 2].reshape(-1, 3); v = q[:, 0].astype(int) << 16 | q[:, 1].astype(int) << 8 | q[:, 2]; P = [np.unique(v[i == c]) for c in range(256)]
        if max(map(len, P)) == 1 and len(set(int(p[0]) for p in P)) > 4: R.append((j, [f'{int(p[0]):06x}' for p in P]))
    return R
for r in range(int(sys.argv[1])):
    t = subprocess.run([sys.executable, '-B', 'colorshd.py', 'hold=3000'], capture_output=True, text=True).stdout; bad = [l for l in t.split('\n') if '<--' in l]; print(time.strftime('%H:%M:%S'), r + 1, 'ALL EXACT' if 'ALL EXACT' in t else bad or t[-300:], flush=True)
    if bad:
        shutil.copy(O, O[:-4] + '_bad.rgb'); shutil.copy(O + '.txt', O[:-4] + '_bad.rgb.txt'); m = re.match(r'(\d+)x(\d+)x8', bad[0])
        if m: P = palette(int(m[1]), int(m[2])); json.dump(P, open(labpath.LAB + '/hdmi/colors_bad.json', 'w')); [print(j, ' '.join(p)) for j, p in P]
        break
