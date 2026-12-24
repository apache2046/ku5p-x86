"""scleave.py: leave StarCraft from wherever it is, to the desktop (the main menu is known by its green words; Escape or X there means Exit)"""
import os, labpath; labpath.cd('board')
import sys, time
import sc
b = sc.b
def green(a, x0, y0, x1, y1): r = a[y0:y1, x0:x1].astype(int); return float(((r[..., 1] > 130) & (r[..., 1] > r[..., 0] + 60) & (r[..., 1] > r[..., 2] + 60)).mean())
def main(): a = sc.im('lv.png'); return a.shape[:2] == (480, 640) and min(green(a, 150, 110, 286, 130), green(a, 488, 320, 530, 338), green(a, 77, 190, 192, 208)) > 0.08
for i in range(14):
    s = b.snap('lv.png')
    if s == ('800', '600'): print('desktop'); sys.exit(0)
    st = sc.state()
    if main(): b.key('KeyX', delay=5)
    elif st == 'game': b.key('F10', delay=1.5); b.key('KeyE', delay=1.5); b.key('KeyQ', delay=1.5); b.key('KeyQ', delay=4)
    elif st == 'finished': b.key('KeyX', delay=4)
    else: b.key('KeyC', delay=2.5); b.key('KeyO', delay=2.5) if b.snap('lv.png') != ('800', '600') and not main() and i % 3 == 2 else None
print('still there', sc.state()); sys.exit(1)
