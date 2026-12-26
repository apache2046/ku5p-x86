"""c3_cmp.py <warm> <insns> <jobs> <variant>[,...] <scene>...: clocks for the same instructions (--det, card) against c3f. A variant is a build (c3_lq32) or c3f with options (c3f:--ddr-lat:3); instructions differ by a few of 1000 where clock values are printed or compared"""
import concurrent.futures as cf, math, re, subprocess, sys
import labpath
C = labpath.LAB + '/ck'; w, n, j = sys.argv[1:4]; V = ['c3f'] + sys.argv[4].split(','); S = sys.argv[5:]
def run(a):
    v, s = a; b, *x = v.split(':'); o = subprocess.run(['nice', '-n', '8', f'{C}/{b}/tb_ckpt', '--ram', f'{C}/v3c/{s}.ram', '--regs', f'{C}/v3c/{s}.regs', '--warm', w, '--insns', n, '--det', '--vd', *x], capture_output=True, text=True).stdout
    g = lambda p: float((re.search(p, o) or [0, 'nan'])[1]); return (re.search(r'CKPT (\w+)', o) or [0, '?'])[1], g(r' cyc=(\d+)') / g(r'insns=(\d+)'), g(r'card: writes=(\d+)'), g(r'UC=([\d.]+)')
with cf.ThreadPoolExecutor(int(j)) as ex:
    F = {(v, s): ex.submit(run, (v, s)) for s in S for v in V}; G = {v: [] for v in V}
    for s in S:
        r = F[V[0], s].result(); l = f'{s} {r[0]} IPC {1 / r[1]:.3f} writes {r[2]:.0f} UC {r[3]:.0f}%'
        for v in V[1:]: q = F[v, s].result(); G[v].append(r[1] / q[1]); l += f' | {v} {100 * (G[v][-1] - 1):+.1f}% ({q[2]:.0f})'
        print(l, flush=True)
for v in V[1:]: print(v, f'mean {100 * (math.exp(sum(map(math.log, G[v])) / len(G[v])) - 1):+.2f}%')
