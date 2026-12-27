"""ntdown.py: shuts down Windows 2000 that runs on the board (somebody is logged on, no full-screen program): start menu, Shut Down, 'Shut down' in the list, OK; waits for the picture 'It is now safe to turn off your computer'"""
import os, sys, time
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
import numpy as np
from PIL import Image
from bd import B
b = B(); b.key('ControlLeft', 'Escape', delay=1.5); b.key('KeyU', delay=3); b.key('Home', delay=0.5); b.key('ArrowDown', delay=0.5)      # the list begins with 'Log off', then 'Shut down', 'Restart' (it opens with the last choice)
b.snap('nd_dialog.png'); b.key('Enter', delay=8)
def end():
    b.snap('nd.png'); a = np.asarray(Image.open('nd.png').convert('RGB')).astype(int); e = np.r_[a[:20].reshape(-1, 3), a[-60:].reshape(-1, 3), a[:, :100].reshape(-1, 3)] if a.shape[:2] == (480, 640) else None      # one colour around the message
    return e is not None and (np.abs(e - e[0]).max() < 4) and e[0].sum() > 60 and (a[180:300, 160:480] > 190).all(-1).mean() > 0.3
for _ in range(45):
    if end(): time.sleep(2); print('safe to turn off') if end() else None; break
    time.sleep(2)
else: print('NOT DOWN: see board/nd.png, the dialog in board/nd_dialog.png')
s = b.stat(); time.sleep(3); print('disk idle' if s == b.stat() else 'disk busy')
