"""timeproof.py <set> <commit> <commit> [insns]: spd.py says BYTES DIFFER for two versions of the core: is it only because the program reads the time (RDTSC)? Both versions are built with an RDTSC that always gives the same
number (not a count of RDTSC: instructions on a wrong path would be counted, too), then all writes have to be equal. Simulators ck/time_<commit>, sources .build/lab/t/time_<commit>"""
import io, os, subprocess, sys, tarfile
import labpath
W = labpath.W; L = labpath.LAB; PY = L + '/venv/bin/python'; what, *C = sys.argv[1:4]; N = sys.argv[4] if len(sys.argv) > 4 else '3000000'; P = []
E = [("ex2_sysrd_v = sys_tsc_in[31:0];", "ex2_sysrd_v = 32'd1000000;"), ("tsc_hi_snap_q <= sys_tsc_in[63:32];", "tsc_hi_snap_q <= 32'd0;")]
for c in C:
    d = f'{L}/t/time_{c}'; os.makedirs(d, exist_ok=True); tarfile.open(fileobj=io.BytesIO(subprocess.run(['git', '-C', W, 'archive', c, 'rtl', 'sim'], capture_output=True, check=True).stdout)).extractall(d, filter='data')
    f = d + '/rtl/ooo_backend.sv'; t = open(f).read()
    for a, b in E: assert t.count(a) == 1, (c, t.count(a), a); t = t.replace(a, b)
    open(f, 'w').write(t); P.append(subprocess.Popen(['nice', PY, '-B', L + '/t/ckb.py', d, 'time_' + c], stdout=subprocess.PIPE, text=True, cwd=L + '/t'))
for p in P: print(p.communicate()[0].strip()[-600:], flush=True)
r = subprocess.run([PY, '-B', L + '/t/spd.py', N, '5', what, *['time_' + c for c in C]], cwd=L + '/t', capture_output=True, text=True); print((r.stdout + r.stderr)[-5000:]); sys.exit(0 if 'all writes equal' in r.stdout else 1)
