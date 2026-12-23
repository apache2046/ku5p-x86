"""dos.py <png> <wait_s> <cmd> [<cmd> ...]: type commands into the open DOS box, wait after each, photograph the text area (found by its black background, x2)"""
import sys,time,numpy as np
from PIL import Image
import sc
b=sc.b
def shot(out):
    b.snap('dos_w.png'); im=Image.open('dos_w.png').convert('RGB'); a=np.asarray(im).max(-1)<8; r=np.nonzero(a[:,:].sum(1)>200)[0]; c=np.nonzero(a[r.min():r.max()+1].sum(0)>40)[0] if len(r) else []
    if len(r) and len(c): im=im.crop((int(c.min()),int(r.min()),int(c.max())+1,int(r.max())+1))
    im.resize((im.width*2,im.height*2),Image.LANCZOS).save(out)
if __name__=='__main__':
    out,w=sys.argv[1],float(sys.argv[2])
    for c in sys.argv[3:]: b.type(c+'\n',0.03); time.sleep(w if c!='cls' else 0.5)
    shot(out)
