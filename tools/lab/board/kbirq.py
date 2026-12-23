"""kbirq.py <n>: press Escape n times; which interrupts does the CPU take meanwhile? (JTAG bank with the last four vectors, polled)"""
import os; os.chdir('/tmp/ku5/board/')
import re, subprocess, sys, threading, time
from bd import B
b = B(); stop = False; L = []
def poll():
    while not stop:
        o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--xray'], capture_output=True, text=True).stdout; m = re.search(r'inta_cnt=(\d+) last4_irqs=\[([^\]]*)\]', o)
        if m: L.append((time.time(), int(m[1]), m[2]))
t = threading.Thread(target=poll); t.start(); time.sleep(1.5); s0 = b.stat()
for i in range(int(sys.argv[1])): b.key('Escape', delay=0.35, hold=0.05)
time.sleep(1.5); stop = True; t.join(); print(len(L), 'samples', (L[-1][1] - L[0][1]) / (L[-1][0] - L[0][0]), 'interrupts per second'); print(sorted({v for _, _, x in L for v in x.split(', ')})); print(s0, b.stat())
