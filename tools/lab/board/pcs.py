"""pcs.py <samples>: flush breakdown and a histogram of retired PCs (JTAG samples)"""
import collections, re, subprocess, sys
P = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/'; sys.path.insert(0, P)
o = subprocess.run(['python3', '-B', P + 'ku5_jtag_probe.py', '--fps', '3'], capture_output=True, text=True).stdout; print('\n'.join(l[:330] for l in o.split('\n') if 'FLUSH' in l or 'PMU' in l))
src = '''
import sys, collections
sys.path.insert(0, %r)
import ku5_jtag_probe as k
j = k.FtdiJtag(); C = collections.Counter(); n = %d
try:
    for _ in range(n):
        w = j.user4_xfer(0); C[w[int(sys.argv[1]) if len(sys.argv) > 1 else 5]] += 1; 
finally: j.close()
for a, c in C.most_common(26): print(f'{a:08x} {c}')
''' % (P, int(sys.argv[1]))
print(subprocess.run(['python3', '-B', '-c', src], capture_output=True, text=True).stdout)
