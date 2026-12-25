"""sysop2.py <build with PERF_PROBE> <warm> <insns> <jobs> <scene>...: like sysops.py with a chosen warm-up: the system operations with the largest share of the time, with their names, and the summary of the slots"""
import concurrent.futures as cf, re, subprocess, sys
from ku import *
b, wm, n, j = sys.argv[1:5]; R = S + '/v/clk7/rtl'; N = {}
for f in ('x86_k62_pkg.sv', 'sys_unit.sv'):
    try: t = open(f'{R}/{f}').read()
    except OSError: continue
    for m in re.finditer(r"\b(SYS_\w+|SOP_\w+|UOP_\w+|OP_SYS_\w+|S_OP_\w+)\s*=\s*\d+'([hd])([0-9A-Fa-f]+)", t): N.setdefault(int(m[3], 16 if m[2] == 'h' else 10), m[1])
def run(s):
    o = subprocess.run([f'{S}/ck/{b}/tb_ckpt', '--ram', f'{S}/ck/{s}.ram', '--regs', f'{S}/ck/{s}.regs', '--warm', wm, '--insns', n], capture_output=True, text=True).stdout; i = o.find('TOPDOWN'); return s, o[i:]
with cf.ThreadPoolExecutor(int(j)) as ex:
    for s, o in ex.map(run, sys.argv[5:]):
        print('=====', s, re.search(r'sysfreeze=[^\]]*\]', o)[0]); L = []
        for l in o.split('\n'):
            m = re.match(r'\s*op(\d+)\s+n/kI=([\d.]+)\s+avg=(\d+)\s+cyc=([\d.]+)%', l)
            if m: L.append((float(m[4]), l.strip()))
        for c, l in sorted(L, reverse=True)[:9]: print('  ', l[:150])
