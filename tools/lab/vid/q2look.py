"""q2look.py <board.npy> <ref.npy> <out.png> <frame,...>: board frame | the most similar reference frames before and after it (by structure) | difference to the better one"""
import sys, numpy as np
from PIL import Image
B = np.load(sys.argv[1]); R = np.load(sys.argv[2], mmap_mode='r'); N, h, w = R.shape; F = list(map(int, sys.argv[4].split(',')))
def lum(a): return ((a >> 11) & 31).astype(float) * 2 + ((a >> 5) & 63) + (a & 31).astype(float) * 2
def rgb(a): return np.stack([(a >> 11 & 31) << 3, (a >> 5 & 63) << 2, (a & 31) << 3], -1).astype(np.uint8)
S = np.stack([lum(np.asarray(R[k])[::6, ::6]).ravel() for k in range(N)]); S -= S.mean(1, keepdims=True); S /= np.linalg.norm(S, axis=1, keepdims=True) + 1e-9
o = Image.new('RGB', (4 * 320, len(F) * 240))
for y, i in enumerate(F):
    v = lum(B[i][::6, ::6]).ravel(); v -= v.mean(); v /= np.linalg.norm(v) + 1e-9; c = S @ v; k = int(c.argmax()); t = np.argsort(-c)[:5]
    n = k + 1 if k + 1 < N and (k == 0 or c[k + 1] > c[k - 1]) else k - 1
    d = np.abs(lum(B[i]) - lum(np.asarray(R[k]))); print(f'frame {i}: reference {t.tolist()} correlation {[round(float(c[x]), 3) for x in t]}, equal {(B[i] == np.asarray(R[k])).mean():.3f}')
    for x, a in enumerate((rgb(B[i]), rgb(np.asarray(R[k])), rgb(np.asarray(R[n])), np.clip(d * 3, 0, 255).astype(np.uint8)[..., None].repeat(3, -1))): o.paste(Image.fromarray(a).resize((320, 240)), (x * 320, y * 240))
o.save(sys.argv[3])
