"""spdiff.py <insns> <set/scene> <build A> <build B>: which bytes two builds write differently (spd.py says how many): address, how many-th write to it, both values, number of the store and the stores around it"""
import os, subprocess, sys
import numpy as np
from ku import *
N, sc, A, B = sys.argv[1:5]; d, s = sc.split('/'); C = S + '/ck'
def run(b):
    g = f'{C}/h/df_{b}_{s}.bin'; h = g[:-3] + 'txt'; subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{d}/{s}.ram', '--regs', f'{C}/{d}/{s}.regs', '--warm', os.environ.get('WARM', '300000'), '--insns', N, '--det', '--hash-log', h, '--st-bin', g], capture_output=True, text=True)
    q = np.fromfile(g, dtype=np.uint32).reshape(-1, 4); ad, va, od = [], [], []
    for k in range(8): i = np.nonzero((q[:, 1] >> k) & 1)[0]; ad.append((q[i, 0] & ~np.uint32(3)).astype(np.uint64) + k); va.append(((q[i, 2 if k < 4 else 3] >> np.uint32(8 * (k & 3))) & 255).astype(np.uint8)); od.append(i)
    ad, va, od = map(np.concatenate, (ad, va, od)); i = np.lexsort((od, ad)); ad, va, od = ad[i], va[i], od[i]; st = np.r_[True, ad[1:] != ad[:-1]]; first = np.maximum.accumulate(np.where(st, np.arange(len(ad)), 0)); return q, (ad << np.uint64(24)) | (np.arange(len(ad)) - first).astype(np.uint64), va, od
a, b = run(A), run(B); _, i, j = np.intersect1d(a[1], b[1], assume_unique=True, return_indices=True); x = np.nonzero(a[2][i] != b[2][j])[0]; print(len(a[0]), len(b[0]), 'stores,', len(x), 'bytes differ')
for n in x[:16]: k = a[1][i[n]]; print(f'  address {int(k) >> 24:08x} write {int(k) & 0xFFFFFF}: {A} {a[2][i[n]]:02x} (store {a[3][i[n]]}), {B} {b[2][j[n]]:02x} (store {b[3][j[n]]})')
if len(x):
    for nm, q, o in ((A, a[0], a[3][i[x[0]]]), (B, b[0], b[3][j[x[0]]])): print(nm); [print('   ', '->' if m == o else '  ', m, ' '.join(f'{v:08x}' for v in q[m])) for m in range(max(0, o - 8), min(len(q), o + 6))]
