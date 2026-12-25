#!/usr/bin/env python3
"""opt_hops.py tag [regex of 'loop | start -> end'] [max] - hop by hop list of fully reported paths: arrival inside the cycle, cell, net delay and fan-out"""
import re, sys, os
sys.path.insert(0, os.path.dirname(__file__))
from opt_skew import full
from opt_full import hops, ends
from opt_paths import reg
from opt_loops import loop
tag, rx = sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else '.'; mx = int(sys.argv[3]) if len(sys.argv) > 3 else 3
n = 0; seen = set()
for f in full(tag):
  k = loop(f['src'], f['dst']) + ' | ' + reg(f['src']) + ' -> ' + reg(f['dst'])
  if not re.search(rx, k) or k in seen: continue
  seen.add(k); n += 1
  if n > mx: break
  s, e = ends(f['txt'])
  print('== %s %+.3f L%d logic %.2f net %.2f skew %.3f  %s' % (tag, f['slack'], f['lev'], f['logic'], f['route'], f['skew'], k)); t = 0.0
  for h in hops(f['txt']):
    t += h[1]; nm = re.sub(r'^u_pc_soc/(u_cpu/)?', '', h[4])
    if h[0] == 'net': print('            net %.3f fo %-4d  %s' % (h[1], h[2], nm[-90:]))
    else: print('   %6.3f  %-9s %-14s %.3f  %s' % (t, h[0], h[3], h[1], nm[-90:]))
