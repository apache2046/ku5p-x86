"""q2bands.py <board.npy> <ref.npy> [jobs]: the board's Quake II pictures that no single reference frame explains, looked at in bands of 8 rows.
Every band may come from its own reference frame (tearing: the picture is captured while the next frame is copied) and may have its own palette (the
red flash of a hit is a palette change). A band counts as explained when at least 90 % of its pixels are equal to one reference frame, or 95 % after one
mapping of the colours; what is left over is listed with its place: random particles are small spots, a drawing error would be a region or a pattern"""
import sys, numpy as np
from multiprocessing import Pool
B = np.load(sys.argv[1]); R = np.load(sys.argv[2], mmap_mode='r'); N, h, w = R.shape; J = int(sys.argv[3]) if len(sys.argv) > 3 else 4; BH = 8
rng = np.random.default_rng(1); ys, xs = rng.integers(0, h, 6000), rng.integers(0, w, 6000); RS = np.array(R[:, ys, xs])
def lum(a): return ((a >> 11) & 31).astype(int) * 2 + ((a >> 5) & 63) + (a & 31).astype(int) * 2
RL = np.stack([lum(r) for r in RS]).astype(float); RL -= RL.mean(1, keepdims=True); RL /= np.linalg.norm(RL, axis=1, keepdims=True) + 1e-9
def mapping(a, b):
    a = a.ravel().astype(np.int64); b = b.ravel().astype(np.int64); k, n = np.unique(a * 65536 + b, return_counts=True); ca, cb = k >> 16, k & 65535; o = np.lexsort((-n, ca)); ca, cb = ca[o], cb[o]; f = np.r_[True, ca[1:] != ca[:-1]]; return ca[f], cb[f]
def one(i):
    b = B[i]; s = (RS == b[ys, xs]).mean(1)
    if s.max() == 1.0 and any((np.asarray(R[k]) == b).all() for k in np.flatnonzero(s == 1.0)): return i, 'exact', 0, []
    l = lum(b[ys, xs]).astype(float); l -= l.mean(); l /= np.linalg.norm(l) + 1e-9; c = RL @ l
    top = set(np.argsort(-s)[:6]) | set(np.argsort(-c)[:6]); cand = sorted({j for k in top for j in range(max(0, k - 3), min(N, k + 4))}); Q = np.asarray(R[cand]); bad = 0; left = []; pal = False; used = set()
    for y in range(0, h, BH):
        bb = b[y:y + BH]; q = Q[:, y:y + BH]; e = (q == bb).mean((1, 2)); k = int(e.argmax())
        if e[k] >= 0.9: bad += int((q[k] != bb).sum()); used.add(cand[k]); continue
        # one row of the band can be the place where the two frames meet
        rows = (q == bb).mean(2); r = rows.max(0)
        if r.min() >= 0.85: bad += int(((1 - r) * w).sum()); used.add(cand[int(rows[:, 0].argmax())]); continue
        best = (0, 0)
        for j in np.argsort(-np.array([np.corrcoef(lum(x).ravel(), lum(bb).ravel())[0, 1] if x.std() and bb.std() else 0 for x in q]))[:8]:
            ca, cb = mapping(q[j], bb); m = cb[np.searchsorted(ca, q[j].astype(np.int64))] == bb; best = max(best, (m.mean(), int(j)))
        if best[0] >= 0.95: pal = True; bad += int((1 - best[0]) * w * BH); continue
        left.append((y, round(float(max(e[k], best[0])), 3))); bad += int((1 - max(e[k], best[0])) * w * BH)
    return i, ('left' if left else 'palette' if pal else 'spliced' if len(used) > 1 else 'particles'), bad, left
if __name__ == '__main__':
    seen = {}; [seen.setdefault(b.tobytes(), i) for i, b in enumerate(B)]; I = sorted(seen.values())
    with Pool(J) as p: L = p.map(one, I, chunksize=4)
    n = {}; [n.__setitem__(q, n.get(q, 0) + 1) for _, q, _, _ in L]; print(f'{len(I)} distinct board frames:', ', '.join(f'{a} {b}' for a, b in sorted(n.items())))
    for q in sorted(n): v = [b for _, k, b, _ in L if k == q]; print(f'  {q}: unexplained pixels median {int(np.median(v))}, most {max(v)} of {h * w}')
    for i, q, b, left in sorted((x for x in L if x[1] == 'left'), key=lambda x: -len(x[3]))[:25]: print(f'  frame {i}: {len(left)} bands left, rows {left[0][0]}..{left[-1][0] + BH - 1}, best {[x[1] for x in left[:8]]}')
