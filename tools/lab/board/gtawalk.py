"""gtawalk.py: GTA (running, 640x480x32 shown): frame rate in its four display modes while the player walks up and down the street (every frame is different then)"""
import os, labpath; labpath.cd('board')
import subprocess, sys, threading, time
import pmu
from bd import B
b = B(); c = B()
def fps(l):
    p = subprocess.Popen(['python3', '-B', (labpath.W + '/tools/ku5_jtag_probe.py'), '--fps', '8'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True); t0 = time.time(); k = 0
    while time.time() - t0 < 9.5: b.key(('ArrowUp', 'ArrowDown')[k & 1], hold=2.2, delay=0.05); k += 1
    r = pmu.read(p.communicate()[0]); print(f"{l:12} {r['fps']} fps, IPC {r['ipc']}, L1D misses {r['l1d']} %", flush=True)
def go(*k):
    b.key('F11', delay=0.6)
    for x in k: b.key(x, delay=0.4)
    b.key('Enter', delay=2.5); return b.snap('gm.png')
fps('640x480x32'); go('ArrowLeft'); fps('640x480x16'); go('ArrowDown'); fps('800x600x16'); go('ArrowRight'); fps('800x600x32'); print(b.snap('gm.png')); go('ArrowUp')
