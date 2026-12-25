"""spd.py <insns> <jobs> <set>[,<set>] <build> [<build> ...]: same-work speed on real-program checkpoints (deterministic runs). sets: era (SPEC95-like), gam (games and Super PI), data (Win98 scenes)
   Work = bytes written by committed stores. The writes must agree between the builds: for every byte address the same sequence of values (independent of how writes are grouped);
   the first build is the reference. IPC values of different builds are not comparable (instructions executed by sys_unit are counted differently)"""
import concurrent.futures as cf, glob, math, os, re, subprocess, sys
import numpy as np
from ku import *
N, J = sys.argv[1], int(sys.argv[2]); sets = sys.argv[3].split(','); B = sys.argv[4:]; C = S + '/ck'; sc = []
for x in sets:
    d, _, p = x.partition('/'); sc += [(d, os.path.basename(f)[:-4]) for f in sorted(glob.glob(f'{C}/{d}/{p or "*"}.ram')) if os.path.exists(f[:-4] + '.regs')]
gone = [f'{d}/{os.path.basename(f)[:-4]}' for x in sets for d, _, q in [x.partition('/')] for f in glob.glob(f'{C}/{d}/{q or "*"}.ram') if not (os.path.exists(f) and os.path.exists(f[:-4] + '.regs'))]
if gone: sys.exit(f'{len(gone)} scenes have no contents (dead links or no .regs): {" ".join(sorted(gone)[:6])} ...: make them again or name the scenes one by one')
if not sc or len(B) < 2: sys.exit(f'nothing to compare: {len(sc)} scenes for {sets}, builds {B} (sets are separated by commas)')
def run(b, d, s):
    h = f'{C}/h/spd_{b}_{s}.txt'; g = f'{C}/h/spd_{b}_{s}.bin'
    o = subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{d}/{s}.ram', '--regs', f'{C}/{d}/{s}.regs', '--warm', os.environ.get('WARM', '300000'), '--insns', N, '--det', '--hash-log', h, '--st-bin', g], capture_output=True, text=True).stdout
    m = re.search(r'CKPT (\w+) insns=\d+ cyc=\d+ IPC=([\d.]+)', o); Cy = [int(l.split()[3]) for l in open(h) if l[0] == 'S']
    q = np.fromfile(g, dtype=np.uint32).reshape(-1, 4); os.remove(g); ad, va, od = [], [], []
    for k in range(8):
        i = np.nonzero((q[:, 1] >> k) & 1)[0]; ad.append((q[i, 0] & ~np.uint32(3)).astype(np.uint64) + k); va.append(((q[i, 2 if k < 4 else 3] >> np.uint32(8 * (k & 3))) & 255).astype(np.uint8)); od.append(i)
    ad, va, od = map(np.concatenate, (ad, va, od)); i = np.lexsort((od, ad)); ad, va = ad[i], va[i]
    st = np.r_[True, ad[1:] != ad[:-1]]; first = np.maximum.accumulate(np.where(st, np.arange(len(ad)), 0))
    return m[1] if m else 'ERR', float(m[2]) if m else 0, Cy, (ad << np.uint64(24)) | (np.arange(len(ad)) - first).astype(np.uint64), va
def scene(d, s):
    G = {}; r = run(B[0], d, s); l = f'{d}/{s:12s} {r[0]:5s} ipc {r[1]:.3f}'; bad = 0
    for b in B[1:]:
        v = run(b, d, s); n = min(len(r[2]), len(v[2])); w = n // 5; _, i, j = np.intersect1d(r[3], v[3], assume_unique=True, return_indices=True); k = int((r[4][i] != v[4][j]).sum()); bad += k > 0
        if n - 1 > w: G[b] = (r[2][n-1] - r[2][w]) / (v[2][n-1] - v[2][w]); t = f'{100 * (G[b] - 1):+6.1f}%'
        else: t = '   n/a'
        l += f' | {b}: {v[0]} ipc {v[1]:.3f} {t}' + (f' {k} BYTES DIFFER' if k else '')
    return d, G, l, bad
R = {}; nb = 0
with cf.ThreadPoolExecutor(J) as ex:
    for d, G, l, bad in ex.map(lambda q: scene(*q), sc):
        print(l, flush=True); nb += bad
        for b in G: R.setdefault((b, d), []).append(G[b])
for (b, d), x in sorted(R.items()): print(f'{b} vs {B[0]}: {d} geomean {100 * (math.exp(sum(map(math.log, x)) / len(x)) - 1):+.1f}% ({len(x)})')
print(f'all writes equal ({len(sc)} scenes)' if not nb else f'{nb} results differ')
