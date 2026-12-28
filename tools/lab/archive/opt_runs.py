#!/usr/bin/env python3
"""opt_runs.py - one line per build log found: clock, directives, WNS/TNS after place / phys_opt / first route pass / route end / final, congestion level, run times"""
import re, os, gzip, glob, sys
B = __import__('os').path.dirname(__import__('os').path.abspath(__file__)) + '/../../../.build'
logs = sorted(glob.glob(B + '/archive/*/vivado_build_ku5p_pc.log*') + glob.glob(B + '/archive/*/*pnr*.log*') + glob.glob(B + '/s2*/vivado_build_ku5p_pc.log'), key=lambda p: [int(x) if x.isdigit() else x for x in re.split(r'(\d+)', p)])
def rd(p): return (gzip.open(p, 'rt', errors='replace') if p.endswith('.gz') else open(p, errors='replace')).read().split('\n')
import time
def tm(l):
  m = re.search(r'>>> (\w+ \w+ +\d+ [\d:]+) \S+ (\d{4})', l)
  return time.mktime(time.strptime(m[1] + ' ' + m[2], '%a %b %d %H:%M:%S %Y')) if m else None
for p in logs:
  L = rd(p); r = dict(div='?', synth='?', place='?'); ph = ''; T = {}
  seq = []; cong = []; inter = []
  for l in L:
    if l.startswith('#'): continue
    m = re.search(r'SOC_CLK_DIV_F=([\d.]+), rate', l);  r['div'] = m[1] if m and l.startswith('>>>') else r['div']
    if l.startswith('>>>'):
      if 'synth_design' in l: r['synth'] = (re.search(r'dir=(\w+)', l) or [0, '?'])[1]; ph = 'synth'; T['synth'] = tm(l)
      if 'opt_design (' in l and 'phys' not in l: ph = 'opt'; T['opt'] = tm(l)
      if 'place_design' in l: r['place'] = (re.search(r'place_design \(?(\w+)', l) or [0, '?'])[1]; ph = 'place'; T['place'] = tm(l)
      m = re.search(r'Post-place WNS=([-+.\d]+)', l)
      if m: r['pp'] = m[1]
      if 'phys_opt_design (Aggr' in l and 'post-place' in l: ph = 'phys'; T['phys'] = tm(l)
      if 'Running route_design' in l: ph = 'route'; T['route'] = tm(l)
      m = re.search(r'Post-route WNS=([-+.\d]+) ns -> round (\d+)', l)
      if m: seq.append(m[1]); ph = 'close'; T.setdefault('close', tm(l))
      m = re.search(r'FINAL POST-ROUTE TIMING: WNS=([-+.\d]+)', l)
      if m: r['final'] = m[1]; T['final'] = tm(l)
    m = re.search(r'WNS=\s*([-.\d]+)\s*\|\s*TNS=\s*([-.\d]+)', l)
    if m:
      if ph == 'phys': r['po'] = (m[1], m[2])
      if ph == 'route':
        inter.append((m[1], m[2]))
        if 'Post Routing' in l or 'Route 35-57' in l: r['rt'] = (m[1], m[2])
    m = re.search(r'Estimated Global/Short routing congestion is level (\d)', l)
    if m: cong.append(m[1])
    m = re.search(r'Post Placement Timing Summary WNS=([-.\d]+)', l)
    if m: r['pp0'] = m[1]
  worst = min(inter, key=lambda x: float(x[0])) if inter else ('?', '?')
  dt = lambda a, b: '%d' % ((T[b] - T[a]) / 60) if T.get(a) and T.get(b) else '-'
  name = p.replace(B + '/', '').replace('/vivado_build_ku5p_pc.log', '').replace('.gz', '')
  print('%-18s div %-5s %-18s %-22s place %-7s physopt %-18s route worst %-20s end %-18s cong %-3s rounds %s final %s | min: synth %s place %s phys %s route %s close %s' % (name[-18:], r['div'], r['synth'], r['place'], r.get('pp', r.get('pp0', '-')), '/'.join(r.get('po', ('-',))), '/'.join(worst), '/'.join(r.get('rt', ('-',))), ','.join(cong) or '-', ' '.join(seq) or '-', r.get('final', '-'),
    dt('synth', 'opt'), dt('place', 'phys'), dt('phys', 'route'), dt('route', 'close') if 'close' in T else dt('route', 'final'), dt('close', 'final')))
