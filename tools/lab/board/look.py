"""look.py <n> <interval s>: a few pictures of the running program on one sheet"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
from bd import B
b = B(); P = []
for i in range(int(sys.argv[1])): print(b.snap(f'lk_{i}.png')); P.append(f'lk_{i}.png'); time.sleep(float(sys.argv[2]))
subprocess.run([sys.executable, '-B', 'sheet.py', 'sheet.png', *P])
