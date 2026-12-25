"""rq.py <worktree> <jobs> [regress.py arguments]: quick regression of a worktree in the background, nice 12; log .build/wt/<worktree>.regress.log"""
import os, subprocess, sys, labpath
w, j = sys.argv[1:3]; d = f'{labpath.W}/.build/wt/{w}'; f = open(f'{labpath.W}/.build/wt/{w}.{"long" if "full" in sys.argv else "regress"}.log', 'w')
p = subprocess.Popen(['nice', '-n', '15', labpath.LAB + '/venv/bin/python', '-B', '-u', 'sim/regress.py', *(sys.argv[3:] or ['quick']), '--jobs', j], cwd=d, stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True); print('pid', p.pid)
