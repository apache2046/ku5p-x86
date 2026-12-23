"""tdfull.py <build with PERF_PROBE> <insns> <scene>...: the complete report of the probes for some scenes"""
import concurrent.futures as cf, subprocess, sys
from ku import *
b, n = sys.argv[1:3]
def run(s):
    o = subprocess.run([f'{S}/ck/{b}/tb_ckpt', '--ram', f'{S}/ck/{s}.ram', '--regs', f'{S}/ck/{s}.regs', '--warm', '200000', '--insns', n], capture_output=True, text=True).stdout; i = o.find('TOPDOWN'); a = o.rfind('\n', 0, o.rfind('IPC=', 0, i if i > 0 else len(o)) if i > 0 else 0)
    return s, o[max(a, 0):i + 3300]
with cf.ThreadPoolExecutor(4) as ex:
    for s, o in ex.map(run, sys.argv[3:]): print('=====', s); print('\n'.join(l[:330] for l in o.split('\n') if not l.strip().startswith(('op', 'top', 'UCMISS', 'UCWIPE')))[:2600])
