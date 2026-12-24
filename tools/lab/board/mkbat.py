"""mkbat.py <name.bat> <line> ...: write a batch file on D: through the open DOS box (COPY CON) and start it"""
import os, labpath; labpath.cd('board')
import sys, time
from bd import B
b = B(); b.type('cls\nd:\ncd \\\n', 0.03); time.sleep(0.6); b.type(f'copy con {sys.argv[1]}\n', 0.03)
for l in sys.argv[2:]: b.type(l + '\n', 0.03)
b.key('F6', delay=0.3); b.key('Enter', delay=1.0); b.type(sys.argv[1] + '\n', 0.03); time.sleep(6); print(b.snap('now.png'))
