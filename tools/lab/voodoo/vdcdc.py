"""vdcdc.py <vd3|vd3b> <vm>: our own timing check on the reports of a routed build, area, and the skew of the Voodoo's queues between two clocks (vd_cdc.tcl)"""
import os, re, shutil, subprocess, sys
import labpath
W = labpath.W; tag, vm = sys.argv[1:3]; sys.path.insert(0, W + '/sim')
from test_pins import timing
O = f'{W}/.build/{tag}/fpga/out_pc_soc/'
try: print('timing summary:', timing(open(O + 'route_timing.rpt', errors='replace').read()))
except ValueError as e: print('TIMING REFUSED:', e)
print(''.join(l for l in open(O + 'route_util.rpt') if re.match(r'\| (CLB LUTs|Block RAM Tile|DSPs  )', l)))
if tag != 'vd3': shutil.copy(W + '/.build/vd3/fpga/vd_cdc.tcl', f'{W}/.build/{tag}/fpga/')
subprocess.run(['sh', W + '/fpga/snap_build.sh', tag], cwd=W, env=dict(os.environ, VM=vm, NOSNAP='1', TCL='vd_cdc.tcl', LOG='cdc', THREADS='4'))
print('\n'.join(l for l in open(f'{W}/.build/{tag}/vivado_cdc.log', errors='replace').read().split('\n') if l.startswith(('>>>', 'ERROR')))); print('VDCDC END')
