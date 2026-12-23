"""hist.py <seconds> [bin bits]: histogram of the retired program counters (samples without a retirement left out)"""
import os; os.chdir('/tmp/ku5/board/')
import collections, sys, time
sys.path.insert(0, '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools'); import ku5_jtag_probe as k
T = float(sys.argv[1]); S = int(sys.argv[2]) if len(sys.argv) > 2 else 8; t0 = time.time(); j = k.FtdiJtag(); C = collections.Counter(); n = 0
try:
    while time.time() - t0 < T:
        p = j.user4_xfer(0)[1]
        if p: C[p >> S << S] += 1; n += 1
finally: j.close()
print(n, 'samples'); print('\n'.join(f'{p:08x} {100 * v / n:5.1f}%' for p, v in C.most_common(40)))
R = collections.Counter()
for p, v in C.items(): R['V86 / DOS below 1 MB' if p < 0x110000 else 'user (below 80000000h)' if p < 0x80000000 else 'shared 80000000-BFFFFFFF' if p < 0xc0000000 else 'ring 0 (C0000000 up)'] += v
print({a: f'{100 * v / n:.1f}%' for a, v in R.items()})
