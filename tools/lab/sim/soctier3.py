"""soctier3.py <tree>: whole-PC simulator of a tree, then the SoC tier of the regression in three independent groups side by side (the long ones apart); log S/reg/soctier3.log"""
import concurrent.futures as cf, re, subprocess, sys, time
from ku import *
TR = sys.argv[1]; t0 = time.time(); L = open(S + '/reg/soctier3.log', 'w', buffering=1); L.write(sh('git', '-C', TR, 'log', '--oneline', '-1') + '\n')
o = sh('make', '-C', TR, 'soc-build', 'SOC_VFLAGS=-GS3_MB=4', timeout=3000); L.write(f'built after {time.time() - t0:.0f} s\n')
if '%Error' in o: sys.exit('build failed: ' + o[-1500:])
G = [('test_vesa_modes', '1'), ('vgawr|frame_buffer_soc', '1'), ('test_soc_m2|test_pc_chipset_std|test_udp_server|s3-|vid-port|trans-cmp', '2')]
def run(g):
    r = subprocess.run([PY, '-u', '-B', TR + '/sim/regress.py', 'soc', '--no-build', '--only', g[0], '--jobs', g[1]], cwd=TR, capture_output=True, text=True); L.write(f'--- {g[0]} after {time.time() - t0:.0f} s\n' + '\n'.join((r.stdout + r.stderr).strip().split('\n')[-12:]) + '\n'); return r.returncode
with cf.ThreadPoolExecutor(3) as ex: rc = list(ex.map(run, G))
L.write(f'DONE after {time.time() - t0:.0f} s, exit codes {rc}\n'); print(open(S + '/reg/soctier3.log').read()[-3000:]); sys.exit(any(rc))
