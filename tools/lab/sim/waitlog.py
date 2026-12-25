"""waitlog.py <max seconds> <log> <pattern> [<log> <pattern>]...: ends as soon as one of the logs has a line with its pattern (or ERROR / exit) that was not there at the start; prints the milestones"""
import re, sys, time
T = float(sys.argv[1]); P = list(zip(sys.argv[2::2], sys.argv[3::2])); t0 = time.time()
def lines(f, p):
    try: return [l for l in open(f, errors='replace').read().split('\n') if not l.startswith('#') and (re.search(p, l) or re.match(r'ERROR|exit \d', l))]
    except OSError: return []
S = [len(lines(f, p)) for f, p in P]
while time.time() - t0 < T:
    N = [lines(f, p) for f, p in P]
    if any(len(n) > s for n, s in zip(N, S)): break
    time.sleep(10)
for (f, p), n in zip(P, N): print(f.split('.build/')[-1]); [print('   ' + l[:190]) for l in n[-3:]]
