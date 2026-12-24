"""pcdiff.py <dir/ckpt> <binA> <binB> <pc hex> [insns]: retired-PC traces of two builds of the same checkpoint: first divergence, and every x87/system instruction executed up to the first visits of <pc>"""
import labpath
import array, collections, struct, subprocess, sys
import capstone as cs
import concurrent.futures as cf
C = (labpath.LAB + '/ck'); c, A, B, pc = sys.argv[1:5]; pc = int(pc, 16); N = sys.argv[5] if len(sys.argv) > 5 else '1500000'
m = open(f'{C}/{c}.ram', 'rb').read(); R = {x.split()[0]: [int(v, 16) for v in x.split()[1:]] for x in open(f'{C}/{c}.regs') if x[0] != '#'}
rd = lambda p: struct.unpack_from('<I', m, p)[0] if p + 4 <= len(m) else 0
def v2p(v):
    d = rd((R['cr3'][0] & ~0xfff) + ((v >> 22) << 2))
    if not d & 1: return None
    if d & 0x80: return (d & 0xffc00000) | (v & 0x3fffff)
    t = rd((d & ~0xfff) + (((v >> 12) & 1023) << 2)); return (t & ~0xfff) | (v & 0xfff) if t & 1 else None
def tr(b):
    f = f'{C}/h/pct_{b}.bin'; subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{c}.ram', '--regs', f'{C}/{c}.regs', '--warm', '0', '--insns', N, '--det', '--pc-trace', f, N], stdout=subprocess.DEVNULL)
    a = array.array('I'); a.frombytes(open(f, 'rb').read()); return a
with cf.ThreadPoolExecutor(2) as ex: a, b = ex.map(tr, (A, B))
print('trace lengths', len(a), len(b)); n = min(len(a), len(b)); d = next((i for i in range(n) if a[i] != b[i]), None); print('first PC divergence at', d)
M = cs.Cs(cs.CS_ARCH_X86, cs.CS_MODE_32); memo = {}
def dis(v):
    if v not in memo:
        p = v2p(v); i = next(M.disasm(m[p:p + 15], v), None) if p is not None and p + 15 < len(m) else None
        memo[v] = f'{i.mnemonic} {i.op_str}' if i else '?'
    return memo[v]
if d is not None:
    for i in range(max(0, d - 12), min(n, d + 8)): print(f'{i:8d} {a[i]:08x} {dis(a[i]):44s} | {b[i]:08x} {dis(b[i])}')
for nm, x in ((A, a), (B, b)):
    v = [i for i, q in enumerate(x) if q == pc]; print(f'\n{nm}: {len(v)} visits of {pc:08x}, first at', v[:5])
    if not v: continue
    e = v[0]; print(' last 14 instructions'); [print(f'  {i:8d} {x[i]:08x} {dis(x[i])}') for i in range(max(0, e - 13), e + 2)]
    L = [(i, x[i]) for i in range(e + 1) if dis(x[i]).split()[0] in ('fninit', 'fnsave', 'fsave', 'frstor', 'fldcw', 'fnstcw', 'fnstenv', 'fldenv', 'clts', 'fnclex', 'finit', 'int', 'smsw', 'lmsw') or ('cr0' in dis(x[i]))]
    print(' control instructions before it:', len(L)); [print(f'  {i:8d} {q:08x} {dis(q)}') for i, q in L[-24:]]
