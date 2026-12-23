"""cycdiff.py <build a> <build b> <set/scene> [insns]: first cycle in which two builds retire differently"""
import os, subprocess, sys
import numpy as np
from ku import *
A, B, sc = sys.argv[1:4]; N = sys.argv[4] if len(sys.argv) > 4 else '200000'; C = S + '/ck'; X = []
for b in (A, B):
    f = f'{C}/h/cyc_{b}.bin'; subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{sc}.ram', '--regs', f'{C}/{sc}.regs', '--warm', '1000', '--insns', N, '--det', '--cyc-bin', f], capture_output=True); X.append(np.fromfile(f, dtype=np.uint32).reshape(-1, 4)); os.remove(f)
n = min(map(len, X)); d = np.nonzero((X[0][:n] != X[1][:n]).any(axis=1))[0]; print(len(X[0]), len(X[1]), 'cycles; first difference at', d[0] if len(d) else None)
if len(d):
    for c in range(max(0, d[0] - 14), min(n, d[0] + 10)): print(c, ' '.join(f'{v:8x}' for v in X[0][c]), '|', ' '.join(f'{v:8x}' for v in X[1][c]), '<<<' if (X[0][c] != X[1][c]).any() else '')
