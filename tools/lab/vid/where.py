"""where.py <board.npy> <frame> <ref.npy> <first> <last> <out.png> <x0,y0,x1,y1> [zoom]: pixels of a board frame that none of the reference pictures first..last has; enlarged: board, marks, some reference pictures"""
import sys, numpy as np
from PIL import Image, ImageDraw
B = np.load(sys.argv[1], mmap_mode='r'); i = int(sys.argv[2]); R = np.load(sys.argv[3], mmap_mode='r'); a, z = int(sys.argv[4]), int(sys.argv[5]); x0, y0, x1, y1 = map(int, sys.argv[7].split(',')); q = int(sys.argv[8]) if len(sys.argv) > 8 else 5; w = R.shape[2]
b = np.asarray(B[i]); b = b[:, ::2] if b.shape[1] == 2 * w else b; e = np.zeros(b.shape, bool)
for k in range(a, z + 1): e |= np.asarray(R[k]) == b
ys, xs = np.nonzero(~e); print(len(ys), 'pixels', 'rows', sorted(set(ys.tolist())), 'columns', xs.min() if len(xs) else None, xs.max() if len(xs) else None); print([(int(x), int(y), hex(int(b[y, x])), hex(int(R[(a + z) // 2][y, x]))) for x, y in list(zip(xs, ys))[:12]])
rgb = lambda a: np.stack([(a >> 11 & 31) << 3, (a >> 5 & 63) << 2, (a & 31) << 3], -1).astype(np.uint8); L = [('board %d' % i, rgb(b)), ('not in any', np.where(e, 0, 255).astype(np.uint8)[..., None].repeat(3, -1))] + [('ref %d' % k, rgb(np.asarray(R[k]))) for k in np.linspace(a, z, 4).astype(int)]
Wd, Hg = (x1 - x0) * q, (y1 - y0) * q; o = Image.new('RGB', (2 * Wd + 10, 3 * (Hg + 14))); D = ImageDraw.Draw(o)
for n, (t, c) in enumerate(L): p = (n % 2 * (Wd + 10), n // 2 * (Hg + 14)); o.paste(Image.fromarray(c[y0:y1, x0:x1]).resize((Wd, Hg), Image.NEAREST), (p[0], p[1] + 14)); D.text((p[0] + 2, p[1] + 1), t, fill=(255, 255, 0))
o.save(sys.argv[6]); print(o.size)
