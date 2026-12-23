"""tg1.py: experiment: TAGE tables with 2^(12+x) entries -> v/tg<x>, ck/tg<x>; the extra index bits come from bits that the other index bits fold together"""
import os, re, shutil, sys
from ku import *
SRC = W
def make(x):
    D = f'{S}/v/tg{x}'; shutil.rmtree(D, ignore_errors=True); os.makedirs(D + '/sim'); shutil.copytree(SRC + '/rtl', D + '/rtl')
    for f in os.listdir(SRC + '/sim'):
        if f.endswith(('.cpp', '.svh', '.h')): shutil.copy(f'{SRC}/sim/{f}', D + '/sim')
    p = D + '/rtl/bpu.sv'; t = open(p).read()
    def rep(a, b, n=1):
        nonlocal t
        if t.count(a) != n: sys.exit(f'{t.count(a)} times: {a[:90]!r}')
        t = t.replace(a, b)
    rep("  localparam int TAGE_BITS = 12;", f"  localparam int TAGE_XB   = {x};\n  localparam int TAGE_BITS = 12 + TAGE_XB;")
    H = {1: "pc[13:12] ^ pc[1:0]", 2: "pc[13:12] ^ pc[1:0] ^ h[4:3]", 3: "pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[13:12]", 4: "pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[21:20] ^ h[27:26]", 5: "pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[21:20] ^ h[41:40] ^ h[61:60]", 6: "pc[13:12] ^ pc[1:0] ^ h[9:8] ^ h[41:40] ^ h[79:78] ^ h[121:120]"}
    for k, h in H.items():
        m = re.search(r'(  function automatic logic \[TAGE_BITS-1:0\] fold_idx%d\([^\n]*\n)(    return )(.*?);\n' % k, t, re.S); body = ' '.join(m[3].split())
        t = t[:m.start()] + m[1] + f"    logic [11:0] lo; logic [1:0] hi;\n    lo = {body};\n    hi = {h};\n    return TAGE_BITS'({{hi[TAGE_XB-1:0], lo}});\n" + t[m.end():]
    open(p, 'w').write(t); return D
for x in (1, 2): print(make(x))
