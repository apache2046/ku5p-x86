"""dtana.py <name>: what the guest did with the disk (trace of disktrace.py): per scenario requests, time waiting for the network, repeated blocks, sequential share; then a model of other schemes on the same trace"""
import json, struct, sys
import numpy as np, labpath
n = sys.argv[1] if len(sys.argv) > 1 else 's26'; D = labpath.LAB + '/board/trace/'; d = open(D + n + '.bin', 'rb').read(); a = np.frombuffer(d[:len(d) // 13 * 13], np.dtype([('t', '<f8'), ('k', 'u1'), ('lba', '<u4')])); t0 = a['t'][0]; a = a[1:]
M = json.load(open(D + n + '.json')); M = [(m, t - t0) for m, t in M]; B = a['lba'] >> 3
LOC, NET = 188e-6, 375e-6             # measured with DSK.COM: processor and controller for 4 KB, waiting for the network
print(f'{"scenario":28s} {"seconds":>7s} {"4K reads":>8s} {"MB":>6s} {"new":>6s} {"in turn":>7s} {"writes":>6s} {"wait s":>6s} {"PIO s":>6s}   other schemes: seconds of waiting')
seen = set(); C = {}
def misses(idx, ahead, size, warm=None):
    """blocks (4 KB) that must be waited for: LRU cache of <size> blocks, a miss brings <ahead> blocks"""
    from collections import OrderedDict
    c = misses.c.setdefault((ahead, size), OrderedDict()); m = 0
    for b in idx:
        if b in c: c.move_to_end(b); continue
        m += 1
        for x in range(b, b + ahead):
            c[x] = 1; c.move_to_end(x)
        while len(c) > size: c.popitem(last=False)
    return m
misses.c = {}
for (m, s), (_, e) in zip(M, M[1:] + [('', 1e9)]):
    q = (a['t'] >= s) & (a['t'] < e); r = q & (a['k'] == 1); w = q & (a['k'] == 2); b = B[r]; new = len(set(b.tolist()) - seen); seen |= set(b.tolist()); seq = (np.diff(b.astype(np.int64)) == 1).mean() if len(b) > 1 else 0
    o = ' '.join(f'{k}: {misses(b.tolist(), x, y) * NET:5.2f}' for k, x, y in (('64K+16', 16, 16), ('64K+4', 4, 16), ('1M+16', 16, 256), ('256M', 1, 65536), ('256M+16', 16, 65536)))
    if len(b) or w.sum(): print(f'{m:28s} {min(e, a["t"][-1]) - s:7.1f} {len(b):8d} {len(b) / 256:6.1f} {new / 256:6.1f} {seq:7.0%} {w.sum():6d} {len(b) * NET:6.2f} {len(b) * LOC:6.2f}   {o}')
w = a['k'] == 2; dt = np.diff(a['t']); c = dt[(a['k'][:-1] == 2) & (a['k'][1:] == 2)]; c = c[c < 5e-3]; print('from one write to the next (us): median', round(np.median(c) * 1e6), '10%', round(np.percentile(c, 10) * 1e6))
c = dt[(a['k'][:-1] == 1) & (a['k'][1:] == 1)]; c = c[c < 5e-3]; print('from one read to the next (us): median', round(np.median(c) * 1e6), '10%', round(np.percentile(c, 10) * 1e6)); print('different blocks in all:', len(set(B.tolist())) / 256, 'MB; largest sector', a['lba'].max())
