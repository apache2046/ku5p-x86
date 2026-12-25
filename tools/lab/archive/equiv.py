#!/usr/bin/env python3
"""equiv.py ref,var[,var...] [--insns N]: deterministic runs (--det), compare retired-PC and committed-store streams"""
import subprocess,sys,os,glob,argparse,concurrent.futures as cf,re
D='/tmp/ku5/ck'
ap=argparse.ArgumentParser(); ap.add_argument('bins'); ap.add_argument('--insns',default='900000'); ap.add_argument('--sc',default=''); ap.add_argument('-j',type=int,default=14)
a=ap.parse_args(); bins=a.bins.split(','); sc=sorted(os.path.basename(f)[:-4] for f in glob.glob(D+'/data/*.ram'))
if a.sc: sc=[s for s in sc if any(s.startswith(x) for x in a.sc.split(','))]
os.makedirs(D+'/h',exist_ok=True)
def run(b,s):
    h=f'{D}/h/{b}_{s}.txt'
    o=subprocess.run([f'{D}/{b}/tb_ckpt','--ram',f'{D}/data/{s}.ram','--regs',f'{D}/data/{s}.regs','--warm','100000','--insns',a.insns,'--det','--hash-log',h],capture_output=True,text=True).stdout
    m=re.search(r'CKPT (\w+) insns=\d+ cyc=\d+ IPC=([\d.]+)',o); L={'P':[],'S':[]}
    for l in open(h): k,i,v=l.split(); L[k].append(v)
    return (b,s),(m[1] if m else 'ERR',float(m[2]) if m else 0,L)
with cf.ThreadPoolExecutor(a.j) as ex: R=dict(f.result() for f in [ex.submit(run,b,s) for s in sc for b in bins])
def cmp(x,y):
    n=min(len(x),len(y))
    for i in range(n):
        if x[i]!=y[i]: return f'DIFF@{i}/{n}'
    return f'same({n})'
bad=0
for s in sc:
    r=R[(bins[0],s)]; l=f'{s:12s} {r[0]} {r[1]:.4f}'
    for b in bins[1:]:
        v=R[(b,s)]; p,q=cmp(r[2]['P'],v[2]['P']),cmp(r[2]['S'],v[2]['S']); bad+=('DIFF' in p)+('DIFF' in q)
        l+=f' | {b}: {v[0]} {v[1]:.4f} ({100*(v[1]/max(r[1],1e-9)-1):+.1f}%) PC {p} ST {q}'
    print(l)
print('ALL EQUAL' if not bad else f'{bad} streams differ')
