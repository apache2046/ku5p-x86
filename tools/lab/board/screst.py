"""screst.py: all StarCraft measurements so far: replays at x16 (seconds, mean fps and IPC) and fights at 1x"""
import os, labpath; labpath.cd('board')
import glob, json, statistics as st, time
for f in sorted(glob.glob('res_*_[0-9]*.json'), key=os.path.getmtime):
    d = json.load(open(f)); p = d.get('pmu') or []; print(f"{time.strftime('%d. %H:%M', time.localtime(os.path.getmtime(f)))} x16 {d['tag']:12} replay {d['idx']}  {d['total']:6.1f} s" + (f"  fps {st.mean(x[1] for x in p):.2f} ipc {st.mean(x[2] for x in p):.3f}" if p else ''))
for f in sorted(glob.glob('res1x_*.json'), key=os.path.getmtime):
    R = json.load(open(f)); print(f"{time.strftime('%d. %H:%M', time.localtime(os.path.getmtime(f)))} 1x  {f[6:-5]:16} fps {st.mean(r[0] for r in R):.2f} (lowest {min(r[0] for r in R):.2f})  ipc {st.mean(r[1] for r in R):.3f}  n {len(R)}")
for f in sorted(glob.glob('*mass*.json') + glob.glob('res64/*mass*'), key=os.path.getmtime): print(f, open(f).read()[:200])
