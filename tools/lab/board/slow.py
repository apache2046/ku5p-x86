"""slow.py <seconds>: histogram of program counters and code segment bases, interrupts per second, photographs before and after"""
import os; os.chdir('/tmp/ku5/board/')
import collections, sys, time
sys.path.insert(0, '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools'); import ku5_jtag_probe as k
from bd import B
b = B(); T = float(sys.argv[1]); b.snap('slow0.png'); t0 = time.time(); j = k.FtdiJtag(); C = collections.Counter(); X = collections.Counter(); n = 0
try:
    while time.time() - t0 < T:
        r = j.user4_xfer(0); C[(r[1] >> 6 << 6, r[2] if len(r) > 2 else 0)] += 1; n += 1
finally: j.close()
print(n, 'samples; tuple of one sample:', [hex(v) if isinstance(v, int) else v for v in r][:12])
for (p, c), v in C.most_common(24): print(f'{p:08x} {c:08x} {100 * v / n:5.1f}%')
b.snap('slow1.png'); print(f'{time.time() - t0:.0f} s')
