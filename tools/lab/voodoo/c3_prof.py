"""c3_prof.py <build> <scene>...: shares of the time (clocks at the head of the ROB) and of the instructions by module, and the hottest 64-byte blocks, from ck/h/c3_<build>_<scene>.prof"""
import collections, json, sys
import labpath
C = labpath.LAB + '/ck/h/'; J = json.load(open(labpath.LAB + '/cpu3d/bases.json')); DROP = ('OpenGlDrv', 'D3DDrv', 'MeTaLDrv', 'SoftDrv', 'SGLDrv', 'UWeb', 'IpDrv', 'UCC', 'GotoHeat', 'mplaynow', 'Setup', 'Editor', 'UnrealEd', 'OWNG2X', 'UPak')
def mod(n, pc):
    for a, s, x in J[n]:
        if a <= pc < a + s and not x.startswith(DROP): return x.split('.')[0]
    return 'KERNEL32' if 0xBFF70000 <= pc < 0xBFFE3000 else 'Win32 DLLs' if 0xBF000000 <= pc < 0xC0000000 else 'VMM/VxD' if pc >= 0xC0000000 else '16-bit' if pc < 0x400000 else f'{pc >> 20:03x}xxxxx'
T, I = collections.Counter(), collections.Counter(); tot = collections.Counter()
for s in sys.argv[2:]:
    t, i, b, bi = (collections.Counter() for _ in range(4))
    for l in open(f'{C}c3_{sys.argv[1]}_{s}.prof'):
        p, c, k = l.split(); p = int(p, 16); c, k = int(c), int(k); m = mod(s[:2], p); t[m] += c; i[m] += k; b[p >> 6, m] += c; bi[p >> 6, m] += k
    st, si = sum(t.values()), sum(i.values()); print('=====', s, f'{st} clocks, {si} instructions')
    print('  time %:', ', '.join(f'{m} {100 * c / st:.1f} (IPC {i[m] / c:.2f})' for m, c in t.most_common(12)))
    print('  blocks:', ', '.join(f'{k << 6:08x} {m} {100 * c / st:.1f}%/{bi[k, m] / c:.2f}' for (k, m), c in b.most_common(14)))
    for m in t: T[s[:2], m] += t[m] / st; I[s[:2], m] += i[m] / si
    tot[s[:2]] += 1
for n in tot: print('mean', n, ', '.join(f'{m} {100 * T[q, m] / tot[n]:.1f}' for (q, m), _ in T.most_common() if q == n and T[q, m] / tot[n] > 0.004))
