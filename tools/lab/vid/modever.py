"""modever.py <png...>: compare captured frames with the exact MODECHK picture; prints every deviation (geometry and pixels)"""
import sys,numpy as np
from PIL import Image
def expect(w,h,m):
    y,x=np.mgrid[0:h,0:w]; i=((x^y)&127)+1
    b=(y>=32)&(y<48)&(x>=32)&(x<160); i=np.where(b,np.where((m>>np.clip((x-32)>>4,0,31))&1,255,0),i); e=(x==0)|(y==0)|(x==w-1)|(y==h-1); i=np.where(e,255,i)
    c=np.stack([(i&7)*4+1,((i>>3)&7)*4+1,((i>>6)&3)*8+1],-1); c[i==255]=31; c[i==0]=0; return c
def check(f,real=None):
    a=np.asarray(Image.open(f).convert('RGB')).astype(int)>>3; H,W=a.shape[:2]; best=None
    for sx,sy in ((1,1),(1,2),(2,2),(2,1)):
        w,h=W//sx,H//sy
        if w<160 or h<60: continue
        z=a[::sy,::sx]; q=[z[40,32+16*k+8].sum()>45 for k in range(8)]; m=sum(1<<k for k in range(8) if q[k]); rw,rh=(real or {}).get(m,(w,h))
        E=expect(max(rw,w),max(rh,h),m) if (rw,rh)==(w,h) else expect(rw,rh,m); n=min(h,rh); k=min(w,rw); d=(np.abs(z[:n,:k]-E[:n,:k]).max(-1)>0); r=(int(d.sum()),m,(w,h),(rw,rh),(sx,sy),d)
        if best is None or r[0]<best[0]: best=r
    n,m,s,rs,sc,d=best; msg=f'{f.split("/")[-1]}: frame {W}x{H} mode {m} picture {s[0]}x{s[1]}'+('' if s==rs else f' BUT THE MODE IS {rs[0]}x{rs[1]}')+f', wrong pixels {n} of {d.size}'
    if n: yy,xx=np.nonzero(d); msg+=f' (x {xx.min()}..{xx.max()}, y {yy.min()}..{yy.max()})'
    return msg,n,m,s
def modes(log):
    import re; return {int(a):(int(b),int(c)) for a,b,c in re.findall(r'mode (\d+): (\d+) x (\d+) x \d+ pitch',open(log).read())}
if __name__=='__main__':
    A=sys.argv[1:]; R=None
    if A[0].endswith('.txt'): R=modes(A.pop(0))
    for f in A: print(check(f,R)[0])
