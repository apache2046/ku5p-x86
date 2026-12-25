#!/usr/bin/env python3
"""
Generator of rtl/x87_trans_rom.sv: tables, polynomials and microprograms of the transcendental unit (rtl/x87_trans.sv).

  python3 tools/x87_trans_gen.py [--lat 5] [--write | --compare] [--check N] [--list PROGRAM]

    --write      write rtl/x87_trans_rom.sv (without it: only report)
    --compare    is rtl/x87_trans_rom.sv what this script writes? (exit code 1: no)
    --lat 4|5    clocks from the operand registers of the multiplier to the next operand registers; 5: with the output registers of the DSP blocks,
                 4: without them (one adder of 130 bits directly behind the DSP blocks). The RTL takes the number from the generated package.
    --check N    N random operands per instruction through the bit exact model of the unit in this file, against exact values (exit code 1: more than 0.01 ulp)
    --list NAME  the schedule of one microprogram

Everything is integer or Decimal arithmetic with 90 digits and more; no floating point value goes into a table. The same script gives the same file.

The unit is one pipelined multiplier, 79 x 86 bits, signed, with an adder behind it: S = Y + A * B, one operation a clock. Numbers are fixed point, 86 bits, 84 of
them behind the point ("Q84": -2 <= v < 2); A takes 78 fraction bits and must be below 1 in magnitude. Two ROMs of 2048 x 86 bits feed B and Y (constants, tables),
a register file of 32 x 86 bits holds intermediate results. The microprogram says for every clock what each part does; "S" of an operation started in clock t is
there in clock t + LAT and can be an operand of the next one in the same clock.

The mathematics (M: mantissa of the operand, 1/2 <= m = M / 2^64 < 1, e: exponent, |x| = m * 2^(e + 1)):

  sin, cos     x * 2/pi = quadrants + f, |f| <= 1/2, from M (64 bits) times a window of 2/pi of 150 bits that depends on e (Payne-Hanek). f is exact to 2^-84;
               for its relative precision (x near a multiple of pi/2) the product is formed again with the window moved by the number of leading zeros of f.
               sin = f * S(f^2), cos = C(f^2), 9 coefficients each. Both are always computed: FSINCOS and FPTAN find the second one ready.
  2^a - 1      a = i/256 + d; 2^(i/256) from a table, (2^d - 1)/d with 6 coefficients; a below 1/512: no table value, the mantissa of a itself as factor.
  log2(x)      j: the first 8 bits of the mantissa (rounded), r[j] = 1/mantissa to 12 bits: z = 1 - mantissa * r[j] is exact; log2(r[j]) from a table,
               log2(1 - z)/z with 8 coefficients. x near 1: only the last factor, normalised, so that the result keeps its relative precision.
  atan(y/x)    quotient q <= 1 by Goldschmidt's division (table of 512 reciprocals, three steps); q = i/128 + d; atan(i/128) and the 8 coefficients around it from
               tables; quadrant with the constant of the last sum.
"""
import argparse
import math
import os
import random
import re
import sys
from decimal import Decimal as D
from decimal import getcontext
from fractions import Fraction as Fr

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
getcontext().prec = 110
P = 320                                    # fraction bits of the elementary functions below
ONE = 1 << P


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# elementary functions, fixed point, integers only; results within a few units of 2^-318
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
def mul(a, b): return a * b >> P
def div(a, b): return (a << P) // b


def _pi():
    def at(n):                             # atan(1/n)
        s = t = (ONE << 32) // n; k = 1; sg = -1
        while t: t //= n * n; k += 2; s += sg * (t // k); sg = -sg
        return s
    return 4 * (4 * at(5) - at(239)) >> 32


def _ln2():
    s, k = 0, 1
    while True:
        t = (ONE << 64) // (k << k)
        if not t: return s >> 64
        s += t; k += 1


PI, LN2 = _pi(), _ln2()


def exp(x):
    q = P + 64; y = x << 64 >> 40; s = t = 1 << q; k = 1
    while t: t = (t * y >> q) // k if y >= 0 else -((t * -y >> q) // k); s += t; k += 1
    for _ in range(40): s = s * s >> q
    return s >> 64


def ln(x):
    n = x.bit_length() - 1 - P; m = x << 40 >> n if n >= 0 else x << 40 - n; q = P + 40
    for _ in range(24): m = math.isqrt(m << q)
    z = ((m - (1 << q)) << q) // (m + (1 << q)); z2 = z * z >> q; s = t = z; k = 1
    while t: t = t * z2 >> q; k += 2; s += t // k
    return ((2 * s << 24) >> 40) + n * LN2


def sincos(x):
    x %= 2 * PI; q = P + 64; y = x << 64 >> 12; y2 = y * y >> q; s = t = y; k = 1
    while t: t = -(t * y2 >> q) // ((k + 1) * (k + 2)); k += 2; s += t
    c = t = 1 << q; k = 0
    while t: t = -(t * y2 >> q) // ((k + 1) * (k + 2)); k += 2; c += t
    for _ in range(12): s, c = 2 * s * c >> q, (c * c - s * s) >> q
    return s >> 64, c >> 64


def atan(x):
    if x < 0: return -atan(-x)
    if x > ONE: return PI // 2 - atan(div(ONE, x))
    n = 0; q = P + 64; y = x << 64; one = 1 << q
    while y > one >> 6: y = (y << q) // (one + math.isqrt((one + (y * y >> q)) << q)); n += 1
    y2 = y * y >> q; s = t = y; k = 1
    while t: t = -(t * y2 >> q); k += 2; s += t // k
    return s << n >> 64


def dec(x): return D(x) / D(ONE)
def fx(d): return int(D(d) * ONE)


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# polynomials: Remez exchange. fit(f, c0, n, a, b): c0 + x * (n more coefficients) for f on [a, b]; c0 is not touched (exact for operands near 0)
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
def horner(c, x):
    r = D(0)
    for v in reversed(c): r = r * x + v
    return r


def solve(A, y):
    n = len(y); M = [list(r) + [v] for r, v in zip(A, y)]
    for i in range(n):
        p = max(range(i, n), key=lambda r: abs(M[r][i])); M[i], M[p] = M[p], M[i]
        for r in range(i + 1, n):
            f = M[r][i] / M[i][i]
            if f: M[r] = [u - f * v for u, v in zip(M[r], M[i])]
    x = [D(0)] * n
    for i in reversed(range(n)): x[i] = (M[i][n] - sum(M[i][j] * x[j] for j in range(i + 1, n))) / M[i][i]
    return x


def fit(f, c0, n, a, b, grid=240):
    """minimal largest error of c0 + x g(x), g with n coefficients; returns [c0, ...] and that error"""
    a, b = D(a), D(b); m = n + 1; cs = [D(math.cos(math.pi * i / (m - 1))) if m > 1 else D(0) for i in range(m)]
    X = [(a + b) / 2 - (b - a) / 2 * D(math.cos(math.pi * (2 * i + 1) / (2 * grid))) for i in range(grid)]; X = [x for x in X if abs(x) > (b - a) / 10000]
    T = [(f(x) - c0) / x for x in X]; best = None
    near = lambda x: min(range(len(X)), key=lambda i: abs(X[i] - x)); idx = sorted({near((a + b) / 2 - (b - a) / 2 * c) for c in cs})
    while len(idx) < m: idx = sorted(set(idx) | {next(i for i in range(len(X)) if i not in idx)})
    for _ in range(12):
        A = [[X[i] ** k if k else D(1) for k in range(n)] + [D((-1) ** j) / abs(X[i])] for j, i in enumerate(idx)]; c = solve(A, [T[i] for i in idx]); c.pop()
        e = [(T[i] - horner(c, X[i])) * abs(X[i]) for i in range(len(X))]; mx = max(map(abs, e))
        if best is None or mx < best[1]: best = (c, mx)
        ex = [0]
        for i in range(1, len(X)):
            if (e[i] > 0) == (e[ex[-1]] > 0): ex[-1] = i if abs(e[i]) > abs(e[ex[-1]]) else ex[-1]
            else: ex.append(i)
        while len(ex) > m: ex.pop(0) if abs(e[ex[0]]) < abs(e[ex[-1]]) else ex.pop()
        if len(ex) < m or ex == idx: break
        idx = ex
    return [c0] + best[0], best[1]


def lg(x): return float(abs(x).ln() / D(2).ln()) if x else -999.0


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# tables
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
Q = 84                                     # fraction bits of the numbers in the unit
W = 86                                     # their width
def q84(d): return int((D(d) * (1 << Q)).to_integral_value())
def qfx(x): return (x + (1 << P - Q - 1)) >> P - Q
def bits(v, n=W): assert -(1 << n - 1) <= v < 1 << n, v; return v & (1 << n) - 1
def sgn(v, n=W): v &= (1 << n) - 1; return v - (1 << n) if v >> n - 1 else v


PH0, PHN = 40, 176                         # windows of 2/pi for the exponents -40 .. 135
KB_PHW2, KB_PHW1, KB_ATB, KB_POW2, KB_LOGR, KB_RECIP = 0, 176, (352, 768, 897, 1840), 512, 1552, 1026
KY_EXPT, KY_ATY, KY_ATQ, KY_LOGL, KY_POW2, KY_POW2N = 0, (514, 643, 772, 901), 1030, 1546, 1803, 1889


class Tables:
    def __init__(self, log=lambda *a: None):
        self.kb, self.ky, self.names, self.err = {}, {}, {}, {}
        self.poly(log); self.put()

    # (the constants stand in blocks of 8; the second set of a pair, chosen by a flag, has address bit 3 inverted)
    def poly(self, log):
        S = {}; E = self.err; pi2 = PI // 2; one = D(1)
        def fsin(u): f = math.isqrt(fx(u) << P); return dec(div(sincos(mul(pi2, f))[0], 2 * f))
        def fcos(u): return dec(sincos(mul(pi2, math.isqrt(fx(u) << P)))[1])
        S['sin'], E['sin'] = fit(fsin, dec(PI) / 4, 8, 0, one / 4); S['cos'], E['cos'] = fit(fcos, one, 8, 0, one / 4)
        l2 = dec(LN2); h = one / 512
        c, E['exp'] = fit(lambda x: dec(div(exp(mul(fx(x), LN2)) - ONE, fx(x))), l2, 5, -h, h); S['expp'] = c; S['expn'] = [v if k % 2 == 0 else -v for k, v in enumerate(c)]
        h = one / 512 + one / 8192; c, E['log'] = fit(lambda x: dec(div(ln(ONE - fx(x)), mul(LN2, 2 * fx(x)))), -1 / (2 * l2), 7, -h, h)
        S['loga'] = c; S['logb'] = [-v for v in c]; S['logc'] = [-v if k % 2 == 0 else v for k, v in enumerate(c)]
        self.S = {k: [q84(v) for v in c] for k, c in S.items()}; self.at = []; E['atan'] = D(0)
        for i in range(129):
            ci = ONE * i >> 7; a0 = atan(ci); h = one / 256
            f = lambda x: dec(div(atan(ci + fx(x)) - a0, 2 * fx(x))); c, e = fit(f, dec(div(ONE, 2 * (ONE + mul(ci, ci)))), 7, -h if i else 0, h if i < 128 else 0, grid=100)
            self.at.append(([q84(v) for v in c], a0)); E['atan'] = max(E['atan'], e)
        # A cosine next to 1, the sine and the arc tangent of a small number are just below 1, below the argument, below the quotient. The sum must stay below, too: if it
        # reached such a number, rounding up would give the next one (a cosine above 1). So these first coefficients are smaller by a little more than the errors there.
        self.S['cos'][0] -= 1; self.S['sin'][0] -= 32; self.at[0][0][0] -= 8
        for k, v in E.items(): log(f'polynomial {k:5s} largest error 2^{lg(v):.1f}')

    def put(self):
        kb, ky = self.kb, self.ky
        def const(rom, base, name, vals):
            for k, v in enumerate(vals): assert base + k not in rom, name; rom[base + k] = bits(v); self.names[(rom is ky, f'{name}{k}')] = base + k
        # (B gets the odd coefficients and the last one of an odd number, Y the even ones)
        for rom, base, a, b in ((kb, 1984, 'sin', 'cos'), (kb, 2000, 'expp', 'expn'), (kb, 2016, 'loga', 'logb'), (kb, 2032, 'logc', 'logb')):
            sel = lambda c: c[1::2] + ([c[8]] if len(c) == 9 else [])
            const(kb, base, a + '_' if a != 'logc' else 'logc_', sel(self.S[a])); const(kb, base + 8, (b + '_') if base != 2032 else 'logd_', sel(self.S[b]))
        for base, a, b in ((1984, 'sin', 'cos'), (2000, 'expp', 'expn'), (2016, 'loga', 'logb'), (2032, 'logc', 'logb')):
            const(ky, base, a + '_', self.S[a][0:8:2]); const(ky, base + 8, (b + '_') if base != 2032 else 'logd_', self.S[b][0:8:2])
        # windows of 2/pi: weights 2^1 .. 2^-84 (to be multiplied modulo 4) and 2^-85 .. 2^-148
        tp = (2 << 1400) // (_pi_long(700) or 1)
        for x in range(PHN):
            e = x - PH0; w = _shift(tp, e - 63 + 148 - 700); kb[KB_PHW2 + x] = w >> 64 & (1 << W) - 1; kb[KB_PHW1 + x] = w & (1 << 64) - 1
        for j in range(86):
            v = 1 << Q - j if j <= Q else 0; kb[KB_POW2 + j] = bits(v); kb[(KB_POW2 ^ 128) + j] = ky[KY_POW2N + j] = bits(-v); ky[KY_POW2 + j] = bits(v)
        # reciprocals: -1/d to 16 bits for d = 1/2 + (i + 1/2)/1024
        for i in range(512): c = Fr(1, 2) + Fr(2 * i + 1, 2048); kb[KB_RECIP + i] = bits(-(round((1 << 16) / c) << Q - 16))
        # logarithm: -2 r[j], r = 1/(1 + j/256) to 12 bits, and -log2(r)/2 (1/2 for j = 256 is left out: the integer part gets one more)
        for j in range(257):
            r = round(Fr(4096) * 256 / (256 + j)); kb[KB_LOGR + j] = bits(-(r << Q - 11)); l = -div(ln(ONE * r >> 12), LN2) if r < 4096 else 0; ky[KY_LOGL + j] = qfx(l // 2) if j < 256 else 0
        for i in range(257): t = exp(LN2 * i >> 8); ky[KY_EXPT + i] = qfx(t // 4); ky[KY_EXPT + 257 + i] = qfx(div(ONE, t) // 4)
        for i, (c, a0) in enumerate(self.at):
            for n in range(4): kb[KB_ATB[n] + i] = bits(c[2 * n + 1]); ky[KY_ATY[n] + i] = bits(c[2 * n])
            for v, y in enumerate((a0 // 2, PI // 2 - a0 // 2, PI // 4 - a0 // 2, PI // 4 + a0 // 2)): ky[KY_ATQ + 4 * i + v] = qfx(y)
        assert max(kb) < 2048 and max(ky) < 2048

    def addr(self, side, name): return self.names[(side == 'ky', name)]


def _pi_long(n):
    """pi with n fraction bits"""
    def at(k):
        s = t = (1 << n + 32) // k; j = 1; sg = -1
        while t: t //= k * k; j += 2; s += sg * (t // j); sg = -sg
        return s
    return 4 * (4 * at(5) - at(239)) >> 32


def _shift(v, n): return v << n if n >= 0 else v >> -n


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# microprograms. An operation starts in clock t: its factors go into the registers of the multiplier at the end of t (ROM address for B in t - 1), Y into its
# register at the end of t + LAT - 1 (ROM address in t + LAT - 2), and S = Y + A * B is there in t + LAT.
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
FIELDS = [('kba', 11), ('kbx', 2), ('kbm', 2), ('kbc', 4), ('kya', 11), ('kyx', 2), ('kym', 1), ('kyc', 4), ('as_', 2), ('axc', 4), ('ra', 5), ('bs', 2), ('rb', 5), ('rbb', 5), ('rbc', 4), ('bnc', 4),
          ('ys', 2), ('rc', 5), ('rcc', 4), ('yn', 4), ('yj', 1), ('yl', 1), ('ss', 2), ('sc', 4), ('we', 1), ('wa', 5), ('wc', 4), ('wp', 1), ('fm', 3), ('cz', 1), ('ixa', 4), ('ixb', 4), ('flg', 3),
          ('fl', 1), ('fc', 4), ('fp', 1), ('fe', 4), ('fk', 4), ('en', 1), ('pv', 1)]
# conditions
C0, C1, CSA, CFT, CCP, CFS, CSN, CSW, CN1, CLN, CSF = range(11)
COND = {'C0': C0, 'C1': C1, 'CSA': CSA, 'CFT': CFT, 'CCP': CCP, 'CFS': CFS, 'CSN': CSN, 'CSW': CSW, 'CN1': CN1, 'CLN': CLN, 'CSF': CSF}
# sources of the index registers
IX = dict(HOLD=0, E40=1, E40S=2, P2A=3, P2H=4, P2N=5, JM=6, JS=7, IE=8, IT=9, RI=10, PED=11, P2B=12)
# flags: F: quadrant and sign of f; T: 2^a - 1 without table value; A: small quotient; S: shift; H, G: shift and exponent of 1 + a; Z: z = 0
FLG = dict(F=1, T=2, A=3, S=4, H=5, G=6, Z=7)
# exponent of the result
FE = dict(ZERO=0, EA=1, ED=2, SH=3, EXPT=4, ATAN=5, LOG=6, TRIG=7, REM=8)
EARLY = ('kbc', 'kyc', 'axc', 'rbc', 'bnc', 'yn', 'sc', 'wc', 'fc')     # conditions: looked up a clock before their use (they stand in the word before)
AHEAD = ('ss', 'fm')                       # these stand in the word before, too: registers in front of the long path through the sum
SINV, COSV = 30, 31                        # registers that keep the results of a sine / cosine run


class Prog:
    def __init__(self, name, tab, L):
        self.name, self.tab, self.L, self.n, self.order, self.sink = name, tab, L, {}, [], None

    def node(self, name, kind, **k):
        assert name not in self.n, name; self.n[name] = dict(kind=kind, pre=[], t=None, name=name, **k); self.order.append(name); return name

    def dep(self, v, u, d): self.n[v]['pre'].append((u, d))

    def op(self, name, A, B, Y=None, sl='hi', fm=0, neg=C0, adj=0, log=0, at=None, bneg=C0, act=(), ixu=None, wr=None, fr=None, clz=0):
        """A: 'Ma', 'Mb', ('M', c) (Ma, Mb if c), ('N', c) (Mb, Ma if c), value. B: value, (value, value if c, c), ('kb', address, index, mask, c). Y: None, value,
        ('ky', address, index, mask, c). act: loads of index registers and flags with S. wr: (register, condition, polarity). fr: (exponent, constant, condition, polarity)"""
        self.node(name, 'op', A=A, B=B, Y=Y, sl=sl, fm=fm, neg=neg, adj=adj, log=log, bneg=bneg, act=dict(act), wr=wr, fr=fr, clz=clz, at=at); L = self.L
        for x in ((A,) if isinstance(A, str) and A not in ('Ma', 'Mb') else ()): self.dep(name, x, L)
        if isinstance(B, str): self.dep(name, B, L)
        elif isinstance(B, tuple) and B[0] != 'kb': self.dep(name, B[0], L + 1); self.dep(name, B[1], L + 1)
        if isinstance(Y, str): self.dep(name, Y, 1)
        return name

    def yop(self, name, Y, **k): return self.op(name, None, None, Y, sl='off', **k)

    def ev(self, name, fields, after=(), at=None): self.node(name, 'ev', f=dict(fields), at=at); [self.dep(name, u, d) for u, d in after]; return name

    # index registers: a load is an event e or the S of an operation u; users of the old value must have used it
    def use_a(self, v, e): self.dep(v, e, 2 if self.n[e]['kind'] == 'ev' else self.L + 2)
    def use_b(self, v, e): self.dep(v, e, 3 - self.L if self.n[e]['kind'] == 'ev' else 3)
    def load_after_a(self, e, users): [self.dep(e, u, -1 if self.n[e]['kind'] == 'ev' else -1 - self.L) for u in users]
    def load_after_b(self, e, users): [self.dep(e, u, self.L - 2 if self.n[e]['kind'] == 'ev' else -2) for u in users]

    def schedule(self):
        N, L = self.n, self.L; succ = {a: [] for a in N}
        for v in N.values(): [succ[u].append((v['name'], d)) for u, d in v['pre']]
        prio = {}
        def pr(a):
            if a not in prio: prio[a] = max([d + pr(b) for b, d in succ[a]], default=0) + (1000 if a in self.sink else 0)
            return prio[a]
        for a in N: pr(a)
        left = set(N); used = {}; evused = {}
        while left:
            rdy = [a for a in left if all(N[u]['t'] is not None for u, _ in N[a]['pre'])]; a = max(rdy, key=lambda x: (N[x]['at'] is not None, prio[x], -self.order.index(x))); v = N[a]; left.remove(a)
            t = max([N[u]['t'] + d for u, d in v['pre']], default=-99); t = max(t, 1 if v['kind'] != 'op' else 2 if v['sl'] != 'off' else 3 - L if v['Y'][0] == 'ky' else 2 - L)
            if v['at'] is not None: assert t <= v['at'], (self.name, a, t); t = v['at']
            if v['kind'] == 'op':
                while t in used or any((t + L, k) in evused for k in v['act']): assert v['at'] is None, (a, t); t += 1
                used[t] = a; evused.update({(t + L, k): a for k in v['act']})
                if isinstance(v['B'], tuple) and v['B'][0] == 'kb' and v['B'][2] == 2: assert ((t - 1, 'ixa') not in evused); evused[(t - 1, 'ixa')] = a
            else:
                while any((t, k) in evused for k in v['f']): t += 1
                evused.update({(t, k): a for k in v['f']})
            v['t'] = t
        if 'T' in N and N['o']['Y'] == 'T' and N['T']['t'] + 1 != N['o']['t']:
            t = N['o']['t'] - 1; assert t not in used, (self.name, 'no slot in front of the last operation'); N['T']['t'] = t
        for v in N.values(): assert all(v['t'] >= N[u]['t'] + d for u, d in v['pre']), (self.name, v['name'])
        self.allocate(); return self

    def allocate(self):
        N, L = self.n, self.L; rd = {a: [] for a in N}
        for v in N.values():
            if v['kind'] != 'op': continue
            for x in (v['A'], v['B']):
                if isinstance(x, str) and x in N and v['t'] > N[x]['t'] + L: rd[x].append(v['t'])
                elif isinstance(x, tuple) and x[0] in N: rd[x[0]].append(v['t']); rd[x[1]].append(v['t'])
            if isinstance(v['Y'], str) and v['t'] + L - 1 > N[v['Y']]['t'] + L: rd[v['Y']].append(v['t'] + L - 1)
        busy = {}; self.reg = {}
        for a in sorted((a for a in N if rd[a]), key=lambda a: N[a]['t']):
            w = N[a]['t'] + L; r = next(r for r in range(SINV) if busy.get(r, -1) <= w); busy[r] = max(rd[a]); self.reg[a] = r

    def rows(self):
        N, L = self.n, self.L; last = max(v['t'] + (L if v['kind'] == 'op' else 0) for v in N.values()); R = [dict() for _ in range(last + 1)]
        def put(t, **k):
            for a, b in k.items(): assert a not in R[t] or R[t][a] == b, (self.name, t, a); R[t][a] = b
        for v in N.values():
            t = v['t']
            if v['kind'] == 'ev': put(t, **v['f']); continue
            A, B, Y = v['A'], v['B'], v['Y']; s = t + L
            if A == 'Ma': put(t, as_=2)
            elif A == 'Mb': put(t, as_=3)
            elif isinstance(A, tuple): put(t, as_=2 if A[0] == 'M' else 3, axc=A[1])
            elif A: put(t, as_=1) if N[A]['t'] + L == t else put(t, as_=0, ra=self.reg[A])
            if isinstance(B, tuple) and B[0] == 'kb':
                put(t, bs=2); put(t - 1, kba=B[1], kbx=B[2], **(dict(kbm=B[3], kbc=B[4]) if len(B) > 3 else {}))
                if B[2] == 2: put(t - 1, ixa=B[5] if len(B) > 5 else IX[B[-1]])
            elif isinstance(B, tuple): put(t, bs=0, rb=self.reg[B[0]], rbb=self.reg[B[1]], rbc=B[2], bnc=v['bneg'])
            elif B:
                if N[B]['t'] + L == t: assert v['bneg'] == C0; put(t, bs=1)
                else: put(t, bs=0, rb=self.reg[B], bnc=v['bneg'])
            if isinstance(Y, tuple) and Y[0] == 'ky': put(s - 2, kya=Y[1], kyx=Y[2], **(dict(kym=Y[3], kyc=Y[4]) if len(Y) > 3 else {})); put(s - 1, ys=1, yn=v['neg'], yj=v['adj'], yl=v['log'])
            elif isinstance(Y, tuple): put(s - 1, ys=2, rc=Y[1], rcc=Y[2])
            elif Y: put(s - 1, ys=3) if N[Y]['t'] + 1 == t else put(s - 1, ys=2, rc=self.reg[Y])
            put(s, ss={'off': 0, 'hi': 1, 'ph': 2}[v['sl']], sc=v['neg'], fm=v['fm'], cz=v['clz'], **v['act'])
            if v['wr']: put(s, we=1, wa=v['wr'][0], wc=v['wr'][1], wp=v['wr'][2])
            elif v['name'] in self.reg: put(s, we=1, wa=self.reg[v['name']], wc=C1, wp=1)
            if v['fr']: put(s, fl=1, fe=FE[v['fr'][0]], fk=v['fr'][1] & 15, fc=v['fr'][2], fp=v['fr'][3])
        orig = [dict(r) for r in R]
        assert not any(R[1].get(f) for f in EARLY + AHEAD), self.name
        for r in range(1, last + 1):
            for f in EARLY + AHEAD: R[r].pop(f, None)
            if r < last: R[r].update({f: R0[f] for f in EARLY + AHEAD if f in R0} if (R0 := orig[r + 1]) else {})
        self.last = last; return R[1:]


def programs(T, L):
    kb = lambda n, c=None: ('kb', T.addr('kb', n), 0) + ((1, c) if c is not None else ()); ky = lambda n, c=None: ('ky', T.addr('ky', n), 0) + ((1, c) if c is not None else ())
    ONEB, HALFB, MONEB, MHALFB = ('kb', KB_POW2, 0), ('kb', KB_POW2 + 1, 0), ('kb', KB_POW2 ^ 128, 0), ('kb', (KB_POW2 ^ 128) + 1, 0); ONEY, HALFY = ('ky', KY_POW2, 0), ('ky', KY_POW2 + 1, 0); R = {}

    def poly8(p, x, s, c, x2, y=''):
        """pairs and fours of a polynomial with 8 coefficients (names of the constants: s0 .. s3; other set if c)"""
        for k in (3, 1, 2, 0): p.op(f'{y}p{k}', x, kb(f'{s}_{k}', c), ky(f'{s}_{k}', c))
        p.op(y + 'q1', x2, y + 'p3', y + 'p2'); p.op(y + 'q0', x2, y + 'p1', y + 'p0')

    # ---- sine and cosine
    p = Prog('TRIG', T, L); p.op('F1', 'Ma', ('kb', KB_PHW2, 2, 0, C0, IX['E40']), sl='ph', at=2); p.op('f', 'Ma', ('kb', KB_PHW1, 1), 'F1', fm=1, clz=1, act=dict(flg=FLG['F']), at=3)
    p.ev('sh', dict(ixa=IX['E40S'], flg=FLG['S']), [('f', L + 1)]); p.op('u', 'f', 'f'); p.op('G1', 'Ma', ('kb', KB_PHW2, 1), sl='ph'); p.use_a('G1', 'sh'); p.op('g', 'Ma', ('kb', KB_PHW1, 1), 'G1', fm=4); p.use_a('g', 'sh')
    p.op('u2', 'u', 'u'); p.op('u4', 'u2', 'u2'); p.op('u8', 'u4', 'u4'); p.op('x', 'g', kb('sin_4')); p.op('w', 'u8', 'x', bneg=CFS); p.dep('w', 'x', L + 1)
    for y, a in (('', 'sin'), ('b', 'cos')):
        poly8(p, 'u', a, CCP, 'u2', y); p.op(y + 'P', 'u4', y + 'q1', y + 'q0'); first = y == ''
        p.op(y + 's', y + 'P', 'g', 'w', bneg=CFS, wr=(SINV, CCP, 0 if first else 1), fr=('TRIG', 0, CCP, 0) if first else None); p.dep(y + 's', 'g', L + 1)
        p.op(y + 'c', 'u8', kb('cos_4'), y + 'P', wr=(COSV, CCP, 1 if first else 0), fr=('TRIG', 0, CCP, 1) if first else None)
    p.sink = ('s', 'c'); R['TRIG'] = p
    # the second one of a pair: from the register
    p = Prog('PAIR', T, L); p.yop('o', ('r', SINV, CCP), at=2 - L, fr=('TRIG', 0, C1, 1)); p.sink = ('o',); R['PAIR'] = p

    # ---- 2^a - 1
    p = Prog('EXP', T, L); p.op('d', 'Ma', ('kb', KB_POW2, 2, 0, C0, IX['P2A']), fm=2, act=dict(ixb=IX['IE'], flg=FLG['T']), at=2); p.op('m', 'Ma', ONEB); p.op('d2', 'd', 'd')
    for k in (2, 1, 0): p.op(f'p{k}', 'd', kb(f'expp_{k}', CSA), ky(f'expp_{k}', CSA))
    p.yop('t', ('ky', KY_EXPT, 1)); p.use_b('t', 'd'); p.op('r', 't', ('d', 'm', CFT)); p.dep('r', 'd', L + 2); p.op('q1', 'd2', 'p2', 'p1'); p.op('r2', 'd2', 'r')          # (tiny a: its mantissa instead of d, 2^0)
    p.op('T', 'p0', 'r', ('ky', KY_EXPT, 1), adj=1, neg=CSA); p.use_b('T', 'd'); p.op('o', 'q1', 'r2', 'T', fr=('EXPT', 3, C1, 1)); p.sink = ('o',); R['EXP'] = p

    # ---- log2(x), log2(1 + a)
    def tail(p, x, xs, s, c, fr, y=True):
        p.op('x2', x, x); p.op('x4', 'x2', 'x2'); poly8(p, x, s, c, 'x2'); p.op('xn', 'x4', xs); p.op('T', 'q0', xs, ('ky', KY_LOGL, 1) if y else None, log=int(y), neg=CLN if y else C0)
        p.op('o', 'q1', 'xn', 'T', fr=fr); p.sink = ('o',)
    p = Prog('LOG', T, L); p.op('z', 'Ma', ('kb', KB_LOGR, 2, 0, C0, IX['JM']), ONEY, clz=1, at=2); p.ev('jb', dict(ixb=IX['JM']), at=1); p.ev('sh', dict(ixa=IX['P2N'], flg=FLG['S']), [('z', L + 1)])
    p.op('zn', 'z', ('kb', KB_POW2, 1), sl='ph'); p.use_a('zn', 'sh'); tail(p, 'z', ('z', 'zn', CN1), 'loga', CLN, ('LOG', 1, C1, 1)); R['LOG'] = p
    for name, first, f in (('L1GEN', lambda p: p.op('h', 'Ma', ('kb', KB_POW2, 2, 0, C0, IX['P2H']), HALFY, clz=1, at=2), 'H'),
                           ('L1BIG', lambda p: (p.ev('hb', dict(ixb=IX['P2B']), at=1), p.op('h', 'Ma', HALFB, ('ky', KY_POW2, 1), clz=1, at=2)), 'G')):
        p = Prog(name, T, L); first(p); p.ev('sh', dict(ixa=IX['P2N'], flg=FLG[f]), [('h', L + 1)]); p.op('hn', 'h', ('kb', KB_POW2, 1), sl='ph', act=dict(ixa=IX['JS'], ixb=IX['JS'])); p.use_a('hn', 'sh')
        p.op('z', 'hn', ('kb', KB_LOGR, 1), ONEY, clz=1); p.use_a('z', 'hn'); p.dep('z', 'hn', L + 2); p.ev('zf', dict(flg=FLG['Z']), [('z', L + 1)]); tail(p, 'z', 'z', 'loga', CLN, ('ZERO', 1, C1, 1)); p.use_b('T', 'hn'); R[name] = p
    p = Prog('L1POS', T, L); p.op('h', 'Ma', ('kb', KB_POW2, 2, 0, C0, IX['P2H']), HALFY, clz=1, at=2, act=dict(ixa=IX['JS'], ixb=IX['JS'])); p.ev('sh', dict(flg=FLG['H']), [('h', L + 1)])       # (1 + a)/2 is normalised
    p.op('z', 'h', ('kb', KB_LOGR, 1), ONEY, clz=1); p.use_a('z', 'h'); p.dep('z', 'h', L + 2); p.dep('z', 'sh', 1 - L); p.ev('zf', dict(flg=FLG['Z']), [('z', L + 1)]); tail(p, 'z', 'z', 'loga', CLN, ('ZERO', 1, C1, 1)); p.use_b('T', 'h'); R['L1POS'] = p
    p = Prog('L1TINY', T, L); p.op('a', 'Ma', ('kb', KB_POW2, 2, 0, C0, IX['P2A']), at=2); p.op('m', 'Ma', ONEB); tail(p, 'a', 'm', 'logc', CSA, ('EA', 2, C1, 1), y=False); R['L1TINY'] = p

    # ---- atan(y / x)
    p = Prog('ATAN', T, L); p.op('e0', ('M', CSW), ('kb', KB_RECIP, 2, 0, C0, IX['RI']), ONEY, at=3); p.op('n0', ('N', CSW), ('kb', KB_RECIP, 2, 0, C0, IX['RI']), at=4); p.op('e1', 'e0', 'e0'); p.op('e2', 'e1', 'e1')
    p.op('n1', 'e0', 'n0', 'n0'); p.op('n2', 'e1', 'n1', 'n1'); p.op('n3', 'e2', 'n2', 'n2'); p.ev('ed', dict(ixb=IX['PED']), at=2); p.yop('pe', ('ky', KY_POW2N, 1)); p.use_b('pe', 'ed')
    p.op('d', 'pe', 'n3', fm=3, act=dict(ixa=IX['IT'], ixb=IX['IT'], flg=FLG['A'])); p.op('x2', 'd', 'd'); p.op('x4', 'x2', 'x2')
    for k in (3, 1, 2, 0): p.op(f'p{k}', 'd', ('kb', KB_ATB[k], 1), ('ky', KY_ATY[k], 1)); p.use_a(f'p{k}', 'd'); p.use_b(f'p{k}', 'd')
    p.op('q1', 'x2', 'p3', 'p2'); p.op('q0', 'x2', 'p1', 'p0'); ds = ('d', 'n3', CFT); p.op('xn', 'x4', ds, bneg=CSF); p.op('T', 'q0', ds, ('ky', KY_ATQ, 2), bneg=CSF); p.use_b('T', 'd'); p.op('o', 'q1', 'xn', 'T', fr=('ATAN', 1, C1, 1))
    p.sink = ('o',); R['ATAN'] = p

    # ---- last steps of FPREM1: divisor - remainder; dividend between 1/2 and 1 divisor: divisor - dividend
    p = Prog('REMD', T, L); p.op('b', 'Mb', ONEB, at=2); p.op('o', 'Ma', MONEB, 'b', fr=('REM', 1, C1, 1)); p.sink = ('o',); R['REMD'] = p
    p = Prog('REMH', T, L); p.op('b', 'Mb', ONEB, at=2); p.op('o', 'Ma', MHALFB, 'b', fr=('EA', 2, C1, 1)); p.sink = ('o',); R['REMH'] = p
    return {k: v.schedule() for k, v in R.items()}


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# encoding: one word per clock; word 0: nothing happens (the unit waits there)
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
OFF, UW = {}, 0
for _f, _w in FIELDS: OFF[_f] = UW; UW += _w


def encode(row):
    v = 0
    for f, x in row.items(): w = dict(FIELDS)[f]; assert 0 <= x < 1 << w, (f, x); v |= x << OFF[f]
    return v


def layout(progs):
    words, entry = [0], {}
    for name, p in progs.items():
        rows = p.rows(); rows[-1]['en'] = 1
        if name == 'TRIG': rows[-1]['pv'] = 1
        entry[name] = len(words); words += [encode(r) for r in rows]
    assert len(words) <= 512, len(words)
    return words, entry


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# bit exact model of the unit (without the instruction's special cases, FPREM and the normalisation at the end)
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
M100 = (1 << 100) - 1
OPS = dict(FSIN=2, FCOS=3, FPATAN=4, F2XM1=5, FLOG2=6, FLOG2P1=7)


class Model:
    def __init__(self, T, progs, L):
        self.kb = [T.kb.get(i, 0) for i in range(2048)]; self.ky = [T.ky.get(i, 0) for i in range(2048)]; self.words, self.entry = layout(progs); self.L = L

    def run(self, name, op, ea, ma, sa, eb=0, mb=0, sb=0):
        """[(value S, exponent, sign, z = 0)] of the loads of the result register"""
        L, U, F = self.L, dict(FIELDS), OFF; pc = self.entry[name]; rf = [0] * 32; pr = {}; y = kbq = kyq = ixa = ixb = clzi = 0; q = fs = ft = sh = zf = 0; ex = ea; out = []; t = 0; early = dict.fromkeys(EARLY + AHEAD, 0); n1 = 0
        swap = int((eb, mb) > (ea, ma)); ed = abs(ea - eb); sneg = swap ^ sa; cl85 = lambda v: max(0, min(85, v))
        while True:
            t += 1; w = self.words[pc]; f = lambda n: w >> F[n] & (1 << U[n]) - 1
            cp = q & 1 ^ (op == OPS['FCOS']); k = _clz(clzi); shift = k - 2; lneg = int(ea < 0) if op == OPS['FLOG2'] else sa
            cond = [0, 1, sa, ft, cp, fs, sneg, swap, n1, lneg, sneg | ft, 0, 0, 0, 0, 0]; c = lambda n: early[n] if n in early else cond[f(n)]
            # the sum
            p = pr.get(t, 0); ss = early['ss']; x = sgn(p >> 78) if ss == 1 else sgn(p >> 14) if ss == 2 else 0; s = (y + x + c('sc')) & M100; s86 = s & (1 << W) - 1; fm = early['fm']
            sf = s86 if fm == 0 else sgn(s86, (0, 84, 76, 77, 85)[fm]) & (1 << W) - 1
            # index registers
            def src(i):
                md = mb if swap else ma
                return (0, ea + 40, ea + 40 + shift, cl85(-ea - 1), cl85(-ea) + 128 * sa, 64 - shift, (ma >> 55 & 255) + (ma >> 54 & 1), (s >> 75 & 255) + (s >> 74 & 1), (s >> 76 & 511) + (s >> 75 & 1) + 257 * sa,
                        (s >> 77 & 255) + (s >> 76 & 1), md >> 54 & 511, cl85(ed), cl85(ea + 2))[i] & 1023
            a, b = f('ixa'), f('ixb'); kba = f('kba') ^ ((f('kbm') & 1) << 3 | f('kbm') >> 1 << 7 if c('kbc') else 0); kya = f('kya') ^ (f('kym') << 3 if c('kyc') else 0)
            kbn = self.kb[kba + (0, ixa, src(a))[f('kbx')] & 2047]; kyn = self.ky[kya + (0, ixb, ixb << 2 | swap << 1 | sa)[f('kyx')] & 2047]
            # factors
            asl = f('as_') ^ c('axc'); av = sgn((rf[f('ra')], sf, 0, 0)[asl] >> 6, 79) if asl < 2 else (ma, mb)[asl - 2] << 14
            bs = f('bs'); bv = (rf[f('rbb') if c('rbc') else f('rb')] ^ ((1 << W) - 1 if c('bnc') else 0), sf, kbq, 0)[bs]; pr[t + L] = av * sgn(bv)
            # Y
            ys = f('ys'); ey = ex + (ixb == 256)
            if ys == 1:
                yn = (ey << 83) + (kyq & (1 << 83) - 1) if f('yl') else sgn(kyq - (1 << 82) if f('yj') else kyq)
                if c('yn'): yn = ~yn
            else: yn = (0, 0, sgn(rf[f('rc') ^ c('rcc')]), sgn(s, 100))[ys]
            # result, registers, flags
            if f('fl') and c('fc') == f('fp'):
                e = (0, ea, -ed, -sh, ea if ft else -1, -ed if ft else 0, -sh if n1 else 0, 0 if cp else 1 - sh, 0)[f('fe')] + sgn(f('fk'), 4); sg = {2: sa ^ q >> 1 ^ (0 if cp else fs), 3: (q >> 1) if cp else (1 ^ q >> 1 ^ fs), 4: sb, 5: sa}.get(op, lneg); out.append((s, e, sg, zf, t))
            if f('we') and c('wc') == f('wp'): rf[f('wa')] = sf
            g = f('flg'); ixb0, ex0 = ixb, ex
            if g == 1: q = (s86 >> 84) + (s86 >> 83 & 1) & 3; fs = s86 >> 83 & 1
            if g == 2: ft = int(s86 >> 75 == 0)
            if g == 3: ft = int(s86 >> 76 == 0 and not swap and not sa)
            if g in (4, 5, 6): sh = shift
            if g >= 4: zf = int(k == 86)
            if g == 5: ex = -shift
            if g == 6: ex = ea + 1 - shift
            if a: ixan = src(a)
            else: ixan = ixa
            ixb = src(b) if b else ixb; ixa = ixan
            if f('cz'): clzi = sf
            early = {n: cond[f(n)] for n in EARLY} | {n: f(n) for n in AHEAD}; n1 = int((ixb0, ex0) in ((0, 0), (256, -1)))
            y = yn & M100; kbq, kyq = kbn, kyn; pc = 0 if f('en') else pc + 1
            if pc == 0: break
        self.rf = rf; return out


def _clz(v):
    """number of leading bits that are equal to the sign bit (86: all)"""
    s = v >> W - 1; x = v ^ ((1 << W) - 1 if s else 0); return W - x.bit_length()


# ---- exact values, as fractions
def r_fx(v): return Fr(v, ONE)
def to_fx(x): return x.numerator * ONE // x.denominator
def exact(op, x, y=None):
    """x, y: fractions; the exact value (relative error below 2^-150)"""
    tiny = Fr(1, 1 << 90)
    if op in ('FSIN', 'FCOS'):
        if abs(x) < tiny: return x - x ** 3 / 6 if op == 'FSIN' else 1 - x * x / 2 + x ** 4 / 24
        s, c = sincos(to_fx(x)); return r_fx(s if op == 'FSIN' else c)
    if op == 'F2XM1':
        t = x * r_fx(LN2); return t * (1 + t / 2 + t * t / 6) if abs(x) < tiny else r_fx(exp(to_fx(t)) - ONE)
    if op == 'FLOG2P1':
        if abs(x) < tiny: return (x - x * x / 2 + x ** 3 / 3) / r_fx(LN2)
        x += 1
    if op in ('FLOG2', 'FLOG2P1'):
        k = x.numerator.bit_length() - x.denominator.bit_length(); z = x / Fr(2) ** k; return k + r_fx(ln(to_fx(z))) / r_fx(LN2)
    r = abs(y) / abs(x); q = min(r, 1 / r); a = q - q ** 3 / 3 if q < tiny else r_fx(atan(to_fx(q))); p = r_fx(PI)      # y, x: angle of (x, y)
    if r > 1: a = p / 2 - a
    if x < 0: a = p - a
    return a if y > 0 else -a


def ulp(v): e = _lg2(abs(v)); return Fr(2) ** (e - 63)
def _lg2(v):
    k = v.numerator.bit_length() - v.denominator.bit_length(); return k if v >= Fr(2) ** k else k - 1


def program_of(op, ea, sa=0):
    return {'FSIN': 'TRIG', 'FCOS': 'TRIG', 'FPATAN': 'ATAN', 'F2XM1': 'EXP', 'FLOG2': 'LOG'}.get(op) or ('L1TINY' if ea <= -10 else 'L1BIG' if ea >= 0 else 'L1GEN' if sa else 'L1POS')


def operand(r, op, w):
    m = r.choice([lambda: 1 << 63 | r.getrandbits(63)] * 6 + [lambda: 1 << 63, lambda: (1 << 64) - 1, lambda: 1 << 63 | r.getrandbits(r.randrange(1, 40)), lambda: (1 << 64) - 1 - r.getrandbits(r.randrange(1, 40)), lambda: 1 << 63 | r.getrandbits(r.randrange(1, 60)) << r.randrange(1, 4)])()
    s = r.getrandbits(1)
    if op in ('FSIN', 'FCOS'): return s, r.choice([r.randrange(-40, 63), r.randrange(-6, 6), r.randrange(-3, 3)]), m
    if op == 'F2XM1': return s, r.choice([r.randrange(-90, 0), r.randrange(-12, 0), -1, -2, -3]), m
    if op == 'FLOG2':
        e = r.choice([0, -1, 0, -1, r.randrange(-20, 20), r.randrange(-16000, 16000)]); return 0, e, m
    if op == 'FLOG2P1':
        e = r.choice([r.randrange(-90, 0), r.randrange(-12, 0), -1, -2, -3, r.randrange(0, 70), r.randrange(-12, 12)]); return (0 if e >= 0 else s), e, m
    return s, r.choice([0, 0, r.randrange(-20, 20), r.randrange(-90, 90)]), m


def check(mod, n, seed):
    r = random.Random(seed); worst = {}
    for op in OPS:
        w = Fr(0); ww = None; dt = 0; cnt = 0
        for i in range(n):
            sa, ea, ma = operand(r, op, 0); sb, eb, mb = operand(r, op, 1) if op == 'FPATAN' else (0, 0, 1 << 63); o = mod.run(program_of(op, ea, sa), OPS[op], ea, ma, sa, eb, mb, sb); x = Fr(ma) * Fr(2) ** (ea - 63) * (-1 if sa else 1); y = Fr(mb) * Fr(2) ** (eb - 63) * (-1 if sb else 1)
            ex = exact(op, x, y); assert len(o) == 1, (op, len(o)); s, e, sg, zf, t = o[0]; v = Fr(sgn(s, 100)) * Fr(2) ** (e - 84) * (-1 if sg else 1); cnt += 1; dt = max(dt, t)
            if ex == 0: assert v == 0; continue
            d = abs(v - ex) / ulp(ex)
            if d > w: w, ww = d, (sa, ea, f'{ma:016x}', sb, eb, f'{mb:016x}', float(v), float(ex))
        worst[op] = w; print(f'{op:8s} {cnt} operands: sum before rounding at most {float(w):.5f} ulp wrong (2^{math.log2(w) if w else -99:.1f}), result register loaded in clock {dt}; worst: {ww}', flush=True)
    return worst


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# SystemVerilog
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
def rom(name, what, vals, w, depth):
    aw = depth.bit_length() - 1; L = [f'// {what}', f'module {name} (', '  input  logic        clk,', f'  input  logic [{aw - 1}:0] addr,', f'  output logic [{w - 1}:0] q', ');', f'  (* rom_style = "block" *) logic [{w - 1}:0] v;', '  always_comb begin', '    case (addr)']
    for a in sorted(vals): L.append(f"      {aw}'d{a}: v = {w}'h{vals[a]:x};")
    return L + [f"      default: v = {w}'d0;", '    endcase', '  end', '  always_ff @(posedge clk) q <= v;', 'endmodule', '']


def sv(T, words, entry, L, err):
    uw = (UW + 7) // 8 * 8; o = ['// ============================================================================',
         '// x87_trans_rom.sv — tables, constants and microprograms of x87_trans.sv', '// Written by tools/x87_trans_gen.py (do not edit; all numbers from integer and Decimal arithmetic).',
         f'// Largest errors of the polynomials (relative to the function): ' + ', '.join(f'{k} 2^{lg(v):.1f}' for k, v in err.items()), '// ============================================================================',
         '/* verilator lint_off DECLFILENAME */', 'package x87_trans_pkg;', f'  localparam int MLAT = {L};          // clocks from the operand registers of the multiplier to the next ones (4 or 5: tools/x87_trans_gen.py --lat)', f'  localparam int UCW  = {uw};        // microprogram word',
         '  // fields: lowest bit', *(f"  localparam int F_{f.strip('_').upper():4s} = {OFF[f]};" for f, _ in FIELDS), '  // first words of the programs', *(f"  localparam logic [8:0] U_{k:6s} = 9'd{v};" for k, v in entry.items()), 'endpackage', '']
    o += rom('x87_trans_ucode_rom', f'microprograms: {len(words)} words', dict(enumerate(words)), uw, 512)
    o += rom('x87_trans_kb_rom', 'factor B: windows of 2/pi, powers of two, reciprocals, even coefficients of atan, coefficients', T.kb, W, 2048)
    o += rom('x87_trans_ky_rom', 'addend Y: 2^(i/256), logarithms, odd coefficients and values of atan, powers of two, coefficients', T.ky, W, 2048)
    return '\n'.join(o + ['/* verilator lint_on DECLFILENAME */']) + '\n'


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('--lat', type=int, default=5, choices=(4, 5)); ap.add_argument('--write', action='store_true'); ap.add_argument('--compare', action='store_true')
    ap.add_argument('--check', type=int, default=0, metavar='N'); ap.add_argument('--seed', type=int, default=1); ap.add_argument('--list', metavar='NAME'); a = ap.parse_args()
    F = ROOT + '/rtl/x87_trans_rom.sv'
    if a.compare: a.lat = int(re.search(r'MLAT = (\d)', open(F).read())[1])
    T = Tables(lambda s: print(' ', s)); PR = programs(T, a.lat); words, entry = layout(PR)
    for k, p in PR.items(): print(f'  program {k:7s} {p.last:3d} clocks, {sum(v["kind"] == "op" and v["sl"] != "off" for v in p.n.values()):2d} multiplications, results loaded in clock', sorted(v['t'] + a.lat for v in p.n.values() if v['kind'] == 'op' and v['fr']), f'{max(p.reg.values(), default=-1) + 1} registers')
    print(f'  {len(words)} words of {UW} bits; B {len(T.kb)}, Y {len(T.ky)} of 2048 numbers')
    if a.list:
        for v in sorted(PR[a.list].n.values(), key=lambda v: v['t']): print(f"  {v['t']:3d}  {v['name']:4s}", f"S in {v['t'] + a.lat:3d}  A={v['A']} B={v['B']} Y={v['Y']}" if v['kind'] == 'op' else v['f'])
    bad = a.check and max(check(Model(T, PR, a.lat), a.check, a.seed).values()) > Fr(1, 100)
    if a.write: open(F, 'w').write(sv(T, words, entry, a.lat, T.err)); print('  written:', F)
    if a.compare: same = open(F).read() == sv(T, words, entry, a.lat, T.err); bad = bad or not same; print('  rtl/x87_trans_rom.sv is', 'the output of this script' if same else 'NOT the output of this script')
    sys.exit(bool(bad))


if __name__ == '__main__': main()
