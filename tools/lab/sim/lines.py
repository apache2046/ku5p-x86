"""lines.py <tag> <instance substring> [n] [name|line]: LUTs of a synthesized design grouped by the name of the signal they drive, or by RTL source line (with the text of the line)"""
import collections, os, re, sys
from ku import *
tag, pre = sys.argv[1:3]; n = int(sys.argv[3]) if len(sys.argv) > 3 else 60; mode = sys.argv[4] if len(sys.argv) > 4 else 'name'
G, X = collections.Counter(), {}; tot = 0
def key(s):
    s = s.split('/')[-1]; s = re.sub(r'\[[^\]]*\]', '', s); s = re.sub(r'(__\d+)$', '', s); s = re.sub(r'_i_\d+(__\d+)?$', '', s); s = re.sub(r'(_reg|_rep)+$', '', s); return re.sub(r'\d+', '#', s)[:46]
for l in open(f'{W}/.build/{tag}/fpga/an/lines.txt'):
    r, f, ln, nm = l.rstrip('\n').split('\t')
    if pre not in nm or not (r.startswith('LUT') or r.startswith('RAM')): continue
    k = key(nm) if mode == 'name' else (os.path.basename(f), int(ln or 0)); G[k] += 1; tot += 1
print(f'{tag} {pre}: {tot} LUT cells')
def text(k):
    p = f'{W}/.build/{tag}/rtl/{k[0]}'
    if not os.path.exists(p): p = f'{W}/.build/{tag}/soc/{k[0]}'
    try: return open(p).read().split('\n')[k[1] - 1].strip()[:110]
    except Exception: return ''
for k, v in G.most_common(n): print(f'{v:7d}  {k if mode == "name" else f"{k[0]}:{k[1]:<5d} {text(k)}"}')
