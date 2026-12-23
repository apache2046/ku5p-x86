"""pgrp2.py <timing report> [slack limit]: like pgrp.py, all groups, sorted by the number of paths, start and end shortened"""
import collections, re, sys
t = open(sys.argv[1], errors='replace').read(); lim = float(sys.argv[2]) if len(sys.argv) > 2 else 0.0; G = collections.defaultdict(list)
k = lambda x: re.sub(r'(_reg)?(\[\w+\])+|_replica.*|_rep(N|lica)?.*|__\d+$|_bram_\d+|mem_reg.*', '', re.sub(r'^u_pc_soc/(u_cpu/)?', '', x).rsplit('/', 1)[0])
for b in re.split(r'\nSlack', t)[1:]:
    m = re.search(r':\s+(-?[\d.]+)ns', b); s = re.search(r'Source:\s+(\S+)', b); d = re.search(r'Destination:\s+(\S+)', b); l = re.search(r'Logic Levels:\s+(\d+)', b)
    if m and s and d and l and float(m[1]) < lim: G[(k(s[1]), k(d[1]))].append((float(m[1]), int(l[1])))
print(sum(map(len, G.values())), 'paths below', lim, 'in', len(G), 'groups')
for (a, b), v in sorted(G.items(), key=lambda x: -len(x[1]))[:70]: print(f'x{len(v):<4d} {min(v)[0]:7.3f} {min(v)[1]:2d} levels  {a[:52]:52} -> {b[:52]}')
