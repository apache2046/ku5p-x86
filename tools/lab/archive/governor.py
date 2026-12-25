"""governor.py <seconds> <worktree>[,<worktree>...]: simulations started below .build/wt/<worktree> run on the efficiency cores (taskpolicy -b), so that the Vivado machines get the others.
Only processes of my own sub-agents, found by the path in their command line; nothing is stopped."""
import subprocess, sys, time
import labpath
T, names = float(sys.argv[1]), sys.argv[2].split(','); seen = set(); t0 = time.time(); n = 0
while time.time() - t0 < T:
    for l in subprocess.run(['ps', '-Ao', 'pid,command'], capture_output=True, text=True).stdout.split('\n')[1:]:
        p = l.split(None, 1)
        if len(p) == 2 and p[0] not in seen and any(f'{labpath.W}/.build/wt/{w}/' in p[1] for w in names) and 'governor.py' not in p[1]:
            seen.add(p[0]); n += subprocess.run(['taskpolicy', '-b', '-p', p[0]], capture_output=True).returncode == 0
    time.sleep(3)
print(n, 'processes moved')
