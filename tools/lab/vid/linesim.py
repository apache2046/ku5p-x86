"""linesim.py: the lines of GDICHK (seed 12345, 1500 operations) again: which of them differ between a software line (GDI's DIB engine) and a Bresenham line of the
S3 when only (a) the direction at an exact tie and (b) the slope of a line clipped at the left edge are different? Compared with the number the board reports"""
import itertools, sys
rs = 12345; W, H, KINDS = 800, 560, 17
def R(n):
    global rs; rs = (rs * 1664525 + 1013904223) & 0xffffffff; return (rs >> 10) % n
for _ in range(800): R(1)
def line(x0, y0, x1, y1, tie):          # tie: step at an exact tie?
    dx, dy = abs(x1 - x0), abs(y1 - y0); sx, sy = (1 if x1 > x0 else -1), 1; M, m = max(dx, dy), min(dx, dy); e = 2 * m - M; x, y = x0, y0; P = []; t = False
    for _ in range(M):                   # (the end point is left out)
        P.append((x, y)); s = e > 0 or (e == 0 and tie); t |= e == 0
        if dx >= dy: x += sx; y += sy if s else 0
        else: y += sy; x += sx if s else 0
        e += 2 * (m - M) if s else 2 * m
    return P, t
L = []
for i in range(1500):
    k = R(KINDS); z = R(10000); big = R(4) == 0; ww = 1 + R(200 if big else 60); hh = 1 + R(100 if big else 40); x = R(W - ww - 20); y = R(H - hh - 12); sx = R(256 - ww if 256 - ww > 0 else 1); sy = R(256 - hh)
    if k == 13: L.append((x, y, ww, hh, z, x + ww - z % (2 * ww), y + hh))
print(len(L), 'lines (the board counted 91); 26,87 140x8 z 1568 there:', (26, 87, 140, 8, 1568) in [l[:5] for l in L], '; 251,5:', (251, 5, 57, 32, 6243) in [l[:5] for l in L], '; 544,47:', (544, 47, 9, 30, 1364) in [l[:5] for l in L])
def cls(l): dx, dy = l[5] - l[0], l[6] - l[1]; return (abs(dx) >= abs(dy), dx > 0)
clip = [l for l in L if l[5] < 0]; print('lines that leave the screen on the left:', len(clip))
def win(l): x, y, w, h = l[:4]; return max(0, x - 12), max(0, y - 4), min(W, x + w + 32), min(H, y + h + 16)
def differ(l, hw):
    a, b, c, d = win(l); s = {p for p in hw if a <= p[0] < c and b <= p[1] < d}; o = {}
    for tie in (False, True): q = {p for p in line(l[0], l[1], l[5], l[6], tie)[0] if a <= p[0] < c and b <= p[1] < d and p[0] >= 0}; o[tie] = s != q
    return o
T = {}
for l in L:
    if l in clip: continue
    for hwtie in (False, True): T.setdefault(cls(l), []).append((hwtie, differ(l, line(l[0], l[1], l[5], l[6], hwtie)[0])))
n = {c: sum(1 for h, o in v if h and o[False]) for c, v in T.items()}; print('lines with a tie in the window that shows, by (x major, x+):', n)
c = 0
for l in clip:
    x0, y0, x1, y1 = l[0], l[1], l[5], l[6]; t = x0 / (x0 - x1); yc = round(y0 + t * (y1 - y0)); o = differ(l, line(x0, y0, 0, yc, True)[0] + [(0, yc)]); c += o[False] and o[True]; print('  clipped:', l, 'to 0,', yc, 'differs', o)
print('sum for the classes:', {tuple(s): sum(n[k] for k in s) + c for r in range(5) for s in itertools.combinations(n, r)})
