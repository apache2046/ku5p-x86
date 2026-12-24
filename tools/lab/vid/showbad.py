"""showbad.py <ref.npy> <board.npy> <out.png> <frame:ref> ...: board frame, best reference, difference"""
import sys, numpy as np
from PIL import Image
R = np.load(sys.argv[1], mmap_mode='r'); B = np.load(sys.argv[2]); h, w = R.shape[1:]
if B.shape[2] == 2 * w: B = B[:, :, ::2]
def rgb(v): return np.stack([(v >> 11) << 3, ((v >> 5) & 63) << 2, (v & 31) << 3], -1).astype(np.uint8)
L = sys.argv[4:]; out = Image.new('RGB', (3 * 480, len(L) * 300))
for i, s in enumerate(L):
    f, k = map(int, s.split(':')); b, r = B[f], np.asarray(R[k])
    for c, x in enumerate((rgb(b), rgb(r), np.where((b != r)[..., None], np.uint8(255), rgb(b) // 3))): out.paste(Image.fromarray(x).resize((480, 300), Image.NEAREST), (c * 480, i * 300))
out.save(sys.argv[3]); print(out.size)
