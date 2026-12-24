"""leftshow.py <board.npy> <ref.npy> <out.png> <frame:ref,...>: board | reference | places that differ | after the best colour mapping still different"""
import sys, numpy as np
from PIL import Image
B = np.load(sys.argv[1]); R = np.load(sys.argv[2], mmap_mode='r'); h, w = R.shape[1:]; F = [tuple(map(int, x.split(':'))) for x in sys.argv[4].split(',')]
if B.shape[2] == 2 * w: B = B[:, :, ::2]
def rgb(a): return np.stack([(a >> 11 & 31) << 3, (a >> 5 & 63) << 2, (a & 31) << 3], -1).astype(np.uint8)
def m(a, b):
    a, b = a.ravel().astype(np.int64), b.ravel().astype(np.int64); k, n = np.unique(a * 65536 + b, return_counts=True); ca = k >> 16; o = np.lexsort((-n, ca)); f = np.r_[True, ca[o][1:] != ca[o][:-1]]; d = dict(zip(ca[o][f], (k & 65535)[o][f])); return np.array([d[x] for x in a]) == b
o = Image.new('RGB', (4 * 320, len(F) * 200))
for y, (i, k) in enumerate(F):
    b, r = B[i], np.asarray(R[k]); e = b == r; q = m(r, b).reshape(h, w); print(f'frame {i} ref {k}: equal {e.mean():.3f}, after mapping {q.mean():.3f}; unexplained rows {np.flatnonzero((~q).any(1))[[0, -1]] if (~q).any() else None}')
    for x, a in enumerate((rgb(b), rgb(r), np.where(e, 0, 255).astype(np.uint8)[..., None].repeat(3, -1), np.where(q, 0, 255).astype(np.uint8)[..., None].repeat(3, -1))): o.paste(Image.fromarray(a), (x * 320, y * 200))
o.save(sys.argv[3])
