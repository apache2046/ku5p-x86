"""routeone.py <tag> <vm> <directive> [threads]: route one more placement (fpga/route_trial.tcl) in the background; results in out_pc_soc as usual: only for a second choice, it overwrites post_route.dcp and the bitstream -> own directory out_<directive>"""
import os, shutil, subprocess, sys, labpath
t, vm, d = sys.argv[1:4]; th = sys.argv[4] if len(sys.argv) > 4 else '5'; W = labpath.W; F = f'{W}/.build/{t}/fpga'; O = f'{F}/out_{d}'; os.makedirs(O, exist_ok=True)
if not os.path.exists(f'{O}/pl_{d}.dcp'): os.link(f'{F}/out_pc_soc/pl_{d}.dcp', f'{O}/pl_{d}.dcp')
for f in ('route_trial.tcl', 'finish.tcl', 'closing_lib.tcl', 'soc_clock.tcl'): shutil.copy(f'{W}/fpga/{f}', F)
s = open(F + '/route_trial.tcl').read().replace('set outdir out_pc_soc', f'set outdir out_{d}'); open(f'{F}/route_{d}.tcl', 'w').write(s)
p = subprocess.Popen(['sh', W + '/fpga/snap_build.sh', t], cwd=W, env=dict(os.environ, VM=vm, NOSNAP='1', TCL=f'route_{d}.tcl', LOG='route_' + d, THREADS=th, IN_DCP=f'out_{d}/pl_{d}.dcp'), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True); print('pid', p.pid)
