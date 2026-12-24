"""palseq.py <recording.npy> <wad> <first> <last> [recording2 first2 last2 ...]: sequence of distinct frames as (picture, palette): pictures that are equal except for the palette get the same letter; times when known"""
import os, struct, sys, numpy as np
d = open(sys.argv[2], 'rb').read(); n, o = struct.unpack_from('<II', d, 4)
for i in range(n):
    if d[o + 16 * i + 8:o + 16 * i + 16].rstrip(b'\0') == b'PLAYPAL': p, s = struct.unpack_from('<II', d, o + 16 * i); break
P = np.frombuffer(d[p:p + s], np.uint8).reshape(-1, 256, 3).astype(int); G = np.array([min(255, i + 1) if i < 128 else i for i in range(256)]); v = G[P] >> 2; Q = (v[..., 0] >> 1 << 11) | (v[..., 1] << 5) | (v[..., 2] >> 1)
PAIR = [[np.unique(Q[a].astype(np.int64) * 65536 + Q[b]) for b in range(len(Q))] for a in range(len(Q))]
pals = lambda a: [x for x in range(len(Q)) if np.isin(a, Q[x]).mean() > 0.9999]
def same(a, pa, b, pb): return any((np.isin(a * 65536 + b, PAIR[x][y])).all() for x in pa for y in pb)
A = []                                                         # (letter, frame, palettes): pictures seen so far, common to all recordings
args = [(sys.argv[1], sys.argv[3], sys.argv[4])] + [tuple(sys.argv[j:j + 3]) for j in range(5, len(sys.argv), 3)]
for f, a, b in args:
    B = np.load(f, mmap_mode='r'); t = f.replace('.npy', '_t.npy'); T = np.load(t) if os.path.exists(t) else None; prev = None; out = []
    for i in range(int(a), int(b) + 1):
        x = np.asarray(B[i]); x = (x[:, ::2] if x.shape[1] == 640 else x).astype(np.int64)
        if prev is not None and (x == prev).all(): continue
        prev = x; px = pals(x); c = next((n for n, y, py in A if same(x, px, y, py)), None)
        if c is None: c = chr(65 + len(A)) if len(A) < 26 else 'Z%d' % len(A); A.append((c, x, px))
        out.append(f'{i}{" (%.0f ms)" % (1000 * (T[i] - T[int(a)])) if T is not None else ""}: {c}/{px[0] if len(px) == 1 else px if px else "mixed"}')
    print(f.split('/')[-1], '  '.join(out))
