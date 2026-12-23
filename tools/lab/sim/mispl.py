"""mispl.py <warm> <insns> <jobs> <scene,...> <build>...: mispredicted branches per 1000 instructions and clocks after a long warm-up; the first build is the reference"""
import concurrent.futures as cf, re, subprocess, sys
from ku import *
w, n, j, sc, bs = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4].split(','), sys.argv[5:]; C = S + '/ck'
def run(a):
    b, s = a; o = subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{s}.ram', '--regs', f'{C}/{s}.regs', '--warm', w, '--insns', n, '--det'], capture_output=True, text=True).stdout; g = lambda p: float((re.search(p, o) or [0, 'nan'])[1])
    return g(r'cond=([\d.]+)'), g(r'cyc=(\d+)'), g(r'IPC=([\d.]+)'), g(r'flush/kI=([\d.]+)')
A = [(b, s) for s in sc for b in bs]
with cf.ThreadPoolExecutor(j) as ex: R = dict(zip(A, ex.map(run, A)))
tot = {b: [0, 0] for b in bs}
for s in sc:
    r = R[bs[0], s]; l = f'{s:18s} IPC {r[2]:.3f} cond/kI {r[0]:6.2f} flush/kI {r[3]:6.2f}'
    for b in bs[1:]: q = R[b, s]; l += f' | {b}: {q[0]:6.2f} ({100 * (q[0] / max(r[0], 1e-9) - 1):+5.1f}%) speed {100 * (r[1] / q[1] - 1):+5.1f}%'; tot[b][0] += r[0]; tot[b][1] += q[0]
    print(l, flush=True)
for b in bs[1:]: print(b, f'mispredictions of all scenes together {100 * (tot[b][1] / tot[b][0] - 1):+.1f}%')
