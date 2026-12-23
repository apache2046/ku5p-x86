"""cpview2.py <first clock offset> <clocks>: compact view of ck/h/cptr2.txt; addresses as line numbers relative to the first one of their 1 MiB region"""
import re, sys
from ku import *
a, n = int(sys.argv[1]), int(sys.argv[2]); A = 'SCRUB IDLE WBWAIT EVRD EVCAP REFREQ PFREQ REFWR ICP ICP2 ICR ICW'.split(); R = {}
for l in open(S + '/ck/h/cptr2.txt'): R.setdefault(int(l.split()[1]), {})[l.split()[2]] = l
c0 = min(R); base = {}
def ln(h): v = int(h, 16) >> 5; b = v >> 15; base.setdefault(b, (chr(65 + len(base) % 26), v)); return f'{base[b][0]}{v - base[b][1]:+d}'
last = None; g = lambda p, s: re.search(p, s)[1]
for c in range(c0 + a, c0 + a + n):
    if len(R.get(c, {})) < 2: continue
    x, y = R[c]['1'], R[c]['2']; s1 = A[int(g(r'st=(\d+)', x))]
    t = f'{s1:7s}{"pf" if " pf=1" in x else "  "}{"sg" if "sgm=1" in x else "  "}{"nf" if "nof=1" in x else "  "} {ln(g(r"ma=(\w+)", x)) if s1 != "IDLE" else "":7s} sg {g(r"sg v=(\d+)", x)}/{g(r"full=(\d+)", x)} wb {g(r"wb v=(\d)", x)}{g(r"infl=(\d)", x)}'
    e = ('ld ' + ln(g(r'ld req=1 (\w+)', x)) if 'ld req=1' in x else '').ljust(9) + ('st ' + ln(g(r'st req=1 (\w+)', x)) if 'st req=1' in x else '').ljust(9)
    d = re.search(r'd req=(\d) wr=(\d) pf=(\d) (\w+) ack=(\d) miss=(\d)', y); m = re.search(r'mem req=(\d) wr=(\d) (\w+) ca=(\d)', y); q = re.search(r's3 v=(\d) k=(\d)(\d)(\d)(\d) (\w+) hit=(\d) al=(\d) wdo=(\d) ref=(\d)', y); go = g(r'go=(\d+)', y)
    u = (('D' + ('w' if d[2] == '1' else 'p' if d[3] == '1' else 'r') + ' ' + ln(d[4]) + (' ACK' if d[5] == '1' else '') + (' miss' if d[6] == '1' else '')) if d[1] == '1' else '').ljust(15)
    k = 'D' if go[0] == '1' else 'I' if go[1] == '1' else 'W' if go[2] == '1' else 'P' if go[3] == '1' else ' '
    v = (('rd' if q[2] == '1' else 'touch' if q[3] == '1' else 'wr' if q[4] == '1' else 'pf') + ' ' + ln(q[6]) + (' hit' if q[7] == '1' else ' miss') + (' ALLOC' if q[8] == '1' else '') + (' WRITE' if q[9] == '1' else '') + (' refused' if q[10] == '1' else '') if q[1] == '1' else '').ljust(21)
    w = f'F {g(r"F=(\d+)", y)}{" DATA" if "rdv=1" in y else "     "} pw{g(r"pw=(\d)", y)}{g(r"go=(\d) wb", y)} wb{g(r"wb=(\d) p", y)} p{g(r" p=(\d)", y)} {g(r"pfq=(\d+)", y)} {g(r"hum=(\d+)", y)}'
    z = (('WR ' if m[2] == '1' else 'RD ') + ln(m[3]) + (' ca' if m[4] == '1' else '')) if m[1] == '1' else ''; key = (t, e, u, k, v, w, z)
    if key != last: print(f'{c - c0:4d} {e}| {t} | {u}| {k} | {v}| {w} | {z}')
    last = key
