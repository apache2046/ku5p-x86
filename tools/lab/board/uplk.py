"""uplk.py <tag>: the Half-Life Uplink demo with its console, started from a window of DOS; a picture every 6 s (frames/ul_<tag>_<n>.png), then Alt+Tab, cls, dir in the DOS box"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
import run
from bd import B
tag = sys.argv[1]; T = int(sys.argv[2]) if len(sys.argv) > 2 else 60; b = B(); F = []
def shot(w): f = f'frames/ul_{tag}_{len(F):02d}.png'; s = b.snap(f); F.append(f); print(f[7:], w, s, flush=True)
run.start('command', b); time.sleep(3); b.type('cls\nd:\ncd \\uplink\n', 0.03); time.sleep(1); shot('box'); t0 = time.time()
b.type(f'\\grun {T} hldemo.exe -nosierra -console -vid_mode 3 +map hldemo3 +timedemo ku1\n', 0.03)
while time.time() - t0 < T + 9: time.sleep(6); shot(f'{time.time() - t0:.0f} s')
b.key('AltLeft', 'Tab', delay=4); shot('Alt+Tab'); b.type('cls\ndir /w\n', 0.03); time.sleep(2); shot('cls, dir'); b.key('AltLeft', 'Enter', delay=4); shot('Alt+Enter')
n = len(F); subprocess.run([sys.executable, '-B', 'strip.py', f'ul_{tag}.png'] + F[1:4] + F[max(4, n - 6):n], capture_output=True)
