"""sysops.py <build with PERF_PROBE> <insns> <scene>...: system operations of some scenes: number per 1000 instructions, clocks each, share of the time; summary of the slots"""
import concurrent.futures as cf, re, subprocess, sys
from ku import *
b, n = sys.argv[1:3]
def run(s):
    o = subprocess.run([f'{S}/ck/{b}/tb_ckpt', '--ram', f'{S}/ck/{s}.ram', '--regs', f'{S}/ck/{s}.regs', '--warm', '200000', '--insns', n], capture_output=True, text=True).stdout; i = o.find('TOPDOWN'); return s, o[i:]
with cf.ThreadPoolExecutor(4) as ex:
    for s, o in ex.map(run, sys.argv[3:]):
        L = o.split('\n'); print('=====', s); print('\n'.join(l.strip()[:330] for l in L if 'retire=' in l or 'frontend' in l)); i = next((k for k, l in enumerate(L) if 'sys ops' in l), None)
        for l in L[i:i + 40]:
            if l.strip().startswith('op'): print(' ', l.strip()[:200])
