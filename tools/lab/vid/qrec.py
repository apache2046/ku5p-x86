"""qrec.py <qmp socket> <out.npy> <max_s> <decx> <decy> <WxH>: record every distinct picture of a slow-running guest (icount), RGB565, decimated"""
import sys,os,json,socket,time,hashlib,numpy as np
sock,out,mx,dx,dy=sys.argv[1],sys.argv[2],float(sys.argv[3]),int(sys.argv[4]),int(sys.argv[5]); size=tuple(map(int,sys.argv[6].split('x')))[::-1]+(3,)
s=socket.socket(socket.AF_UNIX); s.connect(sock); f=s.makefile('rw'); f.readline()
def q(c,**a):
    f.write(json.dumps({'execute':c,**({'arguments':a} if a else {})})+'\n'); f.flush()
    while True:
        r=json.loads(f.readline())
        if 'return' in r or 'error' in r: return r
q('qmp_capabilities'); P=out+'.ppm'; seen=set(); L=[]; t0=time.time(); gone=0; n=0; rep=0
while time.time()-t0<mx:
    q('screendump',filename=P); d=open(P,'rb').read(); n+=1; h=d.split(b'\n',3); w,hh=map(int,h[1].split())
    if (hh,w,3)!=size or len(h[3])<w*hh*3:
        gone+=1
        if gone>300 and len(L)>50: break
        continue
    gone=0; a=np.frombuffer(h[3],np.uint8,w*hh*3).reshape(hh,w,3)[::dy,::dx]; k=hashlib.md5(a.tobytes()).digest()
    if k in seen: rep+=1; continue
    seen.add(k); L.append((((a[...,0].astype(np.uint16)>>3)<<11)|((a[...,1].astype(np.uint16)>>2)<<5)|(a[...,2]>>3)))
os.path.exists(P) and os.unlink(P); np.save(out,np.array(L)); print(f'{out}: {len(L)} distinct frames, {n} screen dumps ({rep} repeats) in {time.time()-t0:.0f} s')
