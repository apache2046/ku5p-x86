"""mk.py <source tree> [out binary]: build the core test bench of a tree (sim/tb_k62); the old binary is removed first, errors are shown"""
import sys, os, shutil, re
from ku import *
R = sys.argv[1]; out = sys.argv[2] if len(sys.argv) > 2 else None
b = R + '/sim/tb_k62'
if os.path.exists(b): os.unlink(b)
t = sh('make', 'build', cwd=R, timeout=1800)
if not os.path.exists(b):
    L = [l for l in t.split('\n') if re.search(r'%Error|%Warning|error:|Error', l)]
    print('BUILD FAILED'); print('\n'.join(x[:260] for x in L[:25]) or t[-3000:]); sys.exit(1)
print('built', b)
if out: shutil.copy2(b, out); print('copied to', out)
