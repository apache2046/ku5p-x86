"""palproof.py <board.npy> <ref.npy> <wad> <window> [frame,...]: frames that no reference holds: is there a reference picture k and a pair of the game's own palettes (PLAYPAL) so that EVERY pixel is the same palette index, shown with another palette?
Without a list: all frames that are not identical to a reference frame"""
import struct, sys, numpy as np
d = open(sys.argv[3], 'rb').read(); n, o = struct.unpack_from('<II', d, 4); L = {}
for i in range(n): p, s = struct.unpack_from('<II', d, o + 16 * i); L.setdefault(d[o + 16 * i + 8:o + 16 * i + 16].rstrip(b'\0').decode('latin1'), (p, s))
p, s = L['PLAYPAL']; P = np.frombuffer(d[p:p + s], np.uint8).reshape(-1, 256, 3).astype(int); G = np.array([min(255, i + 1) if i < 128 else i for i in range(256)])
def r565(a): v = a >> 2; return (v[..., 0] >> 1 << 11) | (v[..., 1] << 5) | (v[..., 2] >> 1)
PALS = {'gamma table': r565(G[P]), 'plain': r565(P)}
B = np.load(sys.argv[1], mmap_mode='r'); R = np.load(sys.argv[2], mmap_mode='r'); W = int(sys.argv[4]); h, w = R.shape[1:]; f = lambda a: a[:, ::2] if a.shape[1] == 2 * w else a
H = {}
for k in range(len(R)): H.setdefault(np.asarray(R[k]).tobytes(), k)
kind = max(PALS, key=lambda k: np.isin(np.asarray(R[len(R) // 2]), PALS[k]).mean()); Q = PALS[kind]; print(f'{len(P)} palettes, {kind}; colours of the reference that are in the palettes: {100 * np.isin(np.asarray(R[len(R) // 2]), Q).mean():.2f} %')
F = list(map(int, sys.argv[5].split(','))) if len(sys.argv) > 5 else None
if F is None:
    seen = set(); F = []
    for i in range(len(B)):
        t = np.ascontiguousarray(f(np.asarray(B[i]))).tobytes()
        if t not in seen and t not in H: F.append(i)
        seen.add(t)
PAIR = [[np.unique(Q[a].astype(np.int64) * 65536 + Q[b]) for b in range(len(Q))] for a in range(len(Q))]; good = 0
def last(i):
    for j in range(i, -1, -1):
        k = H.get(np.ascontiguousarray(f(np.asarray(B[j]))).tobytes())
        if k is not None: return k
    return 0
for i in F:
    b = f(np.asarray(B[i])).astype(np.int64); k0 = last(i); best = (0,); pb = [a for a in range(len(Q)) if np.isin(b, Q[a]).mean() > 0.9999] or [int(np.argmax([np.isin(b, Q[a]).mean() for a in range(len(Q))]))]
    for k in range(max(0, k0 - 2), min(len(R), k0 + W + 1)):
        r = np.asarray(R[k]).astype(np.int64); pr = [a for a in range(len(Q)) if np.isin(r, Q[a]).mean() > 0.9999] or [int(np.argmax([np.isin(r, Q[a]).mean() for a in range(len(Q))]))]
        for a in pb:
            for c in pr: best = max(best, (float(np.isin(b * 65536 + r, PAIR[a][c]).mean()), k, a, c))
    ok = best[0] == 1.0; good += ok
    if len(F) <= 20 or not ok: print(f'frame {i}: {100 * best[0]:.3f} % of the pixels are reference picture {best[1]} (palette {best[3]}) shown with palette {best[2]}; before it reference {k0}')
print(f'{good} of {len(F)} frames are exactly a reference picture with another palette of the game')
