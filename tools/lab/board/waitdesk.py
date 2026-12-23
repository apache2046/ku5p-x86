"""waitdesk.py <max_s> : poll screenshots until the 800x600 desktop is back, print the elapsed seconds since t0"""
import sys,time,io,numpy as np; from PIL import Image; from bd import B
b=B(); t0=int(open('t0').read())
while time.time()-t0<float(sys.argv[1]):
    r=b.snap('w.png')
    if not r: time.sleep(1); continue
    a=np.asarray(Image.open('w.png').convert('RGB')).astype(int)
    if (np.abs(a-np.array([0,128,128])).max(axis=2)<6).mean()>0.5: print('desktop back after %.0f s'%(time.time()-t0)); break
    time.sleep(1.5)
else: print('timeout', r)
