"""csmap.py <n>: which code segments does the CPU spend its time in? selector, base, EIP of n samples"""
import collections, re, subprocess, sys
c = collections.Counter(); ex = {}
for i in range(int(sys.argv[1])):
    o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--xray'], capture_output=True, text=True).stdout
    b = re.search(r'CS_BASE=0x(\w+)', o); s = re.search(r'CS=0x(\w+) SS=0x(\w+)', o); p = re.search(r'ret_PC=0x(\w+)', o); f = re.search(r'F1_lo=0x(\w+)', o); g = re.search(r'EAX=0x(\w+) EBX=0x(\w+).*?EDX=0x(\w+) ESP=0x(\w+)', o); cpl = re.search(r'CPL=(\d)', o)
    if b and s: k = (s[1], b[1], cpl[1] if cpl else '?'); c[k] += 1; ex.setdefault(k, []).append((p[1], f[1] if f else '', g.groups() if g else ''))
for k, v in c.most_common(12): print(v, 'CS %s base %s CPL %s' % k, ex[k][:4])
