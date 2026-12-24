"""palorder.py <wad> <recording.npy>...: every change of the palette in a recording: X/p -> X/q (the picture stays: palette written after the flip), X/p -> Y/q (both between two samples), and whether X/q was seen before Y/q.
If the game wrote the palette BEFORE it draws and flips the picture it belongs to, X/q would last as long as the drawing"""
import struct, sys, numpy as np
from collections import Counter
d = open(sys.argv[1], 'rb').read(); n, o = struct.unpack_from('<II', d, 4)
for i in range(n):
    if d[o + 16 * i + 8:o + 16 * i + 16].rstrip(b'\0') == b'PLAYPAL': p, s = struct.unpack_from('<II', d, o + 16 * i); break
P = np.frombuffer(d[p:p + s], np.uint8).reshape(-1, 256, 3).astype(int); G = np.array([min(255, i + 1) if i < 128 else i for i in range(256)]); v = G[P] >> 2; Q = (v[..., 0] >> 1 << 11) | (v[..., 1] << 5) | (v[..., 2] >> 1)
M = np.zeros(65536, np.uint16)
for a in range(len(Q)): M[Q[a]] |= 1 << a
PAIR = {}
def same(x, a, y, b):
    if (a, b) not in PAIR: PAIR[a, b] = np.unique(Q[a].astype(np.int64) * 65536 + Q[b])
    return bool(np.isin(x.astype(np.int64) * 65536 + y, PAIR[a, b]).all())
for f in sys.argv[2:]:
    B = np.load(f, mmap_mode='r'); L = []; pv = None; pal = 0
    for i in range(len(B)):
        x = np.asarray(B[i]); x = x[:, ::2] if x.shape[1] == 640 else x
        if pv is not None and np.array_equal(x, pv): continue
        pv = x; m = int(np.bitwise_and.reduce(M[x].ravel())); c = [a for a in range(len(Q)) if m >> a & 1]
        if not c: L.append((i, None, x)); continue
        pal = pal if pal in c else c[0]; L.append((i, pal, x))
    C = Counter(); ex = {}
    for (i, a, x), (j, b, y) in zip(L, L[1:]):
        if a is None or b is None: C['mixed palettes in one picture'] += 1; continue
        if a != b: k = 'picture stays, palette changes (X/p -> X/q)' if same(x, a, y, b) else 'both change (X/p -> Y/q)'; C[k] += 1; ex.setdefault(k, []).append((i, j, a, b))
    print(f.split('/')[-1], len(L), 'distinct frames;', dict(C)); [print('   ', k, e[:6]) for k, e in ex.items()]
