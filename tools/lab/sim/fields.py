"""fields.py <tag> <regex on cell name> [n]: LUT cells grouped by the last fields of the name (indices removed)"""
import collections, re, sys
from ku import *
tag, rx = sys.argv[1], re.compile(sys.argv[2]); n = int(sys.argv[3]) if len(sys.argv) > 3 else 60; G = collections.Counter(); T = 0
for l in open(f'{W}/.build/{tag}/fpga/an/lines.txt'):
    r, f, ln, nm = l.rstrip('\n').split('\t')
    if not (r.startswith('LUT') or r.startswith('RAM') or r.startswith('MUXF')) or not rx.search(nm): continue
    s = nm.split('/')[-1]; s = re.sub(r'(__\d+)$', '', s); s = re.sub(r'_i_\d+(__\d+)?$', '', s); s = re.sub(r'\[\d+\]', '', s); s = re.sub(r'\d+(?=\[)|(?<=_)\d+(?=_|$)', '#', s)
    k = ('MUXF ' if r.startswith('MUXF') else '') + s; G[k] += 1; T += 1
print(T, 'cells')
for k, v in G.most_common(n): print(f'{v:7d}  {k}')
