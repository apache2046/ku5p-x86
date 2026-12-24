"""refmem2.py: three memory sizes at the same time"""
import labpath
import subprocess, sys
S = labpath.LAB
P = [(a, subprocess.Popen([S + '/venv/bin/python', '-B', S + '/vid/refmem.py', *a], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)) for a in (('dm8', '8', '5', '512'), ('dm12', '12', '5', '1024'), ('dm128', '128', '5', '16384'))]
for a, p in P: print('#####', a); print(p.communicate()[0], flush=True)
