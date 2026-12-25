"""dosbox.py: start programs on the board with a check on the picture (keys sent to a desktop that is not ready are lost), and marks that tell a new result file from an old one
open_box(b): a DOS box with the prompt D:\\>; start_prog(b, cmd): Start / Run, until the desktop is gone; mark(b, dir) / marked(dir, token): KUMARK.TXT written by this run"""
import labpath
import os, time
import numpy as np
from PIL import Image
HERE = (labpath.LAB + '/board/')
def pic(b, f='dosbox_w.png'):
    b.snap(HERE + f); return np.asarray(Image.open(HERE + f).convert('RGB')).astype(int)
def desktop(a): return a.shape[:2] == (600, 800) and (np.abs(a - np.array([0, 128, 128])).max(axis=2) < 6).mean() > 0.35
def is_box(a): return a.shape[:2] == (400, 720) or (a.shape[:2] == (600, 800) and 0.15 < (a.sum(axis=2) == 0).mean() < 0.62)
def open_box(b, tries=6, new=False):
    """new: another box although one is there: after a game that one often has no focus, and keys are lost"""
    for i in range(tries):
        a = pic(b)
        if is_box(a) and not (new and i == 0):
            if a.shape[:2] == (600, 800) and i == 0: b.click(400, 300); time.sleep(0.4)          # (after a game the window has no focus: keys would be lost; one that was just opened has it)
            b.key('Escape', delay=0.2); b.type('\nd:\ncd \\\ncls\n', 0.03); time.sleep(0.6); return i + 1
        b.key('Escape', delay=0.4); b.key('MetaLeft', 'KeyR', delay=1.2); b.type('command\n', 0.03); time.sleep(3)
    return 0
def start_prog(b, cmd, tries=4, wait=25):
    """Start / Run cmd; True when the desktop has gone (another mode, or a window over most of it)"""
    for i in range(tries):
        b.key('Escape', delay=0.4); b.key('MetaLeft', 'KeyR', delay=1.2); b.type(cmd + '\n', 0.02); t = time.time()
        while time.time() - t < wait:
            time.sleep(1)
            if not desktop(pic(b)): return i + 1
    return 0
def mark(b, d):
    k = f'KU{int(time.time())}'; b.type(f'cd \\{d}\necho {k} > kumark.txt\n', 0.03); time.sleep(0.8); return k
def marked(d, k):
    from gfile import Guest
    try: return k.encode() in Guest().read(f'{d}/KUMARK.TXT')
    except FileNotFoundError: return False
