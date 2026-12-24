"""crashtime.py <command> <max seconds>: start a command in the DOS box; when does the crash message appear, or the prompt come back? (looks at the picture)"""
import os, labpath; labpath.cd('board')
import sys, time
from bd import B
from PIL import Image
b = B(); b.type('cls\n', 0.03); time.sleep(0.5); b.type(sys.argv[1] + '\n', 0.02); t = time.time(); last = None
while time.time() - t < float(sys.argv[2]):
    time.sleep(0.3); b.snap('ct.png'); im = Image.open('ct.png').convert('RGB')
    if im.size != (800, 600): print('%.1f s: mode %s' % (time.time() - t, im.size)); break
    red = sum(1 for p in im.crop((205, 250, 250, 295)).getdata() if p[0] > 200 and p[1] < 60 and p[2] < 60)
    if red > 200: print('%.1f s: crash message' % (time.time() - t)); break
print('%.1f s' % (time.time() - t)); b.snap('now.png')
