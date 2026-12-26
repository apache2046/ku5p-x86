"""gtrace_raw.py LOG [first last]: what is in a raw log: marks, frames (triangles, area, writes, texture bytes); --regs: the names of the first writes"""
import sys
import numpy as np
from gtrace_lib import *
a = raw(sys.argv[1]); g = Log(a); n = len(a); print(n, 'records', len(g.swap), 'swaps', len(g.tri), 'triangles', int(g.istex.sum()) * 4, 'texture bytes', int(g.islfb.sum()), 'frame buffer writes', int((g.kind == KIND_CFG).sum()), 'configuration writes')
i = np.flatnonzero((g.kind == KIND_MARK) & (g.off != 1)); print('marks', [(int(k), int(g.off[k]), hex(int(g.d[k])), int(g.frame(k))) for k in i[:40]], len(i))
ar = g.area(); ft = g.frame(g.tri); fr = g.frame(np.arange(n)); F = len(g.swap) + 1; ms = g.d[(g.kind == KIND_MARK) & (g.off == 1)]
c = lambda w, x=None: np.bincount(fr[w], minlength=F) if x is None else np.bincount(fr[w], weights=x, minlength=F)
T = np.bincount(ft, minlength=F); A = np.bincount(ft, weights=ar, minlength=F); W = c(g.isreg); X = c(g.istex) * 4; P = c(g.par); FF = c(g.reg == 0x124)
lo, hi = (int(sys.argv[2]), int(sys.argv[3])) if len(sys.argv) > 3 else (0, F); st = max(1, (hi - lo) // 40)
print('frame  tri   area/640x480  reg.writes  of them param.  tex.bytes  fills  ms')
for f in range(lo, min(hi, F), st): print(f'{f:5d} {T[f]:5d} {A[f] / 307200:8.2f} {W[f]:9d} {P[f]:9d} {X[f]:9d} {FF[f]:3d}', int(ms[f] - ms[f - 1]) if 0 < f < len(ms) else '')
print('mean of the frames shown:', [round(float(x[lo:hi].mean()), 1) for x in (T, A / 307200, W, P, X)])
if '--regs' in sys.argv:
    for k in range(0, 400): print(k, ['mem', 'cfg', 'mark'][g.kind[k]], f'{g.off[k]:06x} be={g.be[k]:x} {g.d[k]:08x}', REG.get(int(g.reg[k]), ''))
