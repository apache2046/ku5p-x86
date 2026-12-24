"""gfile.py <file on D:>... [--to dir] [--ls dir]: files of the running PC's D: from tools/ku5_server.py (image plus what the PC has written), reading only the blocks that are needed.
As a module: Guest().read('ERAG/ALLRES.TXT') -> bytes, .ls('ERAG')"""
import labpath
import os, struct, sys, time, urllib.request
class Guest:
    def __init__(g, port=8652, part=314572800):
        g.u = f'http://127.0.0.1:{port}/disk'; g.c = {}; g.p = part; g.nreq = 0
        b = g.rd(0, 512); assert b[510:512] == b'\x55\xaa', 'no boot sector'; g.bps, g.spc, rs, nf, re, ts, _, f16 = struct.unpack_from('<HBHBHHBH', b, 11); f32, = struct.unpack_from('<I', b, 36); g.fs = f16 or f32; ts = ts or struct.unpack_from('<I', b, 32)[0]
        g.fat = rs * g.bps; g.root = (rs + nf * g.fs) * g.bps; g.re = re; g.data = g.root + (re * 32 + g.bps - 1) // g.bps * g.bps; n = (ts - g.data // g.bps) // g.spc; g.t = 12 if n < 4085 else 16 if n < 65525 else 32; g.rc = struct.unpack_from('<I', b, 44)[0]; g.cl = g.spc * g.bps
    def blocks(g, L):
        L = [b for b in dict.fromkeys(L) if b not in g.c]; i = 0
        while i < len(L):
            n = 1
            while i + n < len(L) and n < 2048 and L[i + n] == L[i] + n: n += 1
            d = urllib.request.urlopen(f'{g.u}?lba={L[i] * 8}&n={n * 8}', timeout=20).read(); g.nreq += 1; assert len(d) == n * 4096
            for k in range(n): g.c[L[i] + k] = d[4096 * k:4096 * k + 4096]
            i += n
    def rd(g, off, n): a = g.p + off; b0, b1 = a // 4096, (a + n - 1) // 4096; g.blocks(range(b0, b1 + 1)); return b''.join(g.c[b] for b in range(b0, b1 + 1))[a - b0 * 4096:][:n]
    def nxt(g, c):
        if g.t == 12: v, = struct.unpack('<H', g.rd(g.fat + c * 3 // 2, 2)); v = v >> 4 if c & 1 else v & 0xfff; return None if v >= 0xff8 else v
        if g.t == 16: v, = struct.unpack('<H', g.rd(g.fat + 2 * c, 2)); return None if v >= 0xfff8 else v
        v = struct.unpack('<I', g.rd(g.fat + 4 * c, 4))[0] & 0xfffffff; return None if v >= 0xffffff8 else v
    def chain(g, c):
        L = []
        while c and c >= 2: L.append(c); c = g.nxt(c)
        return L
    def body(g, c, size=None):
        L = g.chain(c); L = L if size is None else L[:(size + g.cl - 1) // g.cl]; B = [b for x in L for b in range((g.p + g.data + (x - 2) * g.cl) // 4096, (g.p + g.data + (x - 1) * g.cl - 1) // 4096 + 1)]; g.blocks(dict.fromkeys(B)); d = b''.join(g.rd(g.data + (x - 2) * g.cl, g.cl) for x in L); return d if size is None else d[:size]
    def entries(g, d):
        R = []; ln = {}
        for i in range(0, len(d), 32):
            e = d[i:i + 32]
            if e[0] == 0: break
            if e[0] == 0xe5: ln = {}; continue
            if e[11] == 15: ln[e[0] & 31] = (e[1:11] + e[14:26] + e[28:32]).decode('utf-16-le', 'replace'); continue
            if e[11] & 8: ln = {}; continue
            s = e[:8].decode('latin1').rstrip(); x = e[8:11].decode('latin1').rstrip(); hi, = struct.unpack_from('<H', e, 20); lo, = struct.unpack_from('<H', e, 26); sz, = struct.unpack_from('<I', e, 28); tm, dt = struct.unpack_from('<HH', e, 22)
            R.append((s + ('.' + x if x else ''), ''.join(ln[k] for k in sorted(ln)).split('\0')[0], bool(e[11] & 16), (hi << 16 if g.t == 32 else 0) | lo, sz, f'{1980 + (dt >> 9)}-{dt >> 5 & 15:02d}-{dt & 31:02d} {tm >> 11:02d}:{tm >> 5 & 63:02d}')); ln = {}
        return R
    def dir(g, c): return g.entries(g.body(g.rc) if c == 0 and g.t == 32 else g.rd(g.root, g.re * 32) if c == 0 else g.body(c))
    def find(g, path):
        c = 0; e = None
        for n in [x for x in path.replace('\\', '/').split('/') if x]:
            e = next((x for x in g.dir(c) if n.upper() in (x[0].upper(), x[1].upper())), None)
            if e is None: raise FileNotFoundError(path)
            c = e[3]
        return e, c
    def ls(g, path=''): return g.dir(g.find(path)[1] if path.strip('/\\') else 0)
    def read(g, path): e, c = g.find(path); return g.body(c, e[4]) if e[4] else b''
if __name__ == '__main__':
    A = sys.argv[1:]; to = A[A.index('--to') + 1] if '--to' in A else None; t0 = time.time(); G = Guest()
    if '--ls' in A: [print(f'{e[0]:14s} {"<DIR>" if e[2] else e[4]:>10} {e[5]} {e[1]}') for e in G.ls(A[A.index('--ls') + 1])]
    else:
        for f in [x for i, x in enumerate(A) if x != '--to' and (i == 0 or A[i - 1] != '--to')]:
            try: d = G.read(f)
            except FileNotFoundError: print(f'===== {f}: not there'); continue
            if to: open(os.path.join(to, os.path.basename(f.replace('\\', '/'))), 'wb').write(d)
            print(f'===== {f} ({len(d)} bytes)'); print(d.decode('latin1').replace('\r', '')[:6000] if d.count(b'\0') < 4 else '(binary)')
    print(f'[{time.time() - t0:.2f} s, {G.nreq} blocks, FAT{G.t}]')
