"""gkey.py <action>...: actions in a running program: Key+Key | seconds | =text (\\n = Enter) | @x,y (click) | @@x,y (double click) | !x,y (move only) | snap:<name>"""
import os, labpath; labpath.cd('board')
import sys, time
from bd import B
b = B()
for k in sys.argv[1:]:
    if k.replace('.', '').isdigit(): time.sleep(float(k))
    elif k[0] == '=': b.type(k[1:].replace('\\n', '\n'), 0.03)
    elif k[:2] == '@@': b.click(*map(int, k[2:].split(',')), double=True)
    elif k[0] == '@': b.click(*map(int, k[1:].split(',')))
    elif k[0] == '!': b.move(*map(int, k[1:].split(',')))
    elif k.startswith('hold:'): b.key(*k.split(':')[1].split('+'), hold=float(k.split(':')[2]))
    elif k.startswith('snap:'): print(k[5:], b.snap(k[5:] + '.png'))
    else: b.key(*k.split('+'), delay=0.4)
