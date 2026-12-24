"""fewpix.py <board.npy> <ref.npy> <frame:ref,...>: the few pixels that differ from the reference picture: position, value, in which neighbouring reference pictures the pixel has this value"""
import sys, numpy as np
B = np.load(sys.argv[1], mmap_mode='r'); R = np.load(sys.argv[2], mmap_mode='r'); w = R.shape[2]
for x in sys.argv[3].split(','):
    i, k = map(int, x.split(':')); b = np.asarray(B[i]); b = b[:, ::2] if b.shape[1] == 2 * w else b; r = np.asarray(R[k]); ys, xs = np.nonzero(b != r); print(f'frame {i} against {k}: {len(ys)} pixels, rows {ys.min()}-{ys.max()}, columns {xs.min()}-{xs.max()}')
    near = {j: float((np.asarray(R[j]) == b).mean()) for j in range(max(0, k - 6), min(len(R), k + 7))}; print('   equal pixels with neighbours:', {j: round(100 * v, 3) for j, v in near.items() if v > 0.98})
    for y, c in list(zip(ys, xs))[:10]: print(f'   x {c:3} y {y:3}: board {int(b[y, c]):04x}, reference {int(r[y, c]):04x}; same value in', [j for j in range(max(0, k - 6), min(len(R), k + 7)) if R[j][y, c] == b[y, c]])
