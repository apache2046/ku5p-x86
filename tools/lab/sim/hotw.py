"""hotw.py <build> <scene> <warm> <insns> [n]: cycles by program counter for a chosen window, with the bytes at the hottest addresses"""
import subprocess, sys
from ku import *
b, sc, w, k = sys.argv[1:5]; n = int(sys.argv[5]) if len(sys.argv) > 5 else 16; C = S + '/ck'; f = f'{C}/h/profw_{sc.replace("/", "_")}.txt'
o = subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{sc}.ram', '--regs', f'{C}/{sc}.regs', '--warm', w, '--insns', k, '--prof', f], capture_output=True, text=True).stdout
R = [l.split() for l in open(f)]; R = [r for r in R if len(r) >= 3 and r[1].isdigit()]; tot = sum(int(r[1]) for r in R); R.sort(key=lambda r: -int(r[1])); print(sc, len(R), 'PCs', tot, 'cycles')
for r in R[:n]: print(r[0], f'{100 * int(r[1]) / tot:5.1f}% of the cycles, {r[2]:>8s} times, {int(r[1]) / max(1, int(r[2])):.1f} cycles each')
