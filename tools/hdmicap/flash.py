"""flash.py <recording> <sheet.png> [cells = 16]: wrong pictures that flash up: a block of the picture (cells x cells dots) that differs in picture i from i-1 and from i+1 while i-1 and i+1 agree there exactly.
Blinking things in a game do that, too: the sheet shows the largest ones (before, flash, after). Self-test: flash.py test"""
import os, sys, numpy as np
from PIL import Image, ImageDraw
def find(a, n, c):
    h, w = a.shape[1:3]; V = np.random.default_rng(1).integers(1, 1 << 62, (c, c * 3), dtype=np.uint64); H = []; hh, ww = h // c, w // c
    for i in range(n): p = np.asarray(a[i])[:hh * c, :ww * c].reshape(hh, c, ww, c * 3).astype(np.uint64); H.append((p * V[None, :, None, :]).sum((1, 3)))
    R = []
    for i in range(1, n - 1): m = (H[i] != H[i - 1]) & (H[i] != H[i + 1]) & (H[i - 1] == H[i + 1]); R.append((int(m.sum()), i, m))
    return R, hh * ww
if __name__ == '__main__':
    if sys.argv[1] == 'test':
        r = np.random.default_rng(5); b = r.integers(0, 256, (96, 128, 3), dtype=np.uint8); a = np.stack([np.roll(b, 0, 1) for _ in range(9)]); a[4, 32:64, 32:64] = 7; R, N = find(a, 9, 16); print('planted flash of 4 blocks found:', [(x, i) for x, i, _ in R if x]); sys.exit()
    f = sys.argv[1]; c = int(sys.argv[3]) if len(sys.argv) > 3 else 16; T = [l.split() for l in open(f + '.txt')]; w, h = int(T[0][0]), int(T[0][1]); T = T[1:]; n = min(len(T), os.path.getsize(f) // (w * h * 3)); a = np.memmap(f, np.uint8, 'r', shape=(n, h, w, 3)); R, N = find(a, n, c)
    z = [x for x, _, _ in R]; print(f'{n} pictures of {N} blocks: {sum(x > 0 for x in z)} with a block that flashes, {sum(x > N // 100 for x in z)} with more than 1 % of the blocks, {sum(x > N // 20 for x in z)} with more than 5 %, largest {max(z)}')
    S = Image.new('RGB', (3 * 400, 8 * 300)); D = ImageDraw.Draw(S)
    for q, (x, i, m) in enumerate(sorted(R, key=lambda r: -r[0])[:8]):
        ys, xs = np.nonzero(m)
        for j in range(3): S.paste(Image.fromarray(np.asarray(a[i - 1 + j])).resize((400, 300), Image.BOX), (j * 400, q * 300))
        if len(xs): D.rectangle((400 + xs.min() * c * 400 // w, q * 300 + ys.min() * c * 300 // h, 400 + (xs.max() + 1) * c * 400 // w, q * 300 + (ys.max() + 1) * c * 300 // h), outline=(255, 255, 0))
        D.text((3, q * 300 + 2), f'{i}: {float(T[i][0]):.2f} s, {x} blocks', fill=(255, 255, 0))
    S.save(sys.argv[2])
