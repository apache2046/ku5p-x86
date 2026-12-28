#!/usr/bin/env python3
"""
ku5_server.py: the host side of the FPGA PC - its disk, keyboard, mouse and console over one network cable, pictures of its screen from the HDMI capture.
Python 3 only, no other packages.   python3 tools/ku5_server.py --disk win98.img [--cow win98.cow] [--bind 192.168.246.1]

Disk      The image file is only read. Sectors the PC writes go into the .cow file (records <sector><512 bytes>, the last one counts) before they are
          confirmed, so nothing is lost when this program is killed: started again it goes on with the same number of the disk (.cow.id), and what
          was not confirmed comes. The FPGA keeps 1.75 GB of sectors in its memory; this program decides what is there: the sector the PC waits for
          first, then what follows it (--ahead), then everything that was wanted in earlier runs (the .hot file), then all files of the image, boot
          partition first. After that the PC never waits for the network. Written sectors are confirmed in the background.
          --no-disk instead of --disk: the PC has its disk from the microSD card in the slot of the board (soc/net/ku5_card.sv, tools/mkcard.py);
          keyboard, mouse, console, CD-ROM drive and everything below work as always. A server with --disk that runs when the PC is switched on takes
          the place of the card.
Input     Key bytes and mouse movement in numbered packets, sent again until the FPGA has taken them: nothing is lost, nothing comes twice.
CD-ROM    With --cd the PC has a CD-ROM drive (what its commands mean: ku5_atapi.py): ISO, BIN, CUE, or a folder of this computer. The disc is changed at
          any time:  curl -d '{"insert":"/path/of/game.iso"}' http://127.0.0.1:8652/cd   or  '{"eject":true}'; without -d: what is in it. The PC looks for
          drives only when it starts. The image is read by a thread of its own: the disk does not wait for a slow one.
Control   HTTP on 127.0.0.1:8652 (page with keyboard and mouse, /type /hotkey /mouse /move /click /hid /stat /state /cd /disk /screenshot.png), for
          programs and pages of this computer only; single JSON datagrams on UDP 127.0.0.1:8653 for the window KU5View.
Memory    GET /look?line=<number of a 32-byte line of the DDR4, a multiple of 16>&n=<1...>: n times 512 bytes. Line 0 is the PC's address 0 (128 MB), line 0x400000 the
          video memory. Lines the processor has changed may still be in its caches (tools/lab/board/snap.py stops the PC for a correct picture). This is done
          by a program of its own (ku5_look.py), the disk does not wait for it.
FPGA      protocol version 2 (soc/net/ku5_net.sv); bitstreams with version 1 (up to s29) are served, too, without the store and the numbered input.
"""
import argparse, array, collections, errno, fcntl, functools, http.server, json, mmap, os, queue, re, select, socket, struct, subprocess, sys, tempfile, threading, time, traceback, urllib.parse, zlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ku5_keys import KEYS, CHARS, make, brk
import ku5_atapi

HDR = struct.Struct('<IBBHII'); MAGIC = 0x5035554B; PORT = 8650
INFO, PIECE, WRITTEN, INPUT, ANSWER, ASK, LOOK = 5, 6, 7, 0x12, 0x13, 0x40, 0x42            # to the FPGA
WANT, WRITE, CONSOLE, COMMAND, STATE, LOOKED = 1, 3, 0x20, 0x21, 0x41, 0x43                 # from it
V1_DATA, V1_ACK, V1_KEYS, V1_MOUSE = 2, 4, 0x10, 0x11
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NOTHING = bytes(516)
CD = 1 << 27                                                                               # sectors from here on belong to the CD-ROM drive
STEP, PACE = 40, 0.005                                                                     # a movement to a place: counts in one step, seconds from step to step (the mouse of the PC reports every 5 ms). Theme Hospital loses part of reports of more than about 100 counts; no hand is that fast
NOROUTE = (errno.EADDRNOTAVAIL, errno.ENETUNREACH, errno.EHOSTUNREACH, errno.EHOSTDOWN, errno.ENETDOWN)


class Aside:
    """what may take long or fail without harm - a terminal that has been stopped, a disk that sleeps - is done by a thread of its own, one after the other. aside(f, ...): f(...) there"""
    def __init__(s): s.q = s.t = None

    def start(s): s.q = queue.SimpleQueue(); s.t = threading.Thread(target=s.work, daemon=True); s.t.start()

    def __call__(s, f, *a): s.q.put((f, a)) if s.q else s.do(f, a)

    def do(s, f, a):
        try: f(*a)
        except Exception: pass                                                             # (nobody reads any more, no room)

    def work(s):
        for f, a in iter(s.q.get, None): s.do(f, a)

    def stop(s):
        """False: it hangs"""
        s.q.put(None); s.t.join(2); s.q = None; return not s.t.is_alive()


aside = Aside()
def say(*a): aside(lambda: print(*a, file=sys.stderr, flush=True))


def show(t): sys.stdout.write(t); sys.stdout.flush()


def store(path, d):
    try:
        with open(path + '.tmp', 'wb') as f: f.write(d)
        os.replace(path + '.tmp', path)
    except OSError as e: print(f'[DISK] {path}: {e.strerror}', file=sys.stderr, flush=True)


def num(v, lo, hi):
    """a number out of a message, within limits; an error if it is none"""
    v = float(v)
    if v != v: raise ValueError('not a number')
    return max(lo, min(hi, v))


def c16(x): return (x & 0xFFFF ^ 0x8000) - 0x8000                                          # difference of two numbers of 16 bits


@functools.lru_cache()
def boot():
    """another one after every start of this computer: what programs had written just before may be lost then"""
    try: return open('/proc/sys/kernel/random/boot_id').read().strip()
    except OSError: return subprocess.run(['/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid'], capture_output=True, text=True).stdout.strip()


def patient(f, what, t=20):
    """f(), again and again while something is in use that another server has (t seconds at most: it may be about to end), or while an address is not there (the cable is out, the FPGA is being configured)"""
    e = time.monotonic() + t; told = 0
    while True:
        try: return f()
        except OSError as x:
            if x.errno not in (errno.EADDRINUSE, errno.EWOULDBLOCK, errno.EADDRNOTAVAIL): raise
            if x.errno != told: told = x.errno; say(f'[WAIT] {what} ' + ('is not there yet' if told == errno.EADDRNOTAVAIL else 'is in use: another server?'))
            if told != errno.EADDRNOTAVAIL and time.monotonic() > e: sys.exit(f'[WAIT] {what} is still in use. Only one server at a time')
        time.sleep(0.05)


def within(t, f, *a):
    """f(...); None if it needs more than t seconds (then it goes on by itself)"""
    r = []; h = threading.Thread(target=lambda: r.append(f(*a)), daemon=True); h.start(); h.join(t); return r[0] if r else None


def sync(f):
    """what is in the file is on the disk itself, not only in the memory of this computer or of the drive"""
    try: fcntl.fcntl(f, fcntl.F_FULLFSYNC)
    except (AttributeError, OSError): os.fsync(f)


def prompt():
    """macOS: this thread runs as soon as it has something to do, as the threads for sound do. The class for interactive threads is not enough: on a busy computer it sinks below all others when the thread works
    for long, as it does while the image is sent (answers 50 ms late). It must not work without a pause: the system takes the right away then"""
    try:
        import ctypes
        c = ctypes.CDLL(None); t = (ctypes.c_uint32 * 2)(); c.mach_timebase_info(t); c.mach_thread_self.restype = ctypes.c_uint32
        c.thread_policy_set(c.mach_thread_self(), 2, (ctypes.c_uint32 * 4)(*(int(ms * 1e6 * t[1] / t[0]) for ms in (5, 2, 5)), 1), 4)        # THREAD_TIME_CONSTRAINT_POLICY: every 5 ms, work of 2 ms, done after 5 ms
    except (OSError, AttributeError): pass


def alone(path):
    """the file, open to append, for this program only: two servers in one file would lose each other's sectors"""
    f = os.open(path, os.O_RDWR | os.O_CREAT | os.O_APPEND, 0o644)
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if not os.path.exists(path) or os.fstat(f).st_ino != os.stat(path).st_ino: raise OSError(errno.EWOULDBLOCK, 'another file by now')          # (put there by the server that has just ended)
    except OSError as x:
        if x.errno in (errno.ENOTSUP, errno.EOPNOTSUPP, errno.ENOLCK): say(f'[DISK] {path}: no locks here, take care that there is only one server'); return f
        os.close(f); raise
    return f


class NoDisk:
    """the PC has its disk from somewhere else. The FPGA is told 0 sectors with the number 0; it never asks for one then"""
    size = id = n = 0; log = path = cow = None
    def read(s, lba, n): return bytes(512 * n)
    def write(s, lba, d): pass
    def flush(s): return True
    def files(s): return iter(())
    def close(s): pass


class Disk:
    def __init__(s, path, cow=None, wait=20, keep=False):
        s.path, s.cow = os.path.abspath(path), cow; s.fd = os.open(path, os.O_RDONLY); s.size = os.fstat(s.fd).st_size // 512; s.over = {}; s.n = 0; s.id = 0; s.log = None    # over: 4 KB block -> data and one byte more, a bit for each changed sector (no lists: the garbage collection would look at each of them, 10 ms for a gigabyte)
        s.new = bytearray(); s.t_bad = -1e9                                                # records that are not yet in the file
        if cow:
            if os.path.exists(cow) and os.path.samefile(path, cow): sys.exit(f'[DISK] {path} is the file for the changed sectors itself, not an image')
            s.log = patient(lambda: alone(cow), cow, wait); s.id = s.number(keep); d = open(cow, 'rb').read(); n = len(d) // 516; bad = 0
            for i in range(n):
                if not s.id and d.startswith(NOTHING, 516 * i): bad += 1; continue         # (a power failure leaves zeros where data should be: that would be an empty partition table)
                s.put(int.from_bytes(d[516 * i:516 * i + 4], 'little'), d[516 * i + 4:516 * i + 516])
            if len(d) % 516: os.ftruncate(s.log, n * 516)                                  # (killed in the middle of a record)
            if bad: say(f'[DISK] {cow}: {bad} records are missing at the end. If the PC still runs, reset it')
            if bad or n - s.n > max(50000, s.n): s.rewrite()                               # (or most of it is out of date: servers that were killed never clean up)
        s.id = s.id or int.from_bytes(os.urandom(4), 'little') | 1
        if cow: s.note()
        say(f'[DISK] {path}: {s.size} sectors, {s.size / 2048:.0f} MB, {s.n} changed ones from earlier; number {s.id:08x}')

    def sign(s, cow=None):                                                                 # changes when somebody else has written the files
        f = lambda p: [os.stat(p).st_size, os.stat(p).st_mtime_ns] if p and os.path.exists(p) else []
        return json.dumps([s.path, f(s.path)] + ([f(cow)] if cow else []))

    def number(s, keep):
        """the same number again if the file has everything that was confirmed: what the FPGA has in its memory still counts, and the writes nobody has confirmed will come. Otherwise 0"""
        try:
            o = json.load(open(s.cow + '.id')); i = os.stat(s.cow); o = o if isinstance(o, dict) else dict(id=o[1], closed=o[0]); was, now = json.loads(o.get('image') or o['closed']), json.loads(s.sign())
            if i.st_size and (was[1] != now[1] if was[0] == now[0] else was[1][0] != now[1][0]) and not keep:                     # (a copy of both under another name is all right)
                sys.exit(f'[DISK] The sectors in {s.cow} were written for {was[0]} as it was before. With {s.path} as it is now they are a damaged disk.\n       Delete {s.cow} to use the image as it is now, or give --keep-cow')
            if o.get('closed') == s.sign(s.cow): return o['id']
            if o.get('boot') and o['boot'] == boot() and o['image'] == s.sign() and o['file'] == i.st_ino and o['size'] <= i.st_size: return o['id']      # (killed: whatever was confirmed is there, as this computer has not stopped since)
        except (OSError, ValueError, TypeError, KeyError, IndexError): pass
        return 0

    def note(s, closed=None):                                                              # for number(), in one step
        i = os.fstat(s.log); f = s.cow + '.id'
        try:
            with open(f + '.tmp', 'w') as t: json.dump(dict(id=s.id, image=s.sign(), boot=boot(), file=i.st_ino, size=i.st_size, closed=closed), t)
            os.replace(f + '.tmp', f)
        except OSError as e: say(f'[DISK] {f}: {e.strerror}'); os.path.exists(f) and os.unlink(f)

    def put(s, lba, d):
        o = s.over.get(lba >> 3)
        if o is None: o = s.over[lba >> 3] = bytearray(os.pread(s.fd, 4096, lba // 8 * 4096).ljust(4097, b'\0'))
        k = lba & 7; o[512 * k:512 * k + 512] = d
        if not o[4096] >> k & 1: o[4096] |= 1 << k; s.n += 1

    def write(s, lba, d):
        if lba >= s.size: return
        s.put(lba, d)
        if s.log is not None: s.new += lba.to_bytes(4, 'little') + d

    def read(s, lba, n):
        a, e = lba >> 3, (lba + n + 7) >> 3; d = os.pread(s.fd, (e - a) * 4096, a * 4096)
        if len(d) < (e - a) * 4096: d = d.ljust((e - a) * 4096, b'\0')
        if s.over:
            c = [b for b in range(a, e) if b in s.over]
            if c:
                d = bytearray(d)
                for b in c: d[(b - a) * 4096:(b - a + 1) * 4096] = memoryview(s.over[b])[:4096]
        o = (lba - a * 8) * 512; return bytes(d) if o == 0 and n * 512 == len(d) else bytes(d[o:o + n * 512])

    def flush(s):
        """True: everything is in the file. Only then it may be confirmed: a kill of this program does not matter any more"""
        try:
            while s.new: del s.new[:os.write(s.log, s.new)]
            return True
        except OSError as e:
            if time.monotonic() - s.t_bad > 10: s.t_bad = time.monotonic(); say(f'[DISK] {s.cow}: {e.strerror}. The writes of the PC wait until that is over')
            return False

    def rewrite(s):
        """a new file with every sector once takes the place of the old one"""
        t = s.cow + '.tmp'; os.path.exists(t) and os.unlink(t); f = alone(t); q = bytearray()
        try:
            for b, d in sorted(s.over.items()):
                for k in range(8):
                    if d[4096] >> k & 1: q += (8 * b + k).to_bytes(4, 'little') + d[512 * k:512 * k + 512]
                while len(q) > 1 << 20: del q[:os.write(f, q)]
            while q: del q[:os.write(f, q)]
            sync(f); s.note(s.sign(t)); os.replace(t, s.cow); os.close(s.log); s.log = f
        except OSError: os.close(f); os.unlink(t); raise

    def close(s):
        if s.log is None or not s.flush(): return
        try:
            if os.fstat(s.log).st_size // 516 - s.n > s.n // 8: s.rewrite()                # (not for a few sectors: that would be a gigabyte copied at every end)
            else: sync(s.log)
        except OSError as e: say(f'[DISK] {s.cow}.tmp: {e.strerror}')                      # (no room for a second file: the first one is as good)
        s.note(s.sign(s.cow)); os.close(s.log); s.log = None; say(f'[DISK] {s.n} changed sectors in {s.cow}')

    def files(s):
        """ranges (first sector, number) of everything the file systems use, boot partition first; the whole disk if it is not FAT. (0, 0): nothing yet, so that somebody who has other things to do can do them"""
        m = s.read(0, 1); P = [(m[446 + 16 * i], *struct.unpack_from('<BxxxII', m, 450 + 16 * i)) for i in range(4)] if m[510:] == b'\x55\xaa' else []
        some = False
        for a, k, p, n in sorted(P, key=lambda x: x[0] != 0x80):
            if k == 0 or n == 0 or p >= s.size: continue
            some = True; n = min(n, s.size - p)                                                         # (a table may hold rubbish)
            if k in (5, 15): yield p, n; continue                                          # (extended partitions: simply everything)
            b = s.read(p, 1); bps, spc, rs, nf, re, _, _, f16 = struct.unpack_from('<HBHBHHBH', b, 11); f = f16 or struct.unpack_from('<I', b, 36)[0]
            if bps != 512 or spc == 0 or nf not in (1, 2) or not 0 < f < 65536 or b[510:] != b'\x55\xaa': yield p, n; continue
            data = p + rs + nf * f + (re * 32 + 511) // 512; yield p, data - p             # boot sector, tables, root directory
            w = 2 if f16 else 4; mask = 0xFFFF if f16 else 0x0FFFFFFF; last = min(f * 512 // w, (p + n - data) // spc + 2); a = None
            for q in range(0, f, 32):                                                      # (16 KB of the table at a time: up to 32 MB in one go were 50 ms and more)
                b = s.read(p + rs + q, min(32, f - q)); k = q * 512 // w
                if k >= last: break
                if a is None and b.count(0) == len(b): yield 0, 0; continue
                for c, u in enumerate(array.array('H' if f16 else 'I', b), k):
                    if c < 2 or c >= last: continue
                    if u & mask:
                        if a is None: a = c
                    elif a is not None: yield data + (a - 2) * spc, (c - a) * spc; a = None
                yield 0, 0
            if a is not None: yield data + (a - 2) * spc, (last - a) * spc
        if not some: yield 0, s.size

    def quick_boot(s):
        """C:\\MSDOS.SYS in the changed sectors only: no logo, no waiting"""
        try:
            p = struct.unpack_from('<I', s.read(0, 1), 454)[0]; b = s.read(p, 1); _, spc, rs, nf, re, _, _, f = struct.unpack_from('<HBHBHHBH', b, 11); root = p + rs + nf * f; data = root + (re * 32 + 511) // 512
            if not f: return
            d = s.read(root, re // 16); i = next(i for i in range(re) if d[32 * i:32 * i + 11] == b'MSDOS   SYS'); l = data + (struct.unpack_from('<H', d, 32 * i + 26)[0] - 2) * spc; t = s.read(l, 1).decode('latin1')
            for a, c in (('AutoScan=1', 'AutoScan=0'), ('DoubleBuffer=1', 'DoubleBuffer=0'), ('BootMenu=1', 'BootMenu=0')): t = t.replace(a, c)
            k = t.find('\r\n;\r\n')
            if 'Logo=0' not in t and k >= 0: t = t[:k] + '\r\nLogo=0\r\nBootDelay=0\r\n' + t[k + 2:]
            t = t[:512].ljust(512, 'x').encode('latin1')
            if t != s.read(l, 1): s.write(l, t)
        except (StopIteration, struct.error, IndexError) as e: say('[DISK] MSDOS.SYS not found', e)


class Cdrom(ku5_atapi.Port):
    """the CD-ROM drive. A thread of its own answers the PC: the image may lie on a disk that sleeps, or far away, and the disk of the PC must not wait for that"""
    def __init__(s, link):
        super().__init__(); s.l = link; s.q = queue.SimpleQueue(); s.at = set(); s.out = collections.deque(); s.n = 0; s.busy = None          # at: questions at work; out: packets for the FPGA; busy: what is being put in
        s.drive.on_eject, s.drive.on_load = lambda: s.eject('the PC'), lambda d: s.insert(d, 'the PC')
        if os.environ.get('KU5_CD_LOG'): s.log = say                                       # (a line for every command of the PC)
        s.t = threading.Thread(target=s.work, daemon=True); s.t.start()

    # ---- the PC ----
    def ask(s, d):
        """(from the loop) a packet of the PC. It comes again every 2 ms until the answer is there, and an image may need seconds: what is at work is not done twice"""
        k = d if d[4] == COMMAND else d[8:16]                                              # (a sector that is wanted again has another number in front)
        if k not in s.at: s.at.add(k); s.q.put((k, d))

    def work(s):
        prompt()
        for k, d in iter(s.q.get, None):
            o = s.last
            try:
                if d[4] == COMMAND and d[30:32] == b'\0\0': s.drive.news = 0               # (this PC has not had an answer from the drive yet: the disc has been there from the beginning)
                L = s.packet(d)
            except Exception:                                                              # (whatever it is: without an answer the PC would stand still, its disk is on the same channel)
                say('[CD]', traceback.format_exc()); s.drive.sense = 4, 0x44, 0; lba, fl = struct.unpack_from('<II', d, 8)
                if d[4] == COMMAND: s.answer = HDR.pack(MAGIC, ANSWER, 0, int.from_bytes(d[6:8], 'little'), 0, 0) + struct.pack('<4BIHH', 2, 4, 0x44, 0, 0, s.med, 0); L = [s.answer]
                else: L = [HDR.pack(MAGIC, PIECE, 1, 0, lba & ~1, fl) + bytes(1024)]
            s.n += s.last != o; s.out.extend(L); s.at.discard(k); s.l.wake()

    # ---- the hand at the drive: from any thread, also when the PC has locked the tray ----
    def open(s, path):
        s.busy = path
        try:
            d = ku5_atapi.Disc(path)
            try:
                if d.blocks > 1 << 24: raise ValueError(f'{path}: larger than 32 GB')      # (the number of a sector has 26 bits, see ku5_atapi.SMALL)
                v = d.read(16, 1); d.name = v[40:72].split(b'\0')[0].decode('latin1').strip() if v[1:6] == b'CD001' else ''
            except Exception: d.close(); raise
            return d
        finally: s.busy = None

    def insert(s, path, who=None):
        """the disc that was there goes out. An error (no such file, no image): nothing changes"""
        d = path if isinstance(path, ku5_atapi.Disc) else s.open(path); super().insert(d)
        say(f'[CD] {who + " has closed the tray: " if who else ""}{d.path} is in the drive: {repr(d.name) + ", " if d.name else ""}{d.blocks / 512:.0f} MB, {len(d.tracks)} track{"s" * (len(d.tracks) > 1)}'); return d

    def eject(s, who=None):
        with s.lock: d, o = s.drive.disc, s.drive.open; super().eject()
        if d or not o: say(f'[CD] {who + " has opened the tray" if who else "the tray is open"}, ' + (f'{d.path} is out' if d else 'it was empty'))

    def first(s, path):
        try: s.insert(path)
        except Exception as e: say(f'[CD] the drive stays empty: {path}: {type(e).__name__}: {e}')

    def state(s):
        """(without the lock: a slow image has it)"""
        r = s.drive; d = r.disc; return dict(drive=True, disc=d and d.path, name=d and d.name, mb=d and round(d.blocks / 512, 1), tracks=d and len(d.tracks), tray='open' if r.open else 'closed', locked=r.locked, inserting=s.busy, commands=s.n)

    def close(s):
        s.q.put(None); s.t.join(2)
        if not s.t.is_alive(): super().close()                                             # (to close a file that is being read would mean to wait for it)


class Look:
    """GET /look: the memory of the FPGA. The work - which questions are on their way, what got lost, the answer for the web client - is done by ku5_look.py, a program of its own, started when it is wanted for the first time.
    The packets come to this port, though: all the loop does with one is to put its 512 bytes into memory that both programs have, and to say after a round which ones came"""
    N = 512                                                                                # (as in ku5_look.py)

    def __init__(s, link): s.l = link; s.lk = threading.Lock(); s.p = s.ctl = s.k = s.m = None; s.new = bytearray(); s.busy = False

    # ---- in the loop ----
    def put(s, d):
        m = s.m
        if m is not None and d[6:8] == m[:2] and len(d) == 528: i = 4096 + 512 * (int.from_bytes(d[8:12], 'little') >> 4 & s.N - 1); m[i:i + 512] = d[16:]; s.new += d[6:12]

    def tell(s):
        try: s.k.send(s.new)
        except OSError: pass                                                               # (it has not read for long: it will ask again)
        s.new.clear()

    # ---- from a web thread ----
    def start(s):
        s.stop(); s.ctl, a = socket.socketpair(); s.k, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM); s.k.setblocking(False); b.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 17)
        with a, b, tempfile.TemporaryFile() as f:
            f.truncate(4096 + 512 * s.N); s.p = subprocess.Popen([sys.executable, '-B', os.path.dirname(os.path.abspath(__file__)) + '/ku5_look.py'], stdin=a, stdout=subprocess.DEVNULL, close_fds=False)             # (close_fds: see Pc.screen)
            a.close(); socket.send_fds(s.ctl, [b'memory'], [f.fileno(), b.fileno()])
            if s.ctl.recv(16) != b'ready': raise OSError('ku5_look.py does not start')
            s.m = mmap.mmap(f.fileno(), 0)

    def serve(s, conn, line, n):
        """writes the answer to this web client. "done", or "none": no answer from the FPGA, "cut": the client has got only a part, or nothing"""
        with s.lk:
            try:
                if not s.p or s.p.poll() is not None: s.start()
                s.busy = True; socket.send_fds(s.ctl, [json.dumps({'line': line, 'n': n, 'to': s.l.peer, 'from': s.l.k.getsockname()[0]}).encode()], [conn.fileno()]); return s.ctl.recv(16).decode() or 'cut'
            except OSError as e: say('[LOOK]', e); return 'cut'
            finally: s.busy = False

    def stop(s):
        p, s.p, s.m = s.p, None, None                                                      # (the loop may be in the middle of put: the memory goes when nobody has it any more)
        if not p: return
        try: s.ctl.shutdown(socket.SHUT_RDWR)                                              # (a web thread may be waiting for its answer)
        except OSError: pass
        s.ctl.close(); s.k.close()
        try: p.wait(1)
        except subprocess.TimeoutExpired: p.kill(); p.wait()


class Link:
    AHEAD, MOST = 64, 1024                                                                 # KB sent behind a sector that was wanted; the most for a PC that reads on and on

    def __init__(s, disk, bind, fpga, port=PORT, ahead=AHEAD, preload=True, hot=None, trace=None, fpga_port=None, wait=20):
        s.disk, s.peer, s.ahead, s.hot_f = disk, (socket.gethostbyname(fpga), fpga_port or port), ahead * 2, hot; s.k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        for o, v in ((socket.SO_RCVBUF, 4 << 20), (socket.SO_SNDBUF, 4 << 20)): s.k.setsockopt(socket.SOL_SOCKET, o, v)          # (with SO_REUSEADDR a server at 0.0.0.0 would start beside one at 192.168.246.1)
        patient(lambda: s.k.bind((bind, port)), f'{bind}:{port}', wait); s.k.setblocking(False); s.wk, s.wk2 = socket.socketpair(); s.wk.setblocking(False); s.run = True; s.ver = 0; s.lock = threading.Lock()
        s.st = {}; s.st_n = 0; s.st_t = 0.0; s.st_ev = threading.Condition(); s.trace = open(trace, 'wb', buffering=1 << 16) if trace else None; s.t0 = time.monotonic()
        if s.trace: s.trace.write(struct.pack('<dBI', s.t0, 0, 0))
        # writes: number of the next one, of the first one the FPGA still has; the last ones (number, sector, data)
        s.next = s.tail = None; s.past = {}; s.ack = False; s.n_want = s.n_write = s.n_again = s.n_piece = 0
        s.n_run = int.from_bytes(os.urandom(2), 'little'); s.t_run = s.low = s.held = None         # the question whose numbers these are (see whose): its own number, when it was asked; s.tail then; what the PC wanted meanwhile
        # what the FPGA has been sent: a byte for each KB; pieces sent and pieces it has counted, those since the last moment when none was missing; what the PC waits for and what follows it; what has to be sent again
        s.there = bytearray(disk.size // 2 + 64); s.own = {}; s.back = None; s.n_sent = 0; s.n_seen = None; s.t_prog = 0.0; s.t_want = 0.0; s.l_want = -1; s.preload = preload; s.jobs = None; s.done = False; s.t_link = None
        s.fly = collections.deque(maxlen=8192); s.soon = collections.deque(); s.redo = collections.deque(); s.t_ask = 0.0; s.most = 2000
        s.when = array.array('d', bytes(8 * len(s.there))); s.num = array.array('I', bytes(4 * len(s.there))); s.runs = []; s.stream = collections.deque(); s.watch = None          # when each KB was sent, as the how many-th piece; what the PC reads in turn: [first KB, end of what is planned, end of the last repair]; the pieces for that; when the question is asked again
        s.mark = 0x8000; s.marked = s.based = False; s.n_mark = None; s.t_mark = 0.0; s.tries = 0
        s.hot = array.array('I'); s.hot_new = []; s.hot_set = set()
        try: b = open(hot, 'rb').read(4 << 20) if hot else b''; s.hot.frombytes(b[:len(b) & ~3]); s.hot_set = set(s.hot)
        except FileNotFoundError: pass
        except OSError as e: say(f'[DISK] {hot}: {e.strerror}')
        # input: key bytes, mouse events [dx, dy, dz, buttons, may be added to, in steps]; the packet on its way (number, data, time); when the next step of a movement is due
        s.keys = bytearray(); s.mouse = collections.deque(); s.t_step = 0.0; s.air = None; s.in_no = None; s.btn = 0; s.in_ev = threading.Condition(s.lock); s.look = Look(s)
        s.cd = None                                                                        # the CD-ROM drive, if the PC has one
        s.t_card = None                                                                    # since when the PC has its disk from the card in the slot, although this program has one
        s.n_view = 0; s.t_v1 = 0.0                                                         # changes when the pointer of the PC may be somewhere else: another picture size, the mouse driver begins or ends, a new start

    def claim(s, b, rep):
        """the place of 64 KB number b in the memory of the FPGA (ku5_store.sv: 7 parts of 256 MB): True if these 64 KB have it, or may take it from others"""
        p = (b >> 12) % 7 * 4096 + (b & 4095); o = s.own.get(p)
        if o == b: return True
        if o is not None:
            if not rep: return False
            s.leave(p)
        s.own[p] = b; return True

    def leave(s, p):
        """the place p is not the disk's any more"""
        o = s.own.pop(p, None)
        if o is not None and o * 64 < len(s.there): s.there[o * 64:o * 64 + 64] = bytes(64); s.when[o * 64:o * 64 + 64] = array.array('d', bytes(512))

    # ---- sending ----
    def send(s, *h, data=b''): return s.raw(HDR.pack(MAGIC, *h) + data)

    def raw(s, d):
        """True; False: the queue of the network port is full; None: it will not work"""
        try: s.k.sendto(d, s.peer); return True
        except OSError as e:
            if e.errno in (errno.ENOBUFS, errno.EAGAIN): return False
            if e.errno not in NOROUTE: say('[NET]', e)
            return None                                                                    # (direct cable: no address while the FPGA is being configured)

    def tag(s): return s.disk.id << 16 & 0xFFFF0000 | (s.next or 0)

    def pieces(s, lba, n, rep, force=False):
        """sends the KBs of n sectors from lba on that the FPGA has not got; False if the network queue is full. force: what the PC waits for is sent in any case, zeros behind the end of the disk"""
        e = lba + n + 1 & ~1; lba &= ~1; e = e if force else min(e, s.disk.size + 1 & ~1); d = None; fl = s.tag(); ok = False; now = time.monotonic()
        for i in range(0, e - lba, 2):
            p = lba + i >> 1
            if i == 0 or p & 63 == 0: ok = s.claim(p >> 6, rep)
            if not ok or not force and (s.there[p] or s.coming(p, now)): continue
            if d is None: d = memoryview(s.disk.read(lba, e - lba))
            try: s.k.sendto(HDR.pack(MAGIC, PIECE, rep, 0, lba + i, fl) + d[512 * i:512 * i + 1024], s.peer)
            except OSError as e:
                if e.errno in NOROUTE: return None
                return False
            if s.n_sent == s.n_seen: s.t_prog = time.monotonic()
            s.n_sent += 1; s.n_piece += 1
            if p < len(s.there): s.there[p] = 1; s.when[p] = now; s.num[p] = s.n_sent & 0xFFFFFFFF; s.fly.append(p)
        return True

    def foreign(s, p):
        """a packet for the CD-ROM drive. A sector in it is counted by the FPGA like those of the disk, and takes the place of 64 KB of the disk; anything of the disk may take it back (ku5_store.sv)"""
        r = s.raw(p)
        if r and p[4] == PIECE:
            if s.n_sent == s.n_seen: s.t_prog = time.monotonic()
            s.n_sent += 1; b = int.from_bytes(p[8:12], 'little') >> 7; s.leave((b >> 12) % 7 * 4096 + (b & 4095))
        return r

    def deliver(s):
        """up to 16 packets of the CD-ROM drive (then the disk may have a question); the time until the next step"""
        for _ in range(min(16, len(s.cd.out))):
            r = s.foreign(s.cd.out[0])
            if r is False: return 0.0002
            s.cd.out.popleft()
            if r is None: s.cd.out.clear(); break                                          # (what the PC still needs it asks for again)
        return 0

    # ---- what comes from the FPGA ----
    def cdrom(s, ty, lba, fl, d):
        """a question to the CD-ROM drive. Without a drive it can only be a sector far behind the end of the disk: zeros, as for the others there"""
        if s.cd: s.cd.ask(d)
        elif ty == WANT: s.foreign(HDR.pack(MAGIC, PIECE, 1, 0, lba & ~1, fl) + bytes(1024))

    def wanted(s, lba, seq):
        now = time.monotonic(); again = lba == s.l_want
        if again and now - s.t_want < 0.0003: return                                       # (the same question several times, from the time while this program was kept from running. Not longer: the CD may have taken the place of this sector since the answer)
        s.n_want += 1; s.t_want = now; s.l_want = lba; s.watch = None; b = lba >> 3; k = lba >> 1; p = b << 2; top = len(s.there)
        if b not in s.hot_set: s.hot_set.add(b); s.hot_new.append(b)
        r = next((r for r in s.runs if r[0] <= k <= r[1] + 4), None); a = s.ahead >> 1; first = p + 4 + a
        if r: s.runs.remove(r)                                                             # the PC goes on where it was read ahead: this time as far ahead as it has read already
        else: r = [k, 0, k]; del s.runs[3:]
        s.runs.insert(0, r); far = max(a, min(k - r[0], s.MOST))
        if k < top and s.coming(k, now) and not again: s.watch = now + 0.0015                    # on its way: only the PC is faster than the line. To send all this again would keep what follows waiting (see watched)
        else:
            x = a if k <= r[2] + 4 else min(a, 12); q = min(top, p + 4 + x); r[2] = q      # (in the middle of what was read ahead: only a little of it once more; much, if the next one behind that is missing, too)
            if p < q and s.there[k]: s.there[p:q] = bytes(q - p)                           # it was sent, but has not come, or was refused: what follows it may be missing, too
            s.soon.clear(); s.soon += [(lba, 1, True), (b << 3, 8, False), ((b + 1) << 3, 2 * x, False)]       # this KB, however often it was sent; the others of the 4 KB; what comes next
            while len(s.soon) > 1 and s.urgent() == 0: pass
        e = min(top, k + far); x = max(first, min(r[1], e))                               # (the first 64 KB are on their way now; the rest goes in front of the image, a little at a time: another question must not wait behind it)
        if a and e > x: s.stream.extendleft((2 * i, min(16, 2 * (e - i)), 1) for i in reversed(range(x, e, 8)))
        r[1] = max(r[1], first, e)

    def coming(s, p, now):
        """is KB p on its way? It was sent a moment ago, or the FPGA has not counted as many pieces yet (when some got lost, that is never the case for the last ones: not longer than 50 ms)"""
        d = now - s.when[p]; return d < 0.001 or d < 0.05 and s.num[p] > (s.n_seen or 0)

    def watched(s, now):
        """the piece the PC waits for was on its way. If there is no new question by now, it may have been lost or refused: this one again (it costs nothing, and the FPGA would only ask again after 16 ms)"""
        if now >= s.watch: s.watch = None; s.soon.appendleft((s.l_want, 1, True))

    def urgent(s):
        """16 KB of what the PC waits for or will want next (the next question is not kept waiting), again until it is on its way: the time until the next step"""
        lba, n, force = s.soon[0]; r = s.pieces(lba, min(n, 32), 1, force)
        if r is False: return 0.0002                                                       # (the queue of the network port is full)
        s.soon.popleft()
        if r is None: s.soon.clear()
        elif n > 32: s.soon.appendleft((lba + 32, n - 32, force))
        return 0

    def settle_up(s, now):
        """have all pieces come? A look into the memory takes its turn behind them (ku5_store.sv has one queue for both), so the first report after its answer has counted them all: see state. The time until the next step"""
        if s.n_mark != s.n_sent: s.n_mark = s.n_sent; s.mark = 0x8000 | s.mark + 1 & 0x3FFF; s.marked = False; s.t_mark = 0.0; s.tries = 0
        if now - s.t_mark > 0.003: s.t_mark = now; s.tries += 1; s.marked |= s.tries > 300; s.send(ASK, 0, 0, 0, 0) if s.marked else s.send(LOOK, 0, s.mark, 0, 0)
        return 0.0005

    def missing(s):
        """not all pieces have come: all since the last time when none was missing are sent again"""
        L = []
        for p in sorted(set(s.fly)):
            s.there[p] = 0; s.when[p] = 0.0
            if L and L[-1][0] + L[-1][1] == 2 * p and L[-1][1] < 32: L[-1][1] += 2
            else: L.append([2 * p, 2])
        if s.preload: s.redo += L; s.done = False
        s.most = max(16, s.most // 4)

    def again(s):
        """the FPGA has started again, or has another disk now: its memory is empty, its numbers begin anywhere"""
        s.there = bytearray(len(s.there)); s.own = {}; s.jobs = s.back = s.n_seen = s.n_mark = s.next = s.tail = s.t_run = None; s.l_want = -1; s.done = s.based = False; s.fly.clear(); s.redo.clear(); s.soon.clear(); s.stream.clear(); s.runs.clear(); s.watch = None

    def packet(s, d, a):
        m, ty, sub, seq, lba, fl = HDR.unpack_from(d)
        if len(d) < {WRITE: 528, COMMAND: 32, STATE: 80, LOOKED: 528}.get(ty, 16): return                # (cut off: a short record would shift all that follow in the file)
        if ty == WANT and sub == 0 or ty == WRITE and sub == 0: return s.v1(ty, seq, lba, d)
        if ty == COMMAND or ty == WANT and lba >= max(CD, s.disk.size): return s.cdrom(ty, lba, fl, d)           # (before anything looks at flags: here they have the number of the disc in the drive, not that of the writes)
        if s.trace and ty in (WANT, WRITE): s.record(ty, lba)
        if ty in (WANT, WRITE):
            if fl >> 16 != s.disk.id & 0xFFFF: return                                      # still about another disk
            t = fl & 0xFFFF
            if s.next is None or c16(t - s.next) > 0 or c16(t - s.tail) < 0:               # a new run of this program or of the FPGA, or a packet that comes late: see whose. (A write comes again)
                if ty == WANT: s.held = lba, seq
                s.whose(time.monotonic()); return
            if ty == WRITE and c16(seq - s.next) < 0 and s.past.get(seq & 255) != (seq, lba, d[16:528]): s.next = t       # this number was another sector: a new run, whatever the numbers say. To confirm it would be to lose it
            s.tail = t
            if ty == WANT: s.wanted(lba, seq)
            else:
                s.ack = True
                if seq == s.next: s.disk.write(lba, d[16:528]); s.past[seq & 255] = seq, lba, d[16:528]; s.next = s.next + 1 & 0xFFFF; s.n_write += 1; s.claim(lba >> 7, 1)
                else: s.n_again += 1
        elif ty == STATE: s.state(seq, d[16:80])
        elif ty == CONSOLE: aside(show, d[16:16 + sub].decode('latin1'))
        elif ty == LOOKED and seq == s.mark: s.marked = True; s.t_mark = 0.0
        elif ty == LOOKED and s.t_run is not None and seq == s.n_run and fl >> 16 == s.disk.id & 0xFFFF:
            t = fl & 0xFFFF; q, s.held, s.t_run = s.held, None, None
            if s.next is None or s.low is None or c16(t - s.low) < 0 or c16(t - s.next) > 0:
                s.next = s.tail = t
                if q: s.wanted(*q)

    def whose(s, now):
        """the numbers of a packet do not go on from those before. After a new start of the FPGA (or of this program) they begin anywhere; but a network that doubles packets, or lets one overtake another, may also bring an old one, and to
        write its sector would put old data over newer. So the FPGA is asked: its answer to this very question has the number of the first write it still has, never smaller than one that came before in the same run"""
        if s.t_run is None: s.n_run = 0xC000 | s.n_run + 1 & 0x3FFF; s.low = s.tail; s.t_run = -1.0
        if now - s.t_run > 0.004: s.t_run = now; s.send(LOOK, 0, s.n_run, 0, 0)

    def record(s, ty, lba):
        try: s.trace.write(struct.pack('<dBI', time.monotonic() - s.t0, 1 if ty == WANT else 2, lba))
        except OSError as e: s.trace = None; say(f'[NET] the trace ends here: {e.strerror}')                   # (the PC does not wait for a list)

    def v1(s, ty, seq, lba, d):
        """bitstreams with the old client: one block of 4 KB, one sector at a time"""
        if s.ver != 1: s.ver = 1; say('[NET] the FPGA has the old link (version 1)')
        if ty == WANT:
            s.n_want += 1; b = s.disk.read(lba & ~7, 8)
            for i in range(4): s.send(V1_DATA, i, seq, lba, 0, data=b[1024 * i:1024 * i + 1024])
        else:
            s.disk.write(lba, d[16:528]); s.n_write += 1
            if s.disk.flush(): s.send(V1_ACK, 0, seq, lba, 0)
        if s.trace: s.record(ty, lba)

    def state(s, seq, d):
        v = struct.unpack('<HHHHIIIIIHHI', d[:36]); p = struct.unpack('<BBBBHHhhBBHIII', d[36:64])
        n = dict(crc=v[0], full=v[1], tail=v[2], head=v[3], id=v[4], rd=v[5], wr=v[6], miss=v[7], piece=v[8], drop=v[9], again=v[10], wait=v[11], fl=p[0], leds=p[1], mid=p[2], keyq=p[3], w=p[4], h=p[5], cx=p[6], cy=p[7], fl2=p[8], post=p[9],
                 pics=p[11], frames=p[12], hz=p[13], seq=seq)
        o = s.st; now = time.monotonic()
        if s.ver != 2: s.ver = 2; say(f'[NET] linked with the FPGA (version 2, {n["hz"] / 1e6:.1f} MHz)')
        new = bool(o) and (any(n[k] < o[k] for k in ('piece', 'rd', 'wr', 'miss')) or c16(seq - o['seq']) < 0)               # configured again
        if new or o and n['id'] != o['id']: s.again()
        if new or o and any(n[k] != o[k] for k in ('w', 'h')) or o and (n['fl'] ^ o['fl']) & 2: s.n_view += 1
        if not s.disk.id or not n['id'] or n['id'] & 1: s.t_card = None                    # (the numbers of the card's disks are even, those of a host odd)
        elif s.t_card is None: s.t_card = now
        elif 3 < now - s.t_card < 1e9: s.t_card = -1e10; say('[DISK] The PC runs from the card in the slot of the board, not from this disk. To change that: python3 tools/ku5_jtag_probe.py --card nocard (what the PC has written is gone then)')
        if n['id'] == s.disk.id:
            if s.next is None: s.whose(now)                                                # (its numbers begin anywhere)
            if s.n_seen is None: s.n_sent = n['piece']; s.t_link = now
            if n['piece'] != s.n_seen: s.t_prog = now
            s.n_seen = n['piece']
            if o and n['drop'] != o['drop']:                                               # (refused: too old, or the place is in use. It is not there, but will only be sent when it is wanted)
                for p in s.fly: s.there[p] = 0; s.when[p] = 0.0
            if s.marked and s.n_mark == s.n_sent:                                          # nothing is on its way
                if s.n_seen != s.n_sent: s.missing()
                elif len(s.fly) >= s.most: s.most = min(2000, s.most * 2)
                s.fly.clear(); s.n_sent = s.n_seen; s.n_mark = None; s.marked = False; s.based = True
        with s.lock:
            if new: s.air = None; s.keys.clear(); s.mouse.clear(); s.btn = 0               # (meant for the PC that was there before)
            if s.air and seq == s.air[0]: s.air = None
            elif s.air and seq != s.air[0] - 1 & 0xFFFF: s.air[0] = seq + 1 & 0xFFFF; s.air[2] = 0.0               # (it takes only the number after its last one)
            s.in_no = seq; s.in_ev.notify_all()
        with s.st_ev: s.st = n; s.st_n += 1; s.st_t = now; s.st_ev.notify_all()

    # ---- filling its memory ----
    def fill(s):
        """one step: 8 KB; the time until the next one"""
        now = time.monotonic()
        more = s.preload and not s.done
        if s.n_seen is None or s.next is None or not more and not s.stream: return 0.05    # (without the number of the writes it would refuse the pieces)
        if now - s.st_t > 0.1: return 0.02                                                 # nobody answers: the cable is out, or the FPGA is being configured
        full = s.n_sent - s.n_seen >= (48 if now - s.t_want < 0.03 else 96)                         # (96 KB are 0.8 ms on the line, which is always busy then: 0.3 ms there and back)
        if len(s.fly) >= s.most or not s.based or full and now - s.t_prog > 0.004: return s.settle_up(now)                   # (every 2000 pieces, more often after a loss; and at the beginning)
        if full: s.count(now, 0.002); return 0.0005
        if s.jobs is None and more: s.jobs = s.todo()
        t = s.n_piece; e = now + 0.0003
        while s.n_piece - t < 8 and time.monotonic() < e:
            q = s.stream or s.redo if s.stream or not s.back else None                     # what the PC reads in turn, what was left over, what got lost, the image
            if q: j = q.popleft()
            elif s.back: j, s.back = s.back, None
            else: j = next(s.jobs, None) if more else None
            if j is None:
                if s.fly: return s.settle_up(now)
                if not more: return 0.05
                s.done = True; say(f'[DISK] everything is in the memory of the FPGA: {s.n_piece >> 10} MB sent, {now - s.t_link:.1f} s after the link was up'); return 0.05
            r = s.pieces(j[0], j[1], len(j) > 2)
            if not r:
                if len(j) > 2: s.stream.appendleft(j)
                else: s.back = j
                s.count(now, 0.002); return 0.0005 if r is False else 0.05
        s.count(now, 0.0002); return 0

    def count(s, now, gap):
        """asks how many pieces have come"""
        if now - s.t_ask >= gap: s.t_ask = now; s.send(ASK, 0, 0, 0, 0)

    def todo(s):
        for b in s.hot:
            if 8 * b < s.disk.size: yield 8 * b, 8
        for p, n in s.disk.files():
            for i in range(0, n or 1, 16): yield p + i, min(16, n - i)

    # ---- input ----
    def put_keys(s, b, wait=False):
        with s.lock: s.keys += b
        s.wake()

    def put_mouse(s, dx=0, dy=0, dz=0, b=None, own=False, steps=False):
        """movement (right and up are positive), wheel, buttons (1 left, 2 right, 4 middle); own: a report of its own; steps: a movement to a place, at the speed of a hand (see STEP)"""
        dx, dy, dz, b = int(num(dx, -20000, 20000)), int(num(dy, -20000, 20000)), int(num(dz, -127, 127)), b if b is None else int(b) & 7
        with s.lock:
            b = s.btn if b is None else b; m = s.mouse; s.btn = b
            if m and not own and m[-1][4] and m[-1][3] == b: m[-1][0] += dx; m[-1][1] += dy; m[-1][2] += dz; m[-1][5] |= steps
            else: m.append([dx, dy, dz, b, not own, steps])
        s.wake()

    def drained(s, t=2.0):
        """until all input is with the PC's devices"""
        e = time.monotonic() + t
        with s.lock:
            while s.keys or s.mouse or s.air:
                if not s.in_ev.wait(e - time.monotonic()): return False
        return True

    def pump(s, now):
        with s.lock:
            if s.ver == 1:
                if now < s.t_v1 or not s.keys and not s.mouse: return                      # (its queues of 32 and 64 bytes are not guarded, and a byte needs 1 ms on the emulated wire: 8 keys and a report every 10 ms)
                s.t_v1 = now + 0.01
                if s.keys: s.send(V1_KEYS, min(8, len(s.keys)), 0, 0, 0, data=bytes(s.keys[:8])); del s.keys[:8]
                if s.mouse:
                    x, y, z, b, *_ = m = s.mouse[0]; a, c = max(-127, min(127, x)), max(-127, min(127, y)); s.send(V1_MOUSE, 3, 0, 0, 0, data=bytes((8 | b | (a < 0) << 4 | (c < 0) << 5, a & 255, c & 255)))
                    m[0] -= a; m[1] -= c; m[2] = 0
                    if not m[0] and not m[1]: s.mouse.popleft()
                s.in_ev.notify_all(); return
            if s.ver != 2 or s.in_no is None: return
            if s.air:
                if now - s.air[2] > 0.004: s.air[2] = now; s.send(INPUT, 0, s.air[0], 0, 0, data=s.air[1])
                return
            go = s.mouse and now >= s.t_step
            if s.keys or go:
                k = bytes(s.keys[:16]); del s.keys[:16]; c = lambda v, m: max(-m, min(m, int(v))); x = y = z = b = 0; f = 0
                if go:
                    m = s.mouse[0]; x, y, z, b = c(m[0], 32000), c(m[1], 32000), c(m[2], 127), m[3] & 7
                    if m[5]:
                        r = max(abs(x), abs(y))
                        if r > STEP: x, y = round(x * STEP / r), round(y * STEP / r); r = STEP
                        s.t_step = now + PACE * r / STEP
                    m[0] -= x; m[1] -= y; m[2] -= z; f = 0x80; m[4] = False
                    if not m[0] and not m[1] and not m[2]: s.mouse.popleft()
                s.air = [s.in_no + 1 & 0xFFFF, struct.pack('<hhbBBB', x, y, z, b | f, len(k), 0) + k.ljust(16, b'\0'), now]; s.send(INPUT, 0, s.air[0], 0, 0, data=s.air[1])

    def wake(s):
        try: s.wk2.send(b'x')
        except OSError: pass

    def ask(s, t=0.3):
        """a new state from the FPGA (version 2), or what is known"""
        with s.st_ev:
            n = s.st_n; s.send(ASK, 0, 0, 0, 0); s.st_ev.wait_for(lambda: s.st_n > n, t); return dict(s.st)

    # ---- the loop ----
    def loop(s):
        sys.setswitchinterval(0.0002); prompt(); said = -9.0                               # (an answer that comes late is waiting time of the PC. Another thread that computes gives way after 0.2 ms, not 5)
        while s.run:
            try: s.turns()
            except Exception:                                                              # (without this program the PC has no disk: whatever is wrong with one packet, it goes on)
                if time.monotonic() - said > 1: said = time.monotonic(); say('[ERROR]', traceback.format_exc())
            time.sleep(0.005)

    def turns(s):
        t_info = t_stat = 0.0; last = None; seen = rest = time.monotonic(); wait = 0.01; n_sync = s.n_write
        while s.run:
            t = time.monotonic()
            try: r, _, _ = select.select([s.k, s.wk], [], [], wait)
            except (OSError, ValueError): break
            now = time.monotonic()
            if now - t > 2e-5: rest = now
            elif now - rest > 0.01: time.sleep(0.0001); rest = now                         # (see prompt)
            if now - seen > 0.5 + wait: say(f'[LATE] {time.strftime("%H:%M:%S")} this program did not run for {now - seen:.2f} s')
            seen = now
            if s.wk in r:
                try: s.wk.recv(4096)
                except OSError: pass
            if s.k in r:
                for _ in range(200):
                    try: d, a = s.k.recvfrom(2048)
                    except (BlockingIOError, InterruptedError): break
                    except OSError as e:
                        if e.errno not in NOROUTE + (errno.ECONNREFUSED,): say('[NET]', e)
                        break
                    if a == s.peer and len(d) >= 16 and d[:4] == b'KU5P':                  # (anybody else in the network could write to the disk)
                        if d[4] == LOOKED and d[7] < 128: s.look.put(d)                    # (the answers to settle_up have larger numbers)
                        else: s.packet(d, a)
                if s.look.new: s.look.tell()
            if s.ack and s.disk.flush(): s.ack = s.next is not None and s.send(WRITTEN, 0, s.next, 0, s.tag()) is False
            if s.t_run is not None: s.whose(now)
            if s.watch: s.watched(now)
            s.pump(now); wait = s.deliver() if s.cd and s.cd.out else s.urgent() if s.soon else 0.002 if s.look.busy else s.fill()             # (the FPGA's queue for packets is short)
            if now - t_info >= 0.25: t_info = now; s.send(INFO, int(s.cd is not None), 0, s.disk.size, s.disk.id); s.send(ASK, 0, 0, 0, 0)
            if s.t_run is not None: wait = min(wait, 0.004)
            if s.air: wait = min(wait, 0.004)
            elif s.mouse and s.ver == 2: wait = min(wait, max(0.0002, s.t_step - now))
            if s.watch: wait = min(wait, max(0.0001, s.watch - now))
            if s.ver == 1 and (s.keys or s.mouse): wait = min(wait, max(0.0005, s.t_v1 - now))
            if now - t_stat >= 5:
                x = (s.st['rd'], s.st['wr']) if s.ver == 2 and s.st else (8 * s.n_want, s.n_write)
                if last and x != last and x[0] >= last[0]:
                    say(f'[STAT] RD={x[0] // 8}x4K ({(x[0] - last[0]) / 2048 / (now - t_stat):.2f} MB/s) WR={x[1]}x512B ({(x[1] - last[1]) / 2048 / (now - t_stat):.2f} MB/s) dirty={s.disk.n}' + (f' waits={s.st["miss"]} ({s.st["wait"] * 1.024e-3:.0f} ms)' if s.ver == 2 and s.st else ''))
                last = x; t_stat = now
                if s.n_write != n_sync and s.disk.log is not None: n_sync = s.n_write; aside(os.fsync, s.disk.log)       # (so that a power failure of this computer costs the PC some seconds, not half a minute)
            if s.hot_f and len(s.hot_new) > 4096: s.save_hot()

    def save_hot(s):
        if s.hot_f and s.hot_new: s.hot.extend(s.hot_new); s.hot_new = []; aside(store, s.hot_f, s.hot.tobytes())             # (only a help for the next run)

    def settle(s, t=1.0):
        """before the end: the writes the FPGA still has are fetched"""
        e = time.monotonic() + t
        while s.ver == 2 and time.monotonic() < e:
            n = s.ask(0.1)
            if n.get('head') == n.get('tail') or n.get('id') != s.disk.id: break

    def close(s, thread):
        s.run = False; s.wake(); thread.join(10); s.k.close(); s.save_hot()                # (the loop may be in the middle of a write, or waiting for the disk)
        if s.trace: aside(s.trace.close)


class Pc:
    """keyboard, mouse and screen as a user sees them"""
    def __init__(s, link):
        s.l = link; s.p = None; s.at = 0; s.scale = 1.0; s.old = (640, 480); s.down = []; s.lk = threading.RLock()        # p: where the pointer is, as long as l.n_view is at; scale: dots for a count of the mouse
        s.kl = threading.RLock(); s.one = threading.Lock(); s.over = False                 # kl: keys and "down", which has those that are held; one: one text after the other; over: nothing is pressed any more

    def hotkey(s, keys, hold=0.05):
        K = [k for k in keys if k in KEYS]; hold = num(hold, 0, 60)
        with s.one:
            for k in K: s.key(k, 1); time.sleep(0.02)
            time.sleep(hold)
            for k in reversed(K): s.key(k, 0); time.sleep(0.02)

    def type(s, text, delay=0.035):
        delay = num(delay, 0, 5)
        with s.one:                                                                        # (two at once would share the shift key)
            for ch in text:
                if ch not in CHARS or s.over: continue
                k, sh = CHARS[ch]
                if sh: s.key('ShiftLeft', 1); time.sleep(0.015)
                s.key(k, 1); time.sleep(delay); s.key(k, 0)
                if sh: time.sleep(0.015); s.key('ShiftLeft', 0)
                time.sleep(delay)

    def key(s, k, d):
        if k not in KEYS: return
        with s.kl:
            if d and s.over: return
            s.l.put_keys(make(k) if d else brk(k))
            if d and k not in s.down: s.down.append(k)
            elif not d and k in s.down: s.down.remove(k)

    def release(s):
        with s.kl:
            for k in list(s.down): s.key(k, 0)
        if s.l.btn: s.l.put_mouse(b=0)

    def end(s): s.over = True; s.release()

    def mode(s):
        t = s.l.st; return (4096, 4096) if s.l.ver == 1 else (t.get('w') or 640, t.get('h') or 480)      # (old bitstreams do not tell it)

    def home(s):
        s.at = s.l.n_view; n = 100 + int(1.25 * max(1024, *s.mode()) / s.scale) if s.l.ver == 2 else 4000; s.l.put_mouse(-n, n, own=True, steps=True); s.l.drained(); time.sleep(0.1); s.p = [0.0, 0.0]

    def move(s, dx, dy, dz=0, b=None):
        """by so much: right, up and the wheel away from the user are positive"""
        if dx or dy: s.p = None
        s.l.put_mouse(dx, dy, -dz, 0 if s.over else b)

    def point(s, x, y, b=None):
        """the pointer to a dot of the picture (needs a pointer without acceleration in the PC)"""
        with s.lk:
            x, y, b = num(x, -1e6, 1e6), num(y, -1e6, 1e6), 0 if s.over else b; w, h = s.mode()
            if s.l.ver == 2 and not s.l.st.get('fl', 2) & 2: s.l.put_mouse(b=b); return    # (nobody in the PC listens to the mouse: movement would be lost)
            if s.p is None or s.at != s.l.n_view: s.home()
            x, y = max(0, min(w - 1, x)), max(0, min(h - 1, y)); cx, cy = round((x - s.p[0]) / s.scale), round((y - s.p[1]) / s.scale); s.p = [s.p[0] + cx * s.scale, s.p[1] + cy * s.scale]; s.l.put_mouse(cx, -cy, 0, b, steps=True)

    def click(s, b=1, double=False):
        for i in range(0 if s.over else 2 if double else 1):
            if i: time.sleep(0.08)
            s.l.put_mouse(b=b, own=True); time.sleep(0.04); s.l.put_mouse(b=0, own=True)

    def old_mouse(s, dx, dy, b=0, corner=False):
        """small steps, as programs with an accelerated pointer need them (the API of version 1): right and down are positive"""
        if corner:
            if s.l.ver == 2: s.home()
            else:
                for _ in range(24): s.l.put_mouse(-60, 60, b=0, own=True); time.sleep(0.008)
                time.sleep(0.03)
        while dx or dy:
            a, c = max(-40, min(40, dx)), max(-40, min(40, dy)); s.p = None; s.l.put_mouse(a, -c, b=b, own=True); dx -= a; dy -= c; time.sleep(0.012)

    def screen(s):
        """(width, height, RGB) of the PC's picture, from the HDMI capture (uvcrgb serve has to run); the scaler's enlargement is undone. (close_fds=False: posix_spawn instead of fork, which stops all threads for 25 ms when there is a gigabyte of changed sectors)"""
        t = s.l.ask() if s.l.ver == 2 else {}; w, h = t.get('w') or 0, t.get('h') or 0; f = tempfile.NamedTemporaryFile(prefix='ku5', delete=False); f.close()
        try:
            subprocess.run([HERE + '/.build/bin/uvcrgb', 'raw', f.name], check=True, capture_output=True, timeout=5, close_fds=False); d = open(f.name, 'rb').read()
        finally: os.unlink(f.name)
        if len(d) != 1280 * 720 * 3: raise RuntimeError(f'picture of {len(d)} bytes')
        if not w or not h: w, h = s.v1_mode()
        zx, zy = (3, 3) if w <= 426 and h <= 240 else (2, 2) if w <= 640 and h <= 360 else (2, 1) if h > w and w <= 640 else (1, 1)
        S = [h <= 720 or r % 16 != 15 for r in range(h)]; n = min(w, 1280 // zx); x0 = max(0, 1280 - w * zx >> 1); y0 = max(0, 720 - sum(S) * zy >> 1); o = bytearray(w * h * 3); y = 0
        for r in range(h):
            if S[r] and y0 + y * zy < 720:
                a = ((y0 + y * zy) * 1280 + x0) * 3; l = d[a:a + n * zx * 3]; y += 1; q = bytearray(n * 3)
                if zx == 1: q[:] = l
                else:
                    for c in range(3): q[c::3] = l[c::3 * zx]
            o[r * w * 3:r * w * 3 + n * 3] = q
        return w, h, bytes(o)

    def v1_mode(s):
        """size of the picture from an old bitstream: over JTAG; while somebody else uses that, the size known last"""
        r = subprocess.run([sys.executable, '-B', HERE + '/tools/ku5_jtag_probe.py', '--mode'], capture_output=True, text=True, timeout=10, close_fds=False).stdout.split()[-2:]
        if len(r) == 2 and r[0].isdigit() and int(r[0]): s.old = int(r[0]), int(r[1])
        return s.old


def png(w, h, rgb):
    c = lambda t, b: struct.pack('>I', len(b)) + t + b + struct.pack('>I', zlib.crc32(t + b)); raw = b''.join(b'\0' + rgb[i * w * 3:(i + 1) * w * 3] for i in range(h))
    return b'\x89PNG\r\n\x1a\n' + c(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + c(b'IDAT', zlib.compress(raw, 4)) + c(b'IEND', b'')


def gone(a):
    """nobody has this port of this computer any more: the program that had it has ended"""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as k:
        try: k.bind(a); return True
        except OSError: return False


def view_port(pc, k):
    """JSON datagrams of KU5View"""
    k.settimeout(0.5); who = None; t = said = 0.0                                          # who: the program that has pressed something. If it ends without a word, its keys and buttons go up
    while pc.l.run:
        now = time.monotonic()
        if who and now - t > 0.5:
            t = now
            if not pc.down and not pc.l.btn: who = None
            elif gone(who): say('[VIEW] the program that held', *pc.down, 'a button' if pc.l.btn else '', 'down has ended'); pc.release(); who = None
        try: d, a = k.recvfrom(4096)
        except socket.timeout: continue
        except OSError:                                                                    # (closed: the end)
            if k.fileno() < 0: break
            continue
        try:
            e = json.loads(d)
            if e.get('d') or e.get('b'): who = a
            if 'k' in e: pc.key(e['k'], int(e.get('d', 0)))
            elif 'x' in e: pc.point(e['x'], e['y'], e.get('b')); e.get('dz') and pc.move(0, 0, int(e['dz']))
            elif 'dx' in e or 'dz' in e or 'b' in e: pc.move(int(e.get('dx', 0)), int(e.get('dy', 0)), int(e.get('dz', 0)), e.get('b'))
            elif 'release' in e: pc.release()
            elif 'state' in e:
                z = pc.l.st; k.sendto(json.dumps(dict(v=pc.l.ver, w=z.get('w', 0), h=z.get('h', 0), leds=z.get('leds', 0), cx=z.get('cx', 0), cy=z.get('cy', 0), con=bool(z.get('fl2', 0) & 1), mouse=bool(z.get('fl', 0) & 2))).encode(), a)
        except Exception as x:                                                             # (whatever it was, the next one is right again)
            if now - said > 1: said = now; say('[VIEW]', type(x).__name__, x, d[:80])


PAGE = """<!doctype html><meta charset=utf-8><title>KU5P-X86</title><style>body{background:#0f172a;color:#e2e8f0;font:15px system-ui;text-align:center}#p{width:1280px;max-width:98vw;outline:2px solid #38bdf8}</style>
<p id=s>点画面开始控制，Esc 松开鼠标<p><img id=p src=/screenshot.png><script>
const P=document.getElementById('p'),Q=[];let b=0,busy=0,held=0;
/* one after the other: several requests at once overtake each other, and a key would go up before it goes down. Movement that waits is added up */
async function go(){if(busy)return;busy=1;while(Q.length){try{await fetch('/hid',{method:'POST',body:JSON.stringify(Q.shift())})}catch(x){}}busy=0}
const put=e=>{const l=Q[Q.length-1];if(l&&l.t=='m'&&e.t=='m'&&l.b==e.b&&!l.dz&&!e.dz){l.dx+=e.dx;l.dy+=e.dy}else Q.push(e);if(e.d||e.b)held=1;go()},m=(x,y,z)=>put({t:'m',dx:x,dy:y,dz:z,b:b});
P.onclick=()=>P.requestPointerLock();const on=()=>document.pointerLockElement===P;
/* what is held goes up when the pointer is given back (keyup and mouseup go elsewhere then), when the window is left and when the page is closed */
const up=()=>{b=0;if(held){held=0;put({t:'r'})}};document.onpointerlockchange=()=>{if(!on())up()};window.onblur=up;window.onpagehide=()=>{if(held)navigator.sendBeacon('/hid','{"t":"r"}')};
document.onmousemove=e=>{if(on())m(e.movementX,-e.movementY,0)};
const B=e=>[1,4,2][e.button]||0;document.onmousedown=e=>{if(on()){b|=B(e);m(0,0,0)}};document.onmouseup=e=>{if(on()){b&=~B(e);m(0,0,0)}};
document.onwheel=e=>{if(on())m(0,0,-Math.sign(e.deltaY))};
for(const t of['keydown','keyup'])document.addEventListener(t,e=>{if(on()){e.preventDefault();put({t:'k',c:e.code,d:t=='keydown'?1:0})}});
setInterval(()=>{P.src='/screenshot.png?'+Date.now()},1000);</script>"""


def web(pc, port, wait=20):
    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def log_message(s, *a): pass

        def out(s, d, ct='application/json', code=200, **h):
            d = d if isinstance(d, bytes) else json.dumps(d).encode(); s.send_response(code); s.send_header('Content-Type', ct); s.send_header('Content-Length', str(len(d)))
            for k, v in h.items(): s.send_header(k.replace('_', '-'), str(v))
            s.end_headers(); s.wfile.write(d)

        def refuse(s, code, why): s.close_connection = True; s.out({'error': why}, code=code)            # (closed, so that what follows is not taken for the next request)

        def strange(s):
            """a page of another site in the user's browser may send a request without being asked for permission (it only cannot read the answer), or give its own name to this address and read everything. It says so
            in Origin, or in Host; programs send no Origin"""
            h, o = s.headers.get('Host', ''), s.headers.get('Origin')
            if re.sub(r':\d+$', '', h) in ('', '127.0.0.1', 'localhost') and o in (None, 'http://' + h): return False
            s.refuse(403, 'only for programs and pages of this computer'); return True

        def do_GET(s):
            if s.strange(): return
            p = urllib.parse.urlsplit(s.path).path; l = pc.l
            if p == '/': s.out(PAGE.encode(), 'text/html; charset=utf-8')
            elif p == '/disk':
                try: q = urllib.parse.parse_qs(urllib.parse.urlsplit(s.path).query); a, n = int(q['lba'][0]), int(q['n'][0])
                except (LookupError, ValueError): a = -1
                s.out(l.disk.read(a, min(16384, n)), 'application/octet-stream') if 0 <= a < 1 << 32 and n >= 0 else s.out({'error': 'lba, n'}, code=400)
            elif p == '/stat': t = l.st; s.out(dict(ver=l.ver, rd=t.get('rd', l.n_want * 8), wr=t.get('wr', l.n_write), dirty=l.disk.n))
            elif p == '/state': s.out(dict(l.ask() if l.ver == 2 else {}, ver=l.ver, want=l.n_want, sent=l.n_piece, writes=l.n_write, twice=l.n_again, filled=l.done, x=pc.p, **({'cd': l.cd.state()} if l.cd else {})))
            elif p == '/cd': s.out(l.cd.state() if l.cd else dict(drive=False))
            elif p == '/look':
                try: q = urllib.parse.parse_qs(urllib.parse.urlsplit(s.path).query); a, n = int(q['line'][0], 0), int(q['n'][0], 0)
                except (LookupError, ValueError): a = -1
                if a < 0 or a % 16 or n < 1 or a + 16 * n > 1 << 26: s.out({'error': 'line (a multiple of 16), n'}, code=400)
                elif l.ver != 2: s.out({'error': 'no FPGA with the new link'}, code=503)
                else:
                    r = l.look.serve(s.connection, a, n)
                    if r == 'none': s.out({'error': 'no answer from the FPGA'}, code=504)
                    elif r != 'done': s.close_connection = True
            elif p == '/screenshot.png':
                try: w, h, d = pc.screen(); s.out(png(w, h, d), 'image/png', X_FB_Width=w, X_FB_Height=h)
                except Exception as e: s.out({'error': f'{type(e).__name__}: {e}'}, code=503)
            else: s.out({'error': 'unknown'}, code=404)

        def do_POST(s):
            if s.strange(): return
            p = urllib.parse.urlsplit(s.path).path; n = s.headers.get('Content-Length', '0')
            if not n.isdigit() or int(n) > 1 << 20: return s.refuse(400, 'Content-Length')
            r = s.rfile.read(int(n))
            try: s.act(p, json.loads(r) if r else {})
            except (LookupError, ValueError, TypeError, AttributeError, OverflowError) as x: s.out({'error': f'{type(x).__name__}: {x}'}, code=400)

        def act(s, p, e):
            if p == '/type': pc.type(str(e.get('text', '')), float(e.get('delay', 0.035)))
            elif p == '/hotkey': pc.hotkey(e.get('keys', []), float(e.get('hold', 0.05)))
            elif p == '/move': pc.point(float(e['x']), float(e['y'])); pc.l.drained()
            elif p == '/click':
                if 'x' in e: pc.point(float(e['x']), float(e['y'])); pc.l.drained(); time.sleep(0.06)
                pc.click(int(e.get('btn', 1)), bool(e.get('double')))
            elif p == '/mouse':
                pc.old_mouse(int(e.get('dx', 0)), int(e.get('dy', 0)), int(e.get('btn', 0)), bool(e.get('reset_corner')))
                if e.get('double_click') or e.get('right_click') or e.get('click'): pc.click(2 if e.get('right_click') else int(e.get('click_btn', 1)), bool(e.get('double_click')))
            elif p == '/hid':
                if e.get('t') == 'k': pc.key(e.get('c', ''), int(bool(e.get('d'))))
                elif e.get('t') == 'm': pc.move(int(e.get('dx', 0)), int(e.get('dy', 0)), int(e.get('dz', 0)), int(e.get('b', 0)))
                elif e.get('t') == 'r': pc.release()
            elif p == '/cd': return s.disc(e)
            else: return s.out({'error': 'unknown'}, code=404)
            s.out({'ok': True})

        def disc(s, e):
            """{"insert": path} or {"eject": true}; the answer comes when it is done. (This port exists on 127.0.0.1 only, and pages of other sites are refused: nobody else can name a file)"""
            c = pc.l.cd
            if not c: return s.out({'error': 'the PC has no CD-ROM drive: this program has to be started with --cd'}, code=409)
            if e.get('insert'):
                f = os.path.expanduser(str(e['insert']))
                if not os.path.isabs(f): raise ValueError('the whole path is needed')      # (this program does not run where the question was typed)
                try: c.insert(f)
                except (OSError, RuntimeError) as x: raise ValueError(x)
            elif e.get('eject'): c.eject()
            else: raise ValueError('insert or eject')
            s.out(c.state())
    http.server.ThreadingHTTPServer.daemon_threads = True; h = patient(lambda: http.server.ThreadingHTTPServer(('127.0.0.1', port), H), f'port {port}', wait); threading.Thread(target=h.serve_forever, args=(0.1,), daemon=True).start(); return h


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); a = ap.add_argument
    x = ap.add_mutually_exclusive_group(required=True); x.add_argument('--disk', help='raw image of the disk (never written)'); x.add_argument('--no-disk', action='store_true', help='the PC has its disk from the card in the slot of the board'); a('--cow', help='file for the changed sectors (default: image name with .cow)'); a('--bind', default='0.0.0.0'); a('--fpga-ip', default='10.10.23.246'); a('--port', type=int, default=PORT); a('--fpga-port', type=int)
    a('--web-port', type=int, default=8652); a('--view-port', type=int, default=8653); a('--ahead', type=int, default=Link.AHEAD, help='KB sent behind a wanted sector'); a('--no-preload', action='store_true', help='send only what is wanted, and --ahead')
    a('--hot', help='file with the sectors wanted in earlier runs (default: ku5.hot next to the image)'); a('--trace', help='write every request of the FPGA to this file: "<dBI" seconds, 1 wanted / 2 written, sector'); a('--logo', action='store_true', help='leave MSDOS.SYS as it is')
    a('--wait', type=float, default=20, help='seconds to wait for the end of another server that has the same file or port'); a('--keep-cow', action='store_true', help='use the .cow file although the image has been changed after it was made')
    a('--cd', metavar='IMAGE', help='the PC has a CD-ROM drive, and this disc is in it: ISO, BIN, CUE or a folder; "-": empty (default: no drive)')
    o = ap.parse_args(); cd = o.cd
    if cd not in (None, '-'):
        cd = os.path.abspath(os.path.expanduser(cd))
        if within(1, os.path.exists, cd) is False: sys.exit(f'[CD] there is no {cd}')      # (a disk that sleeps: the PC must not wait for it)
    d = NoDisk() if o.no_disk else Disk(o.disk, o.cow or os.path.splitext(o.disk)[0] + '.cow', o.wait, o.keep_cow)
    if cd is not None and d.size > CD: sys.exit('[CD] with a CD-ROM drive the disk may have 64 GB at most')
    l = Link(d, o.bind, o.fpga_ip, o.port, o.ahead, not o.no_preload and not o.no_disk, None if o.no_disk else o.hot or os.path.join(os.path.dirname(os.path.abspath(o.disk)), 'ku5.hot'), o.trace, o.fpga_port, o.wait); pc = Pc(l)
    k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); patient(lambda: k.bind(('127.0.0.1', o.view_port)), f'port {o.view_port}', o.wait); w = web(pc, o.web_port, o.wait)          # (first all that may be in use, then the first word to the FPGA)
    if not o.logo and not o.no_disk: d.quick_boot(); d.flush()
    if cd is not None:
        l.cd = Cdrom(l)
        if cd != '-': within(0.2, l.cd.first, cd)                                          # (usually it is in the drive then. A folder needs longer: it comes in while the PC is on)
    aside.start(); t = threading.Thread(target=l.loop, daemon=True); t.start(); threading.Thread(target=view_port, args=(pc, k), daemon=True).start(); say(f'[NET] {o.bind}:{o.port} -> {o.fpga_ip}; http://127.0.0.1:{o.web_port}/')
    import signal
    def stop(*_): raise KeyboardInterrupt
    for i in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP): i == signal.SIGHUP and signal.getsignal(i) == signal.SIG_IGN or signal.signal(i, stop)                  # (nohup stays nohup)
    try:
        while t.is_alive(): t.join(1)
    except KeyboardInterrupt: pass
    finally:
        for i in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP): signal.signal(i, signal.SIG_IGN)
        for f in (w.shutdown, w.server_close, k.close, pc.end, lambda: l.drained(0.3), l.settle, lambda: l.close(t), d.close, l.look.stop, lambda: l.cd and l.cd.close()):      # (the ports first: the next server may be waiting for them; the file in any case)
            try: f()
            except Exception: say(traceback.format_exc())
        if not aside.stop() or l.cd and l.cd.t.is_alive(): os._exit(0)                                                   # (a stopped terminal: the end of Python would wait for it)


if __name__ == '__main__': main()
