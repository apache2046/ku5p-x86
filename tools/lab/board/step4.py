"""step4.py <bit> <tag> [x16,fight,mass,prof]: start Windows with the image that holds StarCraft, check that it is there, then scall.py"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
PY = '../venv/bin/python'; bit, tag = sys.argv[1:3]; t0 = time.time(); IMG = 'img/m031339.img'
def run(*a, to=2400): r = subprocess.run([PY, '-B', *a], capture_output=True, text=True, timeout=to); o = (r.stdout + r.stderr).strip(); print(f'[{time.time() - t0:.0f} s] {a[0]}:', o[-5000:], flush=True); return r.returncode
o = subprocess.run(['mdir', '-b', '-i', IMG + '@@314572800', '::/BW'], capture_output=True, text=True, env=dict(os.environ, MTOOLS_SKIP_CHECK='1')).stdout.upper()
if 'STARCRAFT.EXE' not in o: sys.exit(f'StarCraft is not on {IMG}: {o[:300]}')
if run('start.py', bit, '--image', IMG): sys.exit('not started')
run('scall.py', tag, *sys.argv[3:]); print(open('server_run.log').read().count('[LATE]'), 'late answers of the disk server')
