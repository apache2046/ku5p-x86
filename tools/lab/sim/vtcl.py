"""vtcl.py <tag> <vm> <file in .build/<tag>/fpga> [KEY=value...]: a Tcl script in Vivado 2025.2, in the foreground; prints the lines with >>> and the errors"""
import os, subprocess, sys, labpath
t, vm, f = sys.argv[1:4]; W = labpath.W; n = f[:-4]
subprocess.run(['sh', W + '/fpga/snap_build.sh', t], cwd=W, env=dict(os.environ, VM=vm, NOSNAP='1', TCL=f, LOG=n, **dict(a.split('=', 1) for a in sys.argv[4:])), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print('\n'.join(l[:400] for l in open(f'{W}/.build/{t}/vivado_{n}.log', errors='replace').read().split('\n') if l.startswith(('>>>', 'ERROR', 'exit'))))
