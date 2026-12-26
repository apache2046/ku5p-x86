"""c3_up.py lq32|uc8k: upper-bound experiments on copies of wt/cpu3d (.build/wt/x_c3_<name>), simulators ck/c3_<name> (no counters); nothing is kept in git"""
import os, shutil, subprocess, sys
import labpath
S = labpath.W + '/.build/wt/cpu3d'
def make(n, *R):
    D = labpath.W + '/.build/wt/x_c3_' + n
    if os.path.isdir(D): shutil.rmtree(D)
    os.makedirs(D); [subprocess.run(['cp', '-Rc', f'{S}/{d}', f'{D}/{d}'], check=True) for d in ('rtl', 'sim')]
    for f, a, b in zip(R[::3], R[1::3], R[2::3]):
        t = open(f'{D}/{f}').read(); assert t.count(a) == 1, (f, t.count(a), a[:100]); open(f'{D}/{f}', 'w').write(t.replace(a, b))
    print(n, subprocess.run(['nice', '-n', '8', sys.executable, '-B', labpath.LAB + '/t/ckb.py', D, 'c3_' + n], capture_output=True, text=True).stdout[-700:], flush=True)
for n in sys.argv[1:]:
    if n == 'uc8k': make(n, 'rtl/fetch_decode.sv', 'localparam int UC_BITS = 12;', 'localparam int UC_BITS = 13;')
    if n == 'lq32':
        P = 'rtl/x86_k62_pkg.sv'; L = 'rtl/lsu.sv'; t = open(f'{S}/{L}').read(); u = open(labpath.LAB + '/t/up_lq.py').read(); g = {}
        i = u.index("i = t.index("); k = u.index('A = [P'); e = u.index('\nprint(', k); ns = dict(t=t, P=P, L=L); exec(u[i:e], ns); make(n, *ns['A'])
