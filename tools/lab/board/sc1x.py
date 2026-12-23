"""sc1x.py <index> <tag> <progress> <mapx> <mapy> <seconds> [speed-down presses]: fast-forward a replay, go to 1x at a fixed game time with the camera on the fight, sample FPS"""
import sys,time,subprocess,re,json
import sc
W='/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude'; idx,tag,p0,mx,my,secs=int(sys.argv[1]),sys.argv[2],float(sys.argv[3]),int(sys.argv[4]),int(sys.argv[5]),int(sys.argv[6]); dn=int(sys.argv[7]) if len(sys.argv)>7 else 4
b=sc.b
def click(x,y):
    b.mouse(0,0,reset_corner=True); dx,dy=round(x/2),round(y/2)
    while dx>0 or dy>0: a,c=min(3,max(dx,0)),min(3,max(dy,0)); b.mouse(a,c); dx-=a; dy-=c
    b.mouse(0,0,click=True)
assert sc.load(idx)
for _ in range(6): b.key('KeyU',delay=0.1)
click(mx,my); t0=time.time()
while time.time()-t0<600:
    a=sc.im('run.png'); p=sc.bar(a) if a.shape[:2]==(480,640) else 0
    if p>=p0: break
    time.sleep(0.15)
for _ in range(dn): b.key('KeyD',delay=0.1)
b.snap(f'v1x_{tag}_{idx}_a.png'); R=[]
for k in range(max(1,secs//10)):
    o=subprocess.run(['python3','-B',W+'/tools/ku5_jtag_probe.py','--fps','10'],capture_output=True,text=True).stdout
    f=re.search(r'avg_uniq_fps=([\d.]+)',o); i=re.search(r'IPC=([\d.]+)\s+L1D_miss=([\d.]+)%\s+L2_DDR4=([\d.]+)%\s+TLB_walk=([\d.]+)%\s+UC_hit=([\d.]+)%',o); R.append((float(f[1]),)+tuple(float(i[j]) for j in range(1,6)))
    b.snap(f'v1x_{tag}_{idx}_{k}.png')
json.dump(R,open(f'res1x_{tag}_{idx}.json','w')); print(tag,idx,'fps/ipc/l1d%/ddr%/tlb%/uc%'); [print('  %.2f %.3f %.1f %.1f %.1f %.1f'%r) for r in R]; print('mean fps %.2f'%(sum(r[0] for r in R)/len(R)))
