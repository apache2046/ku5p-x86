"""step3.py <bit> <tag> [game,...]: start Windows with the image that holds the Windows games, check that every game's directory and GRUN.EXE are there, then wingames.py"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
PY = '../venv/bin/python'; bit, tag = sys.argv[1:3]; t0 = time.time(); IMG = 'img/n23181726.img'
def run(*a, to=2400): r = subprocess.run([PY, '-B', *a], capture_output=True, text=True, timeout=to); o = (r.stdout + r.stderr).strip(); print(f'[{time.time() - t0:.0f} s] {a[0]}:', o[-4000:], flush=True); return r.returncode
o = subprocess.run(['mdir', '-b', '-i', IMG + '@@314572800', '::/'], capture_output=True, text=True, env=dict(os.environ, MTOOLS_SKIP_CHECK='1')).stdout.upper()
need = [x.upper() for x in re.findall(r"^ '\w+':\s+\('(\w+)'", open('wingames.py').read(), re.M)]; miss = [x for x in need if f'::/{x}/' not in o] + ([] if '::/GRUN.EXE' in o else ['GRUN.EXE'])
if miss: sys.exit(f'missing on {IMG}: {miss}')
if run('start.py', bit, '--image', IMG, '--put', '../vid/GDICHK.EXE', 'GDICHK.EXE'): sys.exit('not started')
run('wingames.py', tag, *sys.argv[3:]); print(open('server_run.log').read().count('[LATE]'), 'late answers of the disk server')
