"""fz.py <source tree> <tb binary> <scale> <jobs> <seed base> [categories] [sys]: random programs against Unicorn; prints the summary and the first failures"""
import sys, re
from ku import *
R, tb, sc, j, sb = sys.argv[1:6]; rest = sys.argv[6:]
t = sh(PY, '-B', S + '/fz/par.py', R + '/sim', tb, sc, j, sb, *(rest or ['all']), timeout=7200)
L = t.rstrip().split('\n'); F = [l for l in L if re.search(r'\[FAIL\]|DEADLOCK|ERR\]', l)]
print('\n'.join(x[:330] for x in F[:8])); print(L[-1][:600])
