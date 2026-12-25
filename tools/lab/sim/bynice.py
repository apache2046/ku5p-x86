"""bynice.py: processor use by nice level, and the largest users with nice below 5"""
import collections, re, subprocess
C = collections.Counter(); L = []
for l in subprocess.run(['ps', '-Ao', 'pcpu,nice,pri,pid,command'], capture_output=True, text=True).stdout.split('\n')[1:]:
    p = l.split(None, 4)
    if len(p) == 5: C[int(p[1])] += float(p[0]); L.append((float(p[0]), int(p[1]), int(p[2]), p[4]))
print({k: round(v) for k, v in sorted(C.items())}, 'sum', round(sum(C.values())))
for c, n, pr, x in sorted(L, reverse=True)[:22]:
    if n < 5: print(f'{c:6.1f} nice {n} pri {pr}  {re.sub(r"/[^ ]*/", "", x)[:110]}')
