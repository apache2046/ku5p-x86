"""q2class.py <board.npy> <ref.npy>: Quake II frames of the board that are not in the reference sequence: how do they differ from the best reference frame?
 few    = less than 3 % of the pixels (random particles)
 colour = one mapping of the colours explains at least 99 % (the palette flash of a hit was set a moment earlier or later than in the reference)
 both   = after the best colour mapping less than 3 % is left
 large  = the rest: listed, the worst as pictures (board / reference / difference)"""
import sys, numpy as np
from PIL import Image
B = np.load(sys.argv[1]); R = np.load(sys.argv[2], mmap_mode='r'); N, h, w = R.shape; rng = np.random.default_rng(1); ys, xs = rng.integers(0, h, 6000), rng.integers(0, w, 6000); RS = np.array(R[:, ys, xs])
def lum(a): return ((a >> 11) & 31).astype(int) * 2 + ((a >> 5) & 63) + (a & 31).astype(int) * 2
RL = np.stack([lum(r) for r in RS]).astype(float); RL -= RL.mean(1, keepdims=True); RL /= np.linalg.norm(RL, axis=1, keepdims=True) + 1e-9
def mapped(a, b):
    """share of the pixels explained when every colour of a becomes the colour of b that is most frequent at its places"""
    a = a.ravel().astype(np.int64); b = b.ravel().astype(np.int64); k, n = np.unique(a * 65536 + b, return_counts=True); ca = k >> 16; st = np.r_[0, np.flatnonzero(ca[1:] != ca[:-1]) + 1]; return np.maximum.reduceat(n, st).sum() / len(a)
seen = set(); cnt = dict(exact=0, few=0, colour=0, both=0, large=0); L = []; H = {np.asarray(R[k]).tobytes() for k in range(N)}
for i, b in enumerate(B):
    t = b.tobytes()
    if t in seen: continue
    seen.add(t)
    if t in H: cnt['exact'] += 1; continue
    s = (RS == b[ys, xs]).mean(1); l = lum(b[ys, xs]).astype(float); l -= l.mean(); l /= np.linalg.norm(l) + 1e-9; c = RL @ l
    cand = set(np.argsort(-s)[:4]) | set(np.argsort(-c)[:6]); best = (0, 0, 0)
    for k in cand:
        r = np.asarray(R[k]); e = (r == b).mean(); m = mapped(r, b); best = max(best, (max(e, m), e, int(k)))
    m, e, k = best; q = 'few' if e >= 0.97 else 'colour' if m >= 0.99 else 'both' if m >= 0.97 else 'large'; cnt[q] += 1
    if q == 'large': L.append((m, e, i, k))
print(f'{len(seen)} distinct board frames:', ', '.join(f'{a} {b}' for a, b in cnt.items())); L.sort()
for m, e, i, k in L[:12]: print(f'  frame {i}: reference {k}: {100 * e:.1f} % equal, {100 * m:.1f} % with one colour mapping')
def rgb(a): return np.stack([(a >> 11 & 31) << 3, (a >> 5 & 63) << 2, (a & 31) << 3], -1).astype(np.uint8)
if L:
    P = [L[0], L[len(L) // 4], L[len(L) // 2]]; o = Image.new('RGB', (3 * w // 2, len(P) * h // 2))
    for y, (m, e, i, k) in enumerate(P):
        for x, a in enumerate((rgb(B[i]), rgb(np.asarray(R[k])), np.where((B[i] == np.asarray(R[k]))[..., None], np.uint8(0), np.uint8(255)).repeat(3, -1))): o.paste(Image.fromarray(a).resize((w // 2, h // 2)), (x * w // 2, y * h // 2))
    o.save(sys.argv[1][:-4] + '_large.png')
