"""ckmany.py <name>=<tree>[,macro...] ...: checkpoint simulators of several trees with the probes (-DPERF_PROBE), side by side"""
import concurrent.futures as cf, sys
from ku import *
def go(x): n, r = x.split('='); r, *m = r.split(','); return sh(PY, '-B', S + '/t/ckb.py', r, n, '-DPERF_PROBE', '-Isim', '-Irtl', *['-D' + k for k in m], timeout=1800).strip()
with cf.ThreadPoolExecutor(3) as ex:
    for r in ex.map(go, sys.argv[1:]): print(r[-300:])
