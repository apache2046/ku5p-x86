"""load2.py: processor use by worktree of the sub-agents (found through the parents of each process), with the number of busy processes"""
import collections, re, subprocess
P = {}
for l in subprocess.run(['ps', '-Ao', 'pid,ppid,pcpu,nice,command'], capture_output=True, text=True).stdout.split('\n')[1:]:
    p = l.split(None, 4)
    if len(p) == 5: P[int(p[0])] = (int(p[1]), float(p[2]), int(p[3]), p[4])
def who(i):
    n = 0; last = ''
    while i in P and n < 25:
        c = P[i][3]; m = re.search(r'/\.build/wt/(\w+)', c)
        if m: return m[1]
        if 'Virtualization' in c: return 'VM'
        last = last or re.sub(r'\S*/', '', c)[:40]; i = P[i][0]; n += 1
    return 'other'
C = collections.Counter(); N = collections.Counter(); X = collections.defaultdict(collections.Counter)
for i, (pp, cpu, ni, c) in P.items():
    if cpu < 5: continue
    k = who(i); C[k] += cpu; N[k] += 1; X[k][re.sub(r'\S*/', '', c)[:34]] += 1
for k, v in C.most_common(): print(f'{k:8s} {v:6.0f} %  {N[k]:3d}   ' + ' | '.join(f'{a} x{b}' for a, b in X[k].most_common(3)))
