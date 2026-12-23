"""lmone.py <category> <seed>: one random program on the counting simulator: command line, clocks, instructions, reports of parked misses, their distance in clocks"""
import collections, importlib.util, os, random, re, shutil, subprocess, sys
from ku import *
cat, seed = sys.argv[1], int(sys.argv[2]); D = S + '/v/lmcov'; w = D + '/sim/tbk.py'
open(w, 'w').write(f'''#!{PY} -B
import shutil, subprocess, sys
a = sys.argv[1:]; b = a[a.index('--bin') + 1]; shutil.copy(b, '{D}/one.bin'); open('{D}/one.cmd', 'w').write(repr(a))
for i, x in enumerate(a):
    if x.startswith('/') and i and a[i - 1] != '--bin':
        try: shutil.copy(x, '{D}/one_' + str(i))
        except OSError: pass
r = subprocess.run(['{D}/sim/tb_k62', *a], capture_output=True, text=True, errors='replace'); open('{D}/one.out', 'w').write(r.stdout); sys.stdout.write('\\n'.join(l for l in r.stdout.split('\\n') if not l.startswith(('LMHIT', 'EXMEXC', 'SLDMISS')))); sys.exit(r.returncode)
'''); os.chmod(w, 0o755)
sys.path.insert(0, D + '/sim'); sp = importlib.util.spec_from_file_location('fz', D + '/sim/fuzz_unicorn.py'); fz = importlib.util.module_from_spec(sp); sp.loader.exec_module(fz); fz.TB = w
print(fz.run_one(cat, seed, fz.CATEGORIES[cat][0](random.Random(seed)), verbose_fail=True, sysmode='sys')); o = open(D + '/one.out').read().split('\n')
print(open(D + '/one.cmd').read()[:400]); print('reports', sum(l == 'SLDMISS' for l in o), 'AGU', sum(l == 'EXMEXC' for l in o)); print('\n'.join(l[:200] for l in o if l and not l.startswith(('LMHIT', 'EXMEXC', 'SLDMISS')))[:1500])
