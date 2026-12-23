"""keeplab.py: copy the helper scripts worth keeping from the scratchpad to tools/lab in the work tree (again after changes), with a list made of their first lines"""
import ast, os, re, shutil
from ku import *
D = W + '/tools/lab'; os.makedirs(D, exist_ok=True)
SIM = '''ku build bld2 stopb ckb ckmany ckvar spd perturb mispl refill tdsum tdfull sysops hot hotw ckdis cptr2 cpview2 cpstat missprof missana cachebuild cachemany2 cachefind cachedbg cachehang fz ooc2 ooc_bpu pathdet pathsum
 pgrp dse hierlut merge16 soctier2 wait4 tscan ra95b ldport violpc segstat lines fields load status icp1 tg1 nli1 mutrate dcptim soctier3 mshr pgrp2 lmcov lmone guardmem mktree area getfile gdimode latsens ldiff cycdiff pcdiff profcommit keeplab'''.split()
def put(src, sub):
    d = f'{D}/{sub}'; os.makedirs(d, exist_ok=True); shutil.copy(src, d + '/' + os.path.basename(src)); return os.path.basename(src)
def head(f):
    t = open(f, errors='replace').read()
    if f.endswith('.py'):
        try: s = ast.get_docstring(ast.parse(t)) or ''
        except SyntaxError: s = ''
    elif f.endswith('.c'): m = re.match(r'\s*/\*(.*?)\*/', t, re.S) or re.match(r'\s*//(.*)', t); s = m[1] if m else ''
    else: s = ''
    return ' '.join(s.split())[:230].replace('|', '\\|')
L = {'board': [], 'sim': [], 'guest': []}
for f in sorted(glob.glob(S + '/board/*.py')): L['board'].append(put(f, 'board'))
miss = []
for n in SIM:
    f = f'{S}/t/{n}.py'
    if os.path.exists(f): L['sim'].append(put(f, 'sim'))
    else: miss.append(n)
for f in sorted(glob.glob(S + '/vid/*.c')) + sorted(glob.glob(S + '/bat/*')): L['guest'].append(put(f, 'guest'))
fz = S + '/review/fz/fz4.py'
if os.path.exists(fz): L['sim'].append(put(fz, 'sim'))
o = ['# tools/lab: helper scripts of the optimisation work', '', 'Copies of the scripts used from the scratch directory. Constants at the top name absolute directories: `S` (scratch directory: checkpoints `ck/`, disk images `board/img/`, worktrees `v/`), `W` (this tree).',
     'Adjust them before use elsewhere. Started as `python -B <script> …`; findings and how they were used: `docs/WIN98-NOTES.md`.', '']
T = {'board': 'Board: start Windows, keyboard and mouse, pictures, games, benchmarks', 'sim': 'Simulation, builds, analysis', 'guest': 'Programs and batch files that run in Windows 98'}
for k in L:
    o += [f'## {T[k]} (`{k}/`)', '', '| File | What it does |', '|---|---|'] + [f'| `{n}` | {head(f"{D}/{k}/{n}")} |' for n in L[k]] + ['']
open(D + '/README.md', 'w').write('\n'.join(o)); print({k: len(v) for k, v in L.items()}, 'missing', miss, sh('du', '-sh', D).split()[0])
