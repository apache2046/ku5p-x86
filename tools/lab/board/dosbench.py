"""dosbench.py <bitstream> [tag]: programs of Phil's DOS benchmark pack as other FPGA projects run them: 3DBench 1.0c, PC Player Benchmark (/vgamode), Doom demo3 with max.cfg, Quake 1.06 demo1 with mode0.cfg without sound; in a DOS box
of Windows 98, three times each. The pack is .build/lab/dl_apps/dosbench/dl/dosbench.zip (not in the repository). Results: pictures frames/db_<tag>_*.png and one sheet dosbench_<tag>.png; Doom and Quake also in text files on D:"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time, zipfile
sys.path[:0] = ['.', labpath.W + '/tools/lab/board']; bit = labpath.arg(sys.argv[1]); tag = sys.argv[2] if len(sys.argv) > 2 else 'db'; X = labpath.LAB + '/dl_apps/dosbench/four'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1')
if not os.path.isdir(X):
    z = zipfile.ZipFile(labpath.LAB + '/dl_apps/dosbench/dl/dosbench.zip')
    for d in ('3DBENCH2', 'PCPBENCH', 'DOOMS', 'QUAKES'):
        for n in z.namelist():
            if n.startswith(f'DOSBENCH/MARKS/{d}/') and not n.endswith('/') and '..' not in n: p = f'{X}/{n[15:]}'; os.makedirs(os.path.dirname(p), exist_ok=True); open(p, 'wb').write(z.read(n))
img = 'img/dosbench.img'; subprocess.run(['cp', '-c', 'img/lab.img', img], check=True)
for d in ('3DBENCH2', 'PCPBENCH', 'DOOMS', 'QUAKES'): r = subprocess.run(['mcopy', '-s', '-D', 'o', '-i', img + '@@314572800', f'{X}/{d}', '::/'], env=E, capture_output=True, text=True); assert r.returncode == 0, r.stderr
print(subprocess.run([sys.executable, '-B', 'start.py', bit, '--image', img, '--fresh'], capture_output=True, text=True).stdout.strip().split('\n')[-1], flush=True)
import dosbox, gfile
from bd import B
b = B(); F = []
def shot(n): f = f'frames/db_{tag}_{n}.png'; s = b.snap(f); F.append(f); print(time.strftime('%H:%M:%S'), n, s, flush=True)
if not dosbox.open_box(b): sys.exit('no DOS box')
for i in range(3):
    b.type('cd \\3dbench2\ncls\n3dbench2\n', 0.03); time.sleep(6); i or shot('3da'); time.sleep(24); shot(f'3d{i}'); b.key('Escape', delay=0.5); b.key('Enter', delay=0.5); time.sleep(2); dosbox.open_box(b)
for i in range(3):
    b.type('cd \\pcpbench\ncls\npcpbench /vgamode\n', 0.03); time.sleep(12); i or shot('pca'); time.sleep(50); shot(f'pc{i}'); b.key('Escape', delay=0.5); time.sleep(2); dosbox.open_box(b)
for i in range(3): b.type(f'cd \\dooms\ncls\ndoom -config max.cfg -timedemo demo3 > r{i}.txt\n', 0.03); time.sleep(5); i or shot('doa'); time.sleep(25); shot(f'do{i}')
b.type('del \\quakes\\id1\\qconsole.log\n', 0.03)
for i in range(3): b.type('cd \\quakes\ncls\nquake.exe -condebug +timedemo demo1 +exec mode0.cfg -nosound -nocdaudio\n', 0.03); time.sleep(9); i or shot('qua'); time.sleep(16); shot(f'qu{i}'); b.key('Escape', delay=0.5); b.key('Backquote', delay=0.5) if i > 9 else None; b.key('F10', delay=0.8); b.type('y', 0.1); time.sleep(4); shot(f'qe{i}')
g = gfile.Guest()
for p in ('DOOMS/R0.TXT', 'DOOMS/R1.TXT', 'DOOMS/R2.TXT', 'QUAKES/ID1/QCONSOLE.LOG'):
    try: t = g.read(p).decode('latin1'); print(p, re.findall(r'timed \d+ gametics in \d+ realtics|\d+ frames\s+[\d.]+ seconds\s+[\d.]+ fps', t))
    except (FileNotFoundError, KeyError, OSError) as e: print(p, repr(e)[:80])
subprocess.run([sys.executable, '-B', '../t/sheet.py', f'dosbench_{tag}.png', '4', *F])
