#!/usr/bin/env python3
"""opt_gone.py tag... - fixed placement: how much the WNS improves when a group of paths is removed and the next one decides (ps), and endpoints left within 0.1 ns of the old WNS"""
import sys, os
sys.path.insert(0, os.path.dirname(__file__))
from opt_paths import load, reg
from opt_loops import loop
from opt_pins import kind
from opt_pkg2 import P
def pkg(a):
  s, e = reg(a[4]), reg(a[5]); l = loop(a[4], a[5]); k = kind(a[5])
  for n, f in P:
    if f(s, e, l, k, a[4], a[5]): return n[0]
  return '-'
L = lambda *p: lambda a, l, g: any(l.startswith(x) for x in p)
G = [('front end A1+A2+A3+B', L('A1', 'A2', 'A3', 'B ')), ('issue I1+I2', L('I1', 'I2')), ('C decode', L('C ')), ('E+E2 AGU/execute', L('E ', 'E2')), ('F FPU', L('F ', 'F2', 'F3')), ('K retire', L('K ')), ('M L2/DDR', L('M ')), ('P1 devices', L('P1')),
     ('package X', lambda a, l, g: g == 'X'), ('X+Y', lambda a, l, g: g in 'XY'), ('X+Y+Z', lambda a, l, g: g in 'XYZ'), ('X+Y+Z + I1+I2', lambda a, l, g: g in 'XYZ' or l[:2] in ('I1', 'I2')), ('X+Y+Z + I + E + C', lambda a, l, g: g in 'XYZ' or l[:2] in ('I1', 'I2', 'E ', 'E2', 'C '))]
T = sys.argv[1:]; D = {t: [(a[0], a, loop(a[4], a[5]), pkg(a)) for a in load(t)] for t in T}
print('%-24s' % 'removed' + ''.join('| %-14s' % t for t in T) + '  (gain of the WNS in ps / endpoints left within 0.1 ns)')
print('%-24s' % 'nothing' + ''.join('| %4d / %5d  ' % (0, sum(x[0] <= D[t][0][0] + 0.1 for x in D[t])) for t in T))
for n, f in G:
  r = []
  for t in T:
    w = D[t][0][0]; q = [x[0] for x in D[t] if not f(x[1], x[2], x[3])]; r.append('| %4d / %5d  ' % (round(1000 * (min(q) - w)), sum(x <= w + 0.1 for x in q)))
  print('%-24s' % n + ''.join(r))
