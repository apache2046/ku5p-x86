"""run.py <command>: starts a program with the Run dialog of Windows. The dialog has to be on the screen before the command is typed: keys that go to the desktop open whatever begins with that letter"""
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


def open_run(b, tries=5):
    for i in range(tries):
        b.key('Escape', delay=0.4)
        if i % 2 == 0: b.key('MetaLeft', 'KeyR', delay=1.0)                                # Windows key and R; in the Start menu the R is sometimes only a selection
        else: b.key('ControlLeft', 'Escape', delay=1.0); b.key('KeyR', delay=1.0)
        if dialog(b): return True
        if i % 2: b.key('Enter', delay=1.0)
        if i % 2 and dialog(b): return True
        time.sleep(0.5)
    return False


def start(cmd, b=None):
    b = b or B(); ok = open_run(b)
    if not ok: print('no Run dialog for', cmd, flush=True)
    b.type(cmd + '\n', 0.02); return ok


if __name__ == '__main__': start(' '.join(sys.argv[1:]))
