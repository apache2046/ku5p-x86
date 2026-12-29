"""screplay.py <index> <tag> [mapx mapy at_fraction]... : play one replay at x16 on the board, log progress bar vs wall time and PMU samples"""
import labpath
import sys,time,subprocess,threading,json,numpy as np
import pmu,sc; from PIL import Image
W=labpath.W
idx,tag=int(sys.argv[1]),sys.argv[2]; views=[(float(sys.argv[i+2]),int(sys.argv[i]),int(sys.argv[i+1])) for i in range(3,len(sys.argv)-2,3)]
b=sc.b; pm=[]; stop=False
def sampler():
    while not stop:
        t=time.time(); o=subprocess.run(['python3','-B',W+'/tools/ku5_jtag_probe.py','--fps','8'],capture_output=True,text=True).stdout
        r=pmu.read(o)
        if r['valid'] and r['fps'] is not None: pm.append((round((t+time.time())/2-t0,1),r['fps'],r['ipc'],r['fki'],r['tlb'],r['uc']))
def click(x,y): # absolute guest position via the top-left corner, small steps
    b.mouse(0,0,reset_corner=True); dx,dy=round(x/2),round(y/2)
    while dx>0 or dy>0: a,c=min(3,dx),min(3,dy); b.mouse(a,c); dx-=a; dy-=c
    b.mouse(0,0,click=True)
assert sc.load(idx); 
for _ in range(6): b.key('KeyU',delay=0.12)
t0=time.time(); th=threading.Thread(target=sampler); th.start(); prog=[]
while time.time()-t0<900:
    a=sc.im('run.png'); t=time.time()-t0
    if a.shape[:2]==(480,640):
        p=sc.bar(a); prog.append((round(t,1),round(p,3)))
        if views and p>=views[0][0]: _,x,y=views.pop(0); click(x,y); 
        if sc.state(a)=='finished': break
    time.sleep(0.6)
stop=True; th.join(); json.dump({'tag':tag,'idx':idx,'total':prog[-1][0],'prog':prog,'pmu':pm},open(f'res_{tag}_{idx}.json','w'))
print(tag,idx,'total %.1f s'%prog[-1][0]); print(' t   fps  ipc  flush/kI tlb% uc%'); [print(' %5.1f %5.2f %.3f %s %s %s'%x) for x in pm]
