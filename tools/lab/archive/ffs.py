"""ffs.py <tag> [min bits] [instance substring]: arrays of flip-flops (names with an index before the bit index), with the LUTs that drive or carry the same name. Candidates for RAM."""
import collections, re, sys
from ku import *
tag = sys.argv[1]; mn = int(sys.argv[2]) if len(sys.argv) > 2 else 128; pre = sys.argv[3] if len(sys.argv) > 3 else ''
def base(nm):
    p, _, s = nm.rpartition('/'); s = re.sub(r'(_rep|_replica)(__\d+)?', '', s); m = re.match(r'(.*?)_reg((?:\[[^\]]*\])*)', s)
    return (p + '/' + m[1], re.findall(r'\[([^\]]*)\]', m[2])) if m else (None, None)
F = collections.defaultdict(lambda: [0, set(), set()])
for l in open(f'{W}/.build/{tag}/fpga/an/ffs.txt'):
    r, f, ln, nm = l.rstrip('\n').split('\t')
    if pre not in nm: continue
    b, ix = base(nm)
    if b is None: continue
    e = F[b]; e[0] += 1
    if ix: e[1].add(ix[0]); e[2].add(tuple(ix[1:]))
L = collections.Counter()
for l in open(f'{W}/.build/{tag}/fpga/an/lines.txt'):
    r, f, ln, nm = l.rstrip('\n').split('\t')
    if not r.startswith('LUT'): continue
    p, _, s = nm.rpartition('/'); s = re.sub(r'_i_\d+(__\d+)?$', '', s); s = re.sub(r'\[.*', '', s); L[p + '/' + s] += 1
T = [(n, b, len(a), len(c), L[b]) for b, (n, a, c) in F.items() if n >= mn and len(a) >= 4 and len(c) >= 2]
print(f'{"FFs":>6} {"entries":>7} {"fields":>6} {"LUTs with its name":>18}  register')
for n, b, a, c, l in sorted(T, key=lambda x: -(x[0] + x[4])): print(f'{n:6d} {a:7d} {c:6d} {l:18d}  {b}')
print(sum(1 for _ in open(f'{W}/.build/{tag}/fpga/an/ffs.txt')), 'flip-flops in all')
