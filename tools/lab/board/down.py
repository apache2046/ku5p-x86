"""down.py [noexit]: close the DOS box (not with noexit) and shut Windows down cleanly; wait for the 'safe to turn off' screen"""
import os, labpath; labpath.cd('board')
import sc,time
from PIL import Image
import numpy as np
import sys
b=sc.b
if 'noexit' not in sys.argv: b.type('exit\n',0.03); time.sleep(1.5)
b.key('ControlLeft','Escape',delay=1.0); b.key('KeyU',delay=2.0); b.key('Enter',delay=8)
for _ in range(20):
    b.snap('sd2.png'); a=np.asarray(Image.open('sd2.png').convert('RGB')).astype(int)
    if a.shape[:2]==(400,640) and a.mean()<8 and (a[:,:,0]>200).sum()>500: print('safe to turn off'); break
    time.sleep(2)
else: print('NOT DOWN',a.shape,a.mean())
s0=b.stat(); time.sleep(3); print(s0==b.stat() and 'disk idle' or 'disk busy')
