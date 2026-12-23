"""dcptim.py <tag> <vm> <slack> <n>: full detail of the longest paths of a routed build: .build/tim_<tag>/fpga/paths_full.rpt (opens post_route.dcp in a Vivado of its own: about 9 GB)"""
import os, shutil, subprocess, sys, time
from ku import *
tag, vm, sl, n = sys.argv[1:5]; D = f'{W}/.build/tim_{tag}/fpga'; shutil.rmtree(os.path.dirname(D), ignore_errors=True); os.makedirs(D)
src = f'{W}/.build/{tag}/fpga/out_pc_soc/post_route.dcp'; assert os.path.exists(src); os.link(src, D + '/in.dcp')
T = ['set_param general.maxThreads 4', 'open_checkpoint in.dcp', f'report_timing -max_paths {n} -nworst 1 -slack_lesser_than {sl} -input_pins -file paths_full.rpt', 'puts ">>> done"']
open(D + '/run.tcl', 'w').write('\n'.join(T) + '\n'); t0 = time.time()
subprocess.run([W + '/fpga/snap_build.sh', f'tim_{tag}'], cwd=W, env={**os.environ, 'VM': vm, 'TCL': 'run.tcl', 'NOSNAP': '1'}, capture_output=True, text=True)
print(f'{time.time() - t0:.0f} s', tail(f'{W}/.build/tim_{tag}/vivado_run.log', 3)); print(os.path.getsize(D + '/paths_full.rpt') if os.path.exists(D + '/paths_full.rpt') else 'no report')
