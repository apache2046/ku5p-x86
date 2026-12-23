"""step1.py <bit> <tag>: start Windows with this bitstream on a fresh copy of the image, picture of the desktop, pixel checks of the drawing engine (firstcheck.py)"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time
PY = '../venv/bin/python'; bit, tag = sys.argv[1:3]; t0 = time.time()
def run(*a, to=900): r = subprocess.run([PY, '-B', *a], capture_output=True, text=True, timeout=to); o = (r.stdout + r.stderr).strip(); print(f'[{time.time() - t0:.0f} s] {a[0]}:', o[-2500:], flush=True); return r.returncode
if run('start.py', bit, '--image', 'img/n23205013.img', '--put', '../vid/GDICHK.EXE', 'GDICHK.EXE'): sys.exit('not started')
from bd import B
print('desktop', B().snap(f'{tag}_desk.png'), flush=True); run('firstcheck.py', tag)
