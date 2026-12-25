"""fastplace.py <tag> <vm> <divider> <directive>[,...] [threads] [over]: placements of the finished netlist for another clock (fpga/place_trial.tcl with SOC_CLK_DIV_F) in the background; logs vivado_trial_<directive>_<divider>.log"""
import os, subprocess, sys, labpath
t, vm, div, ds = sys.argv[1:5]; th = sys.argv[5] if len(sys.argv) > 5 else '4'; ov = sys.argv[6] if len(sys.argv) > 6 else '0.08'; W = labpath.W
for f in ('place_trial.tcl', 'closing_lib.tcl', 'soc_clock.tcl'): subprocess.run(['cp', f'{W}/fpga/{f}', f'{W}/.build/{t}/fpga/'], check=True)
for d in ds.split(','): print(d, subprocess.Popen(['sh', W + '/fpga/snap_build.sh', t], cwd=W, env=dict(os.environ, VM=vm, NOSNAP='1', TCL='place_trial.tcl', LOG=f'trial_{d}_{div}', THREADS=th, PLACE_DIR=d, OVER=ov, SOC_CLK_DIV_F=div), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True).pid)
