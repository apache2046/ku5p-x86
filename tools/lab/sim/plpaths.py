"""plpaths.py <report>... [n=25] [w=<slack>]: paths of fpga/closing_lib.tcl's report_paths (slack, levels, logic, net, start, end), grouped by register to register: how many, the worst slack, levels, share of the wire"""
import collections, re, sys
A = [a for a in sys.argv[1:] if '=' not in a]; O = dict(a.split('=') for a in sys.argv[1:] if '=' in a); N = int(O.get('n', 25)); lim = float(O.get('w', 9))
def c(x): x = re.sub(r'^u_pc_soc/(u_cpu/)?', '', x); x = re.sub(r'(_reg|_rep|_replica)?(\[[^\]]*\]|_rep\w*|_replica\w*|_\d+)*/[A-Z0-9_\[\]]+$', '', x); return re.sub(r'\[\d+\]', '', x)[:44]
for f in A:
    P = []
    for l in open(f):
        p = l.split()
        if len(p) >= 6 and re.match(r'-?\d', p[0]): P.append((float(p[0]), int(p[1]), float(p[2]), float(p[3]), c(p[4]), c(p[5])))
    P = [p for p in P if p[0] <= lim]; G = collections.defaultdict(list); [G[p[4], p[5]].append(p) for p in P]; neg = [p for p in P if p[0] < 0]; print(f'{f.split("/")[-1]}: {len(P)} paths, worst {min(p[0] for p in P):+.3f}, {len(neg)} below 0, wire {100 * sum(p[3] for p in P) / sum(p[2] + p[3] for p in P):.0f} %')
    for k, v in sorted(G.items(), key=lambda x: min(p[0] for p in x[1]))[:N]: w = min(v); print(f'  {w[0]:+.3f}  x{len(v):4d}  levels {w[1]:2d}  logic {w[2]:.2f} wire {w[3]:.2f}   {k[0]:44s} -> {k[1]}')
    M = collections.Counter(p[5].split('/')[0] if '/' in p[5] else p[5] for p in P if p[0] < O.get('m', 0) or True); print('  ends in:', ', '.join(f'{a} {b}' for a, b in M.most_common(10)))
