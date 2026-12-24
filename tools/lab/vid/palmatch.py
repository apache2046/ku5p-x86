"""palmatch.py <board.npy> <ref.npy> [<ref.npy> ...]: board frames that are in no recording: is the picture that of a reference frame with another palette?
Every colour of the reference frame must become one colour of the board frame (majority mapping, both directions); share of the pixels that follow it"""
import sys, numpy as np
B = np.load(sys.argv[1]); R = [np.load(f, mmap_mode='r') for f in sys.argv[2:]]; h, w = R[0].shape[1:]
if B.shape[2] == 2 * w: B = B[:, :, ::2]
idx = {}
for q, r in enumerate(R):
    for k in range(len(r)): idx.setdefault(hash(np.asarray(r[k]).tobytes()), (q, k))
seen, order = set(), []
for i, b in enumerate(B):
    k = hash(b.tobytes())
    if k in seen: continue
    seen.add(k); order.append((i, idx.get(k)))
left = [j for j, (i, m) in enumerate(order) if m is None]
def maps(a, b):                                                     # share of pixels of b explained by a colour mapping from a
    a = a.ravel(); b = b.ravel(); o = np.lexsort((b, a)); a, b = a[o], b[o]; st = np.r_[True, (a[1:] != a[:-1]) | (b[1:] != b[:-1])]; p = np.flatnonzero(st); n = np.diff(np.r_[p, len(a)]); ca = a[p]; g = np.r_[True, ca[1:] != ca[:-1]]; return np.maximum.reduceat(n, np.flatnonzero(g)).sum() / len(a)
res = []
for j in left:
    i = order[j][0]; b = B[i]; near = {}
    for d in range(1, 60):                                          # matched neighbours in time, per recording
        for jj in (j - d, j + d):
            if 0 <= jj < len(order) and order[jj][1]: near.setdefault(order[jj][1][0], []).append(order[jj][1][1])
        if sum(map(len, near.values())) >= 4: break
    best = (0, 0, 0)
    for q, L in near.items():
        for k in range(max(0, min(L) - 6), min(len(R[q]), max(L) + 7)):
            a = np.asarray(R[q][k]); s = min(maps(a, b), maps(b, a)); best = max(best, (s, q, k))
    res.append((best[0], i, best[1], best[2]))
s = np.array([x[0] for x in res]); print(f'{len(order)} distinct board frames, {len(order) - len(left)} identical, {len(left)} left; picture of a reference frame with another palette (>= 99% of the pixels): {(s >= 0.99).sum()}, 95-99%: {((s >= 0.95) & (s < 0.99)).sum()}, below: {(s < 0.95).sum()}')
for x in sorted(res)[:45]: print('  board frame %d: %.2f%% (recording %d, frame %d)' % (x[1], 100 * x[0], x[2], x[3]))
