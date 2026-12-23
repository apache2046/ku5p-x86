"""modeboard.py <tag>: run MODECHK.EXE on the board, capture every mode, fetch its log from the disk and verify all pictures exactly"""
import sys,time,os,subprocess,glob
sys.path.insert(0,'../vid'); import run,sc,modever as V
GDI=len(sys.argv)>2; V.TWO=GDI; EXE,LOG=(('d:\\era\\modegdi.exe','MGDI.TXT') if GDI else ('d:\\era\\modechk.exe','MODE.TXT')); b=sc.b; tag=sys.argv[1]; D=f'frames/{tag}_modes'+('g' if GDI else ''); os.makedirs(D,exist_ok=True); [os.remove(f) for f in glob.glob(D+'/m*.png')]
run.start(f'{EXE} 3500 d:\\{LOG}',b); time.sleep(2); t0=time.time(); n=0; idle=0
while time.time()-t0<260 and idle<4:
    f=f'{D}/m{n:03d}.png'
    if b.snap(f):
        n+=1; m,bad,k,s=V.check(f); W=m.split('frame ')[1].split(' ')[0]; idle=idle+1 if (W=='800x600' and bad>200000) else 0
    time.sleep(0.4)
time.sleep(3); env=dict(os.environ,P='8650',MTOOLS_SKIP_CHECK='1'); subprocess.run([sys.executable,'-B','pull.py','img/peek.img'],env=env,capture_output=True); subprocess.run(['mcopy','-n','-o','-i','img/peek.img@@314572800','::/'+LOG,f'{D}/mode.txt'],env=env); os.remove('img/peek.img')
R=V.modes(f'{D}/mode.txt'); best={}
for f in sorted(glob.glob(D+'/m*.png')):
    m,bad,k,s=V.check(f,R)
    if k in R and (k not in best or bad<best[k][0]): best[k]=(bad,m)
for k in sorted(R): print(best.get(k,(None,f'mode {k} {R[k]}: NOT SEEN'))[1])
