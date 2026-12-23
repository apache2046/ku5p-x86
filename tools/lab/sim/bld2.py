"""bld2.py <tree> <name>: both simulators of a tree at the same time: ck/<name> and reg/tb_k62_<name>"""
import subprocess, sys
from ku import *
d, n = sys.argv[1:3]; P = [subprocess.Popen([PY, '-B', S + '/t/ckb.py', d, n], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True), subprocess.Popen([PY, '-B', S + '/t/mk.py', d, f'{S}/reg/tb_k62_{n}'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)]
for p in P: print(p.communicate()[0][-400:].strip())
