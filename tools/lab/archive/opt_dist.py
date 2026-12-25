#!/usr/bin/env python3
"""opt_dist.py tag... - per loop, over the fully reported paths: largest fan-out, longest single net, distance start -> end and way travelled (slice columns / rows)"""
import re, sys, os, collections, statistics as st
sys.path.insert(0, os.path.dirname(__file__))
from opt_skew import full
from opt_full import hops
from opt_loops import loop
COL = {0: 5.5, 1: 15.0, 2: 26.0, 3: 37.5, 4: 47, 5: 63, 6: 74, 7: 86, 8: 97.5, 9: 104}
def pos(l):
  m = re.match(r'(\w+?)_X(\d+)Y(\d+)', l or '')
  if not m: return None
  k, x, y = m[1], int(m[2]), int(m[3])
  return (x, y) if k == 'SLICE' else (COL[x], y * 5 + 2) if k == 'RAMB36' else (COL[x], y * 2.5 + 1) if k == 'RAMB18' else None
G = collections.defaultdict(list)
for t in sys.argv[1:]:
  for f in full(t):
    p = [q for q in (pos(h[3]) for h in hops(f['txt']) if h[0] != 'net') if q]; n = [(h[1], h[2]) for h in hops(f['txt']) if h[0] == 'net']
    if len(p) < 2 or not n: continue
    G[loop(f['src'], f['dst'])].append((max(x[1] for x in n), max(x[0] for x in n), abs(p[0][0] - p[-1][0]), abs(p[0][1] - p[-1][1]), sum(abs(a[0] - b[0]) for a, b in zip(p, p[1:])), sum(abs(a[1] - b[1]) for a, b in zip(p, p[1:])), t))
for k, v in sorted(G.items(), key=lambda x: -len(x[1])):
  if len(v) < 2: continue
  m = [st.median(x[i] for x in v) for i in range(6)]
  print('%-44s n%-3d builds %d | largest fan-out %3.0f | longest net %.2f ns | direct x%.0f y%.0f | travelled x%.0f y%.0f' % (k[:44], len(v), len(set(x[6] for x in v)), *m))
