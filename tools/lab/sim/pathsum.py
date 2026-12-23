"""pathsum.py <report_timing -path_type summary> [n]: failing paths grouped by start and end register (indices removed)"""
import collections, re, sys
t = open(sys.argv[1], errors='replace').read(); n = int(sys.argv[2]) if len(sys.argv) > 2 else 60; G = collections.defaultdict(list)
k = lambda x: re.sub(r'\[\d+\]|_replica(_\d+)?|_rep(__\d+)?|u_pc_soc/', '', x)
for s, d, v in re.findall(r'^(\S+/\S+)\s+(\S+/\S+)\s+(-?\d+\.\d+)\s*$', t[t.index('Startpoint'):], re.M): G[(k(s), k(d))].append(float(v))
print(sum(map(len, G.values())), 'paths,', len(G), 'groups')
for (s, d), v in sorted(G.items(), key=lambda x: (min(x[1]), -len(x[1])))[:n]: print(f'{min(v):7.3f} ns {len(v):4d}x  {s[-62:]:62} -> {d[-62:]}')
