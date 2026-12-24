"""dosgames.py <tag>: the DOS games of D:\\ERAG\\RUNG.BAT (Doom, Heretic, Hexen, Strife, Quake); results res64/<tag>_dg.txt, host times of the display modes in res64/<tag>_dg_times.txt"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
import numpy as np
from PIL import Image
from bd import B
tag = sys.argv[1]; b = B(); b.click(400, 250); b.type('d:\ncd \\erag\ndel allres.txt\ncopy con dg.bat\n', 0.02); time.sleep(0.5)
b.type('@echo off\n' + ''.join(f'call one {x}\n' for x in ('doom run result', 'heretic run result', 'hexen run result', 'strife run result', 'quake rundos dos')) + 'echo finished >> allres.txt\n', 0.02); b.key('F6', delay=0.3); b.key('Enter', delay=0.6)
b.type('cls\ndg\n', 0.02); t0 = time.time(); last = None; still = t0; T = []; sz = None
while time.time() - t0 < 900:
    time.sleep(0.4)
    try:
        if not b.snap('dg_w.png'): continue
        a = np.asarray(Image.open('dg_w.png').convert('L')).astype(int)
    except Exception: continue
    now = time.time()
    if a.shape != sz: T.append(f'{now - t0:7.1f} s  {a.shape[1]}x{a.shape[0]}'); sz = a.shape
    if a.shape != (600, 800) or last is None or last.shape != a.shape or (np.abs(a - last) > 40).sum() > 60: still = now
    last = a
    if now - still > 45 and now - t0 > 60: break
open(f'res64/{tag}_dg_times.txt', 'w').write('\n'.join(T) + '\n'); print(f'finished {still - t0:.0f} s after the start'); print(subprocess.run([sys.executable, '-B', 'getd.py', 'erag/ALLRES.TXT', f'res64/{tag}_dg.txt'], capture_output=True, text=True).stdout[-300:]); print(open(f'res64/{tag}_dg.txt', errors='replace').read()[:3500])
