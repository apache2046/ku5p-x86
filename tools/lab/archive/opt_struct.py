#!/usr/bin/env python3
"""opt_struct.py tag... - for every loop: distance of its worst endpoint from the WNS and endpoints within 0.1 ns in each build; sorted by the LARGEST distance over the builds (small = comes back in every build)"""
import sys, os, collections
sys.path.insert(0, os.path.dirname(__file__))
from opt_paths import load
from opt_loops import loop
T = sys.argv[1:]; B = collections.defaultdict(dict); end = {}
for t in T:
  D = load(t); w = D[0][0]; end[t] = D[-1][0] - w; g = collections.defaultdict(list)
  for a in D: g[loop(a[4], a[5])].append(a)
  for k, v in g.items(): B[k][t] = (min(x[0] for x in v) - w, sum(x[0] <= w + 0.1 for x in v), sum(x[1] for x in v[:50]) / len(v[:50]), sum(x[2] for x in v[:50]) / len(v[:50]), sum(x[3] for x in v[:50]) / len(v[:50]))
print('list ends behind the WNS at:', ' '.join('%s %.2f' % (t, end[t]) for t in T))
R = sorted(B.items(), key=lambda x: max(x[1][t][0] if t in x[1] else end[t] for t in T))
for k, v in R:
  print('%-46s worst case %.3f | ' % (k[:46], max(v[t][0] if t in v else end[t] for t in T)) + ' | '.join('%.3f /%4d' % v[t][:2] if t in v else '  -   /   0' for t in T))
