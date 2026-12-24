"""explain.py <board.npy> <window> <ref.npy> [<ref.npy> ...]: every distinct board frame of a game that draws directly into the visible memory:
identical to a reference frame / rows of neighbouring reference frames (tearing) / pixels of neighbouring frames / the same after a change of the palette"""
import sys, numpy as np
B = np.load(sys.argv[1]); W = int(sys.argv[2]); R = [np.load(f) for f in sys.argv[3:]]; h, w = R[0].shape[1:]
if B.shape[2] == 2 * w: B = B[:, :, ::2]
rng = np.random.default_rng(1); ys, xs = rng.integers(0, h, 4000), rng.integers(0, w, 4000); RS = [r[:, ys, xs] for r in R]; H = {}
for q, r in enumerate(R):
    for k in range(len(r)): H.setdefault(r[k].tobytes(), (q, k))
def maps(a, b):
    a = a.ravel(); b = b.ravel(); o = np.lexsort((b, a)); a, b = a[o], b[o]; st = np.r_[True, (a[1:] != a[:-1]) | (b[1:] != b[:-1])]; p = np.flatnonzero(st); n = np.diff(np.r_[p, len(a)]); ca = a[p]; g = np.r_[True, ca[1:] != ca[:-1]]; return np.maximum.reduceat(n, np.flatnonzero(g)).sum() / len(a)
cnt = dict(identical=0, rows=0, pixels=0, palette=0, left=0); seen = set(); left = []; last = [0] * len(R)
for i, b in enumerate(B):
    t = b.tobytes()
    if t in seen: continue
    seen.add(t)
    if t in H: cnt['identical'] += 1; q, k = H[t]; last[q] = k; continue
    best = None
    for q, r in enumerate(R):
        k = int(np.argmax((RS[q] == b[ys, xs]).sum(1))); Q = r[max(0, k - W):k + W + 1]; eq = Q == b; rows = eq.all(2).any(0).all(); px = int((~eq.any(0)).sum()); best = min(best or (9, 1 << 30, 0, 0), (0 if rows else 1 if px == 0 else 2, px, q, k))
    if best[0] == 0: cnt['rows'] += 1; last[best[2]] = best[3]; continue
    if best[0] == 1: cnt['pixels'] += 1; last[best[2]] = best[3]; continue
    s = max((min(maps(r[k], b), maps(b, r[k])), q, k) for q, r in enumerate(R) for k in range(max(0, last[q] - 3), min(len(r), last[q] + 3 * W)))
    if s[0] >= 0.95: cnt['palette'] += 1; continue
    cnt['left'] += 1; left.append((best[1], i, best[2], best[3], round(100 * s[0], 1)))
print(f'{len(seen)} distinct board frames, references {[len(r) for r in R]}:', ', '.join(f'{a} {b}' for a, b in cnt.items()))
for x in sorted(left, reverse=True)[:14]: print('  frame %d: best reference %d:%d, %d unexplained pixels, colour mapping %.1f%%' % (x[1], x[2], x[3], x[0], x[4]))
