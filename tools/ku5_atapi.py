#!/usr/bin/env python3
"""
ku5_atapi.py — the CD-ROM drive of the PC, host side: what its commands mean (MMC-2, SFF-8020i), the discs, and its packets at the link. No dependencies.

The FPGA has only the registers of an ATAPI drive (soc/pc_atapi_cd.sv, slave of the primary channel). Every 12-byte command comes here and is answered with
a status, the sense key, a number of bytes and the place of the data in the disk store. The disc can be changed at any time, also while Windows runs.

  Drive       handle(packet) -> (status, sense, data, length)   status 0 or 2 (CHECK CONDITION); sense (key, ASC, ASCQ); data: bytes, or an int, the
                                                                 offset in the image (2048 bytes a block), or None (length > 0: the PC sends, dropped)
              insert(disc), eject(), reset()
  Disc        an ISO image, a BIN with or without CUE, or a folder (make_iso): blocks, tracks, read(block, n)
  Port        a drive at the link: packet(payload) -> [payloads to send back]; insert(path), eject()
  make_iso    ISO image with Joliet names of a folder, made by hdiutil (macOS)

What the host program (tools/ku5_server.py) has to do:

  cd = ku5_atapi.Port()                       an empty drive;  cd.insert('games.iso'), cd.insert('a folder'), cd.eject()  from any thread, at any time
  type 05 (disk)      sub = 1                 "there is a CD-ROM drive"; with 0 the PC finds nobody at the slave position
  type 21, and type 01 with bit 27 of lba     for p in cd.packet(payload): send(p)      (such a type 01 has no write number in flags: do not look at it)
  what is sent of type 06 (p[4] == 6)         is counted by the FPGA with the pieces of the disk (n_sent) and takes the place of 64 KB of the disk in its memory
                                              (own, there: this place is empty for the disk now)
  type 03 with bit 27 of lba                  never comes from a sane PC: confirm it, do not write it anywhere

As a program:  ku5_atapi.py iso <folder> <file.iso>    makes an image;   ku5_atapi.py info <image>    shows what the PC would see
               ku5_atapi.py pipe [image]               speaks the packets on stdin/stdout, for the simulations (sim/cd_host.h)
"""
import os, re, shutil, struct, subprocess, sys, tempfile, threading

BLOCK, RAW, DATA, AUDIO = 2048, 2352, 4, 0                                # bytes of a block, of a raw sector; control nibble of a track
SYNC = b'\x00' + b'\xff' * 10 + b'\x00'
OK = (0, 0, 0)
NOT_PRESENT, TRAY_OPEN, CHANGED = (2, 0x3A, 1), (2, 0x3A, 2), (6, 0x28, 0)          # medium not present, tray closed / open; medium may have changed
BAD_COMMAND, BAD_FIELD, OUT_OF_RANGE = (5, 0x20, 0), (5, 0x24, 0), (5, 0x21, 0)
LOCKED, NO_SAVING, WRONG_TRACK, READ_ERROR = (5, 0x53, 2), (5, 0x39, 0), (5, 0x64, 0), (3, 0x11, 0)


# ======================================================================================================================================== discs
class Disc:
    """blocks: length of the disc; tracks: [(number, control, first block)]; read(block, n): the user data (2048 bytes a block)"""

    def __init__(self, path):
        self.path, self.part = path, []                                   # part: (first block, blocks, file, offset, bytes a sector, offset of the user data or None)
        self.tracks, self.blocks, self.temp = [], 0, None
        if os.path.isdir(path):
            self.temp = tempfile.mkdtemp(prefix='ku5cd_')
            try: path = make_iso(path, self.temp + '/disc.iso')
            except Exception: self.close(); raise
        if path.lower().endswith('.cue'): self._cue(path)
        else:
            f = open(path, 'rb'); size = os.fstat(f.fileno()).st_size; h = f.read(16)
            if h[:12] == SYNC: self._add(f, 0, size // RAW, RAW, 16 if h[15] == 1 else 24)                                        # a raw image
            else: self._add(f, 0, (size + BLOCK - 1) // BLOCK, BLOCK, 0)
            self.tracks = [(1, DATA, 0)]
        if not self.blocks: raise ValueError(f'{path}: empty image')

    def _add(self, f, offset, n, sector, user):
        self.part.append((self.blocks, n, f, offset, sector, user)); self.blocks += n

    def _cue(self, path):
        """FILE "name" BINARY, TRACK n MODEm/s or AUDIO, INDEX 01: any number of tracks and files; a gap before a track belongs to the one before"""
        kinds = {'MODE1/2048': (2048, 0), 'MODE1/2352': (2352, 16), 'MODE2/2352': (2352, 24), 'MODE2/2336': (2336, 8), 'AUDIO': (2352, None)}
        L, name, cur = [], None, None                                      # [file, number, kind, first frame]
        for t in open(path, encoding='utf-8', errors='replace'):
            t = t.strip(); w = t.split()
            if not w: continue
            k = w[0].upper()
            if k == 'FILE': name = os.path.join(os.path.dirname(path), re.match(r'FILE\s+(?:"([^"]*)"|(\S+))', t, re.I).expand(r'\1\2'))
            elif k == 'TRACK':
                if w[2].upper() not in kinds: raise ValueError(f'{path}: track type {w[2]} is not supported')
                cur = [name, int(w[1]), kinds[w[2].upper()], None]
            elif k == 'INDEX' and int(w[1]) == 1:
                m, s, f = map(int, w[2].split(':')); cur[3] = (m * 60 + s) * 75 + f; L.append(cur)
        if not L: raise ValueError(f'{path}: no track')
        files = {}; base = None; off = first = 0                          # off, first: where the piece at work begins in its file, in bytes and frames
        for i, (name, no, (sector, user), start) in enumerate(L):
            if name != base: base = name; off = first = 0; files[name] = open(name, 'rb')
            if i == 0: first, off = start, start * sector                 # block 0 is where the first track begins
            f = files[name]; nxt = L[i + 1] if i + 1 < len(L) and L[i + 1][0] == name else None
            n = nxt[3] - first if nxt else (os.fstat(f.fileno()).st_size - off) // sector
            self.tracks.append((no, AUDIO if user is None else DATA, self.blocks + start - first)); self._add(f, off, n, sector, user)
            off += n * sector; first += n

    def read(self, block, n):
        out = []
        for b0, cnt, f, off, sector, user in self.part:
            a, e = max(block, b0), min(block + n, b0 + cnt)
            if a >= e: continue
            d = os.pread(f.fileno(), (e - a) * sector, off + (a - b0) * sector) if user is not None else b''
            d = d.ljust((e - a) * sector, b'\0')
            out.append(d if sector == BLOCK else b''.join(d[i + user:i + user + BLOCK] for i in range(0, len(d), sector)) if user is not None else bytes((e - a) * BLOCK))
        return b''.join(out).ljust(n * BLOCK, b'\0')

    def is_data(self, block, n):
        return all(user is not None for b0, cnt, _, _, _, user in self.part if b0 < block + n and block < b0 + cnt)

    def close(self):
        for f in {p[2] for p in self.part}: f.close()
        if self.temp: shutil.rmtree(self.temp, ignore_errors=True); self.temp = None


def make_iso(folder, out, name=None):
    """an ISO 9660 image with Joliet names of everything in the folder; returns its path"""
    name = re.sub(r'[^A-Za-z0-9_ -]', '_', name or os.path.basename(os.path.abspath(folder)))[:16] or 'CDROM'; junk = '{*/.DS_Store,*/._*,*/.fseventsd,*/.Trashes}'
    if not out.endswith('.iso'): out += '.iso'                             # (hdiutil would do the same)
    r = subprocess.run(['/usr/bin/hdiutil', 'makehybrid', '-quiet', '-ov', '-iso', '-joliet', '-iso-volume-name', re.sub(r'[^A-Z0-9_]', '_', name.upper()),
                        '-joliet-volume-name', name, '-hide-iso', junk, '-hide-joliet', junk, '-o', out, folder], capture_output=True, text=True, close_fds=False)          # (so it is posix_spawn: fork stops all threads of a big program)
    if r.returncode or not os.path.exists(out): raise RuntimeError(f'hdiutil: {(r.stderr or r.stdout).strip()}')
    return out


# ======================================================================================================================================== drive
def be(b): return int.from_bytes(b, 'big')
def msf(block): block += 150; return bytes((0, block // 4500 & 255, block // 75 % 60, block % 75))


class Drive:
    """The SCSI side. After a change of the disc the PC hears first that there is none, then that it may have changed, as from a drive whose tray was open."""
    # commands that say nothing about a new disc
    QUIET = {0x03, 0x12, 0x46, 0x4A}

    def __init__(self, vendor='KU5P', product='CD-ROM DRIVE', revision='1.0'):
        self.disc, self.open, self.locked = None, False, False
        self.tray = None                                                  # the disc the PC has ejected; it is there again when the PC closes the tray
        self.on_eject, self.on_load = self.eject, self.insert             # what the PC does with the tray
        self.sense, self.news, self.event = OK, 0, 0                      # news: 2 "no disc", 1 "changed" are still to be reported; event: for GET EVENT STATUS
        self.id = vendor.ljust(8)[:8].encode() + product.ljust(16)[:16].encode() + revision.ljust(4)[:4].encode()
        self.table = {0x00: self.test_ready, 0x01: self.done, 0x03: self.request_sense, 0x12: self.inquiry, 0x15: self.mode_select, 0x1A: self.mode_sense, 0x1B: self.start_stop,
                      0x1E: self.prevent, 0x25: self.capacity, 0x28: self.read, 0x2B: self.seek, 0x42: self.subchannel, 0x43: self.toc, 0x44: self.header, 0x4A: self.events,
                      0x4E: self.done, 0x51: self.disc_info, 0x55: self.mode_select, 0x5A: self.mode_sense, 0xA8: self.read, 0xBB: self.done, 0xBD: self.mechanism, 0xBE: self.read_cd}
        for c in (0x45, 0x47, 0x48, 0xA5): self.table[c] = self.play      # audio

    # ---- the hand at the drive
    def insert(self, disc):
        """a disc, or None; returns the one that was there"""
        old, self.disc, self.open, self.tray = self.disc, disc, False, None
        self.news, self.event = (2 if disc else 0), (2 if disc else 3)
        return old

    def eject(self): old, self.disc, self.open, self.tray, self.news, self.event = self.disc, None, True, None, 0, 3; return old
    def reset(self): self.locked, self.sense = False, OK

    # ---- a command
    def handle(self, p):
        p = bytes(p).ljust(12, b'\0'); f = self.table.get(p[0])
        if p[0] not in (0x03, 0x12): self.sense = OK
        if self.news and p[0] not in self.QUIET: self.news -= 1; return self.fail(NOT_PRESENT if self.news else CHANGED)
        return f(p) if f else self.fail(BAD_COMMAND)

    def fail(self, sense): self.sense = sense; return 2, sense, None, 0
    def good(self, data=None, limit=None, length=0): d = data if data is None else data[:limit]; return 0, OK, d or None, len(d) if d else length
    def ready(self): return None if self.disc else self.fail(TRAY_OPEN if self.open else NOT_PRESENT)

    def done(self, p): return self.good()
    def test_ready(self, p): return self.ready() or self.good()
    def play(self, p): return self.ready() or self.fail(WRONG_TRACK)
    def prevent(self, p): self.locked = bool(p[4] & 1); return self.good()
    def mode_select(self, p): return self.good(length=p[4] if p[0] == 0x15 else be(p[7:9]))                       # (its data are dropped)
    def capacity(self, p): return self.ready() or self.good(struct.pack('>II', self.disc.blocks - 1, BLOCK))

    def request_sense(self, p):
        k, a, q = self.sense; self.sense = OK
        return self.good(bytes((0x70, 0, k, 0, 0, 0, 0, 10, 0, 0, 0, 0, a, q, 0, 0, 0, 0)), p[4])

    def inquiry(self, p):
        if p[1] & 1 or p[2]: return self.fail(BAD_FIELD)
        return self.good(bytes((0x05, 0x80, 0x00, 0x21, 31, 0, 0, 0)) + self.id, p[4])                          # CD-ROM, removable, ATAPI

    def start_stop(self, p):
        if p[4] & 0xF0 or not p[4] & 2: return self.good()                # power conditions; start and stop without the tray
        if p[4] & 1:                                                      # close it
            self.open = False
            if self.tray: self.on_load(self.tray)
        elif self.locked: return self.fail(LOCKED)
        elif self.open: pass                                              # it is open (a second eject must not close the image that lies in the tray)
        else: d = self.disc or self.tray; self.on_eject(); self.tray = d
        return self.good()

    def blocks(self, first, n):
        """n blocks of user data from the disc"""
        if n == 0: return self.good()
        if n > 0xFFFF or first + n > self.disc.blocks: return self.fail(OUT_OF_RANGE)
        if not self.disc.is_data(first, n): return self.fail(WRONG_TRACK)
        return 0, OK, first * BLOCK, n * BLOCK

    def read(self, p): return self.ready() or self.blocks(be(p[2:6]), be(p[7:9]) if p[0] == 0x28 else be(p[6:10]))

    def read_cd(self, p):
        if self.ready(): return self.fail(self.sense)
        what = p[9] & 0xF8
        if p[10] & 7 or what not in (0x00, 0x10) or p[1] >> 2 & 7 not in (0, 2, 4): return self.fail(BAD_FIELD)                   # only user data of data sectors
        return self.blocks(be(p[2:6]), be(p[6:9]) if what else 0)

    def seek(self, p): return self.ready() or (self.good() if be(p[2:6]) < self.disc.blocks else self.fail(OUT_OF_RANGE))

    def header(self, p):
        if self.ready(): return self.fail(self.sense)
        b = be(p[2:6]); a = msf(b) if p[1] & 2 else b.to_bytes(4, 'big')
        return self.good(bytes((1, 0, 0, 0)) + a, be(p[7:9])) if b < self.disc.blocks else self.fail(OUT_OF_RANGE)

    def toc(self, p):
        if self.ready(): return self.fail(self.sense)
        form = p[2] & 15 or p[9] >> 6; T = self.disc.tracks; first, last = T[0][0], T[-1][0]; at = msf if p[1] & 2 else lambda b: b.to_bytes(4, 'big')
        if form == 0:                                                     # the tracks from number p[6] on, and the end
            if p[6] > last and p[6] != 0xAA: return self.fail(BAD_FIELD)
            d = b''.join(bytes((0, 0x10 | c, n, 0)) + at(b) for n, c, b in T + [(0xAA, T[-1][1], self.disc.blocks)] if n >= p[6]); h = bytes((first, last))
        elif form == 1: d = bytes((0, 0x10 | T[0][1], first, 0)) + at(T[0][2]); h = b'\1\1'                  # the only session
        elif form == 2:                                                   # as in the lead-in; times always
            def e(point, c, t): return bytes((1, 0x10 | c, 0, point, 0, 0, 0)) + t
            d = e(0xA0, T[0][1], bytes((0, first, 0, 0))) + e(0xA1, T[-1][1], bytes((0, last, 0, 0))) + e(0xA2, T[-1][1], msf(self.disc.blocks))
            d += b''.join(e(n, c, msf(b)) for n, c, b in T); h = b'\1\1'
        else: return self.fail(BAD_FIELD)
        return self.good(struct.pack('>H', len(d) + 2) + h + d, be(p[7:9]))

    def subchannel(self, p):
        if self.ready(): return self.fail(self.sense)
        d = b''
        if p[2] & 0x40:
            if p[3] == 1: a = msf(0) if p[1] & 2 else bytes(4); d = bytes((1, 0x14, self.disc.tracks[0][0], 1)) + a + bytes(4)
            elif p[3] in (2, 3): d = bytes((p[3], 0, 0, 0)) + bytes(16)    # no catalogue number, no ISRC
            else: return self.fail(BAD_FIELD)
        return self.good(bytes((0, 0x15)) + struct.pack('>H', len(d)) + d, be(p[7:9]))                          # (15: no audio)

    def mode_sense(self, p):
        want, how = p[2] & 63, p[2] >> 6
        if how == 3: return self.fail(NO_SAVING)
        speed = 32 * 176
        pages = {0x01: bytes((0x01, 6, 0, 5, 0, 0, 0, 0)),                                                          # error recovery
                 0x0D: bytes((0x0D, 6, 0, 13, 0, 60, 0, 75)),                                                      # CD-ROM: units of a minute and a second
                 0x0E: bytes((0x0E, 14, 4, 0, 0, 0, 0, 75, 1, 255, 2, 255, 0, 0, 0, 0)),                          # audio
                 0x2A: bytes((0x2A, 18, 3, 0, 0x71, 0, 0x29 | self.locked << 1, 0)) + struct.pack('>HHHHI', speed, 256, 512, speed, 0)}    # what it can: tray, eject, lock
        if want != 0x3F and want not in pages: return self.fail(BAD_FIELD)
        d = b''.join(v if how != 1 else v[:2] + bytes(len(v) - 2) for k, v in sorted(pages.items()) if want in (k, 0x3F))
        kind = 0x01 if self.disc else 0x71 if self.open else 0x70                                                 # 120 mm data disc; tray open; no disc
        if p[0] == 0x1A: return self.good(bytes((len(d) + 3, kind, 0, 0)) + d, p[4])
        return self.good(struct.pack('>HB5x', len(d) + 6, kind) + d, be(p[7:9]))

    def mechanism(self, p): return self.good(bytes((0, 0x10 if self.open else 0, 0, 0, 0, 1, 0, 0)), be(p[8:10]))

    def events(self, p):
        if not p[1] & 1: return self.fail(BAD_FIELD)                      # (only to be asked, not to be waited for)
        if not p[4] & 0x10: return self.good(bytes((0, 2, 0x80, 0x10)), be(p[7:9]))                             # nothing in these classes
        e, self.event = self.event, 0
        return self.good(bytes((0, 6, 4, 0x10, e, 1 if self.open else 2 if self.disc else 0, 0, 0)), be(p[7:9]))      # 2 new disc, 3 removed

    def disc_info(self, p):
        if self.ready(): return self.fail(self.sense)
        if p[1] & 7: return self.fail(BAD_FIELD)
        first, last = self.disc.tracks[0][0], self.disc.tracks[-1][0]      # a finished disc with one session
        return self.good(bytes((0, 32, 0x0E, first, 1, first, last, 0x20)) + bytes(8) + b'\xff' * 8 + bytes(10), be(p[7:9]))


# ======================================================================================================================================== link
MAGIC, HEAD = b'KU5P', struct.Struct('<4sBBHII')
T_WANTED, T_PIECE, T_ANSWER, T_COMMAND, CD = 0x01, 0x06, 0x13, 0x21, 1 << 27
SMALL = CD | 1 << 26                                                      # sectors from here on: answers that do not come from the disc
def head(kind, sub, seq, lba, flags): return HEAD.pack(MAGIC, kind, sub, seq & 0xFFFF, lba, flags)


class Port:
    """
    A drive at the link. The disk store of the FPGA keeps every sector it gets and never takes a second version, so a sector is named by its number and a
    16-bit number of the medium, and such a pair always means the same data: every disc gets the next number when it is put in, and answers that do not come
    from the disc get sectors of their own, new ones each time. The FPGA tells the number it had last; a new host program goes on from there.
    """
    def __init__(self, drive=None, ahead=128):
        self.drive = drive or Drive(); self.drive.on_eject, self.drive.on_load = self.eject, self.insert
        self.ahead, self.lock = ahead, threading.RLock()                  # pieces of 1 KB sent beyond a sequential read
        self.med, self.told, self.discs, self.all = 0, 0, {}, set()       # number of the medium, that of the last answer; {number: disc} for these two; all discs that are open
        self.sent, self.next = bytearray(), 0                             # pieces of the disc that were sent; where a sequential read goes on
        self.small, self.nsmall = {}, 0                                   # {(number, sector): 1 KB of an answer}; how many there were with this number
        self.last, self.answer = None, b''                                # the last command: a repeated one gets the same answer
        self.log = None                                                   # function for a line of text about every command

    # ---- from any thread
    def insert(self, path):
        """puts in an image, a folder or a Disc, the old one goes out; also when the PC has locked the tray (drive.locked)"""
        d = path if isinstance(path, Disc) else Disc(path)
        with self.lock: self.drive.insert(d); self._number(self.med + 1)
        return d

    def eject(self):
        with self.lock: self.drive.eject(); self._number(self.med + 1)

    def close(self):
        """the end: files, images made of folders"""
        for d in self.all: d.close()

    def _number(self, n):
        """another number for what is in the drive now; the disc of the last answer stays open: the PC may be in the middle of that command, however often the disc has been changed since"""
        d, old = self.drive.disc, self.discs.get(self.told); keep = {d, old, self.discs.get(self.med), self.drive.tray}
        self.med = n & 0xFFFF; self.discs = {k: v for k, v in ((self.told, old), (self.med, d)) if v}
        for x in self.all - keep: x.close()
        self.all = keep - {None}
        self.sent, self.next, self.nsmall = bytearray(d.blocks * 2 if d else 0), 0, 0

    # ---- packets
    def packet(self, d):
        """a packet of type 21, or 01 with bit 27 of lba: the payloads to send; for any other packet []"""
        if len(d) < 16: return []
        magic, kind, sub, seq, lba, flags = HEAD.unpack_from(d)
        with self.lock:
            if magic != MAGIC: return []
            if kind == T_COMMAND and len(d) >= 32: return self._command(seq, sub & 1, bytes(d[16:28]), *struct.unpack_from('<HH', d, 28))
            if kind == T_WANTED and lba & CD: return self._wanted(lba & ~1, flags & 0xFFFF)
        return []

    def _command(self, *q):
        seq, reset, p, limit, last = q; again = q == self.last            # (also after a long time: the disc may be slow, the cable may have been out)
        if self.last is None or 0 < (last - self.med & 0xFFFF) < 0x8000: self._number(last + 1)       # numbers up to this one were used by another host program
        elif last == 0 and not again: self._number(self.med + 1)          # a new FPGA configuration: its store is empty
        self.last = q
        if again: return [self.answer]                                    # (data that got lost are asked for)
        if reset: self.drive.reset()
        status, (key, asc, ascq), data, n = self.drive.handle(p); first, before, after = 0, [], []
        if isinstance(data, int):
            first = CD | data // 512
            try: before, after = self._ahead(data // 1024, n // 1024)
            except OSError: status, (key, asc, ascq), data, n = self.drive.fail(READ_ERROR); first = 0
        elif data: first, before = self._small(data)
        if self.log:
            what = f'sense {key:x}/{asc:02x}/{ascq:02x}' if status else f'{n} bytes' + (f' of block {data // BLOCK}' if isinstance(data, int) else ' from the PC' if n and data is None else '')
            self.log(f'CD {seq:3d}  {p.hex(" ")}  limit {limit:5d}  {what}')
        self.answer = head(T_ANSWER, 0, seq, first, 0) + struct.pack('<4BIHH', status, key, asc, ascq, n, self.med, 0)
        self.told = self.med; return before + [self.answer] + after

    def _piece(self, lba, data, med): return head(T_PIECE, 1, 0, lba, med) + data

    def _pieces(self, disc, a, n, med):
        """pieces a .. a + n - 1 of a disc"""
        d = disc.read(a // 2, (a + n + 1) // 2 - a // 2)[a % 2 * 1024:]
        return [self._piece(CD | (a + i) * 2, d[i * 1024:i * 1024 + 1024], med) for i in range(n)]

    def _ahead(self, a, n):
        """pieces for a command, before its answer and after it: what was not sent yet, and some more, much more if the PC reads on"""
        end = min(a + n + (self.ahead if a == self.next else 8), len(self.sent)); self.next = a + n; i = self.sent.find(0, a, end)
        if i < 0: return [], []
        L = self._pieces(self.drive.disc, i, end - i, self.med); self.sent[i:end] = b'\1' * (end - i); k = max(0, min(4, a + n - i))
        return L[:k], L[k:]

    def _small(self, data):
        """an answer in sectors of its own: 64 places of 1 KB in every 64 KB; sectors 7 * 2^19 apart share a place in the memory, so 16 rows take one"""
        k = (len(data) + 1023) // 1024
        if self.nsmall % 64 + k > 64: self.nsmall += 64 - self.nsmall % 64
        if self.nsmall >= 1 << 22: self._number(self.med + 1)              # (after weeks)
        row, at = divmod(self.nsmall, 64); first = SMALL | (row % 16 * 7) << 19 | (row // 16) << 7 | at * 2; self.nsmall += k
        L = [(first + 2 * i, data[i * 1024:i * 1024 + 1024].ljust(1024, b'\0')) for i in range(k)]
        for lba, x in L: self.small[(self.med, lba)] = x
        while len(self.small) > 256: del self.small[next(iter(self.small))]
        return first, [self._piece(lba, x, self.med) for lba, x in L]

    def _wanted(self, lba, med):
        """the PC waits for this sector: always an answer, zeros if nobody knows it"""
        if lba >= SMALL: return [self._piece(lba, self.small.get((med, lba), bytes(1024)), med)]
        a = (lba & ~CD) // 2; d = self.discs.get(med) or self.drive.disc   # (a number of another host program: most likely it had the same disc)
        if not d or a >= d.blocks * 2: return [self._piece(lba, bytes(1024), med)]
        n = min(32, d.blocks * 2 - a)
        try: L = self._pieces(d, a, n, med)
        except OSError:                                                   # too late for an error; what the store has now is not asked for again
            if med == self.med: self._number(med + 1)
            return [self._piece(lba, bytes(1024), med)]
        if med == self.med: self.sent[a:a + n] = b'\1' * n
        return L


# ======================================================================================================================================== program
def pipe(image):
    """packets with their length (16 bits) before them on stdin and stdout; every input is answered with a number of packets (16 bits) and the packets.
    Kind F0: the hand at the drive, for tests: data = path of an image to put in, or nothing: eject"""
    port = Port(); i, o = sys.stdin.buffer, sys.stdout.buffer
    if image: port.insert(image); port.drive.news = 0
    if os.environ.get('KU5_CD_LOG'): port.log = lambda t: print(t, file=sys.stderr, flush=True)
    while len(h := i.read(2)) == 2:
        d = i.read(h[0] | h[1] << 8); L = []
        if d[4] == 0xF0: port.insert(d[16:].decode()) if len(d) > 16 else port.eject()
        else: L = port.packet(d)
        o.write(struct.pack('<H', len(L)) + b''.join(struct.pack('<H', len(x)) + x for x in L)); o.flush()


def main(a):
    if a[:1] == ['iso'] and len(a) == 3: p = make_iso(a[1], a[2]); print(p, os.path.getsize(p), 'bytes')
    elif a[:1] == ['info'] and len(a) == 2:
        d = Disc(a[1]); v = d.read(16, 1); tracks = ', '.join(f'{n}: {"data" if c else "audio"} from block {b}' for n, c, b in d.tracks)
        print(f'{d.blocks} blocks, {d.blocks * BLOCK / 1e6:.1f} MB; tracks {tracks}')
        print('volume', v[40:72].decode('latin1').strip() if v[1:6] == b'CD001' else '(no ISO 9660 file system)'); d.close()
    elif a[:1] == ['pipe']: pipe(a[1] if len(a) > 1 else None)
    else: sys.exit(__doc__)


if __name__ == '__main__': main(sys.argv[1:])
