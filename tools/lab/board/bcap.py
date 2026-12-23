"""bcap.py <out.npy> <seconds> <decx> <decy>: capture the board's screen as fast as possible (RGB565, decimated), all frames of the most common size"""
import sys,io,time,urllib.request,numpy as np
from collections import Counter
from PIL import Image
out,T,dx,dy=sys.argv[1],float(sys.argv[2]),int(sys.argv[3]),int(sys.argv[4]); L=[]; t0=time.time(); bad=0
while time.time()-t0<T:
    try: d=urllib.request.urlopen('http://127.0.0.1:8652/screenshot.png',timeout=15).read(); a=np.asarray(Image.open(io.BytesIO(d)).convert('RGB'))
    except Exception: bad+=1; time.sleep(0.2); continue
    L.append((time.time()-t0,a))
c=Counter(a.shape for t,a in L); s=(400,640,3) if c[(400,640,3)]>=50 else c.most_common(1)[0][0]; K=[(t,a[::dy,::dx]) for t,a in L if a.shape==s]
v=np.array([((a[...,0].astype(np.uint16)>>3)<<11)|((a[...,1].astype(np.uint16)>>2)<<5)|(a[...,2]>>3) for t,a in K]); np.save(out,v); np.save(out.replace('.npy','_t.npy'),np.array([t for t,a in K]))
print(f'{out}: {len(L)} captures ({bad} failed) in {T:.0f} s, sizes {dict(c)}; kept {len(K)} of {s}')
