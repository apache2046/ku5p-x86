"""kk.py <png> <key+key> ...: press key combinations (a number = pause in seconds), then photograph the screen"""
import os, labpath; labpath.cd('board')
import sys, time
from bd import B
b = B()
for k in sys.argv[2:]:
    if k.replace('.', '').isdigit(): time.sleep(float(k))
    elif k.startswith('='): b.type(k[1:].replace('\\n', '\n'), 0.03)
    else: b.key(*k.split('+'), delay=0.6)
time.sleep(1); print(b.snap(sys.argv[1]))
