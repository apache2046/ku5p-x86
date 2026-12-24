"""opendos.py: open a DOS box by Start / Run and check on the picture that it is there (window or full screen)"""
import os, labpath; labpath.cd('board')
import time
from bd import B
from PIL import Image
b = B()
def state():
    b.snap('now.png'); im = Image.open('now.png').convert('RGB'); c = dict((v, k) for k, v in im.getcolors(1 << 24)); return im.size, c.get((0, 0, 0), 0) / (im.size[0] * im.size[1])
if state()[1] > 0.999: b.key('Escape', delay=3)         # (all black: the monitor is on standby after 15 minutes without input)
for i in range(6):
    (sz, f) = state()
    if sz == (720, 400): b.key('Escape', delay=0.3); b.type('d:\ncd \\\n', 0.03); print('full screen DOS box'); break
    b.key('ControlLeft', 'Escape', delay=1.0); b.key('KeyR', delay=1.0); b.type('command\n', 0.03); time.sleep(3); (sz, f) = state()
    if sz == (720, 400) or 0.15 < f < 0.6: b.type('d:\ncd \\\n', 0.03); print('open after', i + 1); break
    b.key('Escape', delay=1.0)
else: print('no DOS box')
