"""bands.py <board.npy> <window> <ref.npy>...: for the pictures explain.py leaves over in a game that draws into the visible memory: pixels in no neighbouring picture of ANY of the recordings (each recording misses other pictures),
and how they lie: a picture missing in the recordings leaves whole neighbouring rows (a band between two tears), a drawing fault leaves single dots or columns across explained rows"""
import sys, numpy as np
B = np.load(sys.argv[1]); W = int(sys.argv[2]); R = [np.load(f) for f in sys.argv[3:]]; h, w = R[0].shape[1:]
if B.shape[2] == 2 * w: B = B[:, :, ::2]
rng = np.random.default_rng(1); ys, xs = rng.integers(0, h, 4000), rng.integers(0, w, 4000); RS = [r[:, ys, xs] for r in R]; seen = set(); n = full = 0; left = []
for i, b in enumerate(B):
    t = b.tobytes()
    if t in seen: continue
    seen.add(t); n += 1; ok = np.zeros((h, w), bool)
    for r, s in zip(R, RS):
        k = int(np.argmax((s == b[ys, xs]).sum(1))); ok |= (r[max(0, k - W):k + W + 1] == b).any(0)
    bad = ~ok; c = int(bad.sum())
    if not c: full += 1; continue
    rows = np.flatnonzero(bad.any(1)); band = int(rows[-1] - rows[0] + 1); inside = float(bad.any(1)[rows[0]:rows[-1] + 1].mean())
    left.append((c, i, int(rows[0]), int(rows[-1]), band, round(inside, 2)))
print(f'{n} distinct board pictures, recordings {[len(r) for r in R]}: every pixel explained {full}, left {len(left)}; of these one band of rows (>= 80 % of the rows from the first to the last) {sum(x[5] >= 0.8 for x in left)}')
print('unexplained pixels, all pictures: %.3f %%' % (100 * sum(x[0] for x in left) / (n * h * w)))
for c, i, a, z, band, s in sorted(left, reverse=True)[:12]: print(f'  picture {i}: {c} pixels, rows {a}..{z}, {100 * s:.0f} % of these rows')
