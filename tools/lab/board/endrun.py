"""endrun.py <tag>: ends my running fullboard.py for this tag together with the script it is running (the board itself stays as it is)"""
import os, re, signal, subprocess, sys, time
tag = sys.argv[1]; L = [re.match(r'\s*(\d+)\s+(\d+)\s+(.*)', l) for l in subprocess.run(['ps', '-Ao', 'pid,ppid,command'], capture_output=True, text=True).stdout.split('\n')[1:]]; L = [(int(m[1]), int(m[2]), m[3]) for m in L if m]
R = [p for p, _, c in L if '/bin/zsh' not in c and 'fullboard.py /' in c and f' {tag} ' in c + ' ' and 'boardq.py' not in c]; todo = list(R)
for p in todo: todo += [q for q, pp, c in L if pp == p and q not in todo]
for p in todo:
    try: os.kill(p, signal.SIGTERM); print('ended', p, next(c for q, _, c in L if q == p)[:110])
    except ProcessLookupError: pass
