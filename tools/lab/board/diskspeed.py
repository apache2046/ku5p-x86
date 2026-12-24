"""diskspeed.py <file on the guest>: DOS prompt copies the file to NUL; my server's log gives the rate"""
import os, labpath; labpath.cd('board')
import re, sys, time
from bd import B
b = B(); n0 = os.path.getsize('server_run.log'); b.key('Enter', delay=0.3); t = time.time(); b.type(f'copy /b {sys.argv[1]} nul\n', 0.02); L = []
while time.time() - t < 150:
    time.sleep(1.0); f = open('server_run.log'); f.seek(n0); x = [(int(a), float(r)) for a, r in re.findall(r'RD=(\d+)x4K \(([\d.]+) MB/s\)', f.read())]
    if len(x) >= 3 and x[-1][1] < 0.05 and max(r for _, r in x) > 0.5: break
print('rates', [r for _, r in x], 'late', open('server_run.log').read().count('[LATE]')); print(b.snap('ds.png'))
