"""leftall.py <board.npy> <window> <out.png> <ref.npy>...: ALL frames that explain.py leaves over: number, time, best reference, unexplained pixels, how the unexplained pixels lie (rows/columns), are they in a time gap between two references?
Sheet: board | best reference | difference, 6 rows"""
import sys, numpy as np
from PIL import Image, ImageDraw
B = np.load(sys.argv[1], mmap_mode='r'); W = int(sys.argv[2]); T = np.load(sys.argv[1].replace('.npy', '_t.npy')); R = [np.load(f, mmap_mode='r') for f in sys.argv[4:]]; h, w = R[0].shape[1:]
if B.shape[2] == 2 * w: B = B[:, :, ::2]
rng = np.random.default_rng(1); ys, xs = rng.integers(0, h, 4000), rng.integers(0, w, 4000); RS = [np.asarray(r[:, ys, xs]) for r in R]; H = {}
for q, r in enumerate(R):
    for k in range(len(r)): H.setdefault(np.asarray(r[k]).tobytes(), (q, k))
def rgb(a): return np.stack([(a >> 11 & 31) << 3, (a >> 5 & 63) << 2, (a & 31) << 3], -1).astype(np.uint8)
def maps(a, b):
    a = a.ravel().astype(np.int64); b = b.ravel().astype(np.int64); k, n = np.unique(a * 65536 + b, return_counts=True); ca = k >> 16; g = np.r_[True, ca[1:] != ca[:-1]]; return np.maximum.reduceat(n, np.flatnonzero(g)).sum() / a.size
seen = set(); L = []; last = [0] * len(R); prev = None
for i in range(len(B)):
    b = np.asarray(B[i]); t = b.tobytes()
    if t in seen: continue
    seen.add(t)
    if t in H: q, k = H[t]; last[q] = k; prev = (q, k); continue
    best = None
    for q, r in enumerate(R):
        k = int(np.argmax((RS[q] == b[ys, xs]).sum(1))); Q = np.asarray(r[max(0, k - W):k + W + 1]); eq = Q == b; bad = ~eq.any(0); best = min(best or (1 << 30, 0, 0, None), (int(bad.sum()), q, k, bad), key=lambda z: z[0])
    if best[0] == 0 or ((np.asarray(R[best[1]][max(0, best[2] - W):best[2] + W + 1]) == b).all(2).any(0).all()): last[best[1]] = best[2]; continue
    s = max((min(maps(np.asarray(r[k]), b), maps(b, np.asarray(r[k]))), q, k) for q, r in enumerate(R) for k in range(max(0, last[q] - 3), min(len(r), last[q] + 3 * W)))
    if s[0] >= 0.95: continue
    L.append((i, T[i], best, s, prev))
print(len(L), 'left over')
for i, t, (n, q, k, bad), s, p in L:
    y = np.flatnonzero(bad.any(1)); x = np.flatnonzero(bad.any(0)); print(f'  frame {i:5} at {t:6.1f} s  best {q}:{k}  {n:6} px unexplained ({100 * n / bad.size:4.1f} %) rows {y[0]}-{y[-1]} columns {x[0]}-{x[-1]}  colours alone {100 * s[0]:.1f} % (with {s[1]}:{s[2]})  before it {p}')
P = L[::max(1, len(L) // 6)][:6]; o = Image.new('RGB', (3 * w * (2 if w < 400 else 1), len(P) * h * (1 if h > 250 else 1))); cw = o.width // 3; D = ImageDraw.Draw(o)
for y, (i, t, (n, q, k, bad), s, p) in enumerate(P):
    for c, a in enumerate((rgb(np.asarray(B[i])), rgb(np.asarray(R[q][k])), (bad * 255).astype(np.uint8)[..., None].repeat(3, -1))): o.paste(Image.fromarray(a).resize((cw, h)), (c * cw, y * h))
    D.text((4, y * h + 2), f'board {i}', fill=(255, 255, 0)); D.text((cw + 4, y * h + 2), f'ref {q}:{k}', fill=(255, 255, 0))
o.save(sys.argv[3]); print(sys.argv[3], o.size)
