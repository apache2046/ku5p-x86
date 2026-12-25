"""wbit.py <tag> <vm> [checkpoint]: bitstream of a routed checkpoint (fpga/wbit.tcl)"""
import os, subprocess, sys, labpath
W = labpath.W; tag, vm = sys.argv[1:3]; d = sys.argv[3] if len(sys.argv) > 3 else 'out_pc_soc/post_route.dcp'; subprocess.run(['cp', W + '/fpga/wbit.tcl', f'{W}/.build/{tag}/fpga/'])
subprocess.run(['sh', W + '/fpga/snap_build.sh', tag], cwd=W, env=dict(os.environ, VM=vm, NOSNAP='1', TCL='wbit.tcl', LOG='wbit', IN_DCP=d, THREADS='8'))
print('\n'.join(l for l in open(f'{W}/.build/{tag}/vivado_wbit.log', errors='replace').read().split('\n') if l.startswith(('>>>', 'ERROR', 'exit'))))
