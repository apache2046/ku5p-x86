"""suite.py <tag> [diablo] [sc] [mass] [s3]: the board measurements in one go, starting from the desktop (or an open DOS box)"""
import sys,time,subprocess,json,numpy as np
from PIL import Image
import run,sc
b=sc.b; tag=sys.argv[1]; what=sys.argv[2:] or ['diablo','sc','mass','s3']; PY=[sys.executable,'-B']
def desk(mx,mn=0):
    t0=time.time(); time.sleep(mn)
    while time.time()-t0<mx:
        b.snap('w.png'); a=np.asarray(Image.open('w.png').convert('RGB')).astype(int)
        if a.shape[:2]==(600,800) and (np.abs(a-np.array([0,128,128])).max(axis=2)<6).mean()>0.35: return time.time()-t0
        time.sleep(2)
    return None
def shot(f): b.snap('dos_w.png'); a=Image.open('dos_w.png').convert('RGB').crop((135,180,760,490)); a.resize((a.width*2,a.height*2),Image.LANCZOS).save(f)
def dos(): run.start('command',b); time.sleep(2.5)
def leave_dos(): b.type('exit\n',0.03); time.sleep(1.5)
if 's3' in what:
    dos(); b.type(f'd:\\bench\\s3bench.exe > d:\\s3{tag}.txt\n',0.03); print('s3bench desktop back',desk(90,28),flush=True); b.type('cls\n',0.03); b.type(f'more < d:\\s3{tag}.txt\n',0.03); time.sleep(1.5); shot(f'suite_{tag}_s3a.png'); b.key('Space',delay=1.0); shot(f'suite_{tag}_s3b.png'); b.key('Space',delay=0.6); b.key('Space',delay=0.6); leave_dos()
if 'diablo' in what:
    import dosbox; print('diablo started, attempt',dosbox.start_prog(b,'d:\\diablo\\devilutionx.exe --data-dir d:\\diablo --config-dir d:\\dxdemo --save-dir d:\\dxdemo --demo 0 --timedemo'),flush=True); t=desk(1000,60); print('diablo desktop back',t,flush=True)
    dos(); b.type('cls\n',0.03); b.type('type d:\\diablo\\stderr.txt\n',0.03); time.sleep(1.5); shot(f'suite_{tag}_diablo.png'); leave_dos()
if 'sc' in what or 'mass' in what:
    run.start('d:\\bwstart.exe',b); time.sleep(22); b.key('Escape',delay=2); b.key('Space',delay=2)
    b.snap(f'suite_{tag}_menu.png'); b.key('KeyS',delay=3); b.key('KeyE',delay=3); b.key('KeyO',delay=3); b.snap(f'suite_{tag}_ep.png')
    if 'sc' in what:
        for i in (0,6): print(subprocess.run(PY+['screplay.py',str(i),tag],capture_output=True,text=True).stdout.split('\n')[0],flush=True); time.sleep(3)
        b.snap(f'suite_{tag}_after.png'); b.key('KeyX',delay=4); b.key('KeyO',delay=2) if sc.state()=='finished' else None; b.snap(f'suite_{tag}_ep2.png')
print('done',flush=True)
