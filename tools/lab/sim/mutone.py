"""mutone.py <tree> <name of a planted defect>: builds the simulator of <tree> with this defect of tests/mutants.json into .build/lab/mut/<name> (to look at a test that does not find it); prints the simulator's path"""
import json, os, shutil, subprocess, sys
import labpath
R, n = os.path.abspath(sys.argv[1]), sys.argv[2]; m = next(m for m in json.load(open(R + '/tests/mutants.json')) if m['name'] == n); D = f'{labpath.LAB}/mut/{n}'
shutil.rmtree(D, ignore_errors=True); os.makedirs(D); ig = shutil.ignore_patterns('obj_*', 'out', '__pycache__', 'tb_*[!p]')
for d in ('rtl', 'sim', 'tests'): shutil.copytree(f'{R}/{d}', f'{D}/{d}', ignore=ig, symlinks=True)
shutil.copy(R + '/Makefile', D)
for f in os.listdir(R + '/sim'):
    if f.startswith('tb_') and f.endswith('.cpp'): shutil.copy(f'{R}/sim/{f}', D + '/sim/')
for f, a, b in m['edits']:
    t = open(f'{D}/{f}').read(); assert t.count(a) >= 1, (f, a); open(f'{D}/{f}', 'w').write(t.replace(a, b))
r = subprocess.run(['nice', '-n', '10', 'make', 'build'], cwd=D, capture_output=True, text=True); print(D + '/sim/tb_k62' if r.returncode == 0 else (r.stdout + r.stderr)[-1500:])
