"""pcxcmp.py <refdir> <testdir>: compare PCX screenshots pixel by pixel (palette applied)"""
import sys,os,numpy as np
from PIL import Image
a,b=sys.argv[1:3]; A={f.lower():f for f in os.listdir(a) if f.lower().endswith('.pcx')}; B={f.lower():f for f in os.listdir(b) if f.lower().endswith('.pcx')}; same=0
for f in sorted(A):
    if f not in B: print(f,'MISSING'); continue
    x=np.asarray(Image.open(f'{a}/{A[f]}').convert('RGB')).astype(int); y=np.asarray(Image.open(f'{b}/{B[f]}').convert('RGB')).astype(int)
    if x.shape!=y.shape: print(f,'SIZE',x.shape,y.shape); continue
    d=np.abs(x-y).max(-1); n=int((d>0).sum()); same+=n==0
    if n: yy,xx=np.nonzero(d); print(f'{f}: {n} of {d.size} pixels differ ({100*n/d.size:.3f}%), largest difference {d.max()}, x {xx.min()}..{xx.max()} y {yy.min()}..{yy.max()}')
print(f'{a} / {b}: {same} of {len(A)} pictures identical')
