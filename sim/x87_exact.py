#!/usr/bin/env python3
"""
x87 instructions against a model with exact integer arithmetic (no other emulator): every rounding mode and precision control, denormals, NaN payloads,
infinities, invalid encodings, overflow and underflow of every destination format, condition codes, quotient bits of FPREM / FPREM1.

  python3 sim/x87_exact.py [--tb sim/tb_k62] [--n 3000] [--seed 1] [--only REGEX] [--strict] [--open] [-v]

Each case: FNINIT, FLDCW, FLD m80 x 2, the instruction, FNSTSW, one or two results stored as m80 (or the memory operand). C1 ("rounded up") is not compared for arithmetic, the exception
flags (always 0 in the core) not at all.
--only takes the instructions whose whole name matches (names as in the line "made:", const for all constants); a name that does not exist is an error. The line "made:" counts what was made, with the opcode.

The second part runs the transcendental instructions: special operands against the tables of the manual; operands of every size and in the hard regions (next to
multiples of pi/2, near 1, tiny ones, edges of the tables) in every rounding mode against values with more than 300 correct bits, the largest error is printed; and
ordinary operands with the three precision controls: the precision control only counts for FADD, FSUB, FMUL, FDIV, FSQRT and their forms (Intel SDM volume 1, 8.1.5.2; Bochs cpu/fpu/fpu_trans.cc ORs FPU_PR_80_BITS), so the
bits must be the same; pow(10, 2) and pow(3, 4) as a C run-time library computes them with the control word of Windows programs (027Fh).

Exempted (counted, no error) is only the very result that the core is known to give instead of the right one, bit for bit: CORE below computes it. Any other result in such a case is wrong.
OPEN: defects that are not repaired yet; --open makes them errors; take the entry out when the RTL is repaired. KNOWN: limits of the core for numbers that hardly occur; --strict makes them errors.
Exit code: 0 right; 1 something is wrong, or the program did not come to its end; 2 nothing has been judged (no such instruction, the simulator cannot be started).
"""
import argparse, collections, math, os, random, re, struct, subprocess, sys, tempfile, types

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
B, IND, TOPB = 16383, (1, 0x7FFF, 3 << 62), 1 << 63
C0, C1, C2, C3 = 0x100, 0x200, 0x400, 0x4000
NEAR, DOWN, UP, ZERO = range(4)


OPEN = {
    'constant': 'FLDPI, FLDL2E, FLDLG2, FLDLN2 rounded down or to zero: 1 ulp too large; FLDL2T rounded up: 1 ulp too small (rtl/x87_fpu.sv fp_const_val: the value to nearest in every rounding mode)',
    'scale': 'FSCALE: overflow always gives infinity, a result below 2^-16382 is cut off; both should be rounded',
    'nan': 'two NaNs: a signalling one in an m32 / m64 operand is made quiet before the two are compared and can win where the other one should (rtl/x87_expand.sv); FPREM and FPREM1 take ST0 if the '
           'significands are the same, also when it is the negative one (rtl/x87_trans.sv b_sel_nan)',
    'push': 'FPTAN and FSINCOS push although C2 = 1 (argument x of 2^63 or more): FSINCOS leaves x and x, FPTAN 1.0 and 1.0 (x / x: the operand is lost), instead of x alone '
            '(rtl/x86_uop_dec.sv D9 F2, D9 FB). C2 is known when they execute, the push happens when they are renamed: three more uops (FNSTSW T0, AND, exit if not zero) do not fit into a line of the micro-op cache, nor into the time of the decoder',
    'tan': 'FPTAN of a NaN or an infinity: 1.0 on top of the NaN instead of a second NaN'}
KNOWN = {
    'underflow': 'FMUL, FDIV: a result below 2^-16382 is zero',
    'denormal': 'FMUL with an 80-bit denormal: the factor is not normalised and has the exponent 0 instead of 1, the product is half as large, a denormal, or zero',
    'invalid': 'encodings that the 80387 no longer takes (exponent not 0, integer bit 0) are numbers and NaNs instead of an invalid operation'}


def reason(k, use, res):
    """why the core gives another result here: the name in OPEN or KNOWN; use: classes of the operands"""
    if k in K: return 'constant'
    if 'unsup' in use: return 'invalid'
    if k == 'fscale': return 'scale'
    return 'nan' if nan(cls(res[0])) else 'denormal' if 'den' in use and k.startswith(('fmul', 'fimul')) else 'underflow'


# ---- encodings (sign, exponent field, significand)
def cls(x):
    s, e, m = x
    if e == 0x7FFF: return 'unsup' if not m >> 63 else 'inf' if m == TOPB else 'qnan' if m >> 62 & 1 else 'snan'
    if e == 0: return 'zero' if m == 0 else 'den'
    return 'norm' if m >> 63 else 'unsup'


nan = lambda c: c in ('qnan', 'snan')
quiet = lambda x: (x[0], 0x7FFF, x[2] | 3 << 62)
val = lambda x: (x[2], max(x[1], 1) - B - 63)                                    # magnitude M * 2^X


def rnd(s, M, X, sticky, rc, prec=64, emin=-16382, emax=16383):
    """(M + sticky) * 2^X rounded to prec bits; (exponent of the integer bit, significand of prec bits), None: zero, 'ovf'"""
    if M == 0 and not sticky: return None
    M = M << 2 | (1 if sticky else 0); X -= 2                                    # (room for the sticky bit)
    E = X + M.bit_length() - 1; q = max(E, emin) - prec + 1; k = q - X
    if k > 0: r = M & (1 << k) - 1; M >>= k; h = 1 << k - 1
    else: M <<= -k; r = 0; h = 1
    M += 1 if (rc == NEAR and (r > h or r == h and M & 1)) or (rc == UP and r and not s) or (rc == DOWN and r and s) else 0
    if M >> prec: M >>= 1; q += 1
    if M == 0: return None
    return 'ovf' if q + prec - 1 > emax else (q + prec - 1, M)


def pack(s, M, X, sticky, rc, prec=64):
    r = rnd(s, M, X, sticky, rc, prec)
    if r is None: return s, 0, 0
    if r == 'ovf': return (s, 0x7FFF, TOPB) if rc == NEAR or (rc == UP and not s) or (rc == DOWN and s) else (s, 0x7FFE, ((1 << prec) - 1) << 64 - prec)
    E, m = r; m <<= 64 - prec
    return (s, E + B, m) if m >> 63 else (s, 0, m)


def prop(a, b):
    """the NaN that comes out (a, b: at least one is a NaN)"""
    ca, cb = cls(a), cls(b)
    if not nan(cb): return quiet(a)
    if not nan(ca): return quiet(b)
    if ca == 'snan' and cb == 'qnan': return b
    if ca == 'qnan' and cb == 'snan': return a
    qa, qb = quiet(a), quiet(b)
    if a[2] != b[2]: return qa if a[2] > b[2] else qb
    return qa if a[0] == 0 else qb


def arith(op, a, b, rc, prec):
    ca, cb = cls(a), cls(b)
    if 'unsup' in (ca, cb): return IND
    if nan(ca) or nan(cb): return prop(a, b)
    if op == 'sub': b = (b[0] ^ 1, b[1], b[2]); op = 'add'
    s = a[0] ^ b[0]
    if op == 'add':
        if ca == 'inf': return IND if cb == 'inf' and s else a
        if cb == 'inf': return b
        (ma, xa), (mb, xb) = val(a), val(b); x = min(xa, xb); v = (-1) ** a[0] * (ma << xa - x) + (-1) ** b[0] * (mb << xb - x)
        if v == 0: return (a[0] if not s and ca == cb == 'zero' else 1 if rc == DOWN else 0, 0, 0)
        return pack(int(v < 0), abs(v), x, 0, rc, prec)
    if op == 'mul':
        if 'inf' in (ca, cb): return IND if 'zero' in (ca, cb) else (s, 0x7FFF, TOPB)
        if 'zero' in (ca, cb): return s, 0, 0
        (ma, xa), (mb, xb) = val(a), val(b); return pack(s, ma * mb, xa + xb, 0, rc, prec)
    if ca == 'inf': return IND if cb == 'inf' else (s, 0x7FFF, TOPB)
    if cb == 'inf': return s, 0, 0
    if cb == 'zero': return IND if ca == 'zero' else (s, 0x7FFF, TOPB)
    if ca == 'zero': return s, 0, 0
    (ma, xa), (mb, xb) = val(a), val(b); q, r = divmod(ma << 140, mb); return pack(s, q, xa - xb - 140, r != 0, rc, prec)


def sqrt(a, rc, prec):
    c = cls(a)
    if c == 'unsup': return IND
    if nan(c): return quiet(a)
    if c == 'zero' or (c == 'inf' and not a[0]): return a
    if a[0]: return IND
    m, x = val(a); m <<= 140; x -= 140
    if x & 1: m <<= 1; x -= 1
    r = math.isqrt(m); return pack(0, r, x // 2, r * r != m, rc, prec)


def compare(a, b):
    ca, cb = cls(a), cls(b)
    if nan(ca) or nan(cb) or 'unsup' in (ca, cb): return C3 | C2 | C0
    k = lambda x, c: (-1) ** x[0] * (1 << 40000 if c == 'inf' else 0 if c == 'zero' else x[2] << max(x[1], 1))
    va, vb = k(a, ca), k(b, cb); return 0 if va > vb else C0 if va < vb else C3


def toint(a, rc):
    m, x = val(a)
    if x >= 0: v = m << min(x, 200)
    else:
        k = min(-x, 200); q, r, h = m >> k, m & (1 << k) - 1, 1 << k - 1
        if -x > 200: r = 1 if m else 0
        v = q + (1 if (rc == NEAR and (r > h or r == h and q & 1)) or (rc == UP and r and not a[0]) or (rc == DOWN and r and a[0]) else 0)
    return -v if a[0] else v


def frndint(a, rc):
    c = cls(a)
    if c == 'unsup': return IND
    if nan(c): return quiet(a)
    if c in ('inf', 'zero') or a[1] >= B + 63: return a
    v = abs(toint(a, rc)); return pack(a[0], v, 0, 0, NEAR) if v else (a[0], 0, 0)


def fist(a, rc, bits):
    if cls(a) in ('unsup', 'inf', 'snan', 'qnan'): v = 1 << bits - 1
    else:
        v = toint(a, rc); v = v if -(1 << bits - 1) <= v < 1 << bits - 1 else 1 << bits - 1
    return v & (1 << bits) - 1


def fst(a, rc, prec, ew):
    """to m32 (24, 8) or m64 (53, 11)"""
    s, e, m = a; c = cls(a); top = s << prec - 1 + ew; inf = top | ((1 << ew) - 1) << prec - 1; bias = (1 << ew - 1) - 1
    if c == 'unsup': return (1 << ew + 1) - 1 << prec - 2 + 0 | 0 if False else (1 << prec - 1 + ew) | ((1 << ew) - 1) << prec - 1 | 1 << prec - 2
    if nan(c): return inf | (m & (1 << 63) - 1) >> 64 - prec | 1 << prec - 2
    if c == 'inf': return inf
    if c == 'zero': return top
    M, X = val(a); r = rnd(s, M, X, 0, rc, prec, 1 - bias, bias)
    if r is None: return top
    if r == 'ovf': return inf if rc == NEAR or (rc == UP and not s) or (rc == DOWN and s) else inf - 1
    E, m = r; return top | ((E + bias) << prec - 1 | m & (1 << prec - 1) - 1 if m >> prec - 1 else m)


def fld(v, prec, ew):
    s, e, f = v >> prec - 1 + ew, v >> prec - 1 & (1 << ew) - 1, v & (1 << prec - 1) - 1; bias = (1 << ew - 1) - 1
    if e == (1 << ew) - 1: return (s, 0x7FFF, TOPB | f << 64 - prec | (1 << 62 if f else 0))
    if e == 0: return pack(s, f, 1 - bias - prec + 1, 0, NEAR) if f else (s, 0, 0)
    return s, e - bias + B, TOPB | f << 64 - prec


def fild(v, bits):
    s = v >> bits - 1; m = (1 << bits) - v if s else v; return pack(s, m, 0, 0, NEAR) if m else (0, 0, 0)


def fxam(a):
    c = cls(a); return (C1 if a[0] else 0) | {'unsup': 0, 'snan': C0, 'qnan': C0, 'norm': C2, 'inf': C2 | C0, 'zero': C3, 'den': C3 | C2}[c]


def fprem(a, b, near):
    """the result after as many repetitions as needed, quotient bits"""
    ca, cb = cls(a), cls(b)
    if 'unsup' in (ca, cb): return IND, None
    if nan(ca) or nan(cb): return prop(a, b), None
    if ca == 'inf' or cb == 'zero': return IND, None
    if cb == 'inf': return a, 0
    if ca == 'zero': return a, 0
    (ma, xa), (mb, xb) = val(a), val(b); x = min(xa, xb); A, D = ma << xa - x, mb << xb - x; s = a[0]; q, r = divmod(A, D)
    if near and (2 * r > D or 2 * r == D and q & 1): q += 1; r = D - r; s ^= 1
    return pack(s if r else a[0], r, x, 0, NEAR), (C0 if q & 4 else 0) | (C3 if q & 2 else 0) | (C1 if q & 1 else 0)


def fscale(a, b, rc):
    ca, cb = cls(a), cls(b)
    if 'unsup' in (ca, cb): return IND
    if nan(ca) or nan(cb): return prop(a, b)
    if cb == 'inf': return ((IND if ca == 'inf' else (a[0], 0, 0)) if b[0] else (IND if ca == 'zero' else (a[0], 0x7FFF, TOPB)))
    if ca in ('zero', 'inf'): return a
    m, x = val(a); n = max(-70000, min(70000, toint(b, ZERO))) if cb != 'zero' else 0
    return pack(a[0], m, x + n, 0, rc)


def fxtract(a):
    """(significand, exponent)"""
    c = cls(a)
    if c == 'unsup': return IND, IND
    if nan(c): return quiet(a), quiet(a)
    if c == 'inf': return a, (0, 0x7FFF, TOPB)
    if c == 'zero': return a, (1, 0x7FFF, TOPB)
    m, x = val(a); l = m.bit_length(); return (a[0], B, m << 64 - l), fild((x + l - 1) & 0xFFFFFFFF, 32)


# ---- the same operations as the core has them (rtl/x87_fpu.sv), exact in every bit: different from the ones above for 80-bit denormals, invalid encodings, results below 2^-16382, FSCALE, constants
c_nan = lambda x: x[1] == 0x7FFF and x[2] & TOPB - 1 != 0
c_inf = lambda x: x[1] == 0x7FFF and x[2] == TOPB
c_zero = lambda x: x[1] == 0 and x[2] == 0
c_quiet = lambda x: (x[0], x[1], x[2] | 1 << 62)


def c_pick(a, b):
    if not (c_nan(a) and c_nan(b)): return c_quiet(a if c_nan(a) else b)
    x, y = a[2] & TOPB - 1, b[2] & TOPB - 1; return c_quiet(a if x > y or x == y and not a[0] else b)


def c_norm(x):
    """significand with the integer bit, exponent field (it can be below 1)"""
    n = 64 - x[2].bit_length(); return x[2] << n, max(x[1], 1) - n


def c_round(s, e, sig, rc, prec):
    """round_ext80: 64 bits, guard, round, sticky"""
    u = 1 << 67 - prec; lo = sig & u - 1; sig -= lo; sig += u if (rc == NEAR and (lo > u >> 1 or lo == u >> 1 and sig & u)) or (rc == UP and lo and not s) or (rc == DOWN and lo and s) else 0
    if sig >> 67: sig >>= 1; e += 1
    if e >= 0x7FFF: return (s, 0x7FFF, TOPB) if rc == NEAR or (rc == UP and not s) or (rc == DOWN and s) else (s, 0x7FFE, ((1 << prec) - 1) << 64 - prec)
    return s, e if sig >> 66 else 0, sig >> 3


def c_arith(op, a, b, rc, prec):
    if c_nan(a) or c_nan(b): return c_pick(a, b)
    if op == 'sub': b = (b[0] ^ 1, b[1], b[2]); op = 'add'
    s = a[0] ^ b[0]
    if op == 'add':
        if c_inf(a): return IND if c_inf(b) and s else a
        if c_inf(b): return b
        (sa, ea, ma), (sb, eb, mb) = sorted(((x[0], max(x[1], 1), x[2]) for x in (a, b)), key=lambda x: x[1:], reverse=True); d = ea - eb; zero = (rc == DOWN if s else sa, 0, 0)
        if s and (d == 0 or d == 1 and ma >> 63):                                 # close path: nothing is lost
            v = (ma << d) - mb << 3 - d; n = min(67 - v.bit_length(), ea - 1); return c_round(sa, ea - n, v << n, rc, prec) if v else zero
        v = mb << 3; k = min(d, 67); v = v >> k | (v & (1 << k) - 1 != 0); v = (ma << 3) + (-v if s else v) & (1 << 68) - 1      # (without an integer bit the larger exponent need not be the larger number: 68 bits wrap)
        if v == 0: return zero
        if v >> 67: return c_round(sa, ea + 1, v >> 1 | v & 1, rc, prec)
        return c_round(sa, ea - 1, v << 1, rc, prec) if not v >> 66 and v >> 65 and ea > 1 else c_round(sa, ea, v, rc, prec)
    if op == 'mul':
        if c_inf(a) or c_inf(b): return IND if c_zero(a) or c_zero(b) else (s, 0x7FFF, TOPB)
        if c_zero(a) or c_zero(b): return s, 0, 0
        p = a[2] * b[2]; h = p >> 127; e = a[1] + b[1] - B + h; return c_round(s, e, (p >> 61 + h) << 1 | (p & (1 << 61 + h) - 1 != 0), rc, prec) if e > 0 else (s, 0, 0)
    if c_inf(a) or c_zero(b): return IND if c_inf(b) or c_zero(a) else (s, 0x7FFF, TOPB)
    if c_zero(a) or c_inf(b): return s, 0, 0
    (ma, ea), (mb, eb) = c_norm(a), c_norm(b); q, r = divmod(ma << 140, mb); return pack(s, q, ea - eb - 140, r != 0, rc, prec) if ea - eb + B - (ma < mb) > 0 else (s, 0, 0)


def c_sqrt(a, rc, prec):
    if c_nan(a): return c_quiet(a)
    if c_zero(a) or c_inf(a) and not a[0]: return a
    if a[0]: return IND
    m, e = c_norm(a); x = e - B - 63 - 140; m <<= 140 + (x & 1); r = math.isqrt(m); return pack(0, r, x >> 1, r * r != m, rc, prec)


def c_compare(a, b):
    if c_nan(a) or c_nan(b): return C3 | C2 | C0
    x, y = ((-1) ** v[0] * (max(v[1], v[2] >> 63) << 64 | v[2]) for v in (a, b)); return 0 if x > y else C0 if x < y else C3


def c_frndint(a, rc):
    if c_nan(a): return c_quiet(a)
    if c_zero(a) or c_norm(a)[1] >= B + 63: return a
    v = abs(toint(a, rc)); return pack(a[0], v, 0, 0, NEAR) if v else (a[0], 0, 0)


def c_fist(a, rc, bits):
    v = toint(a, rc) if a[1] < B + 63 else 1 << bits; return (v if -(1 << bits - 1) <= v < 1 << bits - 1 else 1 << bits - 1) & (1 << bits) - 1


def c_fst(a, rc, prec, ew):
    s, e, m = a; x = e - B + (1 << ew - 1) - 1; top = (1 << ew) - 1
    if c_nan(a) or c_inf(a) or c_zero(a) or x >= top: return fst((s, e, m | TOPB) if e else a, rc, prec, ew)
    k = 64 - prec + max(0, 1 - x); m &= TOPB - 1 if x > 0 else -1; lo, h = m & (1 << k) - 1, 1 << k - 1; v = (max(x, 0) << prec - 1) + (m >> k)          # (the integer bit is not looked at)
    return (s << prec - 1 + ew) + v + ((rc == NEAR and (lo > h or lo == h and v & 1)) or (rc == UP and lo > 0 and not s) or (rc == DOWN and lo > 0 and s == 1))


def c_fxam(a): return (C1 if a[0] else 0) | C0 if c_nan(a) else fxam(a)


def c_fscale(a, b, rc):
    if c_nan(a) or c_nan(b): return c_pick(a, b)
    if c_inf(b): return ((IND if c_inf(a) else (a[0], 0, 0)) if b[0] else (IND if c_zero(a) else (a[0], 0x7FFF, TOPB)))
    if c_zero(a) or c_inf(a): return a
    n = b[1] - B; n = 0 if n < 0 else 40000 if n > 15 else b[2] >> 63 - n; m, e = c_norm(a); e += -n if b[0] else n
    return (a[0], 0x7FFF, TOPB) if e >= 0x7FFF else (a[0], e, m) if e > 0 else (a[0], 0, m >> 1 - e)


def c_fxtract(a):
    if c_nan(a): return c_quiet(a), c_quiet(a)
    if c_inf(a) or c_zero(a): return fxtract(a)
    m, e = c_norm(a); return (a[0], B, m), fild(e - B & 0xFFFFFFFF, 32)


def c_fprem(a, b, near): return (quiet(a), None) if nan(cls(a)) and nan(cls(b)) and a[2] == b[2] else fprem(a, b, near)


RIGHT = types.SimpleNamespace(arith=arith, sqrt=sqrt, compare=compare, frndint=frndint, fist=fist, fst=fst, fxam=fxam, fprem=fprem, fscale=fscale, fxtract=fxtract, const=lambda c, rc: pack(0, K[c], -200, 1, rc), signalling=lambda x: (x[0], x[1], x[2] & ~(1 << 62)))
CORE = types.SimpleNamespace(arith=c_arith, sqrt=c_sqrt, compare=c_compare, frndint=c_frndint, fist=c_fist, fst=c_fst, fxam=c_fxam, fprem=c_fprem, fscale=c_fscale, fxtract=c_fxtract, const=lambda c, rc: pack(0, K[c], -200, 1, NEAR), signalling=lambda x: x)


# ---- operands
def special(r):
    m = lambda: r.choice([TOPB, TOPB | 1, (1 << 64) - 1, TOPB | r.getrandbits(63), TOPB | r.getrandbits(20) << 43, TOPB | r.getrandbits(11) << 40, TOPB | 1 << r.randrange(63), (1 << 64) - (1 << r.randrange(63)), TOPB | 0x3FF, TOPB | 0x400, TOPB | 0x7FFFFFFFFF, TOPB | 0x8000000000])
    k = r.random(); s = r.getrandbits(1)
    if k < 0.05: return s, 0, 0
    if k < 0.09: return s, 0x7FFF, TOPB
    if k < 0.14: return s, 0x7FFF, 3 << 62 | r.choice([0, 0, 1, r.getrandbits(62)])
    if k < 0.18: return s, 0x7FFF, TOPB | r.choice([1, 1 << 61, r.getrandbits(62) | 1])
    if k < 0.23: return s, 0, r.choice([1, r.getrandbits(63), TOPB >> 1, TOPB - 1, r.getrandbits(r.randrange(1, 63)) | 1])
    if k < 0.24: return s, 0, m()                                                # pseudo-denormal
    if k < 0.26: return s, r.choice([0x7FFF, 0x3FFF, 1, r.randrange(1, 0x7FFF)]), r.getrandbits(63)
    if k < 0.36: return s, r.choice([1, 2, 0x7FFE, 0x7FFD, r.randrange(1, 70), r.randrange(0x7FC0, 0x7FFF)]), m()
    if k < 0.46: return s, r.choice([B - 1023, B - 1022, B + 1023, B + 1024, B - 127, B - 126, B + 127, B + 128, B - 1074, B - 1075, B - 149, B - 150]) + r.choice([0, 0, 0, 1, -1, -r.randrange(55)]), m()
    if k < 0.60: v = r.choice([1, 2, 3, 5, 7, 10, 100, r.getrandbits(16) | 1, r.getrandbits(31) | 1, r.getrandbits(63) | 1, 1 << 31, (1 << 31) - 1, 1 << 15, (1 << 15) - 1, 1 << 63, (1 << 63) - 1, 1 << 53]); x = fild(v & (1 << 64) - 1, 65); return s, x[1], x[2]
    if k < 0.72: v = r.choice([1, 3, 5, 0xFFFF, 0x10001, 0xFFFFFFFF, 0x100000001, r.getrandbits(20) | 1, r.getrandbits(33) | 1, r.getrandbits(54) | 1]); x = pack(0, v, -r.choice([1, 1, 2, 3, 8]), 0, NEAR); return s, x[1], x[2]     # n + 1/2
    return s, B + r.choice([0, 0, 0, 1, -1, 2, -2, r.randrange(-70, 70), r.randrange(-300, 300), r.randrange(-5000, 5000)]), m()


def near(r, a):
    """an operand close to a: cancellation, halfway cases"""
    s, e, m = a; k = r.random()
    if k < 0.5 or e in (0, 0x7FFF): return special(r)
    if k < 0.6: return s ^ 1, e, max(TOPB, min((1 << 64) - 1, m + r.choice([0, 1, -1, 2, r.randrange(-999, 999)])))
    if k < 0.9: return r.getrandbits(1), max(1, min(0x7FFE, e + r.choice([1, -1, 63, 64, 65, -63, -64, -65, 52, 53, 54, -52, -53, -54, 23, 24, 25, -24, -25, 66, 67, -66, r.randrange(-70, 70)]))), r.choice([TOPB, TOPB | 1, (1 << 64) - 1, TOPB | r.getrandbits(63)])
    return r.getrandbits(1), e, TOPB | r.getrandbits(63)


ENC = {'fadd': 'D8C1', 'fmul': 'D8C9', 'fsub': 'D8E1', 'fsubr': 'D8E9', 'fdiv': 'D8F1', 'fdivr': 'D8F9', 'fcom': 'D8D1', 'fucom': 'DDE1', 'ftst': 'D9E4', 'fxam': 'D9E5', 'fsqrt': 'D9FA', 'frndint': 'D9FC', 'fscale': 'D9FD', 'fxtract': 'D9F4', 'fchs': 'D9E0', 'fabs': 'D9E1',
       'faddp': 'DEC1', 'fmulp': 'DEC9', 'fsubp': 'DEE9', 'fsubrp': 'DEE1', 'fdivp': 'DEF9', 'fdivrp': 'DEF1', 'fxch': 'D9C9', 'fld1': 'D9E8', 'fldl2t': 'D9E9', 'fldl2e': 'D9EA', 'fldpi': 'D9EB', 'fldlg2': 'D9EC', 'fldln2': 'D9ED', 'fldz': 'D9EE'}
CONST = {'fld1': (1, 0, 0), 'fldz': (0, 0, 0)}                                    # the others: digits below


def constants():
    from decimal import Decimal as D, getcontext
    getcontext().prec = 90; pi = D('3.14159265358979323846264338327950288419716939937510582097494459230781640628620899862803482534211706798'); l2, l10 = D(2).ln(), D(10).ln()
    return {'fldl2t': l10 / l2, 'fldl2e': 1 / l2, 'fldpi': pi, 'fldlg2': l2 / l10, 'fldln2': l2}


K = {k: int(v * (1 << 200)) for k, v in constants().items()}


MIX = (['fadd'] * 5 + ['fsub', 'fsubr'] * 2 + ['fmul'] * 4 + ['fdiv', 'fdivr'] * 3 + ['fsqrt'] * 3 + ['fcom', 'fucom', 'ftst', 'fxam', 'fcomi'] + ['frndint'] * 2 + ['fscale'] * 3 + ['fxtract', 'fchs', 'fabs', 'const'] + ['fprem', 'fprem1'] * 3 +
        ['fst32', 'fst64', 'fst32', 'fst64', 'fst80', 'fist16', 'fist32', 'fist64', 'fld32', 'fld64', 'fild16', 'fild32', 'fild64', 'fadd32', 'fadd64', 'fmul32', 'fmul64', 'fdiv32', 'fdiv64', 'fdivr32', 'fsub64', 'fsubr32', 'fiadd16', 'fiadd32', 'fimul16', 'fimul32', 'fidiv32', 'fidivr16', 'fisub16', 'fisubr32', 'ficom16', 'ficom32', 'fcom32', 'fcom64',
         'faddp', 'fmulp', 'fsubp', 'fsubrp', 'fdivp', 'fdivrp', 'fcmov', 'fxch'])
CONSTS = [x for x in ENC if x.startswith('fld')]
TRANS = {'fyl2x': 'D9F1', 'fyl2xp1': 'D9F9', 'fpatan': 'D9F3', 'f2xm1': 'D9F0', 'fptan': 'D9F2', 'fsin': 'D9FE', 'fcos': 'D9FF', 'fsincos': 'D9FB'}


def select(rx):
    """the instructions whose whole name matches: (those of make(), constants, transcendental ones and pow, a sequence of them)"""
    hit = lambda n: re.fullmatch(rx or '.*', n); c = CONSTS if hit('const') else [n for n in CONSTS if hit(n)]
    return [k for k in MIX if (c if k == 'const' else hit(k))], c, [n for n in (*TRANS, 'pow') if hit(n)]


def make(r, first=MIX, consts=CONSTS, M=RIGHT):
    """(name, control word, st0, st1, code, expected results, memory operand, expected memory result, condition codes or None, mask, classes of the operands). M: CORE instead of RIGHT gives what the core delivers"""
    rc, pc = r.randrange(4), r.choice([3, 3, 3, 2, 2, 0]); prec = {3: 64, 2: 53, 0: 24}[pc]; cw = 0x3F | 0x40 | pc << 8 | rc << 10; a = special(r); b = near(r, a)
    k = r.choice(first)
    ca, cb = cls(a), cls(b); use = 2; X = lambda s: bytes.fromhex(s); mem = b''; cc = None; cm = 0; out = b''
    if k in ('fadd', 'fsub', 'fsubr', 'fmul', 'fdiv', 'fdivr'): t = k[1:]; x, y = (b, a) if t[-1] == 'r' and t != 'r' else (a, b); res = [M.arith(t.rstrip('r') if t.endswith('r') else t, x, y, rc, prec)]; code = X(ENC[k])
    elif k in ('faddp', 'fmulp', 'fsubp', 'fsubrp', 'fdivp', 'fdivrp'):            # DE E8: FSUBP st1 = st1 - st0
        t = k[1:-1]; x, y = (a, b) if t.endswith('r') else (b, a); res = [M.arith(t.rstrip('r') if t.endswith('r') else t, x, y, rc, prec)]; code = X(ENC[k])
    elif k == 'fsqrt': res = [M.sqrt(a, rc, prec)]; code = X(ENC[k]); use = 1
    elif k in ('fcom', 'fucom'): res = [a]; code = X(ENC[k]); cc = M.compare(a, b); cm = C0 | C1 | C2 | C3
    elif k == 'ftst': res = [a]; code = X(ENC[k]); cc = M.compare(a, (0, 0, 0)); cm = C0 | C1 | C2 | C3; use = 1
    elif k == 'fxam': res = [a]; code = X(ENC[k]); cc = M.fxam(a); cm = C0 | C1 | C2 | C3; use = 1
    elif k == 'fcomi':                                                            # flags -> EAX -> memory
        i = M.compare(a, b); res = [a]; fl = {0: 0, C0: 1, C3: 0x40}.get(i, 0x45); code = X(r.choice(['DBF1', 'DBE9'])) + X('9C') + X('58') + X('25') + struct.pack('<I', 0x8D5) + X('A3') + b'OUT4'; out = struct.pack('<I', fl)
    elif k == 'frndint': res = [M.frndint(a, rc)]; code = X(ENC[k]); use = 1
    elif k == 'fscale': b = r.choice([b, b, fild(r.choice([0, 1, 2, 3, 63, 64, 1023, 1024, 16382, 16383, 16445, 16446, 32767, 40000]), 32), fild(-r.choice([1, 2, 63, 64, 1022, 1074, 16382, 16445, 16446, 16447, 32766, 32768, 40000]) & 0xFFFFFFFF, 32)]); res = [M.fscale(a, b, rc)]; code = X(ENC[k])
    elif k == 'fxtract': res = list(M.fxtract(a)); code = X(ENC[k]); use = 1
    elif k == 'fchs': res = [(a[0] ^ 1, a[1], a[2])]; code = X(ENC[k])
    elif k == 'fabs': res = [(0, a[1], a[2])]; code = X(ENC[k])
    elif k == 'const': c = r.choice(consts); k = c; res = [M.const(c, rc) if c in K else (0, B, TOPB) if c == 'fld1' else (0, 0, 0)]; code = X(ENC[c]); use = 0
    elif k in ('fprem', 'fprem1'):
        if r.random() < 0.6 and cb == 'norm' and ca == 'norm': a = (a[0], max(1, min(0x7FFE, b[1] + r.choice([0, 1, 2, 3, 5, 10, 30, 62, 63, 64, 65, 100, 1000, -1, -2, -3]))), a[2])
        if ca == cb == 'norm' and a[1] - b[1] > 4000: a = (a[0], b[1] + r.randrange(200) if b[1] + 200 < 0x7FFF else b[1], a[2])
        if k == 'fprem1' and ca == cb == 'norm' and a[1] < 0x7FFE and r.random() < 0.3: a = (a[0], a[1], a[2] | r.getrandbits(1)); b = (b[0], a[1] + 1, TOPB | (a[2] & TOPB - 1) >> r.randrange(1, 64))      # b/2 < a < b
        z, cc = M.fprem(a, b, k[-1] == '1'); res = [z]; cm = C0 | C1 | C2 | C3 if cc is not None else 0; cc = cc or 0
        code = X('D9F8' if k == 'fprem' else 'D9F5') + X('9BDFE0') + X('F6C404') + X('75F6')      # again until C2 = 0
    elif k in ('fst32', 'fst64'): w = k == 'fst32'; v = M.fst(a, rc, *((24, 8) if w else (53, 11))); out = v.to_bytes(4 if w else 8, 'little'); res = [a]; code = X('D915' if w else 'DD15') + b'OUT4'; use = 1
    elif k == 'fst80': res = [b]; out = struct.pack('<QH', a[2], a[1] | a[0] << 15); code = X('DB3D') + b'OUT4'
    elif k.startswith('fist'): w = int(k[4:]); out = M.fist(a, rc, w).to_bytes(w // 8, 'little'); res = [b]; code = X({16: 'DF1D', 32: 'DB1D', 64: 'DF3D'}[w]) + b'OUT4'; use = 1
    elif k in ('fld32', 'fld64') or re.fullmatch(r'f(add|mul|div|divr|sub|subr|com)(32|64)', k):
        w = k.endswith('32'); p = (24, 8) if w else (53, 11); q = b if r.random() < 0.6 else special(r); v = fst(q, rc, *p)
        if r.random() < 0.12: v = r.choice([1, (1 << p[0] - 1) - 1, r.getrandbits(p[0] - 1), ((1 << p[1]) - 1 << p[0] - 1) | r.getrandbits(p[0] - 2) | 1]) | r.getrandbits(1) << 31 + 32 * (not w)   # denormal, signalling NaN
        mem = v.to_bytes(4 if w else 8, 'little'); c = fld(v, *p); sn = (v >> p[0] - 1 & (1 << p[1]) - 1) == (1 << p[1]) - 1 and v & (1 << p[0] - 1) - 1 and not v >> p[0] - 2 & 1
        use = 1; t = k[1:-2]
        if t == 'ld': res = [c]; code = X('D905' if w else 'DD05') + b'INP4'; use = 0
        elif t == 'com': res = [a]; code = X('D815' if w else 'DC15') + b'INP4'; cc = M.compare(a, c); cm = C0 | C1 | C2 | C3
        else:
            g = {'add': 0, 'mul': 1, 'sub': 4, 'subr': 5, 'div': 6, 'divr': 7}[t]; code = bytes([0xD8 if w else 0xDC, 5 | g << 3]) + b'INP4'; d = M.signalling(c) if sn else c     # (a signalling NaN loses against a quiet one)
            x, y = (d, a) if t.endswith('r') else (a, d); res = [M.arith(t.rstrip('r') if t.endswith('r') else t, x, y, rc, prec)]
    elif k.startswith('fi'):                                                      # fild16 .. ficom32
        w = int(k[-2:]); t = k[2:-2]; v = r.choice([0, 1, (1 << w) - 1, 1 << w - 1, (1 << w - 1) - 1, r.getrandbits(w), r.getrandbits(w)]); mem = v.to_bytes(w // 8, 'little'); c = fild(v, w); use = 1
        if t == 'ld': res = [c]; code = X({16: 'DF05', 32: 'DB05', 64: 'DF2D'}[w]) + b'INP4'; use = 0
        elif t == 'com': res = [a]; code = X('DE15' if w == 16 else 'DA15') + b'INP4'; cc = M.compare(a, c); cm = C0 | C1 | C2 | C3
        else: g = {'add': 0, 'mul': 1, 'sub': 4, 'subr': 5, 'div': 6, 'divr': 7}[t]; code = bytes([0xDE if w == 16 else 0xDA, 5 | g << 3]) + b'INP4'; x, y = (c, a) if t.endswith('r') else (a, c); res = [M.arith(t.rstrip('r') if t.endswith('r') else t, x, y, rc, prec)]
    elif k == 'fcmov':
        i, f = r.randrange(8), r.getrandbits(12) & 0x45; take = [f & 1, f & 0x40, f & 0x41, f & 4][i & 3]; take = bool(take) != bool(i & 4); res = [b if take else a]
        code = X('68') + struct.pack('<I', f | 2) + X('9D') + bytes([0xDB if i & 4 else 0xDA, 0xC1 | (i & 3) << 3])
    elif k == 'fxch': res = [b, a]; code = X(ENC[k])
    else: raise ValueError(f'no instruction {k}')
    return k, cw, a, b, code, res, mem, out, cc, cm, (cls(a), cls(b))[:use]


SLOT, IN, CODE = 96, 0x200000, 0x10010


def build(T):
    c, d = bytearray(), bytearray()
    for i, (k, cw, a, b, code, res, mem, out, *_) in enumerate(T):
        s = IN + i * SLOT; s4 = lambda o: struct.pack('<I', s + o)
        d += struct.pack('<QHQHH', a[2], a[1] | a[0] << 15, b[2], b[1] | b[0] << 15, cw) + b'\0\0' + mem.ljust(12, b'\0') + bytes(SLOT - 36)
        c += b'\xDB\xE3\xD9\x2D' + s4(20) + b'\xDB\x2D' + s4(10) + b'\xDB\x2D' + s4(0) + code.replace(b'OUT4', s4(68)).replace(b'INP4', s4(24)) + b'\xDD\x3D' + s4(36)          # FNSTSW
        c += b''.join(b'\xDB\x3D' + s4(40 + 14 * j) for j in range(len(res)))
    return bytes(c + b'\xF4'), bytes(d)


class NoSimulator(Exception): pass
class Stuck(Exception): pass


def execute(tb, T, flags=()):
    """the memory with the results. A program that does not come to its end is a result (Stuck); a simulator that is not there, cannot be started or says nothing about the program is not (NoSimulator)"""
    if not T: return b''
    c, d = build(T)
    with tempfile.TemporaryDirectory() as td:
        open(td + '/c', 'wb').write(c); open(td + '/d', 'wb').write(d)
        p = subprocess.run(['nice', '-n', '15', tb, '--bin', td + '/c', '--load', f'{CODE:x}', '--entry', f'{CODE:x}', '--extra', f'{IN:x}:{td}/d', '--max-cycles', str(len(T) * 20000 + 100000), '--ddr-lat', '5', '--dump-mem', f'{IN:x}:{len(d)}', *flags], capture_output=True, text=True); o = p.stdout; e = p.stderr.strip()[-300:].replace('\n', ' | ')
    if 'STATUS=HALT' not in o:
        x = re.search('STATUS=.*', o)
        if x or re.search('%Error|%Fatal|Assertion', o + e): raise Stuck(f'the program did not come to its end: {x[0] if x else e or o[-300:]} (exit code {p.returncode})')
        raise NoSimulator(f'cannot start the simulator {tb}, or it says nothing: {e} (exit code {p.returncode})')
    return bytes.fromhex(re.search(r'MEM [0-9a-f]+:(.*)', o)[1].replace(' ', ''))


def show(x): return f"{'-' if x[0] else '+'}{x[1]:04x}:{x[2]:016x}"


# ---- transcendental instructions
def ex80(f):
    m, e = math.frexp(abs(f)); return (1 if math.copysign(1, f) < 0 else 0, e - 1 + B, int(m * 2 ** 64)) if f else (int(math.copysign(1, f) < 0), 0, 0)


def special_operands():
    """(instruction, code, st0, st1, results from the top, C2) from the tables of the manual"""
    Z, NZ, INF, NINF, F, NF, ONE = ex80(0.0), ex80(-0.0), (0, 0x7FFF, TOPB), (1, 0x7FFF, TOPB), ex80(3.5), ex80(-3.5), ex80(1.0); T = []; pi = lambda n, d: pack(int(n < 0), K['fldpi'] * abs(n) // d, -200, 1, NEAR); P = pi(1, 1); H = pi(1, 2)
    BIG, NB, Q, S = (0, B + 63, TOPB), (1, B + 70, TOPB | 5), (0, 0x7FFF, 0xC123456789ABCDEF), (1, 0x7FFF, 0x8123456789ABCDEF); SQ = quiet(S); neg = lambda x: (1, x[1], x[2])
    def t(n, c, *L): T.extend((n, bytes.fromhex(c), a, b, r if isinstance(r, list) else [r], c2) for a, b, r, c2 in ((*x, 0)[:4] for x in L))
    t('fpatan', 'D9F3', (INF, INF, pi(1, 4)), (INF, NINF, pi(-1, 4)), (NINF, INF, pi(3, 4)), (NINF, NINF, pi(-3, 4)), (INF, F, Z), (INF, NF, NZ), (NINF, F, P), (NINF, NF, neg(P)), (F, INF, H), (NF, NINF, neg(H)), (F, Z, Z), (F, NZ, NZ), (NF, Z, P), (NF, NZ, neg(P)), (Z, Z, Z), (Z, NZ, NZ), (NZ, Z, P), (NZ, NZ, neg(P)), (Z, F, H), (NZ, F, H), (Z, NF, neg(H)), (Q, F, Q), (F, S, SQ), (Q, S, Q), (S, Q, Q))
    t('fyl2x', 'D9F1', (Z, F, NINF), (Z, NF, INF), (NZ, F, NINF), (Z, Z, IND), (Z, INF, NINF), (Z, NINF, INF), (NF, F, IND), (NINF, F, IND), (ONE, F, Z), (ONE, NF, NZ), (ONE, INF, IND), (INF, F, INF), (INF, NF, NINF), (INF, Z, IND), (ex80(.5), INF, NINF), (ex80(2.), INF, INF), (ex80(2.), NINF, NINF), (ex80(8.), F, ex80(10.5)), (ex80(.25), F, ex80(-7.)), (F, Z, Z), (ex80(.5), Z, NZ), (Q, F, Q), (F, S, SQ))
    t('fyl2xp1', 'D9F9', (Z, F, Z), (NZ, F, NZ), (Z, NF, NZ), (NZ, NF, Z), (Z, INF, IND), (Q, F, Q)); t('f2xm1', 'D9F0', (Z, ONE, Z), (NZ, ONE, NZ), (ONE, ONE, ONE), (ex80(-1.), ONE, ex80(-.5)), (Q, ONE, Q), (S, ONE, SQ))
    for n, c, z in (('fsin', 'D9FE', NZ), ('fcos', 'D9FF', ONE)): t(n, c, (INF, ONE, IND), (NINF, ONE, IND), (BIG, ONE, [BIG, ONE], 1), (NB, ONE, [NB, ONE], 1), (NZ, ONE, z), (Q, ONE, Q), (S, ONE, SQ))
    t('fsincos', 'D9FB', (Z, F, [ONE, Z, F]), (NZ, F, [ONE, NZ, F]), (INF, F, [IND, IND, F]), (BIG, F, [BIG, F], 1), (NB, F, [NB, F], 1), (Q, F, [Q, Q, F])); t('fptan', 'D9F2', (Z, F, [ONE, Z, F]), (NZ, F, [ONE, NZ, F]), (INF, F, [IND, IND, F]), (BIG, F, [BIG, F], 1), (NB, F, [NB, F], 1), (Q, F, [Q, Q, F]))
    return T


def results(q, n):
    r = []
    for j in range(n): v, e = struct.unpack_from('<QH', q, 40 + 14 * j); r.append((e >> 15, e & 0x7FFF, v))
    return r


# Exact values of the transcendental functions: fixed point with FP fraction bits, integers only (nothing from tools/x87_trans_gen.py, nothing from sim/ut/trans.cpp)
FP = 420; FONE = 1 << FP


def _pi():
    def at(n):                                                                    # atan(1/n)
        s = t = (FONE << 32) // n; k, g = 1, -1
        while t: t //= n * n; k += 2; s += g * (t // k); g = -g
        return s
    return 4 * (4 * at(5) - at(239)) >> 32


def f_atanh(z):                                                                   # small |z|
    s = t = z; y = z * z >> FP; k = 1
    while abs(t) > 1: t = t * y >> FP; k += 2; s += t // k
    return s


def f_ln(m):                                                                      # m near 1 .. 2; five square roots first
    for _ in range(5): m = math.isqrt(m << FP)
    return f_atanh((m - FONE << FP) // (m + FONE)) << 6


def f_atan(q):                                                                    # 0 <= q <= 1; the argument is halved five times
    for _ in range(5): q = (q << FP) // (FONE + math.isqrt(FONE * FONE + q * q))
    s = t = q; y = q * q >> FP; k = 1
    while abs(t) > 1: t = -(t * y >> FP); k += 2; s += t // k
    return s << 5


def f_sincos(v):                                                                  # v >= 0
    q = (v + (FPI >> 2)) // (FPI >> 1); x = v - (q * FPI >> 1); y = x * x >> FP; S = []
    for t, k in ((x, 1), (FONE, 0)):
        s = t
        while abs(t) > 1: t = -(t * y >> FP) // ((k + 1) * (k + 2)); k += 2; s += t
        S.append(s)
    s, c = S; return ((s, c), (c, -s), (-s, -c), (-c, s))[q & 3]


FPI, FLN2 = _pi(), f_ln(FONE * 2)
fix = lambda M, X: M << FP + X if FP + X >= 0 else M >> -(FP + X)


def exact(n, a, b):
    """exact results of an instruction from the top of the stack, each as (integer N, exponent E): N * 2^E"""
    (ma, xa), (mb, xb) = val(a), val(b); sa, sb = (-1) ** a[0], (-1) ** b[0]
    if n in ('fsin', 'fcos', 'fsincos', 'fptan'):
        s, c = f_sincos(fix(ma, xa)); s *= sa
        return {'fsin': [(s, -FP)], 'fcos': [(c, -FP)], 'fsincos': [(c, -FP), (s, -FP)], 'fptan': [(1, 0), ((s << FP) // c, -FP)]}[n]
    if n == 'f2xm1':
        v = sa * fix(ma, xa) * FLN2 >> FP; s = t = v; k = 1
        while abs(t) > 1: k += 1; t = (t * v >> FP) // k; s += t
        return [(s, -FP)]
    if n == 'fpatan':                                                             # atan(st1 / st0)
        d = xb - xa; y, x = (mb << d, ma) if d >= 0 else (mb, ma << -d); v = f_atan((min(x, y) << FP) // max(x, y))
        if y > x: v = (FPI >> 1) - v
        return [(sb * (v if sa > 0 else FPI - v), -FP)]
    if n == 'fyl2x': h = ma.bit_length() + xa; v = ma << FP - ma.bit_length()     # 1/2 <= v < 1
    else: v = FONE + sa * fix(ma, xa); h = v.bit_length() - FP; v = v >> h if h >= 0 else v << -h
    if v < FONE * 3 // 4: v <<= 1; h -= 1                                         # (3/4 .. 3/2: nothing is lost next to 1)
    return [(((h * FLN2 + f_ln(v) << FP) // FLN2) * sb * mb, xb - FP)]


HARD = [(int(e), int(m, 16)) for e, m in re.findall(r'\{(-?\d+), (0x[0-9a-f]+)ull\}', open(ROOT + '/sim/ut/trans_hard.h').read())]      # closest to multiples of pi/2


def argument(n, r):
    """operands where an implementation can go wrong: next to multiples of pi/4, near 1, tiny ones, edges of tables (multiples of 1/512), all exponents"""
    s = r.getrandbits(1); m = r.choice([TOPB | r.getrandbits(63)] * 4 + [TOPB, (1 << 64) - 1, TOPB | r.getrandbits(r.randrange(1, 40)), TOPB | r.getrandbits(20) << 43]); k = r.random(); y = (r.getrandbits(1), B + r.randrange(-6, 7), TOPB | r.getrandbits(63))
    def at(N, X): v = pack(s, N, X, 0, NEAR); return s, v[1], max(TOPB, min((1 << 64) - 1, v[2] + r.randrange(-3, 4)))
    if n in ('fsin', 'fcos', 'fsincos', 'fptan'):
        if k < 0.25: e, m = r.choice(HARD); return (s, B + e, m), y
        if k < 0.5: return at(r.randrange(1, 1 << r.randrange(1, 60)) * FPI, -FP - 2), y
        return (s, B + r.choice([r.randrange(-39, 63), r.randrange(-8, 6)]), m), y
    if n == 'f2xm1': return (at(r.randrange(1, 512), -9) if k < 0.3 else (s, B - r.choice([r.randrange(1, 90), r.randrange(1, 12)]), m)), y
    if n == 'fpatan':
        if k < 0.4: q = r.randrange(1, 257); v = pack(0, y[2] * q, -8, 0, NEAR); return y, (s, v[1] - 63 + y[1] - B, v[2])      # quotient i/256
        return (s, B + r.choice([0, r.randrange(-30, 30), r.randrange(-90, 90)]), m), y
    if n == 'fyl2x':
        if k < 0.4: return (0, B, TOPB | r.getrandbits(r.randrange(1, 63))) if k < 0.2 else (0, B - 1, (1 << 64) - 1 - r.getrandbits(r.randrange(1, 62))), y
        return ((0, B + r.randrange(-3, 4), at(512 + r.randrange(512), -9)[2]) if k < 0.6 else (0, r.choice([B + r.randrange(-20, 20), r.randrange(1, 0x7FFF)]), m)), y
    if k < 0.3: N = r.randrange(-149, 211); s = int(N < 0); return (at(abs(N) or 1, -9)), y                                    # -0.29 .. 0.41, the range of the manual
    return (s, B - r.choice([r.randrange(3, 90), r.randrange(3, 14)]), m), y


# largest error in units of the last place: one rounding for the first ones; y * log2(x) and sin / cos are products and quotients of rounded numbers
LIMIT = {'fsin': 0.51, 'fcos': 0.51, 'fsincos': 0.51, 'fpatan': 0.51, 'f2xm1': 0.51, 'fyl2x': 1.51, 'fyl2xp1': 1.51, 'fptan': 2.52}


def accuracy(a, r, bad, tot, ops):
    T, W = [], {}
    for n, c in ops.items():
        for i in range(max(20, a.n // 20)): x, y = argument(n, r); T.append((n, 0x3F | r.choice([3, 3, 2, 0]) << 8 | r.choice([0, 0, 0, 1, 2, 3]) << 10, x, y, bytes.fromhex(c), [x, y][:2 if n in ('fptan', 'fsincos') else 1], b'', b'', None, 0, ()))
    m = b''.join(execute(a.tb, T[i:i + 1500]) for i in range(0, len(T), 1500))
    for i, (n, cw, x, y, _, res, *_) in enumerate(T):
        rc = cw >> 10 & 3; tot[n, T[i][4].hex()] += 1
        for g, (N, E) in zip(results(m[i * SLOT:(i + 1) * SLOT], len(res)), exact(n, x, y)):
            if N == 0:
                if g[1:] != (0, 0): bad[n].append(f'{n} cw={cw:04x} st0={show(x)} st1={show(y)}: {show(g)} want zero')
                continue
            M, X = val(g); k = min(X, E); d = ((-1) ** g[0] * M << X - k) - (N << E - k); u = N.bit_length() + E - 64 - k; d = max(-1 << 80, min(1 << 80, d << 40 >> u if u >= 0 else d << 40 - u)) / 2 ** 40      # (got - exact) in units of the last place
            lim = LIMIT[n]; w = max(W.get(n, (0,))[0], abs(d) if rc == NEAR else 0); W[n] = (w,)
            if lim > 0.6: ok = abs(d) <= lim + (rc != NEAR) * lim
            else: ok = abs(d) <= lim if rc == NEAR else {DOWN: -1.01 < d < 0.01, UP: -0.01 < d < 1.01, ZERO: -1.01 < (d if N > 0 else -d) < 0.01}[rc]
            if not ok: bad[n].append(f'{n} cw={cw:04x} st0={show(x)} st1={show(y)}: {show(g)} is {d:.3f} units of the last place from the exact value')
    if W: print('largest errors to nearest, units of the last place of 64 bits: ' + ', '.join(f'{n} {w[0]:.4f}' for n, w in W.items()))


def transcendental(a, r, bad, ex, tot, sel):
    L = [s for s in special_operands() if s[0] in sel]; m = execute(a.tb, [(n, 0x37F, x, y, c, res, b'', b'', None, 0, ()) for n, c, x, y, res, _ in L])
    for i, (n, c, x, y, res, c2) in enumerate(L):
        tot[n, c.hex()] += 1; e, o = judge_special(m[i * SLOT:(i + 1) * SLOT], n, x, y, res, c2)
        if e: (ex[o] if o and not a.open else bad[n]).append(f'{n} st0={show(x)} st1={show(y)}: {e}')
    ops = {n: c for n, c in TRANS.items() if n in sel}; T = []; accuracy(a, r, bad, tot, ops)
    for n, c in ops.items():
        for i in range(max(8, a.n // 200)):
            x = ex80({'fyl2x': r.choice([r.uniform(.01, 3), 10.0, r.uniform(1, 1e6)]), 'fyl2xp1': r.uniform(-.2, .2), 'f2xm1': r.uniform(-1, 1)}.get(n, r.uniform(-20, 20))); y = ex80(r.choice([3.0, r.uniform(-9, 9), r.uniform(1, 300)])); x = (x[0], x[1], x[2] | r.getrandbits(11))
            for cw in (0x37F, 0x27F, 0x07F): T.append((n, cw, x, y, bytes.fromhex(c), [x, y][:2 if n in ('fptan', 'fsincos') else 1], b'', b'', None, 0, ()))
    P = [(x, y, cw) for x, y in ((10.0, 2.0), (3.0, 4.0), (10.0, 3.0), (5.0, 3.0), (7.0, 5.0)) for cw in (0x37F, 0x27F) if 'pow' in sel]
    T += [('pow', cw, ex80(x), ex80(y), bytes.fromhex('D9F1D9C0D9FCDCE9D9C9D9F0D9E8DEC1D9FDDDD9DD15') + b'OUT4', [ex80(1.0)], b'', b'', None, 0, ()) for x, y, cw in P]; m = execute(a.tb, T)      # y * log2(x), integer part, 2^fraction - 1, + 1, scale
    for i in range(0, len(T) - len(P), 3):
        n = T[i][0]; v = [results(m[(i + k) * SLOT:(i + k + 1) * SLOT], len(T[i][5])) for k in range(3)]; tot[n, T[i][4].hex()] += 3
        for k, cw in ((1, 0x27F), (2, 0x07F)):
            if v[k] != v[0]: bad[n].append(f'{n} st0={show(T[i][2])} st1={show(T[i][3])} cw={cw:04x}: {" ".join(map(show, v[k]))} want {" ".join(map(show, v[0]))}')
    for i, (x, y, cw) in enumerate(P):
        q = m[(len(T) - len(P) + i) * SLOT:]; v = struct.unpack_from('<d', q, 68)[0]; tot['pow', 'd9f1...'] += 1
        if v != x ** y: bad['pow'].append(f'pow({x:g}, {y:g}) with cw={cw:04x}: {v!r} want {x ** y!r}')


def differs(q, k, cw, x, y, code, res, mem, out, cc, cm, use):
    """what is different in the slot of a case"""
    sw = q[36] | q[37] << 8; e = [f'result{j} {show(g)} want {show(w)}' for j, (g, w) in enumerate(zip(results(q, len(res)), res)) if g != w]
    if q[68:68 + len(out)] != out: e.append(f'memory {q[68:68 + len(out)][::-1].hex()} want {out[::-1].hex()}')
    if cc is not None and (sw ^ cc) & cm: e.append(f'codes {sw & cm:04x} want {cc & cm:04x}')
    return '; '.join(e)


def judge(q, c, state, first=MIX, consts=CONSTS):
    """the slot of the case c: (what is wrong, name in OPEN or KNOWN if it is exactly what CORE gives). state: of the random numbers from which make() has made the case"""
    e = differs(q, *c)
    if not e: return '', ''
    r = random.Random(); r.setstate(state); e2 = differs(q, *make(r, first, consts, CORE)); o = reason(c[0], c[-1], c[5]); return (e, o) if not e2 else (e if e2 == e else f'{e} (and as {o} is known: {e2})', '')


def judge_special(q, n, x, y, res, c2):
    """the same for the special operands of the transcendental instructions"""
    g = results(q, len(res)); sw = q[36] | q[37] << 8; C = sw >> 10 & 1
    if g == res and C == c2: return '', ''
    one = ex80(1.0); o, z = ('push', [x, x] if n == 'fsincos' else [one, one]) if c2 and n in ('fptan', 'fsincos') else ('tan', [one, *res[1:]]) if n == 'fptan' else ('', None); return f'{" ".join(map(show, g))}, C2={C}, want {" ".join(map(show, res))}, C2={c2}', o if g == z and C == c2 else ''


def compared(a, r, bad, ex, tot, first, consts):
    """the first part: against exact arithmetic"""
    left = a.n
    while left > 0:
        T, S = [], []
        for _ in range(min(left, 1500)): S.append(r.getstate()); T.append(make(r, first, consts))
        left -= len(T); m = execute(a.tb, T)
        for i, c in enumerate(T):
            k, cw, x, y, code, _, mem, *_ = c; tot[k, code[:2].hex() if k != 'fcmov' else code[6:].hex()] += 1; e, o = judge(m[i * SLOT:(i + 1) * SLOT], c, S[i], first, consts)
            if e: (ex[o] if o and not (a.open if o in OPEN else a.strict) else bad[k]).append(f'{k} cw={cw:04x} st0={show(x)} st1={show(y)}' + (f' mem={mem[::-1].hex()}' if mem else '') + ': ' + e)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('--tb', default=ROOT + '/sim/tb_k62'); ap.add_argument('--n', type=int, default=3000); ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--only', default=''); ap.add_argument('--strict', action='store_true', help='count the known limits as errors'); ap.add_argument('--open', action='store_true', help='count the open defects as errors'); ap.add_argument('-v', action='store_true'); a = ap.parse_args()
    r = random.Random(a.seed); bad, ex, tot = collections.defaultdict(list), collections.defaultdict(list), collections.Counter()
    try: first, consts, sel = select(a.only)
    except re.error as x: print(f'nothing was tested: --only {a.only}: {x}'); sys.exit(2)
    if not first + sel: print(f'nothing was tested: there is no instruction with the name {a.only}, only {", ".join(sorted({*MIX, *CONSTS, *TRANS, "pow"}))}'); sys.exit(2)
    try:
        if first: compared(a, r, bad, ex, tot, first, consts)
        if sel: transcendental(a, r, bad, ex, tot, sel)
    except Stuck as x: print(f'WRONG: {x}'); sys.exit(1)
    except NoSimulator as x: print(x); sys.exit(2)
    for o, L in sorted(ex.items()): print(f'exempted, {o}, {len(L)} cases: {({**OPEN, **KNOWN})[o]}\n      e.g. {L[0].replace(" want ", " instead of ")}')
    n = collections.Counter(); [n.update({k: v}) for (k, _), v in tot.items()]; made = collections.defaultdict(list); [made[k].append(f'{c} {v}') for (k, c), v in sorted(tot.items())]
    for k, L in sorted(bad.items()): print(f'{k}: {len(L)}/{n[k]} wrong'); [print('   ', t) for t in L[:30 if a.v else 4]]
    nb, ne, n = sum(map(len, bad.values())), {o: len(L) for o, L in sorted(ex.items())}, sum(n.values()); print('made: ' + ', '.join(f'{k} ({", ".join(v)})' for k, v in made.items()))
    print(f'=== x87 exact: {n} cases of {len(made)} instructions: {n - nb - sum(ne.values())} exact, {sum(ne.values())} exempted' + (f' ({", ".join(f"{o}: {v}" for o, v in ne.items())})' if ne else '') + f', {nb} wrong ==='); sys.exit(1 if nb else 0 if n else 2)


if __name__ == '__main__': main()
