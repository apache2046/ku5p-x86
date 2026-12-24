"""scq.py — the board's StarCraft control (sc.py) driving a QEMU guest instead: scq.py <guest> replay <idx> <out.png> [start]"""
import labpath
import sys,time,os
sys.path.insert(0,(labpath.LAB + '/qemu')); from qctl import Q
import numpy as np, io, contextlib
from PIL import Image
import sc
class QB:
    M={'Home':'home','ArrowDown':'down','F10':'f10','Enter':'ret','Space':'spc','Escape':'esc'}
    def __init__(s,g): s.g=g
    def q(s): return Q(f'/tmp/q_{s.g}.sock')
    def key(s,*k,delay=0.3,hold=0.05): q=s.q(); q.key(*[s.M.get(x,x[3:].lower() if x.startswith('Key') else x) for x in k]); q.f.close(); q.s.close(); time.sleep(delay)
    def snap(s,f):
        q=s.q()
        with contextlib.redirect_stdout(io.StringIO()): q.snap(os.path.abspath(f))
        q.f.close(); q.s.close(); return 1
if __name__=='__main__':
    g,cmd,idx,out=sys.argv[1],sys.argv[2],int(sys.argv[3]),sys.argv[4]; b=QB(g); sc.b=b; _im=sc.im; sc.im=lambda f='stq.png': _im(f)
    if len(sys.argv)>5:
        q=b.q(); q.key('esc',delay=1); q.key('ctrl','esc',delay=1.5); q.key('r',delay=2.5); q.type('d:\\bwstart.exe\n'); q.f.close(); q.s.close(); del q
        for _ in range(60):
            time.sleep(2)
            if sc.im().shape[:2]==(480,640): break
        print('640x480 after start',sc.im().shape,flush=True); time.sleep(4)
        for k,d in (('spc',3),('spc',4),('s',4),('e',4),('o',4)): b.key(k,delay=d); b.snap(f'stq_{k}.png')
    print('load',sc.load(idx),flush=True)
    for _ in range(6): b.key('KeyU',delay=0.15)
    t0=time.time(); n=0
    while time.time()-t0<2400:
        a=sc.im()
        if sc.state(a)=='finished': n+=1
        else: n=0
        if n>=3: break
        time.sleep(1.5)
    b.snap(out); print('finished after %.0f s'%(time.time()-t0),sc.state(sc.im()))
