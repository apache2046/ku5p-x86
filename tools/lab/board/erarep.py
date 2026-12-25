"""erarep.py <program> <n>: one of the SPEC95-like programs (D:\\ERA\\<program>.EXE) n times in a DOS box: the checksums, and how often each came"""
import os, labpath; labpath.cd('board')
import collections, re, sys, time
sys.path.insert(0, '.')
import dosbox
from bd import B
from gfile import Guest
p, n = sys.argv[1].upper(), int(sys.argv[2]); b = B(); assert dosbox.open_box(b), 'no DOS box'
b.type(f'cd \\era\ndel rep.txt\n', 0.03); time.sleep(0.5); b.type('copy con rep.bat\n', 0.03); time.sleep(0.3); [b.type(f'{p}.EXE>>rep.txt\n', 0.03) for _ in range(n)]; b.type('echo end>>rep.txt\n', 0.03); b.key('F6', delay=0.3); b.key('Enter', delay=0.8); b.type('rep\n', 0.03); t0 = time.time(); t = ''
while time.time() - t0 < 120 * n:
    time.sleep(3)
    try: t = Guest().read('ERA/REP.TXT').decode('latin1')
    except Exception: continue
    if 'end' in t: break
R = re.findall(r'ok=(\d) ms=(\d+) crc=(\w+)', t); print(p, len(R), 'runs:', dict(collections.Counter(c for _, _, c in R)), 'ms', [int(m) for _, m, _ in R], 'ok', ''.join(o for o, _, _ in R))
