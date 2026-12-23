"""build.py <tag> <vm> [threads] [KEY=VALUE...] [prog=SYNTH_AREA] [nosnap]: start a board build (snapshot of the work tree) in the background; log S/t/build_<tag>.log and
W/.build/<tag>/vivado_build_ku5p_pc.log. Keys go into the environment: SOC_CLK_DIV_F=9.0 SOC_CLK_RATE=166666667, PLACE_DIR=..."""
import sys
from ku import *
A = sys.argv[1:]; tag, vmn = A[:2]; env = {'VM': vmn, 'THREADS': '4'}; prog = ''
for a in A[2:]:
    if a.isdigit(): env['THREADS'] = a
    elif a == 'nosnap': env['NOSNAP'] = '1'
    elif a.startswith('prog='): prog = a[5:]
    elif '=' in a: k, v = a.split('=', 1); env[k] = v
    else: sys.exit('? ' + a)
print(env, 'pid', bg(f'{S}/t/build_{tag}.log', W + '/fpga/snap_build.sh', tag, *([prog] if prog else []), cwd=W, env=env))
