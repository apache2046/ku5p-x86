"""tears.py <recording> <sheet.png> [row0 row1]: torn pictures: a picture whose rows up to some row are those of one neighbour (up to 3 pictures away) and the rows below those of another one, neither of them whole.
Rows are compared exactly; rows that are equal in both neighbours do not count. Prints how many, from which neighbours the parts come (-1 the picture before, +1 the one after ...) and where the cut is"""
import os, sys, numpy as np
from collections import Counter
from PIL import Image, ImageDraw
f = sys.argv[1]; T = [l.split() for l in open(f + '.txt')]; w, h = int(T[0][0]), int(T[0][1]); T = T[1:]; n = min(len(T), os.path.getsize(f) // (w * h * 3)); a = np.memmap(f, np.uint8, 'r', shape=(n, h, w, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]
r0, r1 = (int(sys.argv[3]), int(sys.argv[4])) if len(sys.argv) > 4 else (0, h); V = np.random.default_rng(1).integers(1, 1 << 62, w * 3, dtype=np.uint64)
H = np.stack([(np.asarray(a[i])[r0:r1].reshape(r1 - r0, -1).astype(np.uint64) * V).sum(1) for i in range(n)]); N = r1 - r0; C = Counter(); L = []; cuts = []; whole = 0
for i in range(3, n - 3):
    best = None
    for p in (-3, -2, -1, 1, 2, 3):
        for q in (-3, -2, -1, 1, 2, 3):
            if p == q: continue
            A, B = H[i + p], H[i + q]; e1, e2 = H[i] == A, H[i] == B; df = A != B
            if df.sum() < 0.3 * N or not (e1 | e2).all(): continue
            o1, o2 = np.flatnonzero(e1 & df), np.flatnonzero(e2 & df)
            if len(o1) < 4 or len(o2) < 4 or o1[-1] >= o2[0]: continue
            c = (abs(p) + abs(q), p, q, int(o2[0]))
            if best is None or c < best: best = c
    if best: C[best[1:3]] += 1; cuts.append(best[3]); L.append((i, *best[1:]))
print(f'{n} pictures, {len(L)} torn ({100 * len(L) / max(1, n):.1f} %), {sum(k[i + 1] - k[i] for i, *_ in L)} HDMI frames of {k[-1] - k[0]}'); print('upper part from, lower part from: how often', dict(C.most_common(8))); print('cut at row', np.percentile(cuts, [0, 25, 50, 75, 100]).astype(int).tolist() if cuts else '-'); S = Image.new('RGB', (4 * 480, 360 * 3)); D = ImageDraw.Draw(S)
for q, (i, p, z, r) in enumerate(L[:: max(1, len(L) // 12)][:12]): S.paste(Image.fromarray(np.asarray(a[i])).resize((480, 360), Image.BOX), (q % 4 * 480, q // 4 * 360)); D.text((q % 4 * 480 + 3, q // 4 * 360 + 2), f'{i}: {p:+d} / {z:+d} cut at {r}', fill=(255, 255, 0))
S.save(sys.argv[2])
