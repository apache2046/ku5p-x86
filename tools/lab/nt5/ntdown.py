"""ntdown.py: shuts down Windows 2000 or XP that runs on the board (somebody is logged on, no full-screen program): start menu, U; 2000: 'Shut down' in the list, OK; XP: U again ('Turn off') in its dialog;
waits for the picture 'It is now safe to turn off your computer'.  ntdown.py test PICTURE...: what the two looks say about pictures"""
import os, sys, time
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
import numpy as np
from PIL import Image
load = lambda f: np.asarray(Image.open(f).convert('RGB')).astype(int)
def xp(a):
    """the dialog of XP: a dark blue band with the title and one below, in the middle of the screen, three coloured buttons between"""
    h, w = a.shape[:2]; m = a[h // 2 - 170:h // 2 + 40, w // 2 - 160:w // 2 + 160]; r, g, b = m[..., 0], m[..., 1], m[..., 2]
    return ((r < 25) & (g > 30) & (g < 75) & (b > 130) & (b < 180)).mean() > 0.25 and ((r > 200) & (b < 90)).sum() > 200
def safe(a):
    """the last picture of 2000: one colour around, a light message box; of XP: black, the flag and one line of white text below it"""
    if a.shape[:2] != (480, 640): return False
    e = np.r_[a[:20].reshape(-1, 3), a[-60:].reshape(-1, 3), a[:, :100].reshape(-1, 3)]
    if np.abs(e - e[0]).max() >= 4: return False
    if e[0].sum() > 60: return (a[180:300, 160:480] > 190).all(-1).mean() > 0.3
    return a[310:].max() < 60 and (a[275:300, 240:400] > 190).all(-1).sum() > 150 and ((a[100:220, 300:440, 0] > 180) & (a[100:220, 300:440, 2] < 90)).sum() > 500
if __name__ == '__main__':
    if sys.argv[1:2] == ['test']:
        for f in sys.argv[2:]: a = load(f); print(f, a.shape, 'dialog of XP' if xp(a) else '-', 'safe' if safe(a) else '-')
        sys.exit()
    from bd import B
    b = B(); b.key('ControlLeft', 'Escape', delay=1.5); b.key('KeyU', delay=4); b.snap('nd_dialog.png')
    if xp(load('nd_dialog.png')): b.key('KeyU', delay=8)
    else: b.key('Home', delay=0.5); b.key('ArrowDown', delay=0.5); b.snap('nd_dialog.png'); b.key('Enter', delay=8)          # the list begins with 'Log off', then 'Shut down', 'Restart' (it opens with the last choice)
    def end(): b.snap('nd.png'); return safe(load('nd.png'))
    for _ in range(45):
        ok = end(); time.sleep(2)
        if ok and end(): print('safe to turn off'); break
    else: print('NOT DOWN: see board/nd.png, the dialog in board/nd_dialog.png')
    s = b.stat(); time.sleep(3); print('disk idle' if s == b.stat() else 'disk busy')
