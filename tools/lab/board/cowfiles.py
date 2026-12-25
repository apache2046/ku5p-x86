"""cowfiles.py <image> [cow] [--text FILE]: which files the PC has changed since the image was made: every record of the .cow file (in the order of the writes) is assigned to a file of C: or D:. --text: print this file as it is with the changes"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import collections, struct
from gfile import Guest


class Img(Guest):
    """a partition of an image that is not running, with or without the changes"""
    def __init__(g, f, over=None, part=314572800): g.f = open(f, 'rb'); g.o = over or {}; Guest.__init__(g, part=part)
    def blocks(g, L):
        for b in dict.fromkeys(L):
            if b in g.c: continue
            g.f.seek(b * 4096); d = bytearray(g.f.read(4096))
            for k in range(8):
                if b * 8 + k in g.o: d[512 * k:512 * k + 512] = g.o[b * 8 + k]
            g.c[b] = bytes(d)


def owners(g):
    """sector -> path, for all files and directories"""
    M = {}; todo = [('', 0)]
    while todo:
        p, c0 = todo.pop()
        for n, long, sub, c, size, when in g.dir(c0):
            if n in ('.', '..') or not c: continue
            q = f'{p}/{long or n}' if p else (long or n)
            for k in g.chain(c):
                a = (g.p + g.data + (k - 2) * g.cl) // 512
                for s in range(a, a + g.cl // 512): M[s] = q + ('/' if sub else '')
            if sub: todo.append((q, c))
    return M


if __name__ == '__main__':
    A = sys.argv[1:]; txt = A.pop(A.index('--text') + 1) if '--text' in A else None; A = [a for a in A if a != '--text']; img = A[0]; cow = A[1] if len(A) > 1 else os.path.splitext(img)[0] + '.cow'; d = open(cow, 'rb').read(); R = [(struct.unpack_from('<I', d, i)[0], d[i + 4:i + 516]) for i in range(0, len(d) // 516 * 516, 516)]; O = dict(R)
    if txt: g = Img(img, O, 32256 if txt[1:2] == ':' and txt[0].upper() == 'C' else 314572800); print(g.read(txt.split(':')[-1].lstrip('/\\').replace('\\', '/')).decode('latin1').replace('\r', '')); sys.exit()
    print(len(R), 'writes of', len(O), 'sectors'); f = open(img, 'rb'); T = {}
    for letter, part in (('C:', 32256), ('D:', 314572800)):
        g = Img(img, O, part); M = owners(g); fat = range((g.p + g.fat) // 512, (g.p + g.root) // 512); root = range((g.p + g.root) // 512, (g.p + g.data) // 512); T.update({s: letter + '/' + p for s, p in M.items()}); T.update({s: letter + ' FAT' for s in fat}); T.update({s: letter + ' root directory' for s in root})
    last = None; N = 0; seq = []
    for s, x in R:
        w = T.get(s, f'free space or unknown ({s})'); f.seek(s * 512); same = f.read(512) == x
        if w == last: seq[-1][1] += 1; seq[-1][2] += same
        else: seq.append([w, 1, int(same)]); last = w
    C = collections.Counter(); [C.update({w: n}) for w, n, _ in seq]
    print('in the order of the file (a server that has ended has sorted it by sectors):'); [print(f'  {w}  {n} sectors' + (f' ({m} as they were)' if m else '')) for w, n, m in seq[:400]]
