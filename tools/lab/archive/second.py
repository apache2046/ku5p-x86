"""second.py <finished tag> <new tag> <vm> <threads> <place directive> [KEY=VALUE...]: place and route the netlist of another build again with another directive: waits until the first build has written post_opt.dcp and
started its placement, copies its sources (the netlist as a hard link) and starts the build from there"""
import os, shutil, subprocess, sys, time
from ku import *
a, n, vm, th, d = sys.argv[1:6]; A, N = f'{W}/.build/{a}', f'{W}/.build/{n}'; t0 = time.time()
while 'Running place_design (' not in ''.join(l for l in open(A + '/vivado_build_ku5p_pc.log', errors='replace') if l.startswith('>>>')):
    if time.time() - t0 > 7200 or 'exit ' in open(A + '/vivado_build_ku5p_pc.log', errors='replace').read()[-200:]: sys.exit('no placement in ' + a)
    time.sleep(10)
assert not os.path.exists(N), N + ' exists'
shutil.copytree(A, N, ignore=lambda p, L: [x for x in L if x in ('.Xil',) or x.endswith('.log') or (os.path.basename(p) == 'out_pc_soc')], symlinks=True)
os.makedirs(N + '/fpga/out_pc_soc', exist_ok=True); os.link(A + '/fpga/out_pc_soc/post_opt.dcp', N + '/fpga/out_pc_soc/post_opt.dcp')
print(subprocess.run([PY, '-B', S + '/t/build.py', n, vm, th, 'PLACE_DIR=' + d, 'prog=CLEAN_OPT', 'nosnap', *sys.argv[6:]], capture_output=True, text=True).stdout.strip()); time.sleep(20)
print(open(N + '/REV.txt').read().strip()[:200]); print('\n'.join(l[:150].rstrip() for l in open(N + '/vivado_build_ku5p_pc.log', errors='replace') if l.startswith('>>>')))
