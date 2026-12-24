"""gtamodes.py: GTA (running, 800x600x32 chosen): frame rate in the display modes of its F11 menu"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
from bd import B
b = B()
def fps(l): print(subprocess.run([sys.executable, '-B', 'fpsq.py', '5', l], capture_output=True, text=True).stdout.strip(), flush=True)
def go(*k):
    b.key('F11', delay=0.6)
    for x in k: b.key(x, delay=0.4)
    b.key('Enter', delay=2.5); return b.snap('gm.png')
fps('800x600x32'); print(go('ArrowLeft')); fps('800x600x16'); print(go('ArrowUp')); fps('640x480x16'); print(go('ArrowRight')); fps('640x480x32')
