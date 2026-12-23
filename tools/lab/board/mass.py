"""mass.py <tag> [windows] [--nav | --restart]: 200v200 battle, FPS/PMU in 5 s windows from the first battle frame.
   --nav: from the episode screen;  --restart: from inside the running battle (F10, End Mission, Restart);  default: map already selected"""
import sys,time,subprocess,re,json
import sc
b=sc.b; W='/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude'; tag=sys.argv[1]; n=int(sys.argv[2]) if len(sys.argv)>2 and sys.argv[2].isdigit() else 8
def mean(f='mass_wait.png'): a=sc.im(f); return a.mean(), a
def yl(a): r=a[250:480,0:130]; return ((r[...,1]>150)&(r[...,2]<90)).mean()      # green/yellow unit dots on the minimap
if '--restart' in sys.argv: b.key('F10',delay=1.2); b.key('KeyE',delay=1.2); b.key('KeyR',delay=1.2); b.key('KeyR',delay=0.3)
else:
    if '--nav' in sys.argv: b.key('KeyU',delay=3); b.key('ArrowUp',delay=0.4); b.key('ArrowUp',delay=0.4); b.key('KeyO',delay=2); b.key('End',delay=1); b.snap('mass_pick.png')
    b.key('KeyO',delay=0.3)
t0=time.time(); dark=False; sent=0
while time.time()-t0<90:                       # briefing (press S) -> black -> battle with coloured minimap dots
    m,a=mean()
    if m<4: dark=True
    elif a.shape[:2]==(480,640) and yl(a)>0.004 and a[360:480,520:630].mean()<60 and dark: break
    elif time.time()-sent>2.5: b.key('KeyS',delay=0.1); sent=time.time()
    time.sleep(0.15)
b.snap(f'mass_{tag}_start.png'); print('battle after %.1f s'%(time.time()-t0)); R=[]; t1=time.time()
for k in range(n):
    o=subprocess.run(['python3','-B',W+'/tools/ku5_jtag_probe.py','--fps','5'],capture_output=True,text=True).stdout
    f=re.search(r'avg_uniq_fps=([\d.]+)',o); i=re.search(r'IPC=([\d.]+)\s+L1D_miss=([\d.]+)%\s+L2_DDR4=([\d.]+)%\s+TLB_walk=([\d.]+)%\s+UC_hit=([\d.]+)%',o)
    R.append((round(time.time()-t1,1),float(f[1]))+tuple(float(i[j]) for j in range(1,6))); b.snap(f'mass_{tag}_{k}.png')
json.dump(R,open(f'mass_{tag}.json','w')); print('t_end fps ipc l1d% ddr% tlb% uc%'); [print('  %5.1f %6.2f %.3f %.1f %.1f %.1f %.1f'%r) for r in R]; print('mean of first 4 windows %.2f fps, all %.2f'%(sum(r[1] for r in R[:4])/4,sum(r[1] for r in R)/len(R)))
