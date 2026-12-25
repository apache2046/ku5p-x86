"""fecmp.py <probe build a> <probe build b> <insns> <jobs> <set/prefix,...>: front end numbers of two probe builds side by side (deterministic runs)"""
import concurrent.futures as cf, glob, os, re, subprocess, sys
from ku import *
A, B, N, J = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]); C = S + '/ck'; F = sys.argv[5].split(',')
sc = [(d, os.path.basename(f)[:-4]) for d in ('data', 'gam', 'era') for f in sorted(glob.glob(f'{C}/{d}/*.ram')) if any(f'{d}/{os.path.basename(f)}'.startswith(x) for x in F)]
K = ['IPC', 'retire', 'wrongpath', 'flush_refill', 'uc_ovr', 'uc_short', 'dec_bw', 'dec_redir', 'l1i', 'backend', 'misp', 'ucovr/kI', 'd2redir/kI', 'ucmiss/kI', 'cond', 'ret', 'ind']
def one(b, d, s):
    o = subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{d}/{s}.ram', '--regs', f'{C}/{d}/{s}.regs', '--warm', '300000', '--insns', N, '--det'], capture_output=True, text=True).stdout; r = {}
    for k in K:
        m = re.search(r'(?<![\w/])' + re.escape(k) + r'=\s*([\d.]+)', o); r[k] = float(m[1]) if m else -1
    return r
with cf.ThreadPoolExecutor(J) as ex:
    R = list(ex.map(lambda x: (one(A, *x), one(B, *x)), sc))
print(f'{"scene":13s}' + ''.join(f'{k:>14s}' for k in K))
for (d, s), (a, b) in zip(sc, R): print(f'{s:13s}' + ''.join(f'{a[k]:6.2f}>{b[k]:<6.2f} ' for k in K))
