"""seq.py [-k] "<script> <args>"...: runs scripts of the board / lab directory one after the other with the lab's Python, prints time, exit code and output of each; stops at the first failure (-k: goes on)"""
import os, shlex, subprocess, sys, time
import labpath
L = labpath.W + '/.build/lab'; PY = L + '/venv/bin/python'; A = sys.argv[1:]; keep = A and A[0] == '-k'; A = A[1:] if keep else A; bad = 0
for c in A:
    w = shlex.split(c); f = next((p for p in (w[0], f'{L}/board/{w[0]}', f'{L}/t/{w[0]}', f'{labpath.W}/{w[0]}') if os.path.exists(p)), None)
    if not f: sys.exit('no such script: ' + w[0])
    t0 = time.time(); print(time.strftime('--- %H:%M:%S ') + c, flush=True); r = subprocess.run([PY, '-B', f, *w[1:]], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(r.stdout[-6000:].rstrip() + f'\n    ({time.time() - t0:.0f} s, exit code {r.returncode})', flush=True); bad |= r.returncode != 0
    if r.returncode and not keep: break
sys.exit(bad)
