"""shrink32.py IN.img OUT.img [MB=1792]: a disk of nt5.py (one FAT32 partition from sector 63 on) in a smaller size, for the card (mkcard.py takes 1792 MB at most). IN is only read; Windows was shut down.
Clusters behind the new end move into free ones, FAT, directories, boot sectors and partition table follow. Then all files and directories of both disks are read and compared, and every cluster is counted"""
import hashlib, os, struct, subprocess, sys
import numpy as np
import labpath
EOC = 0x0FFFFFF8
class Fat32:
    def __init__(s, f):
        s.f = f; f.seek(446); e = f.read(16); s.a, s.num = struct.unpack('<II', e[8:16]); assert e[4] in (0x0B, 0x0C), 'no FAT32 partition'
        b = s.b = bytearray(s.at(0, 1)); bps, s.spc, s.rs, s.nf = struct.unpack_from('<HBHB', b, 11); s.total, s.fz = struct.unpack_from('<II', b, 32); s.root = struct.unpack_from('<I', b, 44)[0]; s.info, s.back = struct.unpack_from('<HH', b, 48)
        assert bps == 512 and b[510:] == b'\x55\xaa' and s.fz and struct.unpack_from('<H', b, 22)[0] == 0, 'no FAT32'; s.data = s.rs + s.nf * s.fz; s.n = (s.total - s.data) // s.spc                  # n clusters: 2 .. n + 1
        s.fat = np.frombuffer(s.at(s.rs, s.fz), '<u4').copy(); assert all(s.at(s.rs + i * s.fz, s.fz) == s.fat.tobytes() for i in range(1, s.nf)), 'the copies of the FAT differ'
    def at(s, q, n): s.f.seek((s.a + q) * 512); return s.f.read(n * 512)
    def put(s, q, d): s.f.seek((s.a + q) * 512); s.f.write(d)
    def where(s, c): return s.data + (c - 2) * s.spc
    def cluster(s, c): return s.at(s.where(c), s.spc)
    def chain(s, c):
        o = []
        while 2 <= c < EOC:
            assert c <= s.n + 1 and len(o) <= s.n, f'broken chain at {c}'
            o.append(c); c = int(s.fat[c]) & 0x0FFFFFFF
        return o
    def walk(s, c=None, path=''):
        """(path, attributes, size, chain, [(cluster, offset) of the entry]); directories before their contents"""
        for k in s.chain(c or s.root):
            d = s.cluster(k)
            for i in range(0, len(d), 32):
                e = d[i:i + 32]
                if e[0] == 0: return
                if e[0] == 0xE5 or e[11] == 15 or e[11] & 8: continue
                q = struct.unpack_from('<H', e, 20)[0] << 16 | struct.unpack_from('<H', e, 26)[0]; n = path + '/' + e[:11].hex(); dot = e[:2] in (b'. ', b'..')
                yield n, e, q, (k, i), dot
                if e[11] & 16 and not dot: yield from s.walk(q, n)
def shrink(src, dst, mb):
    assert not os.path.exists(dst), dst + ' is there already'; subprocess.run(['cp', '-c', src, dst], check=True); tot = mb * 2048
    with open(dst, 'r+b') as f:
        s = Fat32(f); num = tot // (255 * 63) * 255 * 63 - s.a; n = (num - s.data) // s.spc; assert num < s.num, 'it is not larger than that'
        use = np.nonzero(s.fat[2:s.n + 2] & 0x0FFFFFFF)[0] + 2; high = use[use > n + 1]; free = np.nonzero((s.fat[2:n + 2] & 0x0FFFFFFF) == 0)[0] + 2; assert len(high) <= len(free), f'too full: {len(high)} clusters to move, {len(free)} free'
        to = dict(zip(map(int, high), map(int, free))); print(f'{len(use) * s.spc / 2048:.0f} MB used, {len(high)} clusters move')
        E = [(at, q) for _, e, q, at, _ in s.walk() if q in to]; fat = s.fat.copy()                     # entries whose file, directory, '.' or '..' begins behind the new end
        for h, l in to.items(): s.put(s.where(l), s.cluster(h)); fat[l] = fat[h]
        fat[n + 2:] = 0; v = fat & 0x0FFFFFFF; m = np.nonzero(v > n + 1)[0]
        for i in map(int, m):
            if i > 1 and int(v[i]) in to: fat[i] = int(fat[i]) & 0xF0000000 | to[int(v[i])]
        for i in range(s.nf): s.put(s.rs + i * s.fz, fat.tobytes())
        for (k, i), q in E:
            p = s.where(to.get(k, k)) + i // 512; x = bytearray(s.at(p, 1)); o = i % 512; struct.pack_into('<H', x, o + 20, to[q] >> 16); struct.pack_into('<H', x, o + 26, to[q] & 0xFFFF); s.put(p, x)
        left = int(((fat[2:n + 2] & 0x0FFFFFFF) == 0).sum())
        for q in (0, s.back):
            x = bytearray(s.at(q, 1)); assert x[82:87] == b'FAT32'; struct.pack_into('<I', x, 32, num); struct.pack_into('<I', x, 44, to.get(s.root, s.root)); s.put(q, x); x = bytearray(s.at(q + s.info, 1)); assert x[:4] == b'RRaA' or q; x[:4] == b'RRaA' and (struct.pack_into('<II', x, 488, left, 0xFFFFFFFF), s.put(q + s.info, x))          # (mformat makes no copy of the second one)
        f.seek(446 + 12); f.write(struct.pack('<I', num)); f.truncate(tot * 512)
def table(p):
    """every file and directory by its content; every cluster belongs to exactly one"""
    T = {}; seen = np.zeros(1 << 28 >> 4, bool)
    with open(p, 'rb') as f:
        s = Fat32(f); assert os.path.getsize(p) >= (s.a + s.num) * 512 and s.num == s.total
        def own(c, what): i = np.array(c); assert not seen[i].any(), 'two owners: ' + what; seen[i] = True
        own(s.chain(s.root), 'root')
        for n, e, q, _, dot in s.walk():
            if dot: T[n] = ('dot', q == 0); continue
            c = s.chain(q) if q else []; c and own(c, n); size = struct.unpack_from('<I', e, 28)[0]; h = hashlib.sha1()
            if not e[11] & 16:
                assert (len(c) * s.spc * 512 >= size) and (len(c) - 1) * s.spc * 512 < max(size, 1), f'{n}: {size} bytes, {len(c)} clusters'; r = size
                for k in c: d = s.cluster(k); h.update(d[:r]); r -= len(d[:r])
            T[n] = (e[11:20], e[22:26], size, h.hexdigest())
        lost = int(((s.fat[2:s.n + 2] & 0x0FFFFFFF) != 0).sum()) - int(seen.sum()); D = {}
        for n, e, q, _, dot in s.walk():                                                                  # '.' and '..' point to the directory and its parent
            if e[11] & 16 and not dot: D[n] = q
        for n, e, q, _, dot in s.walk():
            if dot: p_ = n.rsplit('/', 1)[0]; want = D[p_] if e[:2] == b'. ' else D.get(p_.rsplit('/', 1)[0], 0); assert q == want, f'{n} points to {q} instead of {want}'
    return T, lost
if __name__ == '__main__':
    a = sys.argv[1:]
    if len(a) < 2: sys.exit(__doc__)
    a[:2] = map(os.path.abspath, a[:2]); os.makedirs(os.path.dirname(a[1]), exist_ok=True); shrink(a[0], a[1], int(a[2]) if len(a) > 2 else 1792)
    import nt5; nt5.heads(a[1][:-4])          # (the BIOS translates a smaller disk with other heads)
    A, la = table(a[0]); B, lb = table(a[1]); assert A == B, 'DIFFERENT: ' + str([k for k in A if A[k] != B.get(k)][:5]); assert lb == la, f'clusters without an owner: {la} before, {lb} after'
    print(len(A), 'files and directories are the same;', lb, 'clusters without an owner, as before;', os.path.getsize(a[1]) >> 20, 'MB'); print('RESULT: all right')
