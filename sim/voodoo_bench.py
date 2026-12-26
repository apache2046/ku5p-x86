#!/usr/bin/env python3
"""voodoo_bench.py [build | all | quad <w> <h> <n> <flags> | fill | random <seed> <n> | trace ...]: builds sim/tb_voodoo_bench (the Voodoo card with a model of the DDR4, sim/tb_voodoo_bench.cpp) and runs scenes; 'all': the standard set, one line each"""
import glob, os, re, subprocess, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); Z = 'soc/vendor/zsst/'; X = R + '/sim/tb_voodoo_bench'
def build():
    k = [Z + 'sst1_pkg.sv', Z + 'generated/sst1_regs_pkg.sv', Z + 'generated/sst1_tmu_tables_pkg.sv']; v = [os.path.relpath(x, R) for d in ('', 'frontend/', 'fbi/', 'tmu/', 'video/') for x in sorted(glob.glob(f'{R}/{Z}{d}*.sv')) if not x.endswith('_pkg.sv')]
    old = [] if os.path.exists(f'{R}/{Z}fbi/sst1_spans.sv') else ['-DOLD']
    r = subprocess.run(['verilator', *old, '--cc', '--exe', '--build', '-j', '8', '-O3', '--x-assign', 'fast', '--x-initial', 'fast', '-CFLAGS', '-O3 -march=native', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-DSIMULATION', '--no-timing', '--timescale-override', '1ns/1ps', '--top-module', 'voodoo_bench', '-Mdir', 'sim/obj_voodoo_bench', '-o', '../tb_voodoo_bench', 'soc/vid_mem_port.sv', *k, *v, 'soc/voodoo/voodoo_mem.sv', 'soc/voodoo/voodoo_card.sv', 'sim/voodoo_bench.sv', 'sim/tb_voodoo_bench.cpp'], cwd=R, capture_output=True, text=True)
    if r.returncode: sys.exit('\n'.join(l for l in (r.stdout + r.stderr).split('\n') if 'rror' in l)[:4000])
SET = [('fill',), ('quad', '128', '96', '25', 'tz'), ('quad', '64', '48', '100', 'tz'), ('quad', '16', '16', '400', 'tz'), ('quad', '8', '8', '800', 'tz'), ('quad', '64', '48', '100', 'tzb'), ('quad', '16', '16', '400', 'tzb'), ('quad', '64', '48', '100', 'tzm'), ('quad', '128', '96', '25', '')]
def run(*a): r = subprocess.run([X, *a], capture_output=True, text=True); return r.returncode, r.stdout
if __name__ == '__main__':
    a = sys.argv[1:] or ['all']
    if a[0] == 'build' or not os.path.exists(X) or any(os.path.getmtime(f) > os.path.getmtime(X) for f in glob.glob(R + '/soc/voodoo/*.sv') + glob.glob(f'{R}/{Z}**/*.sv', recursive=True) + glob.glob(R + '/sim/*voodoo_bench*.*')): build()
    if a[0] == 'all':
        for s in SET: c, o = run(*s); L = o.strip().split('\n'); print(L[0] if L else c, '|', L[-1] if L else '', flush=True)
    elif a[0] != 'build': c, o = run(*a); print(o); sys.exit(c)
