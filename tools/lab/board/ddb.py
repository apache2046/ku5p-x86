"""ddb.py <n>: the same on the board"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
from bd import B
b = B(); P = []
def snap(n): b.snap(n + '.png'); P.append(n + '.png')
for k in range(int(sys.argv[1])):
    b.type('cls\n'); time.sleep(0.5); b.type('demo\n'); time.sleep(16); b.key('Enter'); time.sleep(12); b.key('Enter'); time.sleep(10); b.key('Enter'); time.sleep(8); b.key('KeyA', hold=12)
    b.key('Escape', delay=3); b.key('ArrowDown', delay=0.5); b.key('Enter', delay=5); snap(f'dd{k}a')
    for _ in range(3): b.key('Escape', delay=2)
    time.sleep(3); snap(f'dd{k}b'); b.key('Escape', delay=0.5)
subprocess.run([sys.executable, '-B', 'sheet.py', 'sheet.png', *P])
