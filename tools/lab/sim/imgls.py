"""imgls.py <image>...: D: of an image file that is not running: directories with sizes, batch files in the root with their contents"""
import os, sys, labpath; labpath.cd('board'); sys.path.insert(0, '.')
from gfile import Guest
class Img(Guest):
    def __init__(g, f): g.f = open(f, 'rb'); Guest.__init__(g)
    def blocks(g, L):
        for b in dict.fromkeys(L):
            if b not in g.c: g.f.seek(b * 4096); g.c[b] = g.f.read(4096)
if __name__ == '__main__':
    for f in sys.argv[1:]:
        g = Img(f); E = g.ls(''); print('=====', os.path.basename(f)); print('dirs:', ' '.join(sorted(e[0] for e in E if e[1]))); print('files:', ' '.join(sorted(e[0] for e in E if not e[1])))
        for e in E:
            if e[0].upper().endswith('.BAT') and not e[1]: print('--', e[0], '|', g.read(e[0]).decode('latin1').replace('\r', '').strip().replace('\n', ' ; ')[:230])
