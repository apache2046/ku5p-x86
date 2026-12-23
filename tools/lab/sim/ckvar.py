"""ckvar.py <tree> <jobs> <name>=<macro,macro>...: checkpoint simulators of variants of one tree, built side by side"""
import concurrent.futures as cf, sys
from ku import *
R, j = sys.argv[1], int(sys.argv[2])
def go(x): n, _, m = x.partition('='); return sh(PY, '-B', S + '/t/ckb.py', R, n, *(['-D' + k for k in m.split(',')] if m else []), timeout=1800).strip()
with cf.ThreadPoolExecutor(j) as ex:
    for r in ex.map(go, sys.argv[3:]): print(r[-300:])
