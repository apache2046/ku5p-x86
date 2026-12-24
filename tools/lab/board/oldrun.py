"""oldrun.py <image name without ending> <file on D:>...: files of a finished run: image plus overlay (.cow), read without a server. As a module: Old(name).read(path)"""
import labpath
import struct, sys
B = labpath.LAB + '/board/'; sys.path[:0] = [B, labpath.W + '/tools']; import ku5_server
import gfile
class Old(gfile.Guest):
    def __init__(g, name, part=314572800):
        g.disk = ku5_server.Disk(f'{B}img/{name}.img', f'{B}img/{name}.cow'); g.c = {}; g.p = part; g.nreq = 0
        b = g.rd(0, 512); g.bps, g.spc, rs, nf, re, ts, _, f16 = struct.unpack_from('<HBHBHHBH', b, 11); f32, = struct.unpack_from('<I', b, 36); g.fs = f16 or f32; ts = ts or struct.unpack_from('<I', b, 32)[0]
        g.fat = rs * g.bps; g.root = (rs + nf * g.fs) * g.bps; g.re = re; g.data = g.root + (re * 32 + g.bps - 1) // g.bps * g.bps; n = (ts - g.data // g.bps) // g.spc; g.t = 12 if n < 4085 else 16 if n < 65525 else 32; g.cl = g.spc * g.bps
    def blocks(g, L):
        for b in L:
            if b in g.c: continue
            g.c[b] = g.disk.read(8 * b, 8)
if __name__ == '__main__':
    o = Old(sys.argv[1])
    for f in sys.argv[2:]:
        try: print('=====', f); print(o.read(f).decode('latin1'))
        except FileNotFoundError: print('not there')
