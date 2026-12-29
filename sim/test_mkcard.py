#!/usr/bin/env python3
"""
test_mkcard.py: tools/mkcard.py with file systems made here: random trees, files in pieces all over the partition, folders behind the new end. The partition is made smaller and
everything is compared with what was put in; the disks on the card are compared with their images; wrong wishes are refused and leave everything as it was.   [seed]
"""
import array, hashlib, os, random, struct, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.dirname(HERE) + '/tools'); sys.dont_write_bytecode = True
import mkcard as K

FULL = K.MOST; quiet = lambda *a: None


def fat16(f, a, total, rnd, use, spc=4, top=None):
    """a file system with files in random clusters (use: part of the clusters up to top that is taken). Returns path -> contents"""
    re = 512; rs = 1; n = (total - rs - 32) // spc; fz = -(-(n + 2) * 2 // 512); data = rs + 2 * fz + 32; n = (total - data) // spc; b = bytearray(512); b[0:3] = b'\xeb\x3c\x90'; b[3:11] = b'MSWIN4.1'
    struct.pack_into('<HBHBHHBHHHII', b, 11, 512, spc, rs, 2, re, 0, 0xF8, fz, 63, 16, a, total); b[510:] = b'\x55\xaa'; fat = array.array('H', bytes(fz * 512)); fat[0], fat[1] = 0xFFF8, 0xFFFF
    free = list(range(2, (top or n) + 2)); rnd.shuffle(free); free = free[:int(len(free) * use)]; bad = [c for c in rnd.sample(range(2, n + 2), 5) if c not in set(free)]
    for c in bad: fat[c] = 0xFFF7
    R = {}; put = lambda l, d: (f.seek((a + l) * 512), f.write(d)); size = spc * 512

    def store(d):
        k = [free.pop() for _ in range(-(-len(d) // size))]
        for i, c in enumerate(k): put(data + (c - 2) * spc, d[i * size:(i + 1) * size]); fat[c] = k[i + 1] if i + 1 < len(k) else 0xFFFF
        return k[0] if k else 0

    def folder(path, up, depth):
        """returns the data of the folder; the first cluster of a folder has to be known before its contents: '..' of the folders in it"""
        me = free.pop() if path else 0; E = [] if not path else [(b'.          ', 16, me, 0), (b'..         ', 16, up, 0)]
        if use > 0.9 and not path: d = rnd.randbytes(int(len(free) * 0.9) * size); E.append((b'FULL    DAT', 32, store(d), len(d))); R[b'/FULL    DAT'] = d
        for i in range(rnd.randrange(3, 30)):
            nm = f'F{i:<7}{rnd.choice(("TXT", "EXE", "DAT"))}'.encode()
            if rnd.random() < 0.2: E.append((b'\xe5' + nm[1:], 32, rnd.randrange(65535), 999))          # deleted: its cluster means nothing
            if rnd.random() < 0.3: E.append((b'Along name', 0x0F, 0, 0x12345678))                       # a part of a long name
            if depth and rnd.random() < 0.25 and len(free) > 400: nm = f'D{i:<10}'.encode(); E.append((nm, 16, folder(path + b'/' + nm, me, depth - 1), 0)); R[path + b'/' + nm] = None; continue
            z = rnd.choice((0, 1, size, size + 1, rnd.randrange(60000)))
            if len(free) * size < z + 100000: continue
            d = rnd.randbytes(z); E.append((nm, 32, store(d), z)); R[path + b'/' + nm] = d
        if not path: E.insert(0, (b'VOLUME     ', 8, 0, 0))
        d = b''.join(struct.pack('<11sB14xHI', n_.ljust(11)[:11], at, c, z) for n_, at, c, z in E)
        if not path: put(rs + 2 * fz, d); return 0
        d = d.ljust(-(-len(d) // size) * size, b'\0'); k = [me] + [free.pop() for _ in range(len(d) // size - 1)]
        for i, c in enumerate(k): put(data + (c - 2) * spc, d[i * size:(i + 1) * size]); fat[c] = k[i + 1] if i + 1 < len(k) else 0xFFFF
        return me
    folder(b'', 0, 3); put(0, b); put(rs, fat.tobytes()); put(rs + fz, fat.tobytes()); return R


def disk(path, total, P):
    """P: (type, first sector, sectors, active)"""
    m = bytearray(512); m[510:] = b'\x55\xaa'
    for i, (k, a, n, x) in enumerate(P): struct.pack_into('<B3sB3sII', m, 446 + 16 * i, 0x80 * x, b'\1\1\0', k, b'\x0f\xff\xff', a, n)
    f = open(path, 'w+b'); f.truncate(total * 512); f.seek(0); f.write(m); return f


def sha(p): return hashlib.sha1(open(p, 'rb').read()).hexdigest()


def same(t, R, what):
    """a tree of mkcard's own reader against what was put in"""
    assert set(t) == set(R), (what, set(t) ^ set(R))
    for p, d in R.items(): assert t[p] == ((-1, '') if d is None else (len(d), hashlib.sha1(d).hexdigest())), (what, p)


def refuse(f, *a, **k):
    try: f(*a, **k)
    except K.Bad as e: return str(e)
    raise AssertionError(('not refused', a))


def probe():
    """ku5_jtag_probe.py --card without a cable: the words of soc/net/ku5_card.sv (ct_d), and st where soc/ku5p_pc_top.sv has it in Bank 7"""
    import ku5_jtag_probe as J
    for w, v in ((['3'], 0x52), (['menu'], 0x60), (['16', 'slow'], 0x15F), (['nohost', 'tap=5'], 0x1640), (['nocard'], 0x80), (['normal'], 0)): assert J.card_word(w) == v, (w, hex(J.card_word(w)))
    for w in (['0'], ['17'], ['tap=16'], ['tap=x'], ['menu', '2'], ['x'], ['']):
        try: J.card_word(w)
        except ValueError: continue
        raise AssertionError(('not refused', w))

    class Cable(J.FtdiJtag):
        def __init__(s, st, magic=0x55A75344): s.log = []; s.r = magic << 224 | sum(x << (96 + 32 * k) for k, x in enumerate(st)) | 0xFFFFFFFF
        def reset_to_idle(s): pass
        def shift_ir(s, i): pass
        def shift_dr(s, v, n): s.log.append(v); return s.r
        def close(s): pass
    st = [2 | 1 << 2 | 1 << 3 | 10 << 8 | 0xD << 16 | 1 << 22, 5 | 2 << 16, 3670016, 777 | 0x1225 << 16]; f = Cable(st); assert f.card(0x52) == st and f.log[0] == 0xA55D0000 | 0x52 << 32 and Cable(st, 0x55A70000).card() is None
    t = J.decode_card(st); assert all(x in t for x in ('the card: disk 2', '50 MHz', 'SDHC', '..1225', '1792.0 MB', 'Wanted sectors 777, errors 5', 'cannot be read 2')) and 'ANOTHER' not in t, t; assert 'ANOTHER CARD' in J.decode_card([st[0] | 1 << 13, *st[1:]])


def main():
    seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1; rnd = random.Random(seed); T = tempfile.TemporaryDirectory(prefix='mkcard_'); D = T.name + '/'; done = 0
    probe()
    # the menu in the repository is the one of the source
    r = subprocess.run(['nasm', '-f', 'bin', HERE + '/../soc/firmware/cardmenu.asm', '-o', D + 'm.bin'], capture_output=True, text=True); assert r.returncode == 0, r.stderr; assert open(D + 'm.bin', 'rb').read() == open(HERE + '/../soc/firmware/cardmenu.bin', 'rb').read(), 'soc/firmware/cardmenu.bin is not made from cardmenu.asm'
    # cutting, small: 40 MB instead of 1792
    K.MOST = 81920
    for k in range(6):
        a = 20480; n = rnd.choice((110000, 131072)) - a; p = D + 'big.img'; f = disk(p, a + n, [(14, 63, a - 63, 1), (14, a, n, 0)]); R1 = fat16(f, 63, a - 63, rnd, 0.3, spc=1); R2 = fat16(f, a, n, rnd, rnd.choice((0.2, 0.45))); f.close(); h = sha(p); out = []
        L, total = K.make(D + 'card.img', [('Windows 98', p, None)], say=out.append); assert sha(p) == h, 'the image was changed'; assert any('clusters moved' in x for x in out), out
        with open(D + 'card.img', 'rb') as f:
            f.seek(L[0][1] * 512); m = f.read(512); q = K.parts(m); assert [x[2:] for x in q] == [(63, a - 63), (a, K.MOST - a)] and L[0][2] == K.MOST, (q, L)
            for i, R in enumerate((R1, R2)): v = K.Fat16(f, L[0][1] + q[i][2]); same(v.tree(), R, (k, i)); assert v.lost == 0 and v.total == q[i][3], (v.lost, v.total); done += len(R)
            b = f.seek((L[0][1] + a) * 512) and f.read(512 * (1 + 2 * v.fz)); assert b[512:512 + v.fz * 512] == b[512 + v.fz * 512:], 'the two tables are different'; f.seek((L[0][1] + L[0][2]) * 512); assert K.zero(f.read(K.GAP * 512)), 'something behind the disk'
    # no room, other file systems, damage
    f = disk(D + 'full.img', 120000, [(14, 63, 119937, 1)]); fat16(f, 63, 119937, rnd, 0.95); f.close(); old = sha(D + 'card.img'); e = refuse(K.make, D + 'card.img', [('A', D + 'full.img', None)], say=quiet); assert 'too much in this partition' in e, e; assert sha(D + 'card.img') == old and sorted(os.listdir(D)) == ['big.img', 'card.img', 'full.img', 'm.bin'], 'something was left behind'
    # files and folders that are left out: they are gone, everything else is the same, nothing belongs to nobody
    for k in range(4):
        f = disk(p := D + 'big.img', 120000, [(14, 63, 119937, 1)]); R = fat16(f, 63, 119937, rnd, 0.4); f.close(); h = sha(p); q = [x for x in R if x.count(b'/') == 1 + k % 2]
        if not q: continue
        x = rnd.choice(q); nm = '/'.join((y[:8].strip() + b'.' + y[8:].strip()).strip(b'.').decode() for y in x.split(b'/')[1:]); K.make(D + 'x.img', [('A', p, None)], say=quiet, leave=[('A', nm)]); assert sha(p) == h
        with open(D + 'x.img', 'rb') as f: v = K.Fat16(f, K.MENU + 63); same(v.tree(), {y: d for y, d in R.items() if y != x and not y.startswith(x + b'/')}, nm); assert v.lost == 0, v.lost
    e = refuse(K.make, D + 'x.img', [('A', p, None)], say=quiet, leave=[('A', 'NOTHING.X')]); assert 'there is no' in e, e; refuse(K.make, D + 'x.img', [('A', p, None)], say=quiet, leave=[('B', nm)])
    f = disk(D + 'ntfs.img', 120000, [(7, 63, 119937, 1)]); f.close(); e = refuse(K.make, D + 'x.img', [('XP', D + 'ntfs.img', None)], say=quiet); assert 'type 07' in e, e
    while True:                                                                            # (drawn again until there is a file with two clusters or more, and another one)
        f = disk(p := D + 'big.img', 131072, [(14, 63, 20417, 1), (14, 20480, 110592, 0)]); fat16(f, 63, 20417, rnd, 0.3, spc=1); fat16(f, 20480, 110592, rnd, 0.3); f.close()
        with open(p, 'rb') as f: v = K.Fat16(f, 20480)
        two = [c for c in range(2, v.n + 2) if 2 <= v.fat[c] <= v.n + 1 and v.fat[v.fat[c]] >= 0xFFF8]; end = [c for c in range(2, v.n + 2) if v.fat[c] >= 0xFFF8 and two and c != v.fat[two[0]]]
        if two and end: break
    f = disk(D + 'free.img', 120000, [(7, 63, 60000, 1)]); f.close(); out = []; K.make(D + 'x.img', [('XP', D + 'free.img', None)], say=out.append)                 # (nothing is used behind the new end)
    with open(D + 'big.img', 'r+b') as f:                                                  # two files with the same cluster
        v = K.Fat16(f, 20480); v.fat[end[0]] = v.fat[two[0]]; v.put(v.rs, v.fat.tobytes())
    refuse(K.make, D + 'x.img', [('A', D + 'big.img', None)], say=quiet)
    # four disks, the full size of the board; sectors the PC has written; what is on the card is what was in the images
    K.MOST = FULL; I = []; D4 = [('Windows 98', 40000), ('Windows 2000', FULL), ('Windows XP', 30001), ('Linux', 65536)]
    for i, (n, z) in enumerate(D4):
        p = D + f'{i}.img'; f = disk(p, z, [(0x83, 63, z - 63, 1)])
        for _ in range(60): f.seek(512 + rnd.randrange(z - 9) * 512); f.write(rnd.randbytes(4096))
        f.close(); I.append(p)
    w = {rnd.randrange(1, 40000): rnd.randbytes(512) for _ in range(50)}; open(D + '0.cow', 'wb').write(b''.join(l.to_bytes(4, 'little') + d for l, d in [(5, bytes(512))] + list(w.items())))
    L, total = K.make(D + 'four.img', [(n, p, D + '0.cow' if i == 0 else None) for i, ((n, z), p) in enumerate(zip(D4, I))], default=2, secs=7, say=quiet, serial=0x12345678); assert K.check(D + 'four.img', quiet) == L and [x[0] for x in L] == [x[0] for x in D4]
    with open(D + 'four.img', 'rb') as f:
        h = f.read(1024); assert h[510:512] == b'\x55\xaa' and h[450] == 0xDA; assert K.read_header(h[512:])[:5] == (2, 7, 0, 0x12345678, 16384)
        for i, ((n, z), p) in enumerate(zip(D4, I)):
            _, a, k = L[i]; assert k == z + (z & 1) and a % 8192 == 0 and (i == 0 or a >= L[i - 1][1] + L[i - 1][2] + 2048), L; g = open(p, 'rb')
            for l in range(0, z, 2048):
                f.seek((a + l) * 512); g.seek(l * 512); x = f.read(min(2048, z - l) * 512); y = bytearray(g.read(1 << 20))
                if i == 0:
                    for s, d in w.items():
                        if l <= s < l + 2048: y[(s - l) * 512:(s - l + 1) * 512] = d
                    if l == 0 and 5 not in w: y[5 * 512:6 * 512] = bytes(512)
                assert x == y, (n, l)
    assert os.stat(D + 'four.img').st_blocks < total * 0.7, ('the zeros take room on the disk', os.stat(D + 'four.img').st_blocks, total)
    # the last file of the last disk lies in the last cluster and is nothing but zeros (they are left out of the image: it must not end before the disk does)
    f = disk(p := D + 'end.img', 120000, [(14, 63, 119937, 1)]); fat16(f, 63, 119937, rnd, 0.3, top=3000); f.close()
    with open(p, 'r+b') as f:
        v = K.Fat16(f, 63); c = v.n + 1; P, d = v.folder(0); e = next(e for e in range(0, len(d), 32) if d[e] == 0); d[e:e + 32] = struct.pack('<11sB14xHI', b'LAST    DAT', 32, c, 1000); v.fat[c] = 0xFFFF; v.put(v.root, d); v.put(v.rs, v.fat.tobytes()); v.put(v.rs + v.fz, v.fat.tobytes())
    L1, n1 = K.make(D + 'x.img', [('A', p, None)], say=quiet); K.check(D + 'x.img', quiet); assert os.path.getsize(D + 'x.img') == n1 * 512 >= (L1[0][1] + L1[0][2]) * 512
    # wrong wishes; a damaged card
    whole = sha(D + 'four.img')
    ok = [('A', I[0], None)]
    for a, k in (([('A' * 17, I[0], None)], {}), ([('', I[0], None)], {}), ([('Ä', I[0], None)], {}), (ok, dict(default=1)), (ok, dict(secs=100)), ([], {}), (ok * 17, {}), ([('A', '/dev/null', None)], {}), ([('A', D + 'nothing.img', None)], {}), ([('A', D + 'four.img', None)], {}), ([('A', I[1], None), ('B', D + 'ntfs2.img', None)], {})): refuse(K.make, D + 'four.img', a, say=quiet, **k)
    refuse(K.make, '/dev/null', ok, say=quiet); K.check(D + 'four.img', quiet)
    # an older menu: a note, and only the menu changes
    h = open(D + 'four.img', 'rb').read(1 << 20)
    with open(D + 'four.img', 'r+b') as f: f.seek(20); f.write(b'old'); f.seek(3000); f.write(b'older')
    s = sha(D + 'four.img'); out = []; K.check(D + 'four.img', out.append); assert any('another one' in x for x in out) and s == sha(D + 'four.img'), out; K.new_menu(D + 'four.img', out.append); assert open(D + 'four.img', 'rb').read(1 << 20) == h and sha(D + 'four.img') == whole; m = open(D + 'four.img.menu', 'rb').read(); assert m == h[:9216] and len(m) % 1024 == 0
    for o, d in ((512 + 40, b'\xff'), (600, b'\1'), (512, b'X')):
        with open(D + 'four.img', 'r+b') as f: f.seek(o); s = f.read(1); f.seek(o); f.write(bytes([s[0] ^ 1])); f.flush(); refuse(K.check, D + 'four.img', quiet); f.seek(o); f.write(s)
    K.check(D + 'four.img', quiet); print(f'test_mkcard: PASS (seed {seed}; {done} files and folders the same after the partition was made smaller)')


if __name__ == '__main__':
    try: main()
    except K.Bad as e: sys.exit(f'FAIL: mkcard.py calls a right image bad, or has made a bad one: {e}')
