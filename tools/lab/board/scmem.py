"""scmem.py <tag> <replay index> <seconds>: StarCraft replay at x16, share of the time in L1D misses and in L2 misses (DDR4) every second, from the desktop"""
import os; os.chdir('/tmp/ku5/board/')
import re, subprocess, sys, time
import run, sc
b = sc.b; tag, idx, secs = sys.argv[1], int(sys.argv[2]), sys.argv[3]
import scstart
if not scstart.go(): sys.exit('StarCraft does not run')
assert sc.load(idx)
for _ in range(6): b.key('KeyU', delay=0.12)
o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--fps', secs], capture_output=True, text=True).stdout; open(f'scmem_{tag}_{idx}.txt', 'w').write(o)
R = [(float(m[1]), float(m[2]), float(m[3]), float(m[4]), float(m[5])) for m in re.finditer(r'\[t\+\s*(\d+)s\].*?IPC=([\d.]+)\s+L1Dm=\s*([\d.]+)%\s+L2m=\s*([\d.]+)%\s+TLBw=\s*([\d.]+)%', o)]
print('  t   IPC  L1Dm%  L2m%  TLBw%'); print('\n'.join('%4d %5.2f %6.1f %5.1f %5.1f' % r for r in R[::4])); n = len(R)
if n: print('mean: IPC %.3f, L1D miss %.1f %%, L2 miss %.1f %%, TLB %.1f %%' % tuple(sum(r[k] for r in R) / n for k in (1, 2, 3, 4)))
b.snap(f'scmem_{tag}_{idx}.png')
