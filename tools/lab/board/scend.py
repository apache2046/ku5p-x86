"""scend.py <idx> <out.png> <ref.png>: play a replay to its end on the board (x16) and compare the final, static screen with the QEMU reference"""
import sys,time,numpy as np
from PIL import Image
import sc
idx,out,ref=int(sys.argv[1]),sys.argv[2],sys.argv[3]; b=sc.b
if len(sys.argv)>4:
    import run
    run.start('d:\\bwstart.exe',b)
    for _ in range(40):
        time.sleep(1.5)
        if sc.im().shape[:2]==(480,640): break
    time.sleep(3)
    for k,d in (('Space',2),('Space',3),('KeyS',3),('KeyE',3),('KeyO',3)): b.key(k,delay=d)
assert sc.load(idx)
for _ in range(6): b.key('KeyU',delay=0.12)
t0=time.time(); n=0
while time.time()-t0<600 and n<3:
    n=n+1 if sc.state(sc.im())=='finished' else 0; time.sleep(0.7)
print('finished after %.1f s'%(time.time()-t0)); time.sleep(1); b.snap(out)
def q(f): a=np.asarray(Image.open(f).convert('RGB')).astype(int); return np.stack([a[...,0]>>3,a[...,1]>>2,a[...,2]>>3],-1)
A,B=q(ref),q(out); print(A.shape,B.shape); d=(A!=B).any(-1); yy,xx=np.nonzero(d); print(f'{d.sum()} of {d.size} pixels differ'+(f', x {xx.min()}..{xx.max()} y {yy.min()}..{yy.max()}' if d.any() else ''))
w=Image.new('RGB',(1920,480)); w.paste(Image.open(ref).convert('RGB'),(0,0)); w.paste(Image.open(out).convert('RGB'),(640,0)); w.paste(Image.fromarray((d*255).astype(np.uint8)),(1280,0)); w.save('sh.png')
