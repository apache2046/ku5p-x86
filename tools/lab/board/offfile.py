"""offfile.py <image> <file on D:>... [--c] [--ls dir] [--df]: files of an image that is not being served (with the changes in its .cow file); --c: partition C:. As a module: Off(image, part).read(path)"""
import os, labpath; labpath.cd('board')
import struct, sys; sys.path.insert(0, '.')
import gfile
class Off(gfile.Guest):
    def __init__(g, img, part=314572800):
        g.f = open(img, 'rb'); g.o = {}; c = img[:-4] + '.cow'
        if os.path.exists(c):
            d = open(c, 'rb').read()
            for i in range(0, len(d) // 516 * 516, 516): g.o[int.from_bytes(d[i:i + 4], 'little')] = d[i + 4:i + 516]
        super().__init__(part=part)
    def blocks(g, L):
        for b in L:
            if b in g.c: continue
            g.f.seek(b * 4096); d = bytearray(g.f.read(4096).ljust(4096, b'\0'))
            for k in range(8):
                if b * 8 + k in g.o: d[512 * k:512 * k + 512] = g.o[b * 8 + k]
            g.c[b] = bytes(d); g.nreq += 1
def free(g):
    """free bytes of the partition (FAT16 / FAT32)"""
    w = 2 if g.t == 16 else 4; ts = struct.unpack_from('<H', g.rd(0, 512), 19)[0] or struct.unpack_from('<I', g.rd(0, 512), 32)[0]; n = (ts - g.data // g.bps) // g.spc; f = g.rd(g.fat, (n + 2) * w)
    return sum(1 for c in range(2, n + 2) if not any(f[c * w:c * w + w])) * g.cl, n * g.cl
def size(g, path):
    return sum(size(g, path + '/' + e[0]) if e[2] else e[4] for e in g.ls(path) if e[0] not in ('.', '..'))
if __name__ == '__main__':
    A = sys.argv[1:]; g = Off(os.path.abspath(A.pop(0)), 32256 if '--c' in A else 314572800); A = [a for a in A if a != '--c']
    if '--df' in A:
        a, b = free(g); print(f'{a / 1e6:.0f} of {b / 1e6:.0f} MB free, clusters of {g.cl // 1024} KB'); [print(f'{size(g, e[0]) / 1e6:8.1f} MB  {e[0]}') for e in g.ls('') if e[2]]
    elif '--ls' in A: [print(f'{e[0]:14s} {"<DIR>" if e[2] else e[4]:>10} {e[5]} {e[1]}') for e in g.ls(A[A.index('--ls') + 1])]
    else: [print(f'===== {f}\n' + g.read(f).decode('latin1').replace('\r', '')[:9000]) for f in A]
