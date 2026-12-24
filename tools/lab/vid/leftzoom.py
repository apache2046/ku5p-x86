"""leftzoom.py <board.npy> <ref.npy> <out.png> <frame:ref,...> <x0,y0,x1,y1> [zoom]: part of the board frame | of the reference frames before, best, after | of the difference to the best, enlarged"""
import sys, numpy as np
from PIL import Image, ImageDraw
B = np.load(sys.argv[1], mmap_mode='r'); R = np.load(sys.argv[2], mmap_mode='r'); h, w = R.shape[1:]; F = [tuple(map(int, x.split(':'))) for x in sys.argv[4].split(',')]; x0, y0, x1, y1 = map(int, sys.argv[5].split(',')); z = int(sys.argv[6]) if len(sys.argv) > 6 else 4
if B.shape[2] == 2 * w: B = B[:, :, ::2]
def rgb(a): return np.stack([(a >> 11 & 31) << 3, (a >> 5 & 63) << 2, (a & 31) << 3], -1).astype(np.uint8)
W, H = (x1 - x0) * z, (y1 - y0) * z; o = Image.new('RGB', (W * 5 + 40, (H + 14) * len(F))); D = ImageDraw.Draw(o)
for y, (i, k) in enumerate(F):
    b = np.asarray(B[i]); L = [('board %d' % i, rgb(b))] + [('ref %d' % j, rgb(np.asarray(R[j]))) for j in (k - 1, k, k + 1)] + [('differs from %d' % k, np.where(b == R[k], 0, 255).astype(np.uint8)[..., None].repeat(3, -1))]
    for c, (n, a) in enumerate(L): o.paste(Image.fromarray(a[y0:y1, x0:x1]).resize((W, H), Image.NEAREST), (c * (W + 10), y * (H + 14) + 14)); D.text((c * (W + 10) + 2, y * (H + 14) + 1), n, fill=(255, 255, 0))
    e = b != np.asarray(R[k]); ys, xs = np.nonzero(e); print(f'frame {i} ref {k}: {e.sum()} px differ; first ones:', [(int(x), int(yy), hex(int(b[yy, x])), hex(int(R[k][yy, x]))) for x, yy in list(zip(xs, ys))[:6]])
o.save(sys.argv[3]); print(sys.argv[3], o.size)
