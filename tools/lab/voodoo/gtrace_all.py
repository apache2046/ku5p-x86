"""gtrace_all.py RAWLOG NAME FIRST LAST: numbers of every frame FIRST..LAST of a run (records and the software Voodoo) -> trace/<NAME>_frames.csv; prints the distribution, so that windows can be chosen that stand for the whole"""
import os, subprocess, sys
import numpy as np
import labpath, gtrace_cut
from gtrace_lib import *
O = labpath.LAB + '/voodoo/trace'; f, n, a, z = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]); subprocess.run(['clang', '-O2', '-fno-strict-aliasing', '-w', '-o', O + '/vdtdraw', O + '/vdtdraw.c', '-lm'], check=True)
g = Log(raw(f)); gtrace_cut.O = O + '/raw'; gtrace_cut.cut(g, n, 'all', a, z - a + 1); del g; v = f'{O}/raw/{n}_all.vdt'; h, r = load(v); r = subprocess.run([O + '/vdtdraw', v], capture_output=True, text=True); print(r.stderr.strip()); L = [x.split() for x in r.stdout.strip().split('\n')]
K = L[0][2::2]; D = np.array([[float(y) for y in x[3::2]] for x in L]); T = h['table']; g = None; assert len(D) == len(T), (len(D), len(T))
C = ['frame', 'triangles', 'reg_writes', 'tex_words', 'ms_emulator'] + [k for k in K if k not in ('tri', 'texwords', 'lfbwords')]; M = np.column_stack([np.arange(a, z + 1), T[:, 2], T[:, 3], T[:, 4], T[:, 7]] + [D[:, K.index(k)] for k in C[5:]])
np.savetxt(f'{O}/{n}_frames.csv', M, fmt='%d', delimiter=',', header=','.join(C), comments=''); print(f'{O}/{n}_frames.csv', len(M), 'frames'); print(f'{"":12s}' + ' '.join(f'{x:>9s}' for x in ('mean', 'min', '10 %', 'median', '90 %', 'max')))
for i, c in enumerate(C[1:], 1): q = M[:, i]; print(f'{c:12s}' + ' '.join(f'{x:9.0f}' for x in (q.mean(), q.min(), *np.percentile(q, (10, 50, 90)), q.max())))
i, j, k = C.index('triangles'), C.index('pixels'), C.index('dstread'); m = M[:, [i, j, k]].mean(0); s = M[:, [i, j, k]].std(0) + 1; d = (np.abs(M[:, [i, j, k]] - m) / s).sum(1)
for lab, q in (('begin', slice(0, len(M) // 3)), ('middle', slice(len(M) // 3, 2 * len(M) // 3)), ('end', slice(2 * len(M) // 3, len(M)))): o = np.argsort(d[q])[:5] + (q.start or 0); print(lab, 'nearest to the mean:', [int(M[x, 0]) for x in o])
os.remove(v)
