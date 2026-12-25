"""slowroute.py <tag> <vm> <directive> <divider>: fpga/slow_route.tcl in the background: a test bitstream with a slower clock from a placement that misses its timing"""
import os, subprocess, sys, labpath
t, vm, d, div = sys.argv[1:5]; W = labpath.W; subprocess.run(['cp', W + '/fpga/slow_route.tcl', W + '/fpga/closing_lib.tcl', f'{W}/.build/{t}/fpga/'], check=True)
p = subprocess.Popen(['sh', W + '/fpga/snap_build.sh', t], cwd=W, env=dict(os.environ, VM=vm, NOSNAP='1', TCL='slow_route.tcl', LOG='slow', THREADS='6', IN_DCP=f'out_pc_soc/pl_{d}.dcp', SOC_CLK_DIV_F=div), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True); print('pid', p.pid)
