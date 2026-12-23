"""guardmem.py <context> <limit GB> <tag to stop> <max s>: stops my build <tag> when the containers of a VM need more memory than the limit; ends when only one container is left"""
import re, sys, time
from ku import *
ctx, lim, tag, mx = sys.argv[1], float(sys.argv[2]), sys.argv[3], float(sys.argv[4]); t0 = time.time(); top = 0; seen2 = False
while time.time() - t0 < mx:
    L = [l for l in sh('docker', '--context', ctx, 'stats', '--no-stream', '--format', '{{.MemUsage}}').split('\n') if 'iB' in l]; g = sum(float(m[1]) * (1 if m[2] == 'G' else 1 / 1024) for m in (re.match(r'([\d.]+)([GM])iB', l) for l in L) if m); top = max(top, g); seen2 |= len(L) > 1
    if g > lim: print(f'{g:.1f} GB:', sh(PY, '-B', S + '/t/stopb.py', tag)); break
    if seen2 and len(L) < 2: print('one build left'); break
    time.sleep(8)
print(f'highest {top:.1f} GB after {time.time() - t0:.0f} s')
