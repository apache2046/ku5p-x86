#!/usr/bin/env python3
"""
test_ku5_atapi.py — unit tests of tools/ku5_atapi.py (the host side of the CD-ROM drive); no board, no simulator

  [C1] every command: known answers, allocation lengths, errors and their sense data
  [C2] change of the disc: "not present", "may have changed", events, tray, lock, eject and load by the PC
  [C3] images: ISO, raw BIN, CUE with several tracks and files; a folder with long names (hdiutil, macOS only), read back through the drive
  [C4] the link: a model of the FPGA (registers and disk store) with lost, repeated and late packets, changes of the disc, restarts of the host program and
       of the FPGA; the store never gets two versions of a sector and the PC never gets data of another disc
"""
import os, random, shutil, struct, sys, tempfile

sys.dont_write_bytecode = True
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT + '/tools')
import ku5_atapi as A

be = A.be
def cdb(*b): return bytes(b).ljust(12, b'\0')
def read10(block, n): return cdb(0x28, 0, *block.to_bytes(4, 'big'), 0, *n.to_bytes(2, 'big'))


def image(td, name, blocks, seed=1):
    p = os.path.join(td, name); r = random.Random(seed)
    with open(p, 'wb') as f:
        for i in range(blocks): f.write(struct.pack('<II', seed, i) + r.randbytes(2040))
    return p


def ask(d, p, sense=None):
    """a command; the data (bytes of the image are read). sense: the error that is expected; checked with REQUEST SENSE, too"""
    st, s, data, n = d.handle(p)
    if sense is None: assert st == 0 and s == (0, 0, 0), (p.hex(), s)
    else:
        assert (st, s, data, n) == (2, sense, None, 0), (p.hex(), st, s, sense); q = d.handle(cdb(3, 0, 0, 0, 18))[2]
        assert len(q) == 18 and q[0] == 0x70 and (q[2], q[12], q[13]) == sense and q[7] == 10; assert d.handle(cdb(3, 0, 0, 0, 18))[2][2] == 0; return None
    if isinstance(data, int): assert data % 2048 == 0 and n % 2048 == 0; return d.disc.read(data // 2048, n // 2048)
    assert (data is None and p[0] in (0x15, 0x55)) or n == len(data or b''); return data or b''


def test_commands(td):
    d = A.Drive(); p = image(td, 'a.iso', 1000)
    for c in (cdb(0), cdb(0x25), read10(0, 1), cdb(0x43, 0, 0, 0, 0, 0, 0, 0, 100), cdb(0x2B), cdb(0x42, 0, 0, 0, 0, 0, 0, 0, 4), cdb(0x51, 0, 0, 0, 0, 0, 0, 0, 34), cdb(0xBE)): ask(d, c, (2, 0x3A, 1))
    assert ask(d, cdb(0x5A, 0, 0x2A, 0, 0, 0, 0, 0, 100))[2] == 0x70 and d.handle(cdb(0x12, 0, 0, 0, 36))[3] == 36         # without a disc, too
    d.insert(A.Disc(p)); d.news = 0
    q = ask(d, cdb(0x12, 0, 0, 0, 255)); assert q[:5] == bytes((5, 0x80, 0, 0x21, 31)) and q[8:36] == b'KU5P    CD-ROM DRIVE    1.0 ' and len(q) == 36
    assert ask(d, cdb(0x12, 0, 0, 0, 5)) == q[:5] and ask(d, cdb(0x12)) == b''; ask(d, cdb(0x12, 1, 0x80, 0, 255), (5, 0x24, 0))
    assert ask(d, cdb(0)) == b'' and ask(d, cdb(0x25)) == struct.pack('>II', 999, 2048)
    raw = open(p, 'rb').read()
    assert ask(d, read10(16, 3)) == raw[16 * 2048:19 * 2048] and ask(d, cdb(0xA8, 0, 0, 0, 3, 0xE7, 0, 0, 0, 1)) == raw[999 * 2048:] and ask(d, read10(5, 0)) == b''
    for c in (read10(999, 2), read10(1000, 1), read10(0xFFFFFFFF, 1), cdb(0xA8, 0, 0, 0, 0, 0, 0, 1, 0, 0), cdb(0x2B, 0, 0, 0, 3, 0xE8)): ask(d, c, (5, 0x21, 0))
    ask(d, cdb(0x2B, 0, 0, 0, 3, 0xE7)); assert d.handle(read10(16, 3)) == (0, (0, 0, 0), 16 * 2048, 3 * 2048)
    # table of contents: LBA and MSF, from a track on, the formats in both places of the packet
    T0 = bytes((0, 18, 1, 1, 0, 0x14, 1, 0, 0, 0, 0, 0, 0, 0x14, 0xAA, 0, 0, 0, 3, 0xE8))
    assert ask(d, cdb(0x43, 0, 0, 0, 0, 0, 0, 0, 200)) == T0 and ask(d, cdb(0x43, 0, 0, 0, 0, 0, 1, 0, 12)) == T0[:12] and ask(d, cdb(0x43, 0, 0, 0, 0, 0, 0xAA, 0, 200)) == bytes((0, 10, 1, 1)) + T0[12:]
    m = ask(d, cdb(0x43, 2, 0, 0, 0, 0, 0, 0, 200)); assert m[8:12] == bytes((0, 0, 2, 0)) and m[16:20] == bytes((0, 0, 15, 25))                                    # 1150 frames
    assert ask(d, cdb(0x43, 0, 1, 0, 0, 0, 0, 0, 12)) == ask(d, cdb(0x43, 0, 0, 0, 0, 0, 0, 0, 12, 0x40)) == bytes((0, 10, 1, 1, 0, 0x14, 1, 0, 0, 0, 0, 0))
    r = ask(d, cdb(0x43, 2, 2, 0, 0, 0, 0, 4, 0)); assert r == ask(d, cdb(0x43, 2, 0, 0, 0, 0, 0, 4, 0, 0x80)) and be(r[:2]) + 2 == len(r) == 4 + 4 * 11
    assert [r[4 + 11 * i + 3] for i in range(4)] == [0xA0, 0xA1, 0xA2, 1] and r[4 + 22 + 8:4 + 33] == bytes((0, 15, 25)) and r[4 + 33 + 8:] == bytes((0, 2, 0))
    ask(d, cdb(0x43, 0, 0, 0, 0, 0, 2, 0, 200), (5, 0x24, 0)); ask(d, cdb(0x43, 0, 5, 0, 0, 0, 0, 0, 200), (5, 0x24, 0))
    # mode pages
    for page, n in ((1, 8), (0x0D, 8), (0x0E, 16), (0x2A, 20), (0x3F, 52)):
        a, b = ask(d, cdb(0x5A, 0, page, 0, 0, 0, 0, 1, 0)), ask(d, cdb(0x1A, 0, page, 0, 255)); assert len(a) == 8 + n and be(a[:2]) == n + 6 and a[2] == 1 and a[6:8] == b'\0\0'; assert len(b) == 4 + n and b[0] == n + 3 and a[8:] == b[4:]
        q = a[8:]
        while q: assert q[0] in (1, 0x0D, 0x0E, 0x2A) and len(q) >= q[1] + 2; q = q[q[1] + 2:]
        c = ask(d, cdb(0x5A, 0, 0x40 | page, 0, 0, 0, 0, 1, 0)); assert len(c) == len(a) and c[8:10] == a[8:10] and (page == 0x3F or not any(c[10:]))
        assert ask(d, cdb(0x5A, 0, 0x80 | page, 0, 0, 0, 0, 1, 0)) == a; ask(d, cdb(0x5A, 0, 0xC0 | page, 0, 0, 0, 0, 1, 0), (5, 0x39, 0))
    assert ask(d, cdb(0x5A, 0, 0x2A, 0, 0, 0, 0, 0, 10)) == ask(d, cdb(0x5A, 0, 0x2A, 0, 0, 0, 0, 1, 0))[:10]; ask(d, cdb(0x5A, 0, 5, 0, 0, 0, 0, 1, 0), (5, 0x24, 0))
    assert d.handle(cdb(0x55, 0x10, 0, 0, 0, 0, 0, 0, 24)) == (0, (0, 0, 0), None, 24) and d.handle(cdb(0x15, 0x10, 0, 0, 12)) == (0, (0, 0, 0), None, 12)            # MODE SELECT: data out
    # the rest
    assert ask(d, cdb(0xBD, 0, 0, 0, 0, 0, 0, 0, 0, 8)) == bytes((0, 0, 0, 0, 0, 1, 0, 0)); assert ask(d, cdb(0x42, 2, 0x40, 1, 0, 0, 0, 0, 16))[:8] == bytes((0, 0x15, 0, 12, 1, 0x14, 1, 1))
    assert ask(d, cdb(0x42, 0, 0, 0, 0, 0, 0, 0, 16)) == bytes((0, 0x15, 0, 0)) and len(ask(d, cdb(0x42, 0, 0x40, 2, 0, 0, 0, 0, 24))) == 24; ask(d, cdb(0x42, 0, 0x40, 9, 0, 0, 0, 0, 24), (5, 0x24, 0))
    q = ask(d, cdb(0x51, 0, 0, 0, 0, 0, 0, 0, 34)); assert len(q) == 34 and be(q[:2]) == 32 and q[2] == 0x0E and q[3:7] == bytes((1, 1, 1, 1))
    assert ask(d, cdb(0x44, 0, 0, 0, 0, 9, 0, 0, 8)) == bytes((1, 0, 0, 0, 0, 0, 0, 9))
    for t in (0, 2 << 2, 4 << 2): assert ask(d, cdb(0xBE, t, 0, 0, 0, 7, 0, 0, 2, 0x10)) == raw[7 * 2048:9 * 2048]
    assert ask(d, cdb(0xBE, 0, 0, 0, 0, 7, 0, 0, 2, 0)) == b''; ask(d, cdb(0xBE, 0, 0, 0, 0, 7, 0, 0, 2, 0xF8), (5, 0x24, 0)); ask(d, cdb(0xBE, 4, 0, 0, 0, 7, 0, 0, 2, 0x10), (5, 0x24, 0))
    for c in (0x01, 0x4E, 0xBB, 0x1B, 0x1E): assert ask(d, cdb(c)) == b''
    for c in (0x2A, 0x46, 0x52, 0xAD, 0xFF): ask(d, cdb(c), (5, 0x20, 0))
    for c in (0x45, 0x47, 0xA5): ask(d, cdb(c), (5, 0x64, 0))
    # the sense data stay through INQUIRY and go with any other command
    assert d.handle(cdb(0xFF))[0] == 2 and ask(d, cdb(0x12, 0, 0, 0, 36)) and ask(d, cdb(3, 0, 0, 0, 18))[2] == 5; assert d.handle(cdb(0xFF))[0] == 2 and ask(d, cdb(0)) == b'' and ask(d, cdb(3, 0, 0, 0, 18))[2] == 0
    print('  [PASS] [C1] commands: known answers, lengths, sense data')


def test_change(td):
    d = A.Drive(); a, b = A.Disc(image(td, 'a.iso', 50, 1)), A.Disc(image(td, 'b.iso', 70, 2)); ev = cdb(0x4A, 1, 0, 0, 0x10, 0, 0, 0, 8); tur = cdb(0)
    assert ask(d, ev)[:6] == bytes((0, 6, 4, 0x10, 0, 0)); assert d.insert(a) is None
    assert d.handle(cdb(0x12, 0, 0, 0, 36))[0] == 0 and ask(d, ev)[4:6] == bytes((2, 2)) and ask(d, ev)[4:6] == bytes((0, 2))                        # neither takes the news away
    ask(d, tur, (2, 0x3A, 1)); ask(d, tur, (6, 0x28, 0)); assert ask(d, tur) == b'' and ask(d, cdb(0x25)) == struct.pack('>II', 49, 2048)
    assert d.insert(b) is a; ask(d, read10(0, 1), (2, 0x3A, 1)); ask(d, read10(0, 1), (6, 0x28, 0)); assert ask(d, read10(0, 1))[:8] == struct.pack('<II', 2, 0)
    # the PC: lock, eject, load; the hand is stronger than the lock
    ask(d, cdb(0x1E, 0, 0, 0, 1)); ask(d, cdb(0x1B, 0, 0, 0, 2), (5, 0x53, 2)); assert ask(d, cdb(0x5A, 0, 0x2A, 0, 0, 0, 0, 1, 0))[8 + 6] & 2 and ask(d, tur) == b''; ask(d, cdb(0x1E))
    ask(d, cdb(0x1B, 0, 0, 0, 2)); assert d.disc is None and d.open; ask(d, tur, (2, 0x3A, 2)); assert ask(d, ev)[4:6] == bytes((3, 1)) and ask(d, cdb(0xBD, 0, 0, 0, 0, 0, 0, 0, 0, 8))[1] == 0x10
    assert ask(d, cdb(0x5A, 0, 1, 0, 0, 0, 0, 1, 0))[2] == 0x71; ask(d, cdb(0x1B, 0, 0, 0, 3)); assert d.disc is b; ask(d, tur, (2, 0x3A, 1)); ask(d, tur, (6, 0x28, 0)); assert ask(d, tur) == b''
    k = []; f = d.on_eject; d.on_eject = lambda: (k.append(1), f()); ask(d, cdb(0x1B, 0, 0, 0, 2)); ask(d, cdb(0x1B, 0, 0, 0, 2)); assert k == [1] and d.tray is b, 'a second eject closes the image that lies in the tray'
    d.on_eject = f; ask(d, cdb(0x1B, 0, 0, 0, 3)); ask(d, tur, (2, 0x3A, 1)); ask(d, tur, (6, 0x28, 0)); assert ask(d, read10(0, 1))[:8] == struct.pack('<II', 2, 0)
    ask(d, cdb(0x1B, 0, 0, 0, 0)); ask(d, cdb(0x1B, 0, 0, 0, 1)); assert ask(d, tur) == b''                                                          # stop, start
    ask(d, cdb(0x1E, 0, 0, 0, 1)); assert d.eject() is b and d.open; ask(d, tur, (2, 0x3A, 2)); ask(d, cdb(0x1B, 0, 0, 0, 3)); ask(d, tur, (2, 0x3A, 1)); d.reset(); assert not d.locked        # taken out by hand: nothing to load
    assert ask(d, cdb(0x4A, 1, 0, 0, 2, 0, 0, 0, 8)) == bytes((0, 2, 0x80, 0x10)); ask(d, cdb(0x4A, 0, 0, 0, 0x10, 0, 0, 0, 8), (5, 0x24, 0)); a.close(); b.close()
    print('  [PASS] [C2] change of the disc, tray, lock, events')


# ---- a reader of ISO 9660 and Joliet of its own, through the drive
def tree(d, joliet):
    def rd(block, n): return ask(d, read10(block, (n + 2047) // 2048))[:n]
    v = 16
    while True:
        s = rd(v, 2048); assert s[1:6] == b'CD001' and s[0] != 255, 'no volume descriptor'
        if s[0] == (2 if joliet else 1): break
        v += 1
    out = {}

    def go(r, at):
        x = rd(struct.unpack_from('<I', r, 2)[0], struct.unpack_from('<I', r, 10)[0]); i = 0
        while i < len(x):
            if not x[i]: i = (i // 2048 + 1) * 2048; continue
            e = x[i:i + x[i]]; i += x[i]; n = e[33:33 + e[32]]
            if n in (b'\0', b'\1'): continue
            n = n.decode('utf-16-be' if joliet else 'latin1').split(';')[0]
            if e[25] & 2: go(e, at + n + '/')
            else: out[at + n] = rd(struct.unpack_from('<I', e, 2)[0], struct.unpack_from('<I', e, 10)[0]) if struct.unpack_from('<I', e, 10)[0] else b''
    go(s[156:190], ''); return out


def raw_sector(mode, frame, user):
    m = A.msf(frame); h = A.SYNC + bytes(int(str(x), 16) for x in m[1:]) + bytes((mode,)); return (h + (b'' if mode == 1 else bytes(8)) + user).ljust(2352, b'\x55')


def test_images(td):
    n = 300; iso = image(td, 'c.iso', n, 5); data = open(iso, 'rb').read(); B = [data[i * 2048:i * 2048 + 2048] for i in range(n)]
    def drive(p): d = A.Drive(); d.insert(A.Disc(p)); d.news = 0; return d
    open(td + '/short.iso', 'wb').write(data[:2048 * 9 + 100]); d = drive(td + '/short.iso'); assert ask(d, cdb(0x25))[:4] == bytes((0, 0, 0, 9)) and ask(d, read10(9, 1)) == data[2048 * 9:2048 * 9 + 100].ljust(2048, b'\0')
    for mode in (1, 2):                                                   # raw images, known by the first bytes
        open(f'{td}/m{mode}.bin', 'wb').write(b''.join(raw_sector(mode, i, b) for i, b in enumerate(B))); d = drive(f'{td}/m{mode}.bin'); assert d.disc.blocks == n and ask(d, read10(0, n)) == data
    # one file: data and two audio tracks, gaps; a file name with spaces
    audio = bytes(2352) * 400; open(td + '/my disc.bin', 'wb').write(b''.join(raw_sector(1, i, b) for i, b in enumerate(B)) + audio)
    open(td + '/x.cue', 'w').write('FILE "my disc.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    INDEX 00 00:04:00\n    INDEX 01 00:06:00\n  TRACK 03 AUDIO\n    INDEX 01 00:08:10\n')
    d = drive(td + '/x.cue'); assert d.disc.blocks == n + 400 and d.disc.tracks == [(1, 4, 0), (2, 0, 450), (3, 0, 610)] and ask(d, read10(0, n)) == data; ask(d, read10(449, 2), (5, 0x64, 0)); ask(d, read10(610, 1), (5, 0x64, 0))
    t = ask(d, cdb(0x43, 0, 0, 0, 0, 0, 0, 1, 0)); assert t[2:4] == bytes((1, 3)) and [(t[i + 2], t[i + 1] & 15, be(t[i + 4:i + 8])) for i in range(4, len(t), 8)] == [(1, 4, 0), (2, 0, 450), (3, 0, 610), (0xAA, 0, 700)]
    # a file for every track, 2048 bytes a sector, the first track not at the beginning of its file
    open(td + '/t1.bin', 'wb').write(bytes(2048) * 150 + data); open(td + '/t2.bin', 'wb').write(audio)
    open(td + '/y.cue', 'w').write('REM made by hand\nFILE t1.bin BINARY\nTRACK 01 MODE1/2048\nINDEX 00 00:00:00\nINDEX 01 00:02:00\nFILE t2.bin BINARY\nTRACK 02 AUDIO\nINDEX 00 00:00:00\nINDEX 01 00:02:00\n')
    d = drive(td + '/y.cue'); assert d.disc.tracks == [(1, 4, 0), (2, 0, n + 150)] and d.disc.blocks == n + 400 and ask(d, read10(0, n)) == data
    for bad in ('FILE t1.bin BINARY\nTRACK 01 CDG\nINDEX 01 00:00:00\n', 'REM nothing\n'):
        open(td + '/z.cue', 'w').write(bad)
        try: A.Disc(td + '/z.cue'); assert False, 'a bad CUE was taken'
        except ValueError: pass
    if not shutil.which('hdiutil'): print('  [PASS] [C3] images (no hdiutil here: the folder was left out)'); return
    F = {'README.TXT': b'hello\r\n', 'A name that is much longer than 8.3.text': os.urandom(5000), 'Sub Folder/Deep/Datei \u00e4\u00f6\u00fc.bin': os.urandom(70000), 'empty.dat': b'', 'big.bin': os.urandom(3000000), '.DS_Store': b'junk'}
    for k, v in F.items(): q = os.path.join(td, 'My Files', k); os.makedirs(os.path.dirname(q), exist_ok=True); open(q, 'wb').write(v)
    del F['.DS_Store']; d = drive(td + '/My Files'); temp = d.disc.temp; assert os.path.isdir(temp)
    import unicodedata
    got = {unicodedata.normalize('NFC', k): v for k, v in tree(d, True).items()}; assert got == F, (sorted(got), sorted(F))
    v = tree(d, False); assert sorted(v.values(), key=len) == sorted(F.values(), key=len); d.disc.close(); assert not os.path.exists(temp)
    print('  [PASS] [C3] images: ISO, BIN, CUE, folder with long names (Joliet)')


# ---- the FPGA as the host sees it
class Fpga:
    """registers of the drive, network and disk store; the store refuses nothing silently: a second version of a sector is an error of the host"""
    def __init__(f): f.no = f.last = 0; f.store = {}; f.row = {}

    def take(f, L, loss, r):
        ans = None
        for x in L:
            assert len(x) <= 1040
            if r.random() < loss: continue
            magic, kind, sub, seq, lba, fl = A.HEAD.unpack_from(x); assert magic == b'KU5P' and lba >> 27 == (0 if kind == A.T_ANSWER and not lba else 1)
            if kind == A.T_PIECE:
                assert len(x) == 1040 and lba % 2 == 0; k = (fl & 0xFFFF, lba); old = f.store.get(k); assert old is None or old == x[16:], 'the store has another version of this sector'
                u = lba >> 7; place = (u >> 12) % 7, u & 4095
                if f.row.get(place) != (k[0], u): f.store = {a: b for a, b in f.store.items() if a[1] >> 7 != f.row.get(place, (0, -1))[1] or a[0] != f.row[place][0]}; f.row[place] = (k[0], u)        # one row a place
                f.store[k] = x[16:]
            elif kind == A.T_ANSWER and seq == f.no: assert len(x) == 28; ans = (lba,) + struct.unpack_from('<4BIH', x, 16)
        return ans

    def command(f, send, p, loss, r):
        """send(payload) -> payloads; -> (status, sense, data)"""
        f.no = f.no + 1 & 255; q = A.head(0x21, 2, f.no, 0, 0) + p + struct.pack('<HH', 0xFFFE, f.last); a = None; late = []
        for _ in range(300):
            if r.random() < loss: continue
            L = send(q); a = f.take(late + L, loss, r); late = L if r.random() < 0.05 else []
            if a: break
        assert a, 'no answer'; lba, st, key, asc, ascq, n, f.last = a; d = b''
        if not lba & A.CD: return st, (key, asc, ascq), n
        while len(d) < n:
            k = (f.last, lba + len(d) // 512 & ~1)
            for _ in range(300):
                if k in f.store: break
                if r.random() >= loss: f.take(send(A.head(1, 2, 0, k[1], 0x1234 << 16 | f.last)), loss, r)
            d += f.store[k][:n - len(d)]
        return st, (key, asc, ascq), d


def test_link(td):
    paths = [image(td, f'd{i}.iso', 600 + 90 * i, 100 + i) for i in range(5)]; raw = [open(p, 'rb').read() for p in paths]
    for seed in range(12):
        r = random.Random(seed); loss = 0 if seed < 3 else 0.15; f = Fpga(); port = A.Port(); cur = 0; port.insert(paths[0]); n = [0] * 6; news = 2; at = 0
        for _ in range(600):
            k = r.random()
            if k < 0.02: cur = r.randrange(5); port.insert(paths[cur]); news = 2; n[0] += 1
            elif k < 0.022: port.eject(); cur = None; news = 0
            elif k < 0.035:                                               # another host program, the same or another disc in it
                port = A.Port(ahead=r.choice((0, 8, 128))); n[1] += 1; news = 0; cur = r.choice((cur, r.randrange(5)))
                if cur is not None: port.insert(paths[cur]); news = 2
            elif k < 0.04: f = Fpga(); n[2] += 1                          # configured again
            if k > 0.6: p = cdb(*r.choice(((0x12, 0, 0, 0, 36), (0x4A, 1, 0, 0, 0x10, 0, 0, 0, 8), (0x5A, 0, 0x3F, 0, 0, 0, 0, 1, 0), (0x43, 2, 0, 0, 0, 0, 0, 1, 0), (0,), (0x25,), (3, 0, 0, 0, 18), (0x55, 0, 0, 0, 0, 0, 0, 0, 12))))
            else:
                c = r.choice((1, 1, 2, 4, 16, 32)); at = at if r.random() < 0.7 and cur is not None and at + c <= len(raw[cur]) // 2048 else r.randrange(560); p = read10(at, c); at += c
            st, s, d = f.command(port.packet, p, loss, r); n[3] += 1
            if p[0] in A.Drive.QUIET: pass
            elif news: assert st == 2 and s == (A.NOT_PRESENT if news == 2 else A.CHANGED), (s, news); news -= 1
            elif p[0] in (0x28, 0x25, 0x43, 0) and cur is None: assert st == 2 and s[:2] == (2, 0x3A)
            elif p[0] == 0x28: assert d == raw[cur][be(p[2:6]) * 2048:][:be(p[7:9]) * 2048], 'data of another disc or place'; n[4] += 1
            elif p[0] == 0x25: assert d == struct.pack('>II', len(raw[cur]) // 2048 - 1, 2048)
            elif p[0] == 0x43: assert d[17:20] == A.msf(len(raw[cur]) // 2048)[1:]; n[5] += 1
            elif p[0] == 0x55: assert (st, d) == (0, 12)
            if p[0] == 0x12: assert d[8:12] == b'KU5P'
        assert n[4] > 100 and n[0] and n[1], n
    # a repeated command is not carried out twice, the same command with the next number is
    port = A.Port(); port.insert(paths[0]); q = lambda no: port.packet(A.head(0x21, 2, no, 0, 0) + cdb(0) + bytes(4))[-1][16:20]
    assert q(1) == q(1) == bytes((2, 2, 0x3A, 1)) and q(2) == q(2) == bytes((2, 6, 0x28, 0)) and q(3) == q(4) == bytes(4)
    # reset of the drive takes the lock away; other packets are not for us; sectors always come, also of a disc that is gone; read errors
    port.drive.locked = True; port.packet(A.head(0x21, 3, 5, 0, 0) + cdb(0) + bytes(4)); assert not port.drive.locked
    assert port.packet(b'') == port.packet(A.head(1, 2, 0, 77, 0)) == port.packet(A.head(0x41, 0, 0, 0, 0) + bytes(64)) == port.packet(b'X' * 40) == []
    m = port.med; port.insert(paths[1]); w = lambda lba, med: port.packet(A.head(1, 2, 0, A.CD | lba, med))
    assert w(8, m)[0][16:] == raw[0][4096:5120] and w(9, port.med)[0][16:] == raw[1][4096:5120] and w(1 << 26, m)[0][16:] == w(1 << 25, m)[0][16:] == bytes(1024)
    n = port.med; port.eject(); port.insert(paths[2]); port.insert(paths[3]); assert w(8, m)[0][16:] == raw[0][4096:5120] and port.drive.disc.blocks == 870 and len(port.all) == 3        # (the disc of the last answer, whatever came since)
    assert w(8, n)[0][16:] == raw[3][4096:5120]                                                                                                          # (a number the PC was never told)
    class Broken: fileno = lambda s: 999999
    port.drive.news = 0; d = port.drive.disc; good = d.part; d.part = [(0, d.blocks, Broken(), 0, 2048, 0)]; m = port.med
    a = port.packet(A.head(0x21, 2, 6, 0, 0) + read10(300, 1) + struct.pack('<HH', 0, m)); assert len(a) == 1 and a[0][16:20] == bytes((2, 3, 0x11, 0)) and port.med == m
    assert w(8, m)[0][16:] == bytes(1024) and port.med == m + 1; d.part = good; assert w(8, m + 1)[0][16:] == raw[3][4096:5120]                    # zeros, but not for ever
    print('  [PASS] [C4] link: loss, repetition, changes of the disc, restarts: right data, one version of a sector')


if __name__ == '__main__':
    print('=== tools/ku5_atapi.py: CD-ROM drive, host side ===')
    with tempfile.TemporaryDirectory(prefix='ku5cd_test_') as td: test_commands(td); test_change(td); test_images(td); test_link(td)
    print('=== ALL 4 CD-ROM HOST TESTS PASSED ===')
