"""pidig.py: pi_data.txt of Super PI from the board against pi of the host (Chudnovsky series, binary splitting)"""
import glob, re, sys, time
sys.setrecursionlimit(10000)
try: import gmpy2; Z = gmpy2.mpz; isq = gmpy2.isqrt
except ImportError: import math; Z = int; isq = math.isqrt
sys.set_int_max_str_digits(0)
def bs(a, b):
    if b - a == 1:
        if a == 0: P = Q = Z(1)
        else: P = Z((6*a - 5) * (2*a - 1) * (6*a - 1)); Q = Z(a) * a * a * 10939058860032000
        T = P * (13591409 + 545140134 * a); return P, Q, -T if a & 1 else T
    m = (a + b) // 2; P1, Q1, T1 = bs(a, m); P2, Q2, T2 = bs(m, b); return P1 * P2, Q1 * Q2, Q2 * T1 + P1 * T2
t0 = time.time(); N = 524288 + 40; P, Q, T = bs(0, N // 14 + 2); s = isq(Z(10005) * Z(10) ** (2 * (N + 10))); V = str((Q * 426880 * s) // T)[:N + 1]; print(f'{N} digits on the host in {time.time() - t0:.1f} s', V[:20])
f = sorted(glob.glob('tmp*/SUPERPI/pi_data.txt') + glob.glob('tmp*/SUPERPI/PI_DATA.TXT'))[-1]; d = open(f, 'rb').read().decode('latin1'); print(f, len(d)); print(d[:420].replace('\r', ''))
b = d[d.index('3.'):]; g = re.sub(r'\D', '', re.sub(r'\(.*?\)|\[.*?\]', '', b)); n = min(len(g), len(V)); k = next((i for i in range(n) if g[i] != V[i]), n); print('digits in the file', len(g), '| equal up to digit', k, '| after it', g[k:k + 40], 'host', V[k:k + 40])
print(d[-260:].replace('\r', ''))
