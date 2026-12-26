#!/usr/bin/env python3
"""vdparam.py <name>:<file>:<old>=><new>[;<file>:<old>=><new>] ...: variants of the Voodoo (text replaced in a copy of .build/wt/vd), each built and run over the recorded frames; one line each. Variants from a file: @<file>, one a line"""
import labpath
import concurrent.futures as cf, os, re, shutil, subprocess, sys
W = labpath.W + '/.build/'; T = W + 'lab/voodoo/trace/'; Z = 'soc/vendor/zsst/'; WIN = ['ut_begin', 'ut_middle', 'ut_end', 'unreal_begin', 'unreal_middle', 'unreal_end']
V = [l.rstrip('\n') for a in sys.argv[1:] for l in (open(a[1:]) if a[0] == '@' else [a]) if l.strip()]
def one(v):
    name, _, L = v.partition(':'); D = f'{W}lab/voodoo/var/' + re.sub(r'\W+', '_', name); shutil.rmtree(D, ignore_errors=True); os.makedirs(D); [shutil.copytree(f'{W}wt/vd/{d}', f'{D}/{d}') for d in ('soc/vendor/zsst', 'soc/voodoo')]; os.makedirs(D + '/sim'); [shutil.copy(f'{W}wt/vd/{f}', f'{D}/{f}') for f in ('soc/vid_mem_port.sv', 'sim/voodoo_bench.sv', 'sim/tb_voodoo_bench.cpp', 'sim/voodoo_bench.py', 'sim/vdt.h')]
    for e in [x for x in L.split(';;') if x]:
        f, _, r = e.partition(':'); a, b = r.split('=>'); f = f'{D}/{f}' if f.startswith('soc') else f'{D}/{Z}{f}'; s = open(f).read()
        if a not in s: return name, f'"{a}" is not in {f}', None
        open(f, 'w').write(s.replace(a, b))
    r = subprocess.run([sys.executable, '-B', D + '/sim/voodoo_bench.py', 'build'], capture_output=True, text=True)
    if r.returncode: return name, r.stdout[-600:] + r.stderr[-600:], None
    F = {}
    for w in WIN:
        o = subprocess.run(['nice', '-n', '10', D + '/sim/tb_voodoo_bench', 'trace', T + w + '.vdt', f'{T}ref/{w}.tex', '-'], capture_output=True, text=True).stdout
        for f in re.findall(r'frame (\d+): colour (\w+), depth (\w+), .*?: \d+ clocks = ([\d.]+) ms', o): F[(w, f[0])] = (float(f[3]), f[1] + f[2])
    return name, '', F
with cf.ThreadPoolExecutor(4) as x: R = list(x.map(one, ['base:'] + V))
B = R[0][2]; print(f'{"":26}' + ''.join(f'{w:>15}' for w in WIN) + '      mean')
for n, e, F in R:
    if F is None: print(n, 'FAILED', e); continue
    bad = [k for k in B if F.get(k, (0, 0))[1] != B[k][1]]; print(f'{n:26}' + ''.join(f'{(F[(w, "0")][0] + F[(w, "1")][0]) / 2:15.2f}' if (w, '1') in F else '              -' for w in WIN) + f'{sum(x[0] for x in F.values()) / max(1, len(F)):10.2f} ms' + (f'  PICTURES DIFFER: {bad}' if bad else ''), flush=True)
