"""oldrun.py <image name without ending> <file on D:>...: files of a finished run: image plus overlay (.cow), read without a server. As a module: Old(name).read(path)"""
import importlib.util, os, struct, sys
B = '/tmp/ku5/board/'; sys.path.insert(0, B)
_s = importlib.util.spec_from_file_location('u', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_udp_server.py'); u = importlib.util.module_from_spec(_s); _s.loader.exec_module(u)
import gfile
class Old(gfile.Guest):
    def __init__(g, name, part=314572800):
        g.f = open(f'{B}img/{name}.img', 'rb'); g.disk = u.CowDiskImage(f'{B}img/{name}.img', f'{B}img/{name}.cow'); g.c = {}; g.p = part; g.nreq = 0
        b = g.rd(0, 512); g.bps, g.spc, rs, nf, re, ts, _, f16 = struct.unpack_from('<HBHBHHBH', b, 11); f32, = struct.unpack_from('<I', b, 36); g.fs = f16 or f32; ts = ts or struct.unpack_from('<I', b, 32)[0]
        g.fat = rs * g.bps; g.root = (rs + nf * g.fs) * g.bps; g.re = re; g.data = g.root + (re * 32 + g.bps - 1) // g.bps * g.bps; n = (ts - g.data // g.bps) // g.spc; g.t = 12 if n < 4085 else 16 if n < 65525 else 32; g.cl = g.spc * g.bps
    def blocks(g, L):
        for b in L:
            if b in g.c: continue
            d = b''
            for s in range(b * 8, b * 8 + 8):
                x = g.disk.dirty.get(s)
                if x is None: g.f.seek(s * 512); x = g.f.read(512)
                d += bytes(x)
            g.c[b] = d
if __name__ == '__main__':
    o = Old(sys.argv[1])
    for f in sys.argv[2:]:
        try: print('=====', f); print(o.read(f).decode('latin1'))
        except FileNotFoundError: print('not there')
