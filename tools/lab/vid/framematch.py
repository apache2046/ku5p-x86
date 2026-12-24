"""framematch.py <ref.npy> <board.npy> [window]: every captured board frame against the complete set of reference frames.
exact = identical to one reference frame; spliced = every row identical to the row of a reference frame inside the window (tearing);
mixed = every pixel equal to that pixel of some reference frame inside the window (screen memory being redrawn); the rest is listed"""
import sys,numpy as np
R=np.load(sys.argv[1],mmap_mode='r'); B=np.load(sys.argv[2]); W=int(sys.argv[3]) if len(sys.argv)>3 else 10; N,h,w=R.shape
if B.shape[1:]!=(h,w): sys.exit(f'size differs: {R.shape} {B.shape}')
rng=np.random.default_rng(1); ys=rng.integers(0,h,3000); xs=rng.integers(0,w,3000); RS=np.array(R[:,ys,xs]); cnt=dict(exact=0,spliced=0,mixed=0,other=0); bad=[]; last=-1; ks=[]
seen=set()
for i,b in enumerate(B):
    key=b.tobytes()
    if key in seen: continue
    seen.add(key); s=(RS==b[ys,xs]).sum(1); c=np.argsort(-s)[:12]; e=[(int((np.asarray(R[k])==b).sum()),int(k)) for k in c]; n,k=max(e); ks.append(k)
    if n==h*w: cnt['exact']+=1; continue
    lo,hi=max(0,k-W),min(N,k+W+1); Q=np.asarray(R[lo:hi]); eq=Q==b; rows=eq.all(2).any(0)
    if rows.all(): cnt['spliced']+=1; continue
    px=int((~eq.any(0)).sum())
    if px==0: cnt['mixed']+=1; continue
    cnt['other']+=1; bad.append((px,i,k,int((~rows).sum())))
print(f'{len(seen)} distinct board frames against {N} reference frames ({w}x{h}): '+', '.join(f'{a} {b}' for a,b in cnt.items())+f'; reference index range {min(ks)}..{max(ks)}')
for px,i,k,r in sorted(bad,reverse=True)[:12]: print(f'  frame {i}: best reference {k}, {px} unexplained pixels ({100*px/(h*w):.2f}%), {r} rows not identical to one reference row')
