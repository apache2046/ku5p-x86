"""ldport.py <build with PERF_PROBE> <insns> <jobs> <dir/pattern>...: how often a second load port would have something to do: loads issued per cycle, ready loads left waiting per cycle,
share of cycles in which the head of the ROB waits for a load, share of slots lost to a full load queue / load issue queue"""
import concurrent.futures as cf, glob, os, re, subprocess, sys
from ku import *
b, n, J = sys.argv[1], sys.argv[2], int(sys.argv[3]); C = S + '/ck'; F = sorted({f[:-4] for p in sys.argv[4:] for f in glob.glob(f'{C}/{p}.ram') if os.path.exists(f[:-4] + '.regs')})
def run(f):
    o = subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f + '.ram', '--regs', f + '.regs', '--warm', '200000', '--insns', n], capture_output=True, text=True).stdout; g = lambda r: (re.search(r, o) or [0, 'nan'])[1]
    m = re.search(r'issue/cyc: alu0=\S+ alu1=\S+ alu2=\S+ ld=(\S+) st=(\S+) \| extra-ready/cyc: (\S+) (\S+) (\S+) ld=(\S+)', o); return os.path.basename(f), g(r'IPC=([\d.]+)'), m[1] if m else '-', m[6] if m else '-', g(r'LOAD=([\d.]+)'), g(r' lq=([\d.]+)'), g(r'iqld=([\d.]+)'), g(r'\[rob=([\d.]+)')
print(f'{"scene":14} IPC    ld/cyc  waiting/cyc  head on LOAD %  lq full %  iq_ld full %  rob full %'); T = []
with cf.ThreadPoolExecutor(J) as ex:
    for r in ex.map(run, F): T.append(r); print(f'{r[0]:14} {r[1][:5]:6} {r[2]:>6} {r[3]:>10} {r[4]:>13} {r[5]:>12} {r[6]:>12} {r[7]:>12}', flush=True)
