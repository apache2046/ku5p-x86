"""watch.py <dir> <count> <gap_s>: photograph the running program at regular intervals and build a contact sheet (picture check before any FPS counts)"""
import sys,time,os
from PIL import Image
import sc
d,n,gap=sys.argv[1],int(sys.argv[2]),float(sys.argv[3]); os.makedirs(d,exist_ok=True); F=[]
for k in range(n):
    f=f'{d}/f{k:03d}.png'
    if sc.b.snap(f): F.append(f)
    time.sleep(gap)
w,h=480,360; cols=3; rows=(len(F)+cols-1)//cols; s=Image.new('RGB',(cols*w,max(1,rows)*h))
for i,f in enumerate(F):
    a=Image.open(f).convert('RGB'); s.paste(a.resize((w,h),Image.LANCZOS),((i%cols)*w,(i//cols)*h)); print(f,a.size)
s.save(d+'/sheet.png')
