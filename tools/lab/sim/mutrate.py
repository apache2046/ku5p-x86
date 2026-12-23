"""mutrate.py <tree> <defect> <clocks> <jobs> <first seed> <n>: how many seeds of the cache bench find a planted defect"""
import concurrent.futures as cf, json, os, shutil, subprocess, sys
from ku import *
R, name, clk, j, s0, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6]); D = f'{S}/v/mutrate_{name}'
e = next(x for x in json.load(open(R + '/tests/mutants.json')) if x['name'] == name); shutil.rmtree(D, ignore_errors=True); shutil.copytree(R + '/rtl', D + '/rtl')
for f, a, b in e['edits']: p = f'{D}/{f}'; t = open(p).read(); assert t.count(a) == 1, (f, t.count(a)); open(p, 'w').write(t.replace(a, b))
print(name, sh(PY, '-B', S + '/t/cachebuild.py', D + '/rtl', R + '/sim/ut', D, timeout=600).strip()[-200:])
def run(s): o = subprocess.run([D + '/sim/obj_c2/caches', clk, str(s), 'v'], capture_output=True, text=True).stdout.strip().split('\n'); return s, not any(l.startswith('PASS') for l in o), o[-1]
with cf.ThreadPoolExecutor(j) as ex: r = list(ex.map(run, range(s0, s0 + n)))
print(f'{sum(x[1] for x in r)}/{n} seeds find it:', [x[0] for x in r if x[1]][:20], '|', r[0][2])
shutil.rmtree(D, ignore_errors=True)
