"""pathdet.py <timing report> <text in the end point> [n]: nets of the worst path to it (arrival, fan-out, delay, name)"""
import re, sys
t = open(sys.argv[1], errors='replace').read(); w = sys.argv[2]; n = int(sys.argv[3]) if len(sys.argv) > 3 else 1
for b in re.split(r'\nSlack', t)[1:]:
    d = re.search(r'Destination:\s+(\S+)', b)
    if not d or w not in d[1]: continue
    s = re.search(r':\s+(-?[\d.]+)ns', b); print(f'slack {s[1]}  {re.search(r"Source:\s+(\S+)", b)[1]} -> {d[1]}')
    for l in b.split('\n'):
        m = re.search(r'net \(fo=(\d+).*?\)\s+([\d.]+)\s+([\d.]+)\s+(\S+)', l)
        if m and not re.search(r'sys_clk|ddr4|mmcm|clk_50m|clk_soc', m[4]): print(f'  {m[3]:>7}  fo {m[1]:>5}  {m[2]}  {re.sub(r"u_pc_soc/(u_cpu/)?", "", m[4])[:110]}')
    n -= 1
    if not n: break
