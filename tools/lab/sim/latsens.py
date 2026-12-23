"""latsens.py <build> <insns> <jobs> <lat,lat,...> <set/prefix,...>: cycles for the same work (bytes written) with other DDR latencies; the first is the reference"""
import concurrent.futures as cf, glob, math, os, re, subprocess, sys
from ku import *
b, N, J, LL, F = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4].split(','), sys.argv[5].split(','); C = S + '/ck'
sc = [(d, os.path.basename(f)[:-4]) for d in ('data', 'gam', 'era') for f in sorted(glob.glob(f'{C}/{d}/*.ram')) if any(f'{d}/{os.path.basename(f)}'.startswith(x) for x in F)]
def run(d, s, l):
    h = f'{C}/h/lat_{b}_{s}_{l}.txt'; o = subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{d}/{s}.ram', '--regs', f'{C}/{d}/{s}.regs', '--warm', '300000', '--insns', N, '--det', '--ddr-lat', l, '--hash-log', h], capture_output=True, text=True).stdout
    return [int(x.split()[3]) for x in open(h) if x[0] == 'S']
def one(q):
    d, s = q; R = [run(d, s, l) for l in LL]; n = min(map(len, R)); w = n // 5; return s, [(R[0][n-1] - R[0][w]) / (r[n-1] - r[w]) if n - 1 > w else 0 for r in R]
G = [[] for _ in LL]
with cf.ThreadPoolExecutor(J) as ex:
    for s, g in ex.map(one, sc):
        print(f'{s:13s}' + ''.join(f'  lat {l:>3s}: {100 * (x - 1):+6.1f}%' for l, x in zip(LL[1:], g[1:])), flush=True); [G[i].append(x) for i, x in enumerate(g) if x]
print('geomean      ' + ''.join(f'  lat {l:>3s}: {100 * (math.exp(sum(map(math.log, x)) / len(x)) - 1):+6.1f}%' for l, x in zip(LL[1:], G[1:])))
