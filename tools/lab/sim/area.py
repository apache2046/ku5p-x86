"""area.py <tag> [<tag2>] [report]: LUT / FF / memory by module of one or two builds (opt_hier.rpt by default)"""
import os, re, sys
from ku import *
A = [a for a in sys.argv[1:] if not a.endswith('.rpt')]; f = next((a for a in sys.argv[1:] if a.endswith('.rpt')), 'opt_hier.rpt')
def load(tag):
    d = {}; path = []; hdr = None
    for l in open(f'{W}/.build/{tag}/fpga/out_pc_soc/{f}'):
        if not l.startswith('|'): continue
        c = l.strip().strip('|').split('|')
        if 'Instance' in c[0]: hdr = [x.strip() for x in c]; continue
        if hdr is None or len(c) != len(hdr): continue
        ind = len(c[0]) - len(c[0].lstrip()); n = c[0].strip(); path = [p for p in path if p[0] < ind] + [(ind, n)]
        d['/'.join(p[1] for p in path[1:]) or 'TOP'] = {h: int(x.strip()) if x.strip().isdigit() else x.strip() for h, x in zip(hdr[2:], c[2:])}
    return d, hdr
D = [load(t) for t in A]; print('columns', D[0][1][2:])
for k in D[0][0]:
    if k.count('/') > 2: continue
    r = [d[0].get(k, {}) for d in D]; v = [(x.get('Total LUTs', 0), x.get('LUTRAMs', 0), x.get('FFs', 0), x.get('RAMB36', 0), x.get('DSP Blocks', x.get('DSPs', 0))) for x in r]
    if max(q[0] for q in v) < 300: continue
    print(f'{k[:62]:62s}', '  '.join(f'{q[0]:7d} lut {q[1]:5d} ram {q[2]:6d} ff {q[3]:3d} b36 {q[4]:3d} dsp' for q in v), f'{v[-1][0] - v[0][0]:+6d}' if len(v) > 1 else '')
