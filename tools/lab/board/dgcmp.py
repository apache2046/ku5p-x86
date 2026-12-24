"""dgcmp.py <tag> [reference tag]: results of dosgames.py side by side (realtics: smaller is better; fps: larger is better)"""
import os, labpath; labpath.cd('board')
import re, sys
def rd(t):
    x = open(f'res64/{t}_dg.txt', errors='replace').read(); D = {}; g = ''
    for l in x.split('\n'):
        m = re.search(r'=====\s*(\w+)', l) or re.match(r'(DOOM|HERETIC|HEXEN|STRIFE|QUAKE)', l)
        if m: g = m[1].upper()
        m = re.search(r'timed (\d+) gametics in (\d+) realtics', l)
        if m: D.setdefault(g, []).append(('fps', round(int(m[1]) * 35 / int(m[2]), 1), int(m[2])))
        m = re.search(r'(\d+) frames\s+([\d.]+) seconds\s+([\d.]+) fps', l)
        if m: D.setdefault('QUAKE', []).append(('fps', float(m[3]), None))
    return D
a = rd(sys.argv[1]); r = rd(sys.argv[2]) if len(sys.argv) > 2 else {}
for g, L in a.items():
    R = r.get(g, []); print(f'{g:8}', ' / '.join(f'{x[1]}' + (f' ({x[2]})' if x[2] else '') for x in L), '   before', ' / '.join(f'{x[1]}' + (f' ({x[2]})' if x[2] else '') for x in R), '  ', ' '.join(f'{100 * (x[1] / y[1] - 1):+.1f}%' for x, y in zip(L, R)))
