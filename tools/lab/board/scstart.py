"""scstart.py: start StarCraft from the desktop and go to the list of saved games and replays (import and call go(), or run it)"""
import os, labpath; labpath.cd('board')
import time
import numpy as np
from PIL import Image
import run, sc
b = sc.b; REF = np.asarray(Image.open('sc_mainmenu.png').convert('L')).astype(int)
def menu():
    s = b.snap('scst.png')
    if s != ('640', '480'): return False
    a = np.asarray(Image.open('scst.png').convert('L')).astype(int); return a.shape == REF.shape and (np.abs(a - REF)[100:440, 60:600] > 40).mean() < 0.05
def go():
    if sc.state() != 'other': return True
    for attempt in range(3):
        b.key('Escape', delay=1); b.key('Escape', delay=1); run.start('d:\\bwstart.exe', b); t0 = time.time(); n = 0
        while time.time() - t0 < 60 and not menu():
            time.sleep(1.5); s = b.snap('scst.png')
            if s == ('640', '480') and time.time() - t0 > 12 and not menu(): b.key('Escape', delay=1); n += 1
            if n > 6: break
        if menu():
            b.key('KeyS', delay=3); b.key('KeyE', delay=3); b.key('KeyO', delay=3)
            if sc.state() != 'other': return True
        print('attempt', attempt, 'failed', b.snap('scst.png'), sc.state(), flush=True)
    return False
if __name__ == '__main__': print(go(), sc.state())
