"""cpstat.py: ck/h/cptr2.txt: clocks at which the copy first stores into each line, states of the L1D by kind of miss, waits of more than 12 clocks"""
import collections, re
from ku import *
A = 'SCRUB IDLE WBWAIT EVRD EVCAP REFREQ PFREQ REFWR ICP ICP2 ICR ICW'.split(); seen = {}; C = collections.Counter(); runs = []; prev = None; T = []
for l in open(S + '/ck/h/cptr2.txt'):
    p = l.split(); c = int(p[1])
    if p[2] == '1':
        st = A[int(re.search(r'st=(\d+)', l)[1])]; k = st + ('.pf' if ' pf=1' in l and st in ('PFREQ', 'REFWR') else '') + ('.sg' if 'sgm=1' in l and st != 'IDLE' else '') + ('.nf' if 'nof=1' in l and st != 'IDLE' else ''); C[k] += 1
        ma = re.search(r'ma=(\w+)', l)[1]
        if prev and prev[0] == (k, ma): prev[1] += 1
        else:
            if prev and prev[1] > 12: runs.append((prev[2], prev[0][0], prev[0][1], prev[1]))
            prev = [(k, ma), 1, c]
        m = re.search(r'st req=1 (\w+)', l)
        if m:
            a = int(m[1], 16) >> 5
            if a not in seen: seen[a] = c; T.append((c, a))
print('states', dict(C.most_common()))
b = [T[i + 1][0] - T[i][0] for i in range(len(T) - 1) if T[i + 1][1] == T[i][1] + 1]; print('consecutive lines', len(b), 'mean clocks', round(sum(b) / max(1, len(b)), 1), b[:60])
print('breaks', [(T[i][0] - T[0][0], T[i + 1][0] - T[i][0], T[i + 1][1] - T[i][1]) for i in range(len(T) - 1) if T[i + 1][1] != T[i][1] + 1][:20])
print('long waits', [(r[0] - T[0][0], r[1], r[3]) for r in runs])
