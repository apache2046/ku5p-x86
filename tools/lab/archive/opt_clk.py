#!/usr/bin/env python3
"""opt_clk.py tag... - clock tree of clk_soc: root, arrival at launch (max) and capture (min) by position, skew by direction"""
import re, sys, os, collections, statistics as st
sys.path.insert(0, os.path.dirname(__file__))
from opt_skew import rt
from opt_paths import B
def blocks(t):
  return re.split(r'\n(?=Slack)', t)[1:]
RX = re.compile(r'^\s+((?:SLICE|RAMB36|RAMB18|URAM288|DSP48E2)_X\d+Y\d+)\s+(\w+)\s+[rf]\s+(\S+)', re.M)
def pos(loc, col):
  k, x, y = re.match(r'(\w+?)_X(\d+)Y(\d+)', loc).groups(); x, y = int(x), int(y)
  if k == 'SLICE': return x, y
  if k == 'RAMB36': return col.get(x), y * 5 + 2
  if k == 'RAMB18': return col.get(x), y * 2.5 + 1
  return None, (y * 3.75 if k == 'URAM288' else y * 2.5)
def columns(ts):
  """slice column next to each block RAM column, from the shortest nets"""
  d = collections.defaultdict(list)
  for t in ts:
    for b in blocks(t):
      pts = re.findall(r'^\s+((?:SLICE|RAMB36|RAMB18)_X\d+Y\d+)\s', b, re.M)
      for a, c in zip(pts, pts[1:]):
        for u, v in ((a, c), (c, a)):
          m = re.match(r'RAMB\d+_X(\d+)Y(\d+)', u); n = re.match(r'SLICE_X(\d+)Y(\d+)', v)
          if m and n: d[int(m[1])].append(int(n[1]))
  return {k: st.median(v) for k, v in d.items()}
tags = sys.argv[1:]; T = {t: open(rt(t), errors='replace').read() for t in tags}
col = columns(T.values()); print('block RAM column -> slice column (median of the neighbours in paths):', {k: col[k] for k in sorted(col)})
for t in tags:
  tx = T[t]; root = collections.Counter(re.findall(r'^\s+(X\dY\d) \(CLOCK_ROOT\)\s+net \(fo=7\d+, routed\)', tx, re.M))
  late = collections.defaultdict(list); early = collections.defaultdict(list); sk = collections.defaultdict(list)
  for b in blocks(tx):
    if 'Path Group:             clk_soc_raw' not in b or 'Path Type:              Setup' not in b: continue
    s = re.search(r'Source:\s+(\S+)', b); 
    m1 = re.search(r'Clock Net Delay \(Source\):\s+([\d.]+)ns', b); m2 = re.search(r'Clock Net Delay \(Destination\):\s+([\d.]+)ns', b)
    if not (m1 and m2): continue
    sec = b.split('-------------------------------------------------------------------    -------------------')
    if len(sec) < 3: continue
    a = RX.findall(sec[1]); c = RX.findall(sec[2])
    if not a or not c: continue
    p, q = pos(a[-1][0], col), pos(c[-1][0], col)
    if p[0] is None or q[0] is None: continue
    late[(int(p[0]) // 15, int(p[1]) // 60)].append(float(m1[1])); early[(int(q[0]) // 15, int(q[1]) // 60)].append(float(m2[1]))
    k = float(re.search(r'Clock Path Skew:\s+(-?[\d.]+)', b)[1]); sk[(int(p[0]) // 38, int(q[0]) // 38)].append(k)
  print('%s root %s' % (t, dict(root)))
  print('  latest arrival at the start register, by slice column (15 wide) and clock region row:')
  for y in (3, 2, 1, 0): print('   Y%d ' % y + ' '.join('%5s' % ('%.2f' % max(late[(x, y)]) if late.get((x, y)) else '.') for x in range(8)))
  print('  earliest arrival at the end register:')
  for y in (3, 2, 1, 0): print('   Y%d ' % y + ' '.join('%5s' % ('%.2f' % min(early[(x, y)]) if early.get((x, y)) else '.') for x in range(8)))
  print('  skew by thirds of the width (from -> to):', ', '.join('%d->%d %.2f (%d)' % (k[0], k[1], st.mean(v), len(v)) for k, v in sorted(sk.items())))
