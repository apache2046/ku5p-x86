"""srvloop.py <n>: the server test n times one after the other; what failed is kept (.build/lab/t/srvloop_<i>.txt)"""
import subprocess, sys, labpath
for i in range(int(sys.argv[1])):
    r = subprocess.run(['python3', '-B', labpath.W + '/sim/test_ku5_server.py'], capture_output=True, text=True); o = r.stdout + r.stderr; ok = 'test_ku5_server: PASS' in o
    if not ok: open(f'{labpath.LAB}/t/srvloop_{i}.txt', 'w').write(o)
    print(i, 'PASS' if ok else 'FAILED: ' + ' | '.join(l[:160] for l in o.split('\n') if 'Error' in l)[:400], flush=True)
