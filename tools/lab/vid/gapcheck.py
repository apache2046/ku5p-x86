"""gapcheck.py <board.npy> <frame,...> <ref.npy> <other recording.npy>...: a frame that no reference holds: are the distinct frames before and after it neighbours in the reference (the reference has a gap there)?
Do the other recordings (other versions of the CPU, v6.4) hold exactly the same frame?"""
import sys, numpy as np
B = np.load(sys.argv[1], mmap_mode='r'); F = list(map(int, sys.argv[2].split(','))); R = np.load(sys.argv[3], mmap_mode='r'); h, w = R.shape[1:]
f = lambda a: np.ascontiguousarray(a[:, ::2] if a.shape[1] == 2 * w else a)
H = {f(np.asarray(R[k])).tobytes(): k for k in range(len(R) - 1, -1, -1)}
want = {f(np.asarray(B[i])).tobytes(): i for i in F}; found = {i: [] for i in F}
for n in sys.argv[4:]:
    X = np.load(n, mmap_mode='r'); s = n.split('/')[-1][:-4]
    for j in range(len(X)):
        i = want.get(f(np.asarray(X[j])).tobytes())
        if i is not None and not any(a == s for a, _ in found[i]): found[i].append((s, j))
for i in F:
    me = f(np.asarray(B[i])).tobytes(); a = i - 1
    while a > 0 and (f(np.asarray(B[a])).tobytes() == me or f(np.asarray(B[a])).tobytes() not in H): a -= 1
    b = i + 1
    while b < len(B) - 1 and (f(np.asarray(B[b])).tobytes() == me or f(np.asarray(B[b])).tobytes() not in H): b += 1
    print(f'frame {i}: before it reference {H.get(f(np.asarray(B[a])).tobytes())}, after it {H.get(f(np.asarray(B[b])).tobytes())}; exactly the same frame in: {found[i] or "none"}')
