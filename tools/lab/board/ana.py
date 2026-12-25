"""ana.py <res_*.json>...: a StarCraft replay (screplay.py): seconds at every tenth of it, mean frame rate and IPC, frame rate over the progress"""
import json,sys
for f in sys.argv[1:]:
    d=json.load(open(f)); P=d['prog']; m=max(p for _,p in P); tf=next(t for t,p in P if p>=m-1e-6); mk={}
    for t,p in P: mk.setdefault(int(p/m*10+1e-9)*10,t)
    x=[r for r in d['pmu'] if r[0]<tf]; n=len(x)
    print(f"{f}: finished at {tf:.1f}s; wall time at progress% {mk}")
    print('   mean fps %.2f  mean IPC %.3f'%(sum(r[1] for r in x)/n,sum(r[2] for r in x)/n)); print('   t:fps/ipc ',' '.join('%d:%.1f/%.2f'%(r[0],r[1],r[2]) for r in x))
