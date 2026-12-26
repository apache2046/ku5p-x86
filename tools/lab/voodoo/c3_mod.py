"""c3_mod.py: modules of a scene (PE headers at 64 KB steps in the linear space of the stopped program), and the linear memory of a checkpoint"""
import struct, sys
import labpath
C = labpath.LAB + '/ck/v3/'
class Mem:
    def __init__(s, scene, d='v3'):
        s.f = open(f'{labpath.LAB}/ck/{d}/{scene}.ram', 'rb'); s.cr3 = next(int(l.split()[1], 16) for l in open(f'{labpath.LAB}/ck/{d}/{scene}.regs') if l.startswith('cr3')) & ~0xFFF; s.pd = struct.unpack('<1024I', s.rd(s.cr3, 4096)); s.pt = {}
    def rd(s, p, n): s.f.seek(p); return s.f.read(n)
    def phys(s, a):
        d = s.pd[a >> 22]
        if not d & 1: return None
        if d & 0x80: return (d & 0xFFC00000) | (a & 0x3FFFFF)
        if a >> 22 not in s.pt: s.pt[a >> 22] = struct.unpack('<1024I', s.rd(d & ~0xFFF, 4096))
        e = s.pt[a >> 22][a >> 12 & 1023]; return (e & ~0xFFF) | (a & 4095) if e & 1 else None
    def get(s, a, n):
        o = b''
        while n > 0:
            p = s.phys(a); k = min(n, 4096 - (a & 4095))
            if p is None: return None
            o += s.rd(p, k); a += k; n -= k
        return o
def modules(m):
    L = []
    for a in range(0x400000, 0xC0000000, 0x10000):
        if not m.pd[a >> 22] & 1: continue
        h = m.get(a, 0x400)
        if not h or h[:2] != b'MZ': continue
        o = struct.unpack_from('<I', h, 0x3C)[0]
        if o > 0x300 or h[o:o + 4] != b'PE\0\0': continue
        size = struct.unpack_from('<I', h, o + 0x50)[0]; er = struct.unpack_from('<I', h, o + 0x78)[0]; name = '?'
        if er:
            e = m.get(a + er, 40)
            if e: n = m.get(a + struct.unpack_from('<I', e, 12)[0], 32); name = n.split(b'\0')[0].decode('latin1') if n else '?'
        L.append((a, size, name))
    return L
def which(L, pc):
    for a, n, s in L:
        if a <= pc < a + n: return s
    return 'VMM / VxD (C0000000h)' if pc >= 0xC0000000 else '16-bit / other' if pc < 0x400000 or pc >= 0x80000000 else f'other {pc >> 20:x}xxxxx'
if __name__ == '__main__':
    for s in sys.argv[1:]: print(s, *[f'{a:08x}+{n:x} {x}' for a, n, x in modules(Mem(s))], sep='\n  ')
