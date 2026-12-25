"""cpview.py <first clock offset> <clocks>: compact view of ck/h/cptr.txt, one line for each clock in which something changed; addresses as line numbers relative to the first one of their 1 MiB region"""
import re, sys
from ku import *
a, n = int(sys.argv[1]), int(sys.argv[2])
A = 'SCRUB IDLE WBWAIT EVRD EVCAP REFREQ PFREQ REFWR ICP ICP2 ICR ICW'.split(); B = 'SCRUB idle tagw tagc uwr RD2 evrd evwb wbdrain MEMRD inst bginst pfsend'.split()
R = {}
for l in open(S + '/ck/h/cptr.txt'):
    c = int(l.split()[1]); R.setdefault(c, {})[l.split()[2]] = l
c0 = min(R); base = {}
def ln(h):
    v = int(h, 16) >> 5; b = v >> 15; base.setdefault(b, (chr(65 + len(base) % 26), v)); return f'{base[b][0]}{v - base[b][1]:+d}'
last = None
for c in range(c0 + a, c0 + a + n):
    if c not in R or len(R[c]) < 2: continue
    x, y = R[c]['1'], R[c]['2']; g = lambda p, s: re.search(p, s)[1]
    s1 = A[int(g(r'st=(\d+)', x))]; s2 = B[int(g(r'st=(\d+)', y))]
    t = f'{s1:7s}{"pf" if " pf=1" in x else "  "}{"sg" if "sgm=1" in x else "  "}{"nf" if "nof=1" in x else "  "} {ln(g(r"ma=(\w+)", x)) if s1 != "IDLE" else "":8s} sg {g(r"sg v=(\d+)", x)}/{g(r"full=(\d+)", x)} wb {g(r"wb v=(\d)", x)}{g(r"infl=(\d)", x)}'
    e = ('ld ' + ln(g(r'ld req=1 (\w+)', x)) if 'ld req=1' in x else '').ljust(10) + ('st ' + ln(g(r'st req=1 (\w+)', x)) if 'st req=1' in x else '').ljust(10)
    d = re.search(r'd req=(\d) wr=(\d) pf=(\d) (\w+) ack=(\d) miss=(\d)', y); m = re.search(r'mem req=(\d) wr=(\d) (\w+) ca=(\d) rv=(\d)', y)
    u = f'{s2:8s} bg{g(r"bg=(\d)", y)} {g(r"bgv=(\d+)", y)}/{g(r"bgd=(\d+)", y)} pfq {g(r"pfv=(\d+)", y)} hum {g(r"hum=(\d+)", y)} wb{g(r"wb=(\d)", y)}'
    v = (('D' + ('w' if d[2] == '1' else 'p' if d[3] == '1' else 'r') + ' ' + ln(d[4]) + (' ACK' if d[5] == '1' else '') + (' miss' if d[6] == '1' else '')) if d[1] == '1' else '').ljust(18) + ((('WR ' if m[2] == '1' else 'RD ') + ln(m[3]) + (' ca' if m[4] == '1' else '')) if m[1] == '1' else '').ljust(14) + ('DATA' if m[5] == '1' else '')
    k = (t, u, v, e)
    if k != last: print(f'{c - c0:4d} {e}| {t} | {u} | {v}')
    last = k
print(base)
