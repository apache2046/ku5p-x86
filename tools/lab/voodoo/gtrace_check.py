"""gtrace_check.py: checks of the finished traces: does a picture depend on what was in the frame buffer before (VDT_GARBAGE), swap values, byte enables, registers written in the frames, checksums"""
import collections, glob, hashlib, os, subprocess, sys, tempfile
import labpath
from gtrace_lib import *
O = labpath.LAB + '/voodoo/trace'; f = O + '/vdtdraw.c'; t = open(f).read(); a = 'if (i == t.init + t.state) { memset(&st, 0, sizeof st);'
if 'VDT_GARBAGE' not in t: assert t.count(a) == 1; t = t.replace(a, a + ' if (getenv("VDT_GARBAGE")) { memset(col, 0xAA, sizeof col); memset(aux, 0x55, sizeof aux); }'); open(f, 'w').write(t)
subprocess.run(['clang', '-O2', '-fno-strict-aliasing', '-w', '-o', O + '/vdtdraw', f, '-lm'], check=True); T = tempfile.mkdtemp(prefix='gtrace_')
for v in sorted(glob.glob(O + '/*.vdt')):
    h, r = load(v); g = Log(r); b = h['init'] + h['state']; n = os.path.basename(v)[:-4]; subprocess.run([O + '/vdtdraw', v, T + '/' + n], check=True, capture_output=True, env=dict(os.environ, VDT_GARBAGE='1')); D = []
    for k in range(h['nframes']):
        p = f"{n}_{h['first'] + k}.raw"; x, y = (np.fromfile(d + '/' + p, dtype='<u2') for d in (O + '/ref', T)) if os.path.exists(f'{O}/ref/{p}') else (None, None); z = 0 if x is None else len(x) // 2
        D.append('no reference' if x is None else f'{int((x[:z] != y[:z]).sum())} colour, {int((x[z:] != y[z:]).sum())} depth values depend on the old contents')
    S = r[b:]; m = S[:, 0] >> 28 == 0; reg = collections.Counter(REG.get(int(x), hex(x)) for x in g.reg[b:][g.isreg[b:] & ~g.par[b:]]); print(n, os.path.getsize(v), hashlib.sha1(open(v, 'rb').read()).hexdigest()[:12], D)
    print('   swap', [hex(x) for x in g.d[g.swap]], 'byte enables', sorted(set((S[m, 0] >> 24 & 15).tolist())), 'chips', sorted(set(g.chip[b:][g.isreg[b:]].tolist())), 'alternate map', int((g.isreg[b:] & (g.off[b:] >> 21 & 1 == 1)).sum()), 'clip', sorted(set(hex(x) for x in g.d[b:][np.isin(g.reg[b:], (0x118, 0x11c))]))[:6])
    print('  ', dict(reg.most_common(24)))
