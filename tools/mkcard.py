#!/usr/bin/env python3
"""
mkcard.py: makes the image of a microSD card with up to 16 disks for the FPGA PC, each one a complete disk with a system of its own. Python 3 only.

  python3 tools/mkcard.py card.img "Windows 98"=win98.img "Windows 2000"=w2k.img "Windows XP"=xp.img "Linux"=linux.img [--default 1] [--seconds 10]
  python3 tools/mkcard.py --check card.img            what is on it; everything is checked
  python3 tools/mkcard.py --new-menu card.img         puts the present menu into an image that was made earlier, and makes card.img.menu (9 KB) for the card: only its
                                                      first sectors are written then, the disks behind them stay as they are

The order on the command line is the order in the menu. --default: the disk that starts by itself after --seconds; --seconds 0: no menu (KEY1 held at power on shows it),
--now: then without waiting for a host in the network.
A disk may have 1792 MB: that is what the memory of the PC can hold (soc/net/ku5_store.sv). The size of an image is taken as it is. A larger one is cut if its last
partition is FAT16 (our Windows 98 images: drive D:): the file system gets smaller, what lies behind the new end moves, and all files are compared afterwards.
If it is too full for that: --leave-out "Windows 98:WIN98" leaves out this file or folder of the last partition (names 8.3, a/b for one in a folder).
The images are never changed, all work is done on copies. name=file.img+file.cow: with the sectors the PC has written (ku5_server.py), after Windows was shut down.

This program writes a file. How it gets onto the card:
  - with the card in the slot of the FPGA board: python3 tools/ku5_card.py write card.img   (bitstream of the card tool)
  - with a card reader: the commands are printed at the end. They need your password and erase whatever the number of the disk stands for.
Layout (hardware: soc/net/ku5_card.sv, menu: soc/firmware/cardmenu.asm): sector 0 boot sector with a partition table that says "not a file system", 1 header, 2 .. 16
the menu, from 8 MB on the disks, each one from a multiple of 4 MB on, at least 1 MB between them.
"""
import argparse, array, hashlib, os, shutil, struct, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MOST = 3670016                                                                             # sectors: 1792 MB
MENU, ALIGN, GAP = 16384, 8192, 2048
STEP = 1 << 20


class Bad(Exception): pass


# ---- FAT16 ----
class Fat16:
    """the FAT16 file system in sectors a .. of an open file"""
    def __init__(s, f, a):
        s.f, s.a = f, a; b = s.b = bytearray(s.at(0, 1)); bps, s.spc, s.rs, s.nf, s.re, t16, _, s.fz = struct.unpack_from('<HBHBHHBH', b, 11); s.total = t16 or struct.unpack_from('<I', b, 32)[0]
        if bps != 512 or b[510:] != b'\x55\xaa' or not s.spc or s.nf not in (1, 2) or not s.fz or not s.re: raise Bad('no FAT16 file system')
        s.root = s.rs + s.nf * s.fz; s.data = s.root + (s.re * 32 + 511) // 512; s.n = (s.total - s.data) // s.spc                   # n clusters: 2 .. n + 1
        if not 4085 <= s.n < 65525: raise Bad(f'{s.n} clusters: no FAT16 file system')
        s.fat = array.array('H', s.at(s.rs, s.fz))

    def at(s, l, n):
        s.f.seek((s.a + l) * 512); d = s.f.read(n * 512)
        if len(d) != n * 512: raise Bad('the file system goes over the end of the image')
        return d

    def put(s, l, d): s.f.seek((s.a + l) * 512); s.f.write(d)
    def sector(s, c): return s.data + (c - 2) * s.spc
    def cluster(s, c): return s.at(s.sector(c), s.spc)

    def chain(s, c):
        L = []
        while 2 <= c <= s.n + 1 and len(L) <= s.n: L.append(c); c = s.fat[c]
        if c < 0xFFF8 or len(L) > s.n: raise Bad(f'a chain of clusters ends with {c:04x}')
        return L

    def folder(s, c):
        """(place of its data: list of (sector, number), data)"""
        P = [(s.root, s.data - s.root)] if c == 0 else [(s.sector(k), s.spc) for k in s.chain(c)]; return P, bytearray(b''.join(s.at(*p) for p in P))

    def entries(s, d):
        """(offset, name, attributes, first cluster, size) of files and folders in the data of a folder"""
        for o in range(0, len(d), 32):
            if d[o] == 0: break
            if d[o] == 0xE5 or d[o + 11] & 0x3F == 0x0F or d[o + 11] & 8: continue
            yield o, bytes(d[o:o + 11]), d[o + 11], struct.unpack_from('<H', d, o + 26)[0], struct.unpack_from('<I', d, o + 28)[0]

    def tree(s):
        """path -> (size, sum of the contents); every cluster belongs to one file only, and to no chain that nobody has"""
        R = {}; used = {}; todo = [(0, b'')]

        def take(c, who):
            L = s.chain(c) if c else []
            for k in L:
                if k in used: raise Bad(f'cluster {k} belongs to {used[k]} and to {who}')
                used[k] = who
            return L
        while todo:
            c, p = todo.pop(); take(c, p + b'/')
            for o, n, a, k, z in s.entries(s.folder(c)[1]):
                q = p + b'/' + n
                if a & 16:
                    if n[:1] != b'.': R[q] = (-1, ''); todo.append((k, q))
                    elif n[:2] == b'. ' and k != c: raise Bad(f'{q}: "." is cluster {k}, the folder is {c}')
                    continue
                L = take(k, q); h = hashlib.sha1()
                if len(L) != -(-z // (512 * s.spc)): raise Bad(f'{q.decode("latin1")}: {z} bytes in {len(L)} clusters')
                i = 0
                while i < len(L):
                    j = i + 1
                    while j < len(L) and L[j] == L[j - 1] + 1 and j - i < 64: j += 1
                    d = s.at(s.sector(L[i]), (j - i) * s.spc); h.update(d[:z - i * 512 * s.spc]); i = j
                R[q] = (z, h.hexdigest())
        s.lost = sum(1 for c in range(2, s.n + 2) if s.fat[c] not in (0, 0xFFF7) and c not in used); return R

    def remove(s, path):
        """a file or a folder with everything in it; the number of clusters that are free then"""
        c = 0; N = [x for x in path.upper().replace('\\', '/').split('/') if x]; n = 0
        for i, x in enumerate(N):
            b, _, e = x.partition('.'); want = b.ljust(8).encode('latin1') + e.ljust(3).encode('latin1'); P, d = s.folder(c); r = next(((o, a, k) for o, nm, a, k, z in s.entries(d) if nm == want), None)
            if not r or (i + 1 < len(N) and not r[1] & 16): raise Bad(f'there is no {path} in the last partition')
            if i + 1 < len(N): c = r[2]
        if not N: raise Bad('which file or folder is to be left out?')
        o, a, k = r; todo = [(a, k)]
        while todo:
            a, k = todo.pop()
            if a & 16: todo += [(a2, k2) for _, nm, a2, k2, _ in s.entries(s.folder(k)[1]) if nm[:1] != b'.']
            for j in s.chain(k) if k else []: s.fat[j] = 0; n += 1
        d[o] = 0xE5
        while o >= 32 and d[o - 32 + 11] & 0x3F == 0x0F and d[o - 32] != 0xE5: o -= 32; d[o] = 0xE5                  # (its long name)
        i = 0
        for l, k in P: s.put(l, d[i:i + k * 512]); i += k * 512
        for i in range(s.nf): s.put(s.rs + i * s.fz, s.fat.tobytes())
        return n

    def clean(s): return bool(s.fat[1] & 0x8000)

    def shrink(s, total):
        """to this number of sectors. Clusters behind the new end move to free ones"""
        n = (total - s.data) // s.spc; top = n + 1
        if n < 4085: raise Bad('too small for FAT16')
        move = [c for c in range(top + 1, s.n + 2) if s.fat[c] not in (0, 0xFFF7)]; free = [c for c in range(2, top + 1) if s.fat[c] == 0]
        if len(move) > len(free): raise Bad(f'{len(move) * s.spc // 2048} MB lie behind the new end, only {len(free) * s.spc // 2048} MB are free before it: {-(-(len(move) - len(free)) * s.spc // 2048)} MB are too much in this partition (--leave-out)')
        m = dict(zip(move, free)); g = lambda c: m.get(c, c)
        for a, b in m.items(): s.put(s.sector(b), s.cluster(a))
        fat = array.array('H', bytes(len(s.fat) * 2)); fat[0], fat[1] = s.fat[0], s.fat[1]
        for c in range(2, s.n + 2):
            v = s.fat[c]
            if v and (c <= top or c in m): fat[g(c)] = g(v) if 2 <= v <= s.n + 1 else v
        s.fat, s.n, s.total = fat, n, total; todo = [0]; seen = set()
        while todo:                                                                        # every folder: the first clusters in its entries
            c = todo.pop(); P, d = s.folder(c); old = bytes(d)
            if c in seen: raise Bad('folders in a circle')
            seen.add(c)
            for o, nm, a, k, z in list(s.entries(d)):
                struct.pack_into('<H', d, o + 26, g(k))
                if a & 16 and nm[:1] != b'.': todo.append(g(k))
            if d != old:
                i = 0
                for l, k in P: s.put(l, d[i:i + k * 512]); i += k * 512
        for i in range(s.nf): s.put(s.rs + i * s.fz, fat.tobytes())
        b = s.b
        if total < 65536: struct.pack_into('<H', b, 19, total); struct.pack_into('<I', b, 32, 0)
        else: struct.pack_into('<H', b, 19, 0); struct.pack_into('<I', b, 32, total)
        s.put(0, b); return len(m)


# ---- images ----
def zero(b): return b.count(0) == len(b)


def parts(m):
    """[(number, type, first sector, sectors)] of a partition table"""
    return [(i, m[450 + 16 * i], *struct.unpack_from('<II', m, 454 + 16 * i)) for i in range(4) if m[450 + 16 * i] and m[510:512] == b'\x55\xaa']


def clone(a, b):
    if os.path.exists(b): os.unlink(b)
    if subprocess.run(['cp', '-c', a, b], capture_output=True).returncode: shutil.copyfile(a, b)
    os.chmod(b, 0o644)


def add_cow(f, cow, size):
    n = 0
    with open(cow, 'rb') as c:
        while len(r := c.read(516)) == 516:
            l = int.from_bytes(r[:4], 'little')
            if l * 512 < size: f.seek(l * 512); f.write(r[4:]); n += 1
    return n


def cut(path, say, leave=()):
    """makes the disk in this file (a copy) 1792 MB large, without the files and folders in leave"""
    with open(path, 'r+b') as f:
        m = bytearray(f.read(512)); P = sorted(parts(m), key=lambda p: p[2])
        for x in leave:
            if not P: raise Bad('it has no partition table')
            v = Fat16(f, P[-1][2]); say(f'    without {x}: {v.remove(x) * v.spc // 2048} MB')
        if os.path.getsize(path) <= MOST * 512: return
        if not P: raise Bad('it has no partition table: it cannot be cut')
        i, k, a, n = P[-1]
        if a + n <= MOST: pass                                                             # (nothing is used behind the new end)
        elif k in (4, 6, 14) and a < MOST:
            v = Fat16(f, a); old = v.tree(); z = v.shrink(MOST - a); new = Fat16(f, a).tree()
            if old != new: raise Bad(f'{sum(old.get(p) != new.get(p) for p in old.keys() | new.keys())} files are not the same after the partition was made smaller')
            struct.pack_into('<I', m, 458 + 16 * i, MOST - a); f.seek(0); f.write(m); say(f'    partition {i + 1} (FAT16): {n >> 11} -> {MOST - a >> 11} MB, {z} clusters moved, all {len(old)} files and folders compared')
        else: raise Bad(f'partition {i + 1} (type {k:02x}) ends at {(a + n) / 2048:.0f} MB. Only FAT16 can be made smaller here: use the tools of the system itself, or make its disk with 1792 MB at most ({MOST} sectors)')
        f.truncate(MOST * 512)


def look(f, start, n, say, name):
    """what is known about the file systems of a disk"""
    f.seek(start * 512); m = f.read(512); P = parts(m)
    if m[510:] != b'\x55\xaa': say(f'    warning: {name} has no boot sector, the PC cannot start from it'); return
    if P and not any(m[446 + 16 * p[0]] == 0x80 for p in P): say(f'    note: no partition of {name} is marked as active')
    for i, k, a, l in P:
        if a + l > n: raise Bad(f'{name}: partition {i + 1} goes over the end of the disk')
        if k in (4, 6, 14):
            v = Fat16(f, start + a); t = v.tree(); say(f'    partition {i + 1}: FAT16, {l >> 11} MB, {len(t)} files and folders' + (f', {v.lost} clusters belong to nobody' if v.lost else ''))
            if not v.clean(): say(f'    warning: Windows was not shut down properly before {name} was copied. What it writes is lost at power off, so it will look for errors at EVERY start: better copy it again after a proper shutdown')


def header(L, default, secs, now, serial):
    """L: (name, first sector, sectors)"""
    h = bytearray(512); struct.pack_into('<8sHHBBHII', h, 0, b'KU5CARD1', 1, len(L), default, secs, int(now), serial, MENU)
    for i, (n, a, z) in enumerate(L): struct.pack_into('<16sIII', h, 32 + 28 * i, n.encode('ascii'), a, z, 0)
    struct.pack_into('<I', h, 508, -sum(struct.unpack('<127I', h[:508])) & 0xFFFFFFFF); return bytes(h)


def read_header(h):
    if h[:8] != b'KU5CARD1': raise Bad('this is no card for the FPGA PC')
    if sum(struct.unpack('<128I', h)) & 0xFFFFFFFF: raise Bad('the header is damaged')
    v, n, d, s, fl, ser, menu = struct.unpack_from('<HHBBHII', h, 8)
    if v != 1 or not 1 <= n <= 16: raise Bad(f'version {v}, {n} disks')
    return d, s, fl & 1, ser, menu, [(h[32 + 28 * i:48 + 28 * i].rstrip(b'\0').decode('ascii'), *struct.unpack_from('<II', h, 48 + 28 * i)) for i in range(n)]


def table(total):
    """one partition of type DAh (data, no file system) over everything behind sector 0"""
    return struct.pack('<B3sB3sII', 0, b'\xfe\xff\xff', 0xDA, b'\xfe\xff\xff', 1, min(total - 1, 0xFFFFFFFF)) + bytes(48)


def pour(src, dst, at, n):
    """n sectors of an open file, zeros behind its end; zeros are left out (the file is new and reads as zeros there)"""
    dst.seek(at * 512); left = n * 512
    while left:
        d = src.read(min(STEP, left))
        if not d: break
        left -= len(d)
        if zero(d): dst.seek(len(d), 1); continue
        for i in range(0, len(d), 65536): x = d[i:i + 65536]; dst.seek(len(x), 1) if zero(x) else dst.write(x)


def make(out, disks, default=0, secs=10, now=False, say=print, serial=None, leave=()):
    """disks: [(name, image, changed sectors or None)]; leave: [(name, file or folder)]"""
    if not 1 <= len(disks) <= 16: raise Bad('1 to 16 disks')
    if not 0 <= default < len(disks): raise Bad('there is no such disk to start by itself')
    if not 0 <= secs <= 99: raise Bad('seconds: 0 to 99')
    boot = open(HERE + '/soc/firmware/cardmenu.bin', 'rb').read(); L = []; tmp = out + '.disk'; new = out + '.new'
    for n, x in leave:
        if n not in [d[0] for d in disks]: raise Bad(f'to be left out: {x} of "{n}", but there is no such disk')
    for n, i, c in disks:
        if not 1 <= len(n) <= 16 or not n.isascii() or not n.isprintable(): raise Bad(f'"{n}": a name has 1 to 16 plain characters')
        for x in (i, c):
            if x and (x.startswith('/dev/') or not os.path.isfile(x)): raise Bad(f'{x} is not a file')
        if os.path.exists(out) and os.path.samefile(i, out): raise Bad(f'{out} is one of the disks')
    if out.startswith('/dev/') or (os.path.exists(out) and not os.path.isfile(out)): raise Bad(f'{out}: only a file can be made here')
    try:
        with open(new, 'w+b') as f:
            at = MENU
            for n, i, c in disks:
                size = os.path.getsize(i); say(f'  {len(L) + 1}  {n}: {i}, {size / 1048576:.0f} MB'); src = i
                lv = [x for m, x in leave if m == n]
                if size > MOST * 512 or c or lv:
                    clone(i, tmp); src = tmp
                    if c:
                        with open(tmp, 'r+b') as t: say(f'    {add_cow(t, c, size)} written sectors from {c}')
                    if size > MOST * 512 or lv:
                        try: cut(tmp, say, lv)
                        except Bad as e: raise Bad(f'{n}: {e}')
                z = -(-os.path.getsize(src) // 1024) * 2
                if z == 0: raise Bad(f'{i} is empty')
                with open(src, 'rb') as s: pour(s, f, at, z)
                f.truncate((at + z) * 512)                                                 # (zeros at the end were left out: the disk has its full length only now, and look reads it)
                L.append((n, at, z)); look(f, at, z, say, n); at = -(-(at + z + GAP) // ALIGN) * ALIGN
                if src == tmp: os.unlink(tmp)
            total = at; f.truncate(total * 512); m = bytearray(boot); m[446:510] = table(total); m[512:1024] = header(L, default, secs, now, serial or int.from_bytes(os.urandom(4), 'little') | 1 << 12); f.seek(0); f.write(m)
        check(new, lambda *a: None); os.replace(new, out)
    finally:
        for x in (tmp, new):
            if os.path.exists(x): os.unlink(x)
    return L, total


def check(path, say=print):
    size = os.path.getsize(path) // 512
    with open(path, 'rb') as f:
        m = f.read(1024); d, s, now, ser, menu, L = read_header(m[512:]); boot = open(HERE + '/soc/firmware/cardmenu.bin', 'rb').read(); f.seek(0); b = f.read(len(boot))
        if b[:446] != boot[:446] or b[1024:] != boot[1024:]: say('  note: the menu is another one than soc/firmware/cardmenu.bin (--new-menu)')
        say(f'{path}: {size / 2048:.0f} MB, serial number {ser:08x}; ' + (f'menu for {s} s' if s else 'no menu' + (', does not wait for a host' if now else ''))); end = menu
        if menu != MENU or d >= len(L): raise Bad('wrong numbers in the header')
        for i, (n, a, z) in enumerate(L):
            say(f'  {i + 1}  {n:16s} sectors {a} .. {a + z - 1}, {z / 2048:.0f} MB' + ('   (starts by itself)' if i == d else ''))
            if a < end + (GAP if i else 0) or a % ALIGN or not 0 < z <= MOST or z & 1 or a + z > size: raise Bad(f'{n}: wrong place or size')
            end = a + z; look(f, a, z, say, n)
    return L


def new_menu(path, say=print):
    """the present menu into an image, and the beginning of the image as a file of its own"""
    check(path, lambda *a: None); boot = open(HERE + '/soc/firmware/cardmenu.bin', 'rb').read()
    with open(path, 'r+b') as f:
        h = f.read(1024); f.seek(0); f.write(boot[:446] + h[446:1024] + boot[1024:]); f.seek(0); b = f.read(-(-len(boot) // 1024) * 1024)
    with open(path + '.menu', 'wb') as f: f.write(b)
    check(path, say)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); a = ap.add_argument
    a('card', help='the file to make (or to check)'); a('disks', nargs='*', metavar='name=image'); a('--check', action='store_true'); a('--new-menu', action='store_true'); a('--default', type=int, default=1); a('--seconds', type=int, default=10); a('--now', action='store_true'); a('--leave-out', action='append', default=[], metavar='name:file'); o = ap.parse_args()
    try:
        if o.check: check(o.card); return
        if o.new_menu: new_menu(o.card); print(f'\nOnto a card that was made from this image, in the slot of the FPGA board:\n    python3 {HERE}/tools/ku5_card.py write "{os.path.abspath(o.card)}.menu"'); return
        D = []
        for x in o.disks:
            n, e, i = x.partition('=')
            if not e: ap.error(f'{x}: name=image is wanted')
            i, _, c = i.partition('+') if not os.path.exists(i) else (i, '', ''); D.append((n, i, c or None))
        L, total = make(o.card, D, o.default - 1, o.seconds, o.now, leave=[tuple(x.split(':', 1)) if ':' in x else ap.error(f'{x}: name:file is wanted') for x in o.leave_out]); print(); check(o.card)
    except (Bad, OSError) as e: sys.exit(f'mkcard: {e}')
    p = os.path.abspath(o.card); print(f"""
{p} is ready: {total * 512 / 1e9:.2f} GB, the card has to be at least that large.

Onto the card, with the card in the slot of the FPGA board (this program and the bitstream of the card tool; nothing else on this computer is touched):
    python3 {HERE}/tools/ku5_card.py write "{p}"

Or with a card reader at this Mac. NOTHING OF THIS IS DONE FOR YOU: a wrong number erases another disk, and everything on the card is lost.
    diskutil list external physical              look for the card by its size, for example /dev/disk9
    diskutil unmountDisk /dev/diskN              N: the number of the card
    sudo dd if="{p}" of=/dev/rdiskN bs=4m status=progress
    diskutil eject /dev/diskN
macOS will say that the card is not readable: click "Ignore", never "Initialize".""")


if __name__ == '__main__': main()
