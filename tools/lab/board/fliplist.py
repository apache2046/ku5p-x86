"""fliplist.py <modes>: every HDMI picture of these modes in the last recording of fliphd.py: share equal to picture 0 / 1 and the row where one goes over into the other"""
import os, sys; sys.argv += ['again', 'old']; A = [int(x) for x in sys.argv[1].split(',')]; sys.argv[1] = 'x'
import io, contextlib
with contextlib.redirect_stdout(io.StringIO()): exec(open('fliphd.py').read())
for m in A:
    y, x, H, W, z = geo[m]; print('mode', m, M[m])
    for i in range(n):
        q = np.asarray(a[i]) >> 3
        b0 = y + 72 * z - (4 if H == 720 and M[m][1] >= 768 else 0)
        if not q.any() or sum(int(q[b0, x + (40 + 16 * j) * z, 0] > 15) << j for j in range(8)) != m: continue
        r = [(q[y:y + H, x:x + W] == E[m][p][0][y:y + H, x:x + W]).all(1).all(1) for p in (0, 1)]; w = np.where(r[0] & ~r[1], 0, np.where(r[1] & ~r[0], 1, -1)); w = w[w >= 0]; c = np.flatnonzero(np.diff(w))
        print(f'   {t[i]:.3f} s stands {k[i + 1] - k[i]:3}: rows of picture 0: {int(r[0].sum())}, of 1: {int(r[1].sum())}, neither {int((~r[0] & ~r[1]).sum())}, changes at rows {c[:4].tolist()}, top is {w[0] if len(w) else None}')
