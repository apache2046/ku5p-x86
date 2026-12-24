"""strict.py <doom|heretic|hexen|strife> <board.npy> <ref.npy>...: every distinct picture recorded from the board must be explained completely, pixel by pixel:
  identical   the picture is in the reference recording (QEMU)
  palette     one reference picture, every pixel the same palette index in another palette of the game (these games flip first and write the palette with the next picture: t/viotrace.py)
  torn        every pixel comes from one of the reference pictures around this place, also with another palette (Heretic and Hexen draw into the visible memory)
  melt        Doom's opening melt: all 160 columns where its random table puts them (the place in the table depends on the time before)
  edge        only pixels at which Doom reads behind the end of a sprite: the value depends on the memory (the same pixels change in QEMU with another memory size: vid/refmem.py)
  mode        the first or the last picture (switch of the display mode)
Everything else is printed and must be looked at. Last line: ALL EXPLAINED or NOT EXPLAINED: n"""
import labpath
import os, struct, sys, numpy as np
from collections import Counter
V = (labpath.LAB + '/vid/'); WAD = {'doom': 'doom1.wad', 'heretic': 'HERETIC1.WAD', 'hexen': 'HEXEN.WAD', 'strife': 'STRIFE0.WAD'}; EDGE = {'doom': {(172, 100), (29, 166), (30, 166), (31, 166), (200, 115)}}
g = sys.argv[1]; B = np.load(sys.argv[2], mmap_mode='r'); R = [np.load(f, mmap_mode='r') for f in sys.argv[3:]]; h, w = R[0].shape[1:]; W = {'doom': 10, 'strife': 10}.get(g, 16); f = lambda a: np.ascontiguousarray(a[:, ::2] if a.shape[1] == 2 * w else a)
d = open(V + 'wad/' + WAD[g], 'rb').read(); n, o = struct.unpack_from('<II', d, 4); P = []
for i in range(n):
    p, s = struct.unpack_from('<II', d, o + 16 * i); nm = d[o + 16 * i + 8:o + 16 * i + 16].rstrip(b'\0').decode('latin1')
    if nm.endswith('PAL') and s and s % 768 == 0: P.append(np.frombuffer(d[p:p + s], np.uint8).reshape(-1, 256, 3))
P = np.concatenate(P).astype(int)[:32]; G = np.array([min(255, i + 1) if i < 128 else i for i in range(256)])
def r565(a): v = a >> 2; return (v[..., 0] >> 1 << 11) | (v[..., 1] << 5) | (v[..., 2] >> 1)
m = np.asarray(R[0][len(R[0]) // 2]); Q = max((r565(G[P]), r565(P)), key=lambda q: np.isin(m, q[0]).mean()); M = np.zeros(65536, np.uint32)
for a in range(len(Q)): M[Q[a]] |= np.uint32(1 << a)
H = [{} for _ in R]
for q, r in enumerate(R):
    for k in range(len(r)): H[q].setdefault(np.asarray(r[k]).tobytes(), k)
PAIR = {}; PC = {}
def pals(x):
    c = sorted(((float((M[x] >> a & 1).mean()), -a) for a in range(len(Q))), reverse=True); return [-a for v, a in c if v > 0.9999][:4] or [-c[0][1], -c[1][1]]
def rpals(q, k):
    if (q, k) not in PC: PC[q, k] = pals(np.asarray(R[q][k]))
    return PC[q, k]
def pair(b, x, a, c):
    if (a, c) not in PAIR: PAIR[a, c] = np.unique(Q[a].astype(np.int64) * 65536 + Q[c])
    return np.isin(b * 65536 + x, PAIR[a, c])
RND = [0, 8, 109, 220, 222, 241, 149, 107, 75, 248, 254, 140, 16, 66, 74, 21, 211, 47, 80, 242, 154, 27, 205, 128, 161, 89, 77, 36, 95, 110, 85, 48, 212, 140, 211, 249, 22, 79, 200, 50, 28, 188, 52, 140, 202, 120, 68, 145, 62, 70, 184, 190, 91, 197, 152, 224, 149, 104, 25, 178, 252, 182, 202, 182, 141, 197, 4, 81, 181, 242, 145, 42, 39, 227, 156, 198, 225, 193, 219, 93, 122, 175, 249, 0, 175, 143, 70, 239, 46, 246, 163, 53, 163, 109, 168, 135, 2, 235, 25, 92, 20, 145, 138, 77, 69, 166, 78, 176, 173, 212, 166, 113, 94, 161, 41, 50, 239, 49, 111, 164, 70, 60, 2, 37, 171, 75, 136, 156, 11, 56, 42, 146, 138, 229, 73, 146, 77, 61, 98, 196, 135, 106, 63, 197, 195, 86, 96, 203, 113, 101, 170, 247, 181, 113, 80, 250, 108, 7, 255, 237, 129, 226, 79, 107, 112, 166, 103, 241, 24, 223, 239, 120, 198, 58, 60, 82, 128, 3, 184, 66, 143, 224, 145, 224, 81, 206, 163, 45, 63, 90, 168, 114, 59, 33, 159, 95, 28, 139, 123, 98, 125, 196, 15, 70, 194, 253, 54, 14, 109, 226, 71, 17, 161, 93, 186, 87, 244, 138, 20, 52, 123, 251, 26, 36, 17, 46, 52, 231, 232, 76, 31, 221, 84, 37, 216, 165, 212, 106, 197, 242, 98, 43, 39, 175, 254, 145, 190, 84, 118, 222, 187, 136, 120, 163, 236, 249]
STEP = [0]
while STEP[-1] < 200: y = STEP[-1]; STEP.append(min(200, y + (y + 1 if y < 16 else 8)))
def seq(p):
    Y = [-(RND[p + 1 & 255] % 16)]
    for i in range(2, 161): v = Y[-1] + RND[p + i & 255] % 3 - 1; Y.append(0 if v > 0 else -15 if v == -16 else v)
    return np.array(Y)
SEQ = [seq(s) for s in range(256)]
def melt(a):
    blk = (a[:, ::2] == 0) & (a[:, 1::2] == 0); c = np.array([(np.flatnonzero(~blk[:, i])[-1] + 1) if (~blk[:, i]).any() else 0 for i in range(160)]); S = np.array(STEP); n = np.searchsorted(S, c); m = (n > 0) & (n < len(STEP) - 1)
    if m.sum() < 4: return bool((c == 0).sum() > 100 or (n >= len(STEP) - 1).all())
    for s in SEQ:
        D = n[m] - s[m]; T = np.bincount(D - D.min()).argmax() + D.min(); e = np.clip(T + s, 0, len(STEP) - 1)
        if (e == n).all(): return True
    return False
D = []; seen = set()                                            # distinct pictures: (number in the recording, bytes, places in the references)
for i in range(len(B)):
    t = f(np.asarray(B[i])).tobytes()
    if t not in seen: seen.add(t); D.append((i, t, [x.get(t) for x in H]))
C = Counter(); L = []
for j, (i, t, k) in enumerate(D):
    if any(x is not None for x in k): C['identical'] += 1; continue
    b = np.frombuffer(t, np.uint16).reshape(h, w).astype(np.int64); before = next((z[2] for z in D[j - 1::-1] if any(x is not None for x in z[2])), [None] * len(R)) if j else [None] * len(R); after = next((z[2] for z in D[j + 1:] if any(x is not None for x in z[2])), [None] * len(R))
    left = np.ones(b.shape, bool); PB = pals(b); one = False
    for q, r in enumerate(R):
        lo = before[q] if before[q] is not None else (after[q] or 0) - 3 * W; hi = after[q] if after[q] is not None else lo + 3 * W
        for x in range(max(0, min(lo, hi) - W), min(len(r), max(lo, hi) + W + 1)):
            y = np.asarray(r[x]).astype(np.int64); e = y == b
            for a in PB:
                for c in rpals(q, x):
                    if a != c: p = pair(b, y, a, c); one |= bool(p.all()); e |= p
            left &= ~e
            if one: break
        if one or not left.any(): break
    u = set(zip(*(z.tolist() for z in np.nonzero(left)[::-1]))) if left.any() else set(); mode = before == [None] * len(R) or j >= len(D) - 2
    c = 'palette' if one else 'torn' if not u else 'edge' if u <= EDGE.get(g, set()) else 'melt' if g == 'doom' and i < 60 and melt(f(np.asarray(B[i]))) else 'mode' if mode else 'LEFT'; C[c] += 1
    if c in ('LEFT', 'mode', 'edge'): L.append(f'   {c}: frame {i}, between {before} and {after}, {len(u)} pixels, rows {min(y for _, y in u)}-{max(y for _, y in u)}')
print(f'{g}: {len(D)} distinct pictures from the board:', ', '.join(f'{a} {C[a]}' for a in ('identical', 'palette', 'torn', 'melt', 'edge', 'mode', 'LEFT') if C[a])); print('\n'.join(L[:12]) + ('\n' if L else '') + ('   ALL EXPLAINED' if not C['LEFT'] else f'   NOT EXPLAINED: {C["LEFT"]}'))
