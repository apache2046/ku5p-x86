"""merge16.py <branch> <subject>: merge one local branch into claude-perf, lint, build both simulators (reg/tb_k62_<branch>m, ck/<branch>m)"""
import subprocess, sys
from ku import *
b, m = sys.argv[1:3]
def git(*a):
    r = subprocess.run(['git', '-C', W, *a], capture_output=True, text=True)
    if r.returncode: print(r.stdout, r.stderr); sys.exit(f'git {a[:3]} failed')
    return r.stdout.strip()
s = git('status', '--short', '--untracked-files=no')
if s: sys.exit('not clean:\n' + s)
if git('log', '--oneline', f'claude-perf..{b}'): git('merge', '--no-ff', '-m', f"Merge {b}: {m}\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>", b)
print(git('log', '--oneline', '-1'))
o = sh('make', '-C', W, 'lint', timeout=600); print('\n'.join(l for l in o.split('\n') if '%Error' in l or '%Warning' in l)[:1500] or 'lint clean')
print(sh(PY, '-B', S + '/t/mk.py', W, f'{S}/reg/tb_k62_{b}m')[-300:]); print(sh(PY, '-B', S + '/t/ckb.py', W, b + 'm')[-300:])
