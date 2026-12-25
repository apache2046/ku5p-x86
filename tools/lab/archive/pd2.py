"""pd2.py <timing report> <regular expression of the start> <regular expression of the end> [n]: nets of the worst paths between them (arrival, fan-out, delay, name), with the number of such paths"""
import re, sys
t = open(sys.argv[1], errors='replace').read(); a, z = sys.argv[2:4]; n = int(sys.argv[4]) if len(sys.argv) > 4 else 1; L = []
for b in re.split(r'\nSlack', t)[1:]:
    s = re.search(r'Source:\s+(\S+)', b); d = re.search(r'Destination:\s+(\S+)', b)
    if s and d and re.search(a, s[1]) and re.search(z, d[1]): L.append((float(re.search(r':\s+(-?[\d.]+)ns', b)[1]), s[1], d[1], b))
print(len(L), 'paths'); L.sort(key=lambda x: x[0])
for sl, s, d, b in L[:n]:
    print(f'{sl}  {s} -> {d}'.replace('u_pc_soc/u_cpu/', ''))
    for l in b.split('\n'):
        m = re.search(r'net \(fo=(\d+).*?\)\s+([\d.]+)\s+([\d.]+)\s+(\S+)', l)
        if m and not re.search(r'sys_clk|ddr4|mmcm|clk_50m|clk_soc|/clk$', m[4]): print(f'  {m[3]:>7}  fo {m[1]:>5}  {m[2]}  {re.sub(r"u_pc_soc/(u_cpu/)?", "", m[4])[:120]}')
