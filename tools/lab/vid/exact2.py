"""exact2.py <board.npy> <ref.npy> [<ref.npy> ...]: distinct board frames that are identical to a frame of any reference recording"""
import sys, numpy as np
B = np.load(sys.argv[1]); R = [np.load(f, mmap_mode='r') for f in sys.argv[2:]]; h, w = R[0].shape[1:]
if B.shape[2] == 2 * w: B = B[:, :, ::2]
H = [set(hash(np.asarray(f).tobytes()) for f in r) for r in R]; seen = {}; 
for i, b in enumerate(B): seen.setdefault(hash(b.tobytes()), i)
hit = [sum(k in h for k in seen) for h in H]; U = set().union(*H); rest = [i for k, i in seen.items() if k not in U]
print(f'{len(seen)} distinct board frames; references {[len(h) for h in H]} frames, together {len(U)}; identical to one of them: {len(seen) - len(rest)} (single: {hit}); left: {len(rest)}', rest[:40])
