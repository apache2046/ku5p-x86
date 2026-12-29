"""scmem.py <tag> <replay index> <seconds>: StarCraft replay at x16, share of the time in L1D misses and in L2 misses (DDR4), from the desktop. Each line of the table is the window from the start up to there"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
import pmu, run, sc
b = sc.b; tag, idx, secs = sys.argv[1], int(sys.argv[2]), sys.argv[3]
import scstart
if not scstart.go(): sys.exit('StarCraft does not run')
assert sc.load(idx)
for _ in range(6): b.key('KeyU', delay=0.12)
o = subprocess.run(['python3', '-B', (labpath.W + '/tools/ku5_jtag_probe.py'), '--fps', secs], capture_output=True, text=True).stdout; open(f'scmem_{tag}_{idx}.txt', 'w').write(o)
R = [(float(m[1]), float(m[2]), float(m[3]), float(m[4]), float(m[5])) for m in re.finditer(r'\[t\+\s*(\d+)s\].*?IPC=([\d.]+)\s+L1Dm=\s*([\d.]+)%\s+L2m=\s*([\d.]+)%\s+TLBw=\s*([\d.]+)%', o)]
print('  t   IPC  L1Dm%  L2m%  TLBw%'); print('\n'.join('%4d %5.2f %6.1f %5.1f %5.1f' % r for r in R[::4])); r = pmu.read(o)
print('whole window: IPC %.3f, L1D miss %.1f %%, L2 miss %.1f %%, TLB %.1f %%' % pmu.row(o, 'ipc', 'l1d', 'l2', 'tlb'), r['reason'])
b.snap(f'scmem_{tag}_{idx}.png')
