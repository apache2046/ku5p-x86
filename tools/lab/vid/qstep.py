"""qstep.py <qmp socket> <out.npy> <slice_ms> <max_s> <decx> <decy>: run the guest in short slices, dump the screen after each one, keep every distinct
frame (RGB565, decimated to the native resolution) as the reference for framematch.py. Stops when the picture size changes after the start (= game over)"""
import sys,os,json,socket,time,hashlib,numpy as np
sock,out,sl,mx,dx,dy=sys.argv[1],sys.argv[2],float(sys.argv[3])/1000,float(sys.argv[4]),int(sys.argv[5]),int(sys.argv[6])
s=socket.socket(socket.AF_UNIX); s.connect(sock); f=s.makefile('rw'); f.readline()
def q(c,**a):
    f.write(json.dumps({'execute':c,**({'arguments':a} if a else {})})+'\n'); f.flush()
    while True:
        r=json.loads(f.readline())
        if 'return' in r or 'error' in r: return r
want=tuple(map(int,sys.argv[7].split('x')))[::-1] if len(sys.argv)>7 else None          # WxH: only pictures of this size (Hexen shows a loading screen of 640x480 first)
q('qmp_capabilities'); P=out+'.ppm'; seen=set(); L=[]; t0=time.time(); size=None; gone=0; steps=0
def ppm(p):
    d=open(p,'rb').read(); h=d.split(b'\n',3); w,hh=map(int,h[1].split()); return np.frombuffer(h[3],np.uint8,w*hh*3).reshape(hh,w,3)
q('stop')
try:
    while time.time()-t0<mx:
        q('cont'); time.sleep(sl); q('stop'); q('screendump',filename=P); a=ppm(P); steps+=1
        if size is None:
            if a.shape[:2]==want or want is None and a.shape[1]!=720 and (a.shape[0]==400 or a.shape[0]==200 or a.shape[0]==240 or a.shape[0]==480): size=a.shape          # (720x400 is the DOS prompt)
            else: continue
        if a.shape!=size:
            gone+=1
            if gone>40 and len(L)>50: break
            continue
        gone=0; a=a[::dy,::dx]; h=hashlib.md5(a.tobytes()).digest()
        if h in seen: continue
        seen.add(h); L.append((((a[...,0].astype(np.uint16)>>3)<<11)|((a[...,1].astype(np.uint16)>>2)<<5)|(a[...,2]>>3)))
finally: q('cont'); os.path.exists(P) and os.unlink(P)
np.save(out,np.array(L)); print(f'{out}: {len(L)} distinct frames {L[0].shape if L else None}, {steps} steps, {time.time()-t0:.0f} s')
