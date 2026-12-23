"""down.py: close the DOS box and shut Windows down cleanly; wait for the 'safe to turn off' screen"""
import os; os.chdir('/tmp/ku5/board/')
import sc,time
from PIL import Image
import numpy as np
b=sc.b; b.type('exit\n',0.03); time.sleep(1.5); b.key('ControlLeft','Escape',delay=1.0); b.key('KeyU',delay=2.0); b.key('Enter',delay=8)
for _ in range(20):
    b.snap('sd2.png'); a=np.asarray(Image.open('sd2.png').convert('RGB')).astype(int)
    if a.shape[:2]==(400,640) and a.mean()<8 and (a[:,:,0]>200).sum()>500: print('safe to turn off'); break
    time.sleep(2)
else: print('NOT DOWN',a.shape,a.mean())
s0=b.stat(); time.sleep(3); print(s0==b.stat() and 'disk idle' or 'disk busy')
