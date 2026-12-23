"""perturb.py <insns> <jobs> <scene,...> <lat,lat,...> <build>...: IPC of the same program with slightly different memory latencies: how much of a difference is chance"""
import concurrent.futures as cf, os, re, subprocess, sys
import statistics as st
from ku import *
n, j, sc, la, bs = sys.argv[1], int(sys.argv[2]), sys.argv[3].split(','), sys.argv[4].split(','), sys.argv[5:]; C = S + '/ck'
def run(a): b, s, l = a; o = subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{s}.ram', '--regs', f'{C}/{s}.regs', '--warm', os.environ.get('WARM', '300000'), '--insns', n, '--det', '--ddr-lat', l], capture_output=True, text=True).stdout; return float(re.search(r'cyc=(\d+)', o)[1])
A = [(b, s, l) for s in sc for b in bs for l in la]
with cf.ThreadPoolExecutor(j) as ex: R = dict(zip(A, ex.map(run, A)))
for s in sc:
    ref = st.mean(R[bs[0], s, l] for l in la)
    for b in bs: v = [ref / R[b, s, l] * 100 - 100 for l in la]; print(f'{s:16s} {b:8s} mean {st.mean(v):+5.1f}%  range {min(v):+5.1f} .. {max(v):+5.1f}  |', ' '.join(f'{x:+.1f}' for x in v))
