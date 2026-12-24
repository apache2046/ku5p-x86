"""q2amp.py <a.npy> <ref.npy> [jobs]: how far are the pictures of a from the reference sequence, when every row may take the most similar reference frame near the
best one (tearing)? Brightness differences up to 12 of 187 come from Quake II's random light radii (muzzle flash: 200 + rand); larger ones are counted"""
import sys, numpy as np
from multiprocessing import Pool
B = np.load(sys.argv[1]); R = np.load(sys.argv[2], mmap_mode='r'); N, h, w = R.shape; J = int(sys.argv[3]) if len(sys.argv) > 3 else 4
def lum(a): return ((a >> 11) & 31).astype(np.int16) * 2 + ((a >> 5) & 63).astype(np.int16) + (a & 31).astype(np.int16) * 2
S = np.stack([lum(np.asarray(R[k])[::6, ::6]).ravel() for k in range(N)]).astype(np.float32); S -= S.mean(1, keepdims=True); S /= np.linalg.norm(S, axis=1, keepdims=True) + 1e-9
def one(i):
    b = B[i]; v = lum(b[::6, ::6]).ravel().astype(np.float32); v -= v.mean(); v /= np.linalg.norm(v) + 1e-9; c = S @ v; T = np.argsort(-c)[:3]
    cand = sorted({j for k in T for j in range(max(0, k - 3), min(N, k + 4))}); lb = lum(b); D = np.stack([np.abs(lum(np.asarray(R[k])) - lb) for k in cand]); m = D.mean(2); g = m.argmin(0); d = D[g, np.arange(h)]
    sw = int((np.diff(g) != 0).sum()); return i, float((d == 0).mean()), float(((d > 0) & (d <= 12)).mean()), float((d > 12).mean()), sw
if __name__ == '__main__':
    seen = {}; [seen.setdefault(b.tobytes(), i) for i, b in enumerate(B)]; I = sorted(seen.values())
    with Pool(J) as p: L = p.map(one, I, chunksize=4)
    a = np.array([x[1:4] for x in L]); print(f'{len(I)} distinct frames of {sys.argv[1].rsplit("/", 1)[1]} against {sys.argv[2].rsplit("/", 1)[1]}: pixels equal {100 * a[:, 0].mean():.2f} %, slightly brighter or darker {100 * a[:, 1].mean():.2f} %, more than that {100 * a[:, 2].mean():.2f} %')
    q = a[:, 2]; print('  frames by share of clearly different pixels: ' + ', '.join(f'<{t} %: {int((q < t / 100).sum())}' for t in (0.01, 0.3, 1, 2, 5, 10, 20)) + f', all {len(q)}')
    for x in sorted(L, key=lambda x: -x[3])[:8]: print(f'  frame {x[0]}: {100 * x[1]:.1f} % equal, {100 * x[2]:.1f} % slight, {100 * x[3]:.1f} % clear, {x[4]} changes of the reference frame')
