#!/usr/bin/env python3
"""
Writes sim/ut/trans_hard.h: numbers of 64 bits next to multiples of pi/2, the hard operands of FSIN and FCOS (used by sim/ut/trans.cpp and sim/x87_exact.py).

  python3 sim/ut/trans_hard.py

x = m * 2^(e - 63), 2^63 <= m < 2^64; x * 2/pi = integer + f. The unit needs 2/pi at the place e + s for a result of 64 bits, s: leading zeros of f. The list has for
every exponent the two numbers with the smallest |f|, and numbers with chosen s, so that every place e + s from 60 up to the largest possible one occurs. They come
from the convergents K of a = 2/pi * 2^(e - 63): adding K to m moves f by the small amount K * a - integer. Integers only.
"""
import os
import random

N = 400                                                                           # fraction bits


def two_over_pi():
    def at(n):                                                                    # atan(1/n)
        s = t = (1 << N + 80) // n
        k, g = 1, -1
        while t:
            t //= n * n
            k += 2
            s += g * (t // k)
            g = -g
        return s
    return (2 << 2 * N + 80) // (4 * (4 * at(5) - at(239)))


A, ONE = two_over_pi(), 1 << N


def fraction(m, a):
    f = m * a % ONE
    return f - ONE if f > ONE // 2 else f


def convergents(a):
    p, q, k0, k1 = ONE, a, 0, 1
    L = []
    while q and k1 < 1 << 64:
        L.append(k1)
        t = p // q
        p, q, k0, k1 = q, p - t * q, k1, t * k1 + k0
    return L


def zeros(f):
    return N - abs(f).bit_length()


def best(a, n):
    """the n numbers with the smallest |f|: all of them are sums of small multiples of two neighbouring convergents"""
    L = convergents(a)
    c = {u * k0 + v * k1 for k0, k1 in zip(L, L[1:]) if k1 > 1 << 52 for v in range(-8, 9) for u in range(-64, 65)}
    return sorted((m for m in c if 1 << 63 <= m < 1 << 64), key=lambda m: abs(fraction(m, a)))[:n]


def chosen(a, s, r):
    """a number whose f has s leading zeros"""
    L = [(k, fraction(k, a)) for k in convergents(a) if k < 1 << 62]
    for _ in range(2000):
        m = r.randrange((1 << 63) + (1 << 61), (1 << 64) - (1 << 61))
        want = r.choice([1, -1]) * r.randrange(ONE >> s + 1, ONE >> s)
        for k, d in L:
            t = (want - fraction(m, a)) // d
            m += t * k if abs(t * k) < 1 << 61 else 0
            if 1 << 63 <= m < 1 << 64 and zeros(fraction(m, a)) == s:
                return m
    return None


def main():
    r = random.Random(1)
    L, near = [], {}                                                              # near: the closest numbers by their place e + s
    F = {e: (A * 2 ** (e + 1) >> 64) % ONE for e in range(-1, 63)}
    for e, a in F.items():
        B = best(a, 60)
        L += [(e, m) for m in B[:2]]
        for m in B[2:]:
            near.setdefault(e + zeros(fraction(m, a)), []).append((e, m))
    for place in range(60, 136):
        found = []
        for _ in range(12 if place < 126 else 0):
            e = r.randrange(max(-1, place - 63), 63)
            m = chosen(F[e], place - e, r)
            if m:
                found.append((e, m))
            if len(found) == 3:
                break
        found += near.get(place, [])[:3 - len(found)]
        L += found
    have = {e + zeros(fraction(m, F[e])) for e, m in L}
    print(len(L), 'numbers, largest e + s:', max(have), '- without a number:', [p for p in range(60, max(have)) if p not in have])
    P = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'trans_hard.h')
    open(P, 'w').write('// {e, m}: m * 2^(e - 63) is next to a multiple of pi/2 (written by sim/ut/trans_hard.py)\n'
                       + ''.join(', '.join(f'{{{e}, 0x{m:016x}ull}}' for e, m in L[i:i + 6]) + ',\n' for i in range(0, len(L), 6)))


if __name__ == '__main__':
    main()
