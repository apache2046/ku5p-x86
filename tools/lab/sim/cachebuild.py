"""cachebuild.py <rtl dir> <bench dir (sim/ut)> <out dir>: module bench of the caches -> <out dir>/sim/obj_c2/caches"""
import os, sys
from ku import *
R, U, O = sys.argv[1:4]; os.makedirs(O + '/sim/obj_c2', exist_ok=True)
o = sh('verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--x-assign', '0', '-CFLAGS', '-O3', '-Wno-fatal', '-Wno-lint', '-DSIMULATION', '--top-module', 'caches_wrap', '-Mdir', O + '/sim/obj_c2', '-o', 'caches', f'{R}/l1i_cache.sv', f'{R}/l1d_cache.sv', f'{R}/l2_uram_cache.sv', f'{U}/caches_wrap.sv', f'{U}/caches.cpp', timeout=600)
print('built' if '%Error' not in o else o[-1500:])
