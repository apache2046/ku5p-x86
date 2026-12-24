"""step2.py <tag> [skipdos]: DOS games (dosgames.py), then the Windows games with the same actions each time (wingames.py); from the desktop"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
PY = '../venv/bin/python'; tag = sys.argv[1]; t0 = time.time()
def run(*a, to=1500): r = subprocess.run([PY, '-B', *a], capture_output=True, text=True, timeout=to); o = (r.stdout + r.stderr).strip(); print(f'[{time.time() - t0:.0f} s] {a[0]}:', o[-3500:], flush=True); return r.returncode
if 'skipdos' not in sys.argv: run('opendos.py'); run('dosgames.py', tag)
run('wingames.py', tag); print(open('server_run.log').read().count('[LATE]'), 'late answers of the disk server')
