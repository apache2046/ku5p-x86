"""picheck.py: the files Super PI wrote on the running guest's D:, their digits against pi computed on the host (Machin's formula with Python integers)"""
import os, re, subprocess, sys, tempfile, time
env = dict(os.environ, P='8650', MTOOLS_SKIP_CHECK='1'); subprocess.run([sys.executable, '-B', 'pull.py', 'img/peek.img'], env=env, capture_output=True); I = 'img/peek.img@@314572800'
print(subprocess.run(['mdir', '-i', I, '::/ERAG/SUPERPI'], env=env, capture_output=True, text=True, errors='replace').stdout)
D = tempfile.mkdtemp(dir='.'); subprocess.run(['mcopy', '-n', '-o', '-s', '-i', I, '::/ERAG/SUPERPI', D], env=env); os.remove('img/peek.img')
def pi(n):
    s = 10 ** (n + 20)
    def at(x):
        t = s // x; r = t; k = 3; q = x * x; g = -1
        while t: t //= q; r += g * (t // k); g = -g; k += 2
        return r
    return str((4 * (4 * at(5) - at(239))) // 10 ** 20)
t0 = time.time(); P = pi(20000); print('pi on the host', time.time() - t0)
for r, _, f in os.walk(D):
    for n in f:
        d = open(os.path.join(r, n), 'rb').read()
        if n.lower().endswith(('.dat', '.txt', '.out')) and d.count(b'\n') > 20: print(n, len(d), d[:300].decode('latin1').replace('\r', ''))
print('kept in', D)
