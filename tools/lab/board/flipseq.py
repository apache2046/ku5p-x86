"""flipseq.py <width> <height>: FLIPRUN's recording: number of the picture and how many HDMI frames it stood, in turn"""
import sys, numpy as np
O = '../hdmi/fliprun.rgb'; T = [l.split() for l in open(O + '.txt')][1:]; n = len(T); a = np.memmap(O, np.uint8, 'r', shape=(n, 720, 1280, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]; W, H = int(sys.argv[1]), int(sys.argv[2]); s = ''; last = None
for i in range(n):
    q = np.asarray(a[i, ::2, ::4]) >> 3; nz = q[..., 2] == 31; c = np.flatnonzero(nz.any(0)); r = np.flatnonzero(nz.any(1))
    if len(c) < 40 or (int(c[-1] - c[0] + 1) * 4, int(r[-1] - r[0] + 1) * 2) != (W, H) or not (q[r[0]:r[-1] + 1, c[0]:c[-1] + 1, 2] == 31).all(): s += '\n' if s and s[-1] != '\n' else ''; continue
    p = q[r[0], c[0]]; v = int(p[0]) - 1 + 31 * (int(p[1]) - 1); s += (f'\n{float(T[i][0]):.2f} s: ' if last is None or v < last - 3 else '') + f'{v}x{k[i + 1] - k[i]} '; last = v
print(s)
