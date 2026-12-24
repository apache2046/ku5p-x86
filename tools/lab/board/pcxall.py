"""pcxall.py <tag>: copy the Quake screenshots (QSHOT) from the board's disk and compare every pixel with those of QEMU"""
import os, labpath; labpath.cd('board')
import subprocess, sys
tag = sys.argv[1]; env = dict(os.environ, P='8650', MTOOLS_SKIP_CHECK='1'); PY = '../venv/bin/python'
print(subprocess.run([PY, '-B', 'pull.py', 'img/peek.img'], env=env, capture_output=True, text=True).stdout.strip()[-80:])
for d in ('SHOTD', 'SHOTF', 'SHOTW'):
    o = f'pcx/{tag}/{d}'; os.makedirs(o, exist_ok=True); r = subprocess.run(['mcopy', '-n', '-o', '-i', 'img/peek.img@@314572800', f'::/ERAG/QUAKE/{d}/*.PCX', o + '/'], env=env, capture_output=True, text=True)
    if r.stderr: print(r.stderr[-300:])
    t = subprocess.run([PY, '-I', 'pcxcmp.py', f'pcx/qemu/{d}', o], capture_output=True, text=True); print(t.stdout.strip()[-1800:], t.stderr[-300:])
print(subprocess.run(['mdir', '-i', 'img/peek.img@@314572800', '::/ERAG/QUAKE/SHOTD/QUAKE0*.PCX'], env=env, capture_output=True, text=True).stdout[-700:]); os.remove('img/peek.img')
