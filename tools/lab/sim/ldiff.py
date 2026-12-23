"""ldiff.py <tag a> <tag b> <instance substring> [n]: synthesized LUT cells by the signal they drive, difference b - a"""
import collections, re, sys
from ku import *
a, b, pre = sys.argv[1:4]; n = int(sys.argv[4]) if len(sys.argv) > 4 else 50
def key(s):
    s = s.split('/')[-1]; s = re.sub(r'\[[^\]]*\]', '', s); s = re.sub(r'(__\d+)$', '', s); s = re.sub(r'_i_\d+(__\d+)?$', '', s); s = re.sub(r'(_reg|_rep)+$', '', s); return re.sub(r'\d+', '#', s)[:46]
def rd(tag):
    G = collections.Counter()
    for l in open(f'{W}/.build/{tag}/fpga/an/lines.txt'):
        r, f, ln, nm = l.rstrip('\n').split('\t')
        if pre in nm and r.startswith(('LUT', 'RAM')): G[key(nm)] += 1
    return G
A, B = rd(a), rd(b); print(f'{pre}: {a} {sum(A.values())}, {b} {sum(B.values())}')
D = {k: B[k] - A[k] for k in set(A) | set(B)}
for k in sorted(D, key=lambda k: -abs(D[k]))[:n]: print(f'{D[k]:+7d}  {A[k]:6d} -> {B[k]:6d}  {k}')
