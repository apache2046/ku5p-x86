"""tdsum.py <build with PERF_PROBE> <insns> <jobs> <scene pattern>...: one line for each scene: share of the dispatch slots in %, head-of-ROB waits, misses"""
import concurrent.futures as cf, glob, os, re, subprocess, sys
from ku import *
b, n, j = sys.argv[1:4]; sc = []
for a in sys.argv[4:]: sc += [f[len(S) + 4:-4] for f in sorted(glob.glob(f'{S}/ck/{a}.ram')) if os.path.exists(f[:-4] + '.regs')]
def run(s):
    o = subprocess.run([f'{S}/ck/{b}/tb_ckpt', '--ram', f'{S}/ck/{s}.ram', '--regs', f'{S}/ck/{s}.regs', '--warm', os.environ.get('WARM', '200000'), '--insns', n], capture_output=True, text=True).stdout; return s, o
g = lambda p, o: float((re.search(p, o) or [0, 'nan'])[1])
print(f'{"scene":18s} {"IPC":>5s} {"useful":>6s} {"wrong":>6s} {"refill":>6s} {"system":>6s} {"front":>6s} {"back":>6s} | misp/kI  head waits for a load | L1D/kI L2/kI | front: redir  decode  itlb+l1i  short | back: rob  lq  sq  iq')
with cf.ThreadPoolExecutor(int(j)) as ex:
    for s, o in ex.map(run, sc):
        i = o.find('TOPDOWN'); t = o[i:]
        if i < 0: print(s, 'no report', o[-200:]); continue
        fl = g(r'cond=([\d.]+) ret', o) + g(r'ret=([\d.]+) ind', o) + g(r'ind=([\d.]+) rep', o)
        iq = sum(float(x) for x in re.findall(r'iq\w+=([\d.]+)', t[t.find('backend='):t.find('head-stall')]))
        print(f'{s:18s} {g(r"IPC=([0-9.]+)", o):5.2f} {g(r"retire=([0-9.]+)", t):6.1f} {g(r"wrongpath=([0-9.]+)", t):6.1f} {g(r"flush_refill=([0-9.]+)", t):6.1f} {g(r"sysfreeze=([0-9.]+)", t):6.1f} {g(r"frontend=([0-9.]+)", t):6.1f} {g(r"backend=([0-9.]+)", t):6.1f} | {fl:6.1f} {g(r"LOAD=([0-9.]+)", t):12.1f} | {g(r"L1Dldmiss=([0-9.]+)", o):6.1f} {g(r"L2miss=([0-9.]+)", o):6.1f} | {g(r"dec_redir=([0-9.]+)", t):6.1f} {g(r"dec_bw=([0-9.]+)", t):6.1f} {g(r"itlb=([0-9.]+)", t) + g(r"l1i=([0-9.]+)", t):6.1f} {g(r"uc_short=([0-9.]+)", t):6.1f} | {g(r"rob=([0-9.]+)", t[t.find("backend="):]):5.1f} {g(r" lq=([0-9.]+)", t):5.1f} {g(r" sq=([0-9.]+)", t):5.1f} {iq:5.1f}', flush=True)
