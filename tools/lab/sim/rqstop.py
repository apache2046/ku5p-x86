"""rqstop.py <worktree>: ends the regression of a worktree with everything it has started"""
import os, signal, subprocess, sys, time, labpath
T = f'{labpath.W}/.build/wt/{sys.argv[1]}/'; P = [l.split(None, 2) for l in subprocess.run(['ps', '-Ao', 'pid,ppid,command'], capture_output=True, text=True).stdout.split('\n')[1:] if l.strip()]; C = {}
for p, pp, c in P: C.setdefault(pp, []).append(p)
R = [p for p, pp, c in P if 'sim/regress.py' in c and (T in c or os.path.realpath(subprocess.run(['lsof', '-a', '-p', p, '-d', 'cwd', '-Fn'], capture_output=True, text=True).stdout.split('\nn')[-1].strip()) == os.path.realpath(T))]; A = []; todo = list(R)
while todo: p = todo.pop(); A.append(p); todo += C.get(p, [])
for p in A:
    try: os.kill(int(p), signal.SIGTERM)
    except ProcessLookupError: pass
time.sleep(2); n = 0
for l in subprocess.run(['ps', '-Ao', 'pid,command'], capture_output=True, text=True).stdout.split('\n'):
    if T + 'sim/' in l and 'ps -Ao' not in l and str(os.getpid()) != l.split()[0]:
        try: os.kill(int(l.split()[0]), signal.SIGKILL); n += 1
        except ProcessLookupError: pass
print(len(R), 'regressions,', len(A), 'processes ended,', n, 'more')
