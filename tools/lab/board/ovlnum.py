"""ovlnum.py: every screenshot of ovl60.py that shows an overlay: position, size and colours against the formula (RGB565 as grabbed)"""
import os, labpath; labpath.cd('board')
import collections, glob, re
import multiprocessing as mp
import numpy as np
from PIL import Image
cl = lambda a: np.clip((a + 128) >> 8, 0, 255)
def ovl(W, H, w=160, h=120):
    y, x = np.mgrid[0:H, 0:W]; x = x * w // W; y = y * h // H; xe = x & ~1; Y = 16 + x * 219 // w - 16; U = ((xe >> 5) & 3) * 48 + 56 - 128; V = ((y >> 5) & 3) * 48 + 56 - 128
    return np.stack([cl(298 * Y + 409 * V), cl(298 * Y - 100 * U - 208 * V), cl(298 * Y + 516 * U)], -1)
q = lambda a: np.stack([a[..., 0] >> 3, a[..., 1] >> 2, a[..., 2] >> 3], -1); E = {(W, H): q(ovl(W, H)) for W, H in ((160, 120), (240, 180))}
def look(f):
    a = np.asarray(Image.open(f).convert('RGB')).astype(int)
    if a.shape[0] < 470 or a.shape[1] < 640 or a.max() == 0: return None
    a = q(a); best = None
    for (W, H), e in E.items():
        for X, Y in ((64, 48), (96, 80)):
            d = np.abs(a[Y:Y + H, X:X + W] - e).max(-1); r = ((d <= 1).mean(), (W, H), (X, Y), int(d.max()), float((d == 0).mean())); best = max(best or r, r)
    return (os.path.basename(f), a.shape[1], a.shape[0], *best)
if __name__ == '__main__':
    with mp.get_context('fork').Pool(4) as P: R = [r for r in P.map(look, sorted(glob.glob('frames/ovl60/*.png')), chunksize=20) if r]
    C = collections.defaultdict(list); [C[r[1], r[2], r[4], r[5]].append(r) for r in R if r[3] > 0.5]
    for k, v in sorted(C.items()): g = max(v, key=lambda r: r[3]); print(f'mode {k[0]}x{k[1]} overlay {k[2]} at {k[3]}: {len(v)} pictures; best: {g[3] * 100:.2f} % of the pixels within 1 step of RGB565, {g[7] * 100:.1f} % exact, largest difference {g[6]} ({g[0]})')
