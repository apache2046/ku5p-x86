"""sc.py — screen-checked StarCraft control on the board.  sc.py load <index> | sc.py state | sc.py speed <u|d> <n>"""
import sys,time,numpy as np
from PIL import Image
from bd import B
b=B()
def im(f='st.png'):
    b.snap(f); return np.asarray(Image.open(f).convert('RGB')).astype(int)
def yl(a,x0,y0,x1,y1): r=a[y0:y1,x0:x1]; return ((r[...,0]>170)&(r[...,1]>130)&(r[...,2]<110)).mean()
def bl(a,x0,y0,x1,y1): r=a[y0:y1,x0:x1]; return ((r[...,2]>150)&(r[...,2]>r[...,0]+20)).mean()
def bar(a): r=a[380:387,513:619]; return float(((r[...,1]>90)&(r[...,1]>r[...,0]+20)).any(axis=0).sum()/68)
def state(a=None):
    a=im() if a is None else a
    if a.shape[:2]!=(480,640): return 'other'
    if yl(a,517,362,615,376)>0.08:
        sp=(a[409:421,516:538].min(axis=2)>120).mean()          # "Speed:" text is replaced by a centred "Paused" at the end
        return 'finished' if (bar(a)>0.93 and sp<0.02) else 'game'
    if yl(a,58,106,76,119)>0.25: return 'list'
    return 'menu'
def load(idx,tmax=150):
    t=time.time()
    while time.time()-t<tmax:
        s=state()
        if s=='list': break
        if s=='finished': b.key('KeyX',delay=3)
        elif s=='game':
            for _ in range(6): b.key('KeyD',delay=0.15)
            time.sleep(1); b.key('F10',delay=1.5); b.key('KeyE',delay=1.5); b.key('KeyQ',delay=4)
        else: b.key('KeyO',delay=1.0); b.key('KeyR',delay=2.0)
    else: return False
    b.key('Home',delay=0.3)
    for _ in range(idx): b.key('ArrowDown',delay=0.15)
    b.snap('pick.png'); b.key('KeyO',delay=1); t=time.time()
    while time.time()-t<60 and state()!='game': time.sleep(0.3)
    b.key('KeyO',delay=0.4); return True
if __name__=='__main__':
    c=sys.argv[1]
    if c=='state': print(state())
    elif c=='load': print(load(int(sys.argv[2])))
    elif c=='speed':
        for _ in range(int(sys.argv[3])): b.key({'u':'KeyU','d':'KeyD'}[sys.argv[2]],delay=0.15)
