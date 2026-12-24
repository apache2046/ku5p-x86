"""mkimg.py <new image>: the test disk again: base_s3.img (Windows with the S3 driver, StarCraft, Red Alert, Diablo ...) + ERA (SPEC95-like) + ERAG (DOS games, Quake, 7-Zip, Super PI) from benches/era95 + my display test programs, on D:"""
import labpath
import os, subprocess, sys
B = os.path.dirname(os.path.realpath(__file__)); W = labpath.W; o = sys.argv[1]; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); r = subprocess.run(['cp', '-c', B + '/img/lab.img', o]); assert r.returncode == 0
def m(*a): r = subprocess.run([a[0], '-i', o + '@@314572800', *a[1:]], env=E, capture_output=True, text=True); assert r.returncode == 0, (a, r.stderr[-400:]); return r.stdout
have = m('mdir', '-b', '::/').upper()
for d, s in (('ERA', W + '/benches/era95/WIN98'), ('ERAG', W + '/benches/era95/games')):
    if f'::/{d}/' in have: continue
    m('mmd', '::/' + d); m('mcopy', '-s', '-m', *[os.path.join(s, x) for x in sorted(os.listdir(s)) if not x.startswith('.')], '::/' + d)
G = W + '/.build/lab/guest'; m('mcopy', '-o', *[f'{G}/{x}' for x in sorted(os.listdir(G)) if x.endswith(('.EXE', '.COM'))], '::/'); print('ready:', o, len([x for x in m('mdir', '-b', '::/').split('\n') if x]), 'entries in the root')
