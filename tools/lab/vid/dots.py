"""dots.py <ref.npy> <recording.npy>...: all frames of a recording that differ from a picture of the reference by 1..60 pixels only: where, which values, and is the value the one of a pixel beside it / of the same pixel in an earlier picture?"""
import sys, numpy as np
R = np.load(sys.argv[1], mmap_mode='r'); h, w = R.shape[1:]; rng = np.random.default_rng(1); ys, xs = rng.integers(0, h, 1500), rng.integers(0, w, 1500)
RS = np.asarray(R[:, ys, xs]); H = {np.asarray(R[k]).tobytes(): k for k in range(len(R) - 1, -1, -1)}
for f in sys.argv[2:]:
    B = np.load(f, mmap_mode='r'); print('==', f.split('/')[-1], len(B)); seen = set(); last = 0; cnt = 0
    for i in range(len(B)):
        b = np.asarray(B[i]); b = np.ascontiguousarray(b[:, ::2] if b.shape[1] == 2 * w else b); t = b.tobytes()
        if t in seen: continue
        seen.add(t)
        if t in H: last = H[t]; continue
        lo = max(0, last - 40); hi = min(len(R), last + 80); s = (RS[lo:hi] == b[ys, xs]).sum(1); k = lo + int(np.argmax(s))
        if s.max() < 1490: continue
        r = np.asarray(R[k]); e = b != r; n = int(e.sum())
        if n > 60: continue
        y, x = np.nonzero(e); cnt += 1; out = []
        for yy, xx in list(zip(y, x))[:4]:
            v = b[yy, xx]; near = [(dx, dy) for dy in (-1, 0, 1) for dx in (-2, -1, 0, 1, 2) if (dx or dy) and 0 <= yy + dy < h and 0 <= xx + dx < w and r[yy + dy, xx + dx] == v]; old = [k - j for j in range(max(0, k - 400), k) if R[j][yy, xx] == v]
            out.append(f'({xx},{yy}) {int(v):04x} for {int(r[yy, xx]):04x}{" beside " + str(near[:3]) if near else ""}{" earlier: -" + str(min(old)) if old else ""}')
        print(f'   frame {i} against {k}: {n} px, rows {y.min()}-{y.max()}, columns {x.min()}-{x.max()}: ' + '; '.join(out))
    print('  ', cnt, 'frames with only a few different pixels')
