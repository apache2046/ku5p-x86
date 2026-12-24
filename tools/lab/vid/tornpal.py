"""tornpal.py <board.npy> <wad> <window> <frame,...> <ref.npy>...: for games that draw into the visible memory: is every pixel of the frame the pixel of one of the reference pictures near the place where the recording is (from the frames before and after it),
also when the palette (PLAYPAL and the other palette lumps) has changed since? Prints the pixels that nothing explains"""
import struct, sys, numpy as np
d = open(sys.argv[2], 'rb').read(); n, o = struct.unpack_from('<II', d, 4); P = []
for i in range(n):
    p, s = struct.unpack_from('<II', d, o + 16 * i); nm = d[o + 16 * i + 8:o + 16 * i + 16].rstrip(b'\0').decode('latin1')
    if nm in ('PLAYPAL', 'E2PAL', 'TITLEPAL') or nm.endswith('PAL') and s % 768 == 0 and s: P.append(np.frombuffer(d[p:p + s], np.uint8).reshape(-1, 256, 3))
P = np.concatenate(P).astype(int); G = np.array([min(255, i + 1) if i < 128 else i for i in range(256)])
def r565(a): v = a >> 2; return (v[..., 0] >> 1 << 11) | (v[..., 1] << 5) | (v[..., 2] >> 1)
B = np.load(sys.argv[1], mmap_mode='r'); W = int(sys.argv[3]); F = list(map(int, sys.argv[4].split(','))); R = [np.load(f, mmap_mode='r') for f in sys.argv[5:]]; h, w = R[0].shape[1:]; f = lambda a: a[:, ::2] if a.shape[1] == 2 * w else a
m = np.asarray(R[0][len(R[0]) // 2]); Q = max((r565(G[P]), r565(P)), key=lambda q: np.isin(m, q[0]).mean()); print(f'{len(P)} palettes; colours of a reference frame that are in the palettes: {100 * np.isin(m, Q).mean():.2f} %')
M = np.zeros(65536, np.uint32)
for a in range(min(32, len(Q))): M[Q[a]] |= np.uint32(1 << a)
H = [{np.asarray(r[k]).tobytes(): k for k in range(len(r) - 1, -1, -1)} for r in R]
def pals(x, least=0.5):                                         # palettes that explain (nearly) all pixels, the best ones first
    c = [(float((M[x] >> a & 1).mean()), a) for a in range(min(32, len(Q)))]; c.sort(reverse=True); return [a for v, a in c if v >= min(0.9999, c[0][0]) - 1e-9][:4] + ([c[0][1]] if c[0][0] < 0.9999 else [])
def place(i, step):
    j = i + step
    while 0 <= j < len(B):
        t = np.ascontiguousarray(f(np.asarray(B[j]))).tobytes(); k = [x.get(t) for x in H]
        if any(z is not None for z in k): return j, k
        j += step
    return j, [None] * len(R)
for i in F:
    b = f(np.asarray(B[i])).astype(np.int64); (ja, ka), (jb, kb) = place(i, -1), place(i, 1); left = np.ones(b.shape, bool); used = []; PB = pals(b)
    for q, r in enumerate(R):
        lo = max(0, (ka[q] if ka[q] is not None else (kb[q] or 0) - 3 * W) - 3); hi = min(len(r), (kb[q] if kb[q] is not None else (ka[q] or 0) + 3 * W) + 4)
        for k in range(lo, hi):
            x = np.asarray(r[k]).astype(np.int64); e = x == b
            for a in PB:
                for c in pals(x):
                    if a != c: e |= np.isin(b * 65536 + x, np.unique(Q[a].astype(np.int64) * 65536 + Q[c]))
            g = int((left & e).sum()); left &= ~e; used += [(q, k, g)] if g else []
    print(f'frame {i} (palettes {PB}): between {ja} = {ka} and {jb} = {kb}; pixels that nothing explains: {int(left.sum())}; pictures used: {sorted(used, key=lambda z: -z[2])[:4]}')
