"""gtawalk.py: GTA (running, 640x480x32 shown): frame rate in its four display modes while the player walks up and down the street (every frame is different then)"""
import os; os.chdir('/tmp/ku5/board/')
import re, subprocess, sys, threading, time
from bd import B
b = B(); c = B()
def fps(l):
    p = subprocess.Popen(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--fps', '8'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True); t0 = time.time(); k = 0
    while time.time() - t0 < 9.5: b.key(('ArrowUp', 'ArrowDown')[k & 1], hold=2.2, delay=0.05); k += 1
    o = p.communicate()[0]; g = lambda x: (re.search(x + r'=([\d.]+)', o) or [0, '?'])[1]; print(f"{l:12} {g('avg_uniq_fps')} fps, IPC {g('IPC')}, L1D misses {g('L1D_miss')} %", flush=True)
def go(*k):
    b.key('F11', delay=0.6)
    for x in k: b.key(x, delay=0.4)
    b.key('Enter', delay=2.5); return b.snap('gm.png')
fps('640x480x32'); go('ArrowLeft'); fps('640x480x16'); go('ArrowDown'); fps('800x600x16'); go('ArrowRight'); fps('800x600x32'); print(b.snap('gm.png')); go('ArrowUp')
