"""era_run.py <tag> [max_s]: run D:\\ERA\\RUNALL.BAT in a DOS box on the board, wait for the end, photograph the result table"""
import os, labpath; labpath.cd('board')
import sys,time,numpy as np
from PIL import Image
import run
from bd import B
b=B(); tag=sys.argv[1]; mx=int(sys.argv[2]) if len(sys.argv)>2 else 900
import dosbox
if not dosbox.open_box(b): sys.exit('no DOS box')
tok=dosbox.mark(b,'era'); b.type('del result.txt\n',0.03); time.sleep(0.5); b.type('cls\n',0.03); t0=time.time(); b.type('runall\n',0.03)
last=None; same=0; time.sleep(100)
def box():
    b.snap('era_w.png'); a=np.asarray(Image.open('era_w.png').convert('L')).astype(int); return a[60:560,60:740]
while time.time()-t0<mx:                       # finished when the window has not changed for 75 s (every program prints its own banner line)
    a=box(); 
    if last is not None and a.shape==last.shape and (np.abs(a-last)>60).mean()<0.0005: same+=1
    else: same=0; t1=time.time()
    last=a
    if same>=5: break
    time.sleep(15)
print('batch ended about %.0f s after start'%(t1-t0)); b.type('cls\n',0.03); time.sleep(0.5); b.type('type result.txt\n',0.03); time.sleep(1.5); b.snap(f'era_{tag}.png')
if not dosbox.marked('ERA',tok): sys.exit('OLD RESULT FILE: the commands of this run have not arrived')
from gfile import Guest
r=Guest().read('ERA/RESULT.TXT').decode('latin1').replace('\r',''); open(f'res64/{tag}_era.txt','w').write(r); print(r[-5000:])
