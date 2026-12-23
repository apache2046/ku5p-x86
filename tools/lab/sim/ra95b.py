"""ra95b.py <tag> [secs]: Red Alert battle map on the board: walk through the menus, then photos and frame rate during the battle"""
import sys, time, json
from ku import *
import bd, run
tag = sys.argv[1]; secs = int(sys.argv[2]) if len(sys.argv) > 2 else 60
b = bd.B(); D = S + '/board/'; fs = []
def snap(n):
    f = f'{D}ra_{tag}_{n}.png'; print(n, b.snap(f), flush=True); fs.append(f)
def probe(n): return sh('python3', '-B', W + '/tools/ku5_jtag_probe.py', '--fps', str(n))
run.start('d:\\ra95\\ra95.exe', b)
time.sleep(14); snap('intro')
for i in range(4): b.key('Escape', delay=1.5)
time.sleep(3); snap('menu')
for i in range(4): b.mouse(0, -3); time.sleep(0.05)
time.sleep(0.6); snap('hover'); b.mouse(0, 0, click=True); time.sleep(2.5); snap('diff')
b.key('Enter', delay=3); snap('side')
b.key('Enter', delay=6); snap('brief')
b.key('Enter', delay=4); snap('start')
if secs:
    r = probe(secs); open(f'{D}ra_{tag}_fps.txt', 'w').write(r)
    for l in r.split('\n'):
        if 'SUMMARY' in l or 'PMU' in l or 'FLUSH' in l: print(l[:200])
    snap('end')
sheet(fs, cols=4, size=(400, 300))
