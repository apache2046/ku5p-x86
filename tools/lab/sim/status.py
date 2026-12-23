"""status.py [tag]: where do all background jobs stand"""
import sys, os, time, glob
from ku import *
tag = sys.argv[1] if len(sys.argv) > 1 else 's9'
print(time.strftime('%H:%M:%S'), 'load', '%.0f %.0f %.0f' % os.getloadavg(), '|', sh('memory_pressure', '-Q').strip().split('\n')[-1])
L = f'{W}/.build/{tag}/vivado_build_ku5p_pc.log'
print(f'[{tag}]', *[l for l in grep(r'^>>>', L, 140)][-2:], sep='\n   ')
for l in grep(r'WNS=|^\| *(Overall|Setup)|Estimated Timing Summary|ERROR|Post Placement Timing', L, 160)[-3:]: print('   ', l)
for f in sorted(glob.glob(S + '/fz/big_*.log')): print('[fuzz]', os.path.basename(f), tail(f, 1, 150))
for f in sorted(glob.glob(S + '/vid/ref/*')): print('[ref]', os.path.basename(f), os.path.getsize(f), time.strftime('%H:%M', time.localtime(os.path.getmtime(f))), tail(f, 1, 120) if f.endswith('.log') else '')
for p in ps(r'^qemu-system-i386|^/opt/homebrew/bin/qemu-system-i386'): print('[vm]', p[0], p[1], p[2], p[3][:110])
