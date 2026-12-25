"""cowdir.py <image> [cow]: files of C: and D: whose directory entry differs (new, gone, size, date, cluster) between the image and the image with its changes"""
import os, struct, sys, labpath; labpath.cd('board'); sys.path.insert(0, '.')
from cowfiles import Img
img = sys.argv[1]; cow = sys.argv[2] if len(sys.argv) > 2 else img[:-4] + '.cow'; d = open(cow, 'rb').read(); O = {struct.unpack_from('<I', d, i)[0]: d[i + 4:i + 516] for i in range(0, len(d) // 516 * 516, 516)}
def tree(g):
    R = {}; todo = [('', 0)]
    while todo:
        p, c0 = todo.pop()
        for n, long, sub, c, size, when in g.dir(c0):
            if n in ('.', '..'): continue
            q = f'{p}/{n}'; R[q] = (sub, c, size, when)
            if sub and c: todo.append((q, c))
    return R
for l, part in (('C:', 32256), ('D:', 314572800)):
    a, b = tree(Img(img, {}, part)), tree(Img(img, O, part))
    for q in sorted(set(a) | set(b)):
        if a.get(q) != b.get(q): print(l + q, a.get(q), '->', b.get(q))
