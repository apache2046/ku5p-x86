"""hot.py <build> <set/scene> [n]: basic view of where the cycles go: PCs at the ROB head by cycles, with the disassembly of the hottest"""
import subprocess, sys
from ku import *
b, sc = sys.argv[1:3]; n = int(sys.argv[3]) if len(sys.argv) > 3 else 24; C = S + '/ck'; f = f'{C}/h/prof.txt'
subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{sc}.ram', '--regs', f'{C}/{sc}.regs', '--warm', '300000', '--insns', '600000', '--det', '--prof', f], capture_output=True)
R = [l.split() for l in open(f)]; print(R[0]); R = [r for r in R if len(r) >= 3 and r[1].isdigit()]; tot = sum(int(r[1]) for r in R); R.sort(key=lambda r: -int(r[1])); print(len(R), 'PCs', tot, 'cycles')
for r in R[:n]: print(r[0], f'{100 * int(r[1]) / tot:5.1f}% of the cycles, {r[2]:>8s} times, {int(r[1]) / max(1, int(r[2])):.1f} cycles each')
