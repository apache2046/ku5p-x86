#!/usr/bin/env python3
"""opt_skew.py tag... - what is left of the period that is neither logic nor routing (skew + setup + uncertainty), for all paths in route_paths.rpt;
   exact skew for the 20 worst paths from route_timing.rpt"""
import re, sys, os, statistics as st, collections
sys.path.insert(0, os.path.dirname(__file__))
from opt_paths import load, PER, mod, B
def rt(tag):
  for p in ('%s/%s/fpga/out_pc_soc/route_timing.rpt' % (B, tag), '%s/archive/%s/route_timing.rpt' % (B, tag)):
    if os.path.exists(p): return p
def full(tag):
  """setup paths clk_soc_raw -> clk_soc_raw of the report: dicts"""
  t = open(rt(tag), errors='replace').read()
  i = t.index('From Clock:  clk_soc_raw\n  To Clock:  clk_soc_raw')
  a = t.index('Max Delay Paths', i); b = t.index('Min Delay Paths', a)
  r = []
  for blk in re.split(r'\n(?=Slack \()', t[a:b])[1:]:
    g = lambda rx: (lambda m: m[1] if m else None)(re.search(rx, blk))
    d = dict(slack=float(g(r'Slack \(\w+\) :\s+(-?[\d.]+)')), src=g(r'Source:\s+(\S+)'), dst=g(r'Destination:\s+(\S+)'),
      delay=float(g(r'Data Path Delay:\s+([\d.]+)')), logic=float(g(r'logic ([\d.]+)ns')), route=float(g(r'route ([\d.]+)ns')),
      lev=int(g(r'Logic Levels:\s+(\d+)')), skew=float(g(r'Clock Path Skew:\s+(-?[\d.]+)')), unc=float(g(r'Clock Uncertainty:\s+(-?[\d.]+)')), txt=blk)
    r.append(d)
  return r
if __name__ == '__main__':
  for tag in sys.argv[1:]:
    P = PER[tag]; D = load(tag); w = D[0][0]
    o = [(P - a[0] - a[2] - a[3]) for a in D]
    def q(v, f): v = sorted(v); return v[min(len(v) - 1, int(f * len(v)))]
    print('%s all %d endpoints: skew+setup+uncertainty mean %.3f, 10%% %.3f, median %.3f, 90%% %.3f, max %.3f ns' % (tag, len(D), st.mean(o), q(o, .1), q(o, .5), q(o, .9), max(o)))
    for lim in (0.05, 0.1, 0.2):
      v = [x for x, a in zip(o, D) if a[0] <= w + lim]
      print('   within %.2f of WNS: %5d endpoints, mean overhead %.3f' % (lim, len(v), st.mean(v)))
    F = full(tag)
    print('   20 worst paths: skew mean %.3f, min %.3f, max %.3f; uncertainty %.3f' % (st.mean(f['skew'] for f in F), min(f['skew'] for f in F), max(f['skew'] for f in F), F[0]['unc']))
    g = collections.defaultdict(list)
    for x, a in zip(o, D): g[(mod(a[4]), mod(a[5]))].append((x, a))
    for k, v in sorted(g.items(), key=lambda z: -len(z[1]))[:14]:
      print('   %-10s -> %-14s %5d endpoints, overhead mean %.3f  (min slack %+.3f)' % (k[0], k[1][-14:], len(v), st.mean(x for x, _ in v), min(a[0] for _, a in v)))
