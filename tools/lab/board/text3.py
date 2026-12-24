"""text3.py: 3D Text started three times: which colours does it choose?"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
import numpy as np
from PIL import Image
from bd import B
b = B(); P = []
for i in range(3):
    b.click(400, 250); b.type('go k r.txt 7 "C:\\WINDOWS\\SYSTEM\\3D Text.scr" /s\n', 0.01); time.sleep(5.5); b.snap(f't3_{i}.png'); a = np.asarray(Image.open(f't3_{i}.png').convert('RGB')).astype(int); m = a.max(-1) > 60; print(i, 'mean colour of the letters', a[m].mean(0).round() if m.any() else '-'); P.append(f't3_{i}.png'); time.sleep(4)
subprocess.run([sys.executable, '-B', 'sheet.py', 'sheet.png', *P])
