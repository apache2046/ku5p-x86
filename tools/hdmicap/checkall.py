"""checkall.py <recording of uvcrgb rec>: every picture of the test design in a recording against what it must be: exactly equal? numbers without a gap?"""
import os, sys, numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); from capview import tpat
W, H = 1280, 720; n = os.path.getsize(sys.argv[1]) // (W * H * 3); a = np.memmap(sys.argv[1], np.uint8, 'r', shape=(n, H, W, 3)); S = tpat(0).astype(np.uint8); good = 0; N = []; bad = []
y, x = np.mgrid[608:H, 0:W]; back = np.where(((x >> 4) ^ (y >> 4)) & 1, 0x40, 0x20).astype(np.uint8)
for i in range(n):
    p = np.asarray(a[i]); f = int(''.join('1' if p[16, 40 * k + 20, 1] > 127 else '0' for k in range(32)), 2); N.append(f); t = S.copy()
    for k in range(32): t[:32, 40 * k:40 * k + 40] = 255 * (f >> (31 - k) & 1)
    b = (f & 255) * 5; g = back.copy(); g[:, b:b + 5] = 255; t[608:] = g[..., None]; ok = np.array_equal(p, t); good += ok
    if not ok: d = (p != t).any(2); bad.append((i, f, int(d.sum()), int(np.flatnonzero(d.any(1))[0]), int(np.flatnonzero(d.any(1))[-1])))
gap = [(N[i], N[i + 1]) for i in range(n - 1) if N[i + 1] != N[i] + 1]; print(f'{n} pictures, {good} exactly equal in every pixel, numbers {N[0]} to {N[-1]}, gaps {gap[:6] or "none"}, wrong (index, number, pixels, first row, last row): {bad[:6] or "none"}')
