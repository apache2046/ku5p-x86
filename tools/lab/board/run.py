"""run.py <command>: starts a program with the Run dialog of Windows. The command is typed only when the dialog is on the screen: keys that go to the desktop select and open whatever begins with that letter"""
import labpath
import os, sys, time
import numpy as np
from PIL import Image
from bd import B


def dialog(b):
    """is the Run dialog there? (lower left corner, 347 x 163, grey with a white line for the command)"""
    f = labpath.LAB + '/board/run_w.png'; s = b.snap(f)
    if not s: return False
    a = np.asarray(Image.open(f).convert('RGB')).astype(int); h = a.shape[0]; r = a[h - 185:h - 45, 14:340]; return a.shape[1] >= 640 and (np.abs(r - 192).max(axis=2) < 6).mean() > 0.5 and (r.sum(axis=2) > 750).mean() > 0.05


def open_run(b, tries=6):
    for i in range(tries):
        b.key('Escape', delay=0.3); b.key('MetaLeft', 'KeyR', delay=0.8)                   # (the Start menu and R: sometimes only a selection, and on the desktop R is the Recycle Bin)
        for _ in range(2 + i):
            if dialog(b): return True
            time.sleep(0.7)
    return False


def start(cmd, b=None):
    b = b or B()
    if not open_run(b): print('no Run dialog, not started:', cmd, flush=True); return False
    b.type(cmd + '\n', 0.02); return True


if __name__ == '__main__': sys.exit(not start(' '.join(sys.argv[1:])))
