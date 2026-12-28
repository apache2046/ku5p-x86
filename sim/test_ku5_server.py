#!/usr/bin/env python3
"""test_ku5_server.py [part ...]: tools/ku5_server.py against a model of the FPGA's side (UDP on this computer): sectors wanted and written, read-ahead, the whole image sent in advance, lost packets, the server killed and
started again, the FPGA configured again, another disk, numbered input, both programs' files; then the parts below, each aimed at one thing that can go wrong. Prints PASS for each part.
KU5_SERVER=<file>: another version of the program (to see that a part finds the bug it is made for)"""
import collections, json, os, random, select, shutil, signal, socket, struct, subprocess, sys, tempfile, threading, time, urllib.error, urllib.request
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); SERVER = os.environ.get('KU5_SERVER', ROOT + '/tools/ku5_server.py'); H = struct.Struct('<IBBHII'); M = 0x5035554B; R = random.Random(7); T = tempfile.mkdtemp(prefix='ku5srv'); L = []


def free(p):
    try:
        for i, t in ((0, socket.SOCK_DGRAM), (1, socket.SOCK_DGRAM), (2, socket.SOCK_STREAM), (3, socket.SOCK_DGRAM)):
            with socket.socket(socket.AF_INET, t) as k: k.bind(('127.0.0.1', p + i))
        return True
    except OSError: return False


P = next(p for p in range(18650 + os.getpid() % 500 * 10, 30000, 10) if free(p)); W, V = P + 2, P + 3                # (server, FPGA, web, window: two tests at once do not disturb each other)
def c16(x): return (x & 0xFFFF ^ 0x8000) - 0x8000
CD = 1 << 27; NONE, NEW, OPEN = (2, 0x3A, 1), (6, 0x28, 0), (2, 0x3A, 2)                   # sectors of the CD-ROM drive; its errors: no disc, it may be another one, the tray is open
def READ(b, n): return 0x28, 0, *b.to_bytes(4, 'big'), 0, *n.to_bytes(2, 'big')


class Fpga:
    """the FPGA as the host sees it, with the rules of soc/net/ku5_store.sv and ku5_net.sv: sectors (mem) in places of 64 KB, the queue of writes with its window (a number always has the contents it got when the PC wrote, as the log in the DDR4 keeps them), both repeats after 16 ms, pieces that are refused, input packets"""
    PLACES, WINDOW, AGAIN = 7 * 4096, 64, 0.016

    def __init__(s, port):
        s.k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.k.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20); s.k.bind(('127.0.0.1', port + 1)); s.k.setblocking(False); s.host = ('127.0.0.1', port)
        s.loss = s.slow = s.line = s.t_line = 0.0; s.ram = None; s.n_look = 0; s.away = s.still = False; s.first = None; s.known = -9; s.deaf = 0; s.kept = None; s.reset()                    # kept: a list for the packets sent; away: the cable is out; still: no reports of the state; ram: what the DDR4 has; slow: seconds for one look into it

    def reset(s):                                                                          # configured: everything is forgotten
        s.id = s.size = 0; s.clear(); s.piece = s.miss = s.waits = s.drop = s.short = s.n_rd = s.n_wr = 0; s.in_no = 0; s.input = []; s.rd_no = 0; s.mouse_on = True; s.cd_on = s.cmd = s.ans = None; s.cd_no = s.med = s.twice = s.cd_waits = 0

    def clear(s):                                                                          # first: number of the first write (None: anywhere, as the hardware has it since 3390d2a)
        s.mem = {}; s.cds = {}; s.own = {}; s.q = collections.deque(); s.head = s.tail = s.sent = s.old = R.randrange(65536) if s.first is None else s.first; s.t_wr = 0.0

    def tx(s, ty, sub, seq, lba, fl, d=b''):
        p = H.pack(M, ty, sub, seq & 0xFFFF, lba, fl) + d
        if s.kept is not None: s.kept.append(p)
        if not s.away and R.random() >= s.loss: s.k.sendto(p, s.host)

    def copy(s, *p):
        """packets sent before (kept) come once more, late: what a network may do that doubles packets or lets one overtake another, with the number of confirmed writes they had"""
        for x in p: s.k.sendto(x, s.host)

    def fl(s): return (s.id & 0xFFFF) << 16 | s.tail & 0xFFFF

    def state(s):
        d = struct.pack('<HHHHIIIIIHHI', 0, 0, s.tail & 0xFFFF, s.head & 0xFFFF, s.id, s.n_rd, s.n_wr, s.miss, s.piece, s.drop & 0xFFFF, 0, 0)
        if not s.still: s.tx(0x41, 2, s.in_no, 0, 0, d + struct.pack('<BBBBHHhhBBHIII', 1 | s.mouse_on << 1, 2, 0, 0, 800, 600, 10, 20, 1, 0, 0, 5, 6, 164383562))

    def place(s, b): b = b[0] if type(b) is tuple else b; return (b >> 12) % 7 * 4096 + (b & 4095)

    def take(s, b):                                                                        # the place of 64 KB number b (of the CD-ROM drive: number, medium): what others had there is gone
        p = s.place(b); o = s.own.get(p)
        if o == b: return
        if type(o) is tuple:
            for l in range(128 * o[0], 128 * o[0] + 128): s.cds.pop((o[1], l), None)
        elif o is not None:
            s.old = s.head
            for l in range(128 * o, 128 * o + 128): s.mem.pop(l, None)
        s.own[p] = b

    def used(s, b): o = s.own.get(s.place(b), b); return o != b and type(o) is int and s.head != s.tail          # the place is needed, but the host has not got all writes (nobody writes a CD: its places are free)

    def hear(s, d):
        m, ty, sub, seq, lba, fl = H.unpack_from(d); d = d[16:]
        if ty == 5:
            s.size = lba; s.cd_on = sub & 1
            if fl != s.id: s.id = fl; s.clear()
        elif ty == 6:
            if s.line:                                                                     # (a line that needs so many seconds for a piece; what comes meanwhile waits in the queue of the port)
                s.t_line = max(s.t_line, time.monotonic()) + s.line
                while time.monotonic() < s.t_line: pass
            if len(d) != 1024: s.short += 1; return                                        # (no other length is taken)
            s.piece += 1; cd = lba >> 27; b = (lba >> 7, fl & 0xFFFF) if cd else lba >> 7; o = s.own.get(s.place(b), b)
            if not cd: s.known = max(s.known, c16(fl - s.head))                            # (how many writes more than there are the host pretends to have)
            if not s.id or not cd and (fl >> 16 != s.id & 0xFFFF or c16(fl - s.old) < 0) or o != b and type(o) is int and (not sub & 1 or s.head != s.tail): s.drop += 1; return
            s.take(b); lba &= ~1; s.twice += lba in s.mem and lba + 1 in s.mem
            for i in (0, 1):
                x = d[512 * i:512 * i + 512]
                if cd: assert s.cds.setdefault((fl & 0xFFFF, lba + i), x) == x, f'two versions of sector {lba + i - CD} of medium {fl & 0xFFFF}: the first one stays'
                else: s.mem.setdefault(lba + i, x)
        elif ty == 7:
            n = seq - s.tail & 0xFFFF
            if s.id and fl >> 16 == s.id & 0xFFFF and 0 < n <= s.head - s.tail:
                if s.tail - s.old >= 0x2000: s.old = s.tail - 0x1000
                s.tail += n; s.sent = max(s.sent, s.tail); s.t_wr = time.monotonic()
                for _ in range(n): s.q.popleft()
        elif ty == 0x13:                                                                   # (it does not wait in the queue of the pieces, ku5_net.sv)
            if s.cmd and s.ans is None and seq & 255 == s.cd_no and len(d) == 12:
                if s.deaf: s.deaf -= 1
                else: s.ans = (lba, *struct.unpack('<4BIHH', d)); s.med = s.ans[6]
        elif ty == 0x40: s.state()
        elif ty == 0x42:
            a = lba * 32 % len(s.ram) if s.ram else 0; s.n_look += seq < 0x8000; e = time.monotonic() + s.slow
            while time.monotonic() < e: pass
            s.tx(0x43, 2, seq, lba, s.fl(), bytes(s.ram[a:a + 512]) if s.ram else bytes(512))
        elif ty == 0x12:
            if seq == s.in_no + 1 & 0xFFFF: s.in_no = seq; s.input.append(d)
            s.state()

    def work(s):                                                                           # the queue: up to WINDOW on the way, all of these again without an answer
        now = time.monotonic()
        if s.sent == s.tail: s.t_wr = now
        elif now - s.t_wr > s.AGAIN: s.sent = s.tail; s.t_wr = now
        while s.sent < s.head and s.sent - s.tail < s.WINDOW: l, d = s.q[s.sent - s.tail]; s.tx(3, 2, s.sent, l, s.fl(), d); s.sent += 1

    def poll(s, t=0.0):
        e = time.monotonic() + t
        while True:
            s.work()
            if select.select([s.k], [], [], max(0, min(e - time.monotonic(), 0.004)))[0]:
                for _ in range(1 if s.line else 256):
                    try: d, a = s.k.recvfrom(2048)
                    except BlockingIOError: break
                    if not s.away and R.random() >= s.loss: s.host = a[0], s.host[1]; s.hear(d)           # (the host is whoever sent the last packet; its port is always the same)
            if time.monotonic() >= e: return

    # ---- the PC ----
    def read(s, lba, t=3.0):
        e = time.monotonic() + t; ask = 0; cd = lba >> 27; k, b = ((s.med, lba), (lba >> 7, s.med)) if cd else (lba, lba >> 7); mem = lambda: s.cds if cd else s.mem
        if k not in mem(): s.waits += not cd; s.cd_waits += cd                                 # (without the repeats, which depend on how busy this computer is)
        while k not in mem():
            now = time.monotonic(); assert now < e, f'sector {lba} never came'
            if now >= ask and s.id and not s.used(b): ask = now + s.AGAIN; s.miss += 1; s.rd_no += 1; s.tx(1, 2, s.rd_no, lba, (s.id & 0xFFFF) << 16 | s.med if cd else s.fl())
            s.poll(0 if s.line else 0.0005)                                                # (with a slow line: looks after every piece)
        s.n_rd += 1; return mem()[k]

    def cd(s, *p, t=5.0, work=None):
        """a command to the CD-ROM drive (soc/pc_atapi_cd.sv), repeated every 2 ms until its answer is here: (status, sense key, ASC, ASCQ), data. work(): what the PC does in the meantime"""
        s.cd_no = s.cd_no + 1 & 255; s.ans = None; s.cmd = bytes(p).ljust(12, b'\0') + struct.pack('<HH', 0xFFFE, s.med); e = time.monotonic() + t; again = 0; d = []
        while s.ans is None:
            now = time.monotonic(); assert now < e, f'no answer to the command {bytes(p).hex()}'
            if now >= again: again = now + 0.002; s.tx(0x21, 2, s.cd_no, 0, 0, s.cmd)
            work() if work else s.poll(0.0005)
        s.cmd = None; lba, *q, n, _, _ = s.ans
        if lba & CD: d = [s.read(l, t) for l in range(lba, lba + (n + 511) // 512)]
        return tuple(q), b''.join(d)[:n]

    def write(s, lba, d, t=3.0):
        e = time.monotonic() + t
        while not s.id or s.head - s.tail >= 512 or s.used(lba >> 7): assert time.monotonic() < e, f'sector {lba} cannot be written: {s.head - s.tail} wait'; s.poll(0.0005)
        s.take(lba >> 7); s.mem[lba] = d; s.q.append((lba, d)); s.head += 1; s.n_wr += 1; s.work()

    def drain(s, t=4.0):
        e = time.monotonic() + t
        while s.q: s.poll(0.0005); assert time.monotonic() < e, f'{len(s.q)} writes not confirmed'


def start(img, *a, wait=True, logo=False, program=None, **k):
    p = subprocess.Popen([sys.executable, '-B', program or SERVER, *(['--disk', img] if img else ['--no-disk']), '--bind', '127.0.0.1', '--port', str(P), '--fpga-ip', '127.0.0.1', '--fpga-port', str(P + 1), '--web-port', str(W), '--view-port', str(V), *([] if logo else ['--logo']), *a],
                         **{**dict(stdout=subprocess.DEVNULL, stderr=open(T + '/log', 'a')), **k}); L.append(p); e = time.monotonic() + 15
    while wait and p.poll() is None and time.monotonic() < e:
        try: web('/stat'); break
        except OSError: time.sleep(0.03)
    assert not wait or p.poll() is None, 'the server does not start'; return p


def stop(p, sig=signal.SIGTERM): p.send_signal(sig); p.wait(15); L.remove(p)


def web(path, o=None, **h): return urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{W}{path}', json.dumps(o).encode() if o is not None else None, h), timeout=5).read()


def view(sock, **o): sock.sendto(json.dumps(o).encode(), ('127.0.0.1', V))


def image(name, mb, seed, first=63):
    """a FAT16 disk with a few files (clusters in use), random contents"""
    r = random.Random(seed); n = mb * 2048; f = bytearray(r.randbytes(n * 512)); struct.pack_into('<BBBBBBBBII', f, 446, 0x80, 0, 0, 0, 6, 0, 0, 0, first, n - first); f[510:512] = b'\x55\xaa'; b = first * 512; spc = 4; data = first + 1 + 2 * 64 + 32
    f[b:b + 512] = bytes(512); struct.pack_into('<HBHBHHBH', f, b + 11, 512, spc, 1, 2, 512, 0, 0xF8, 64); f[b + 510:b + 512] = b'\x55\xaa'; c = (n - data) // spc; used = [i % 7 < 3 for i in range(c + 2)]; t = b''.join(struct.pack('<H', 0xFFFF if u else 0) for u in used)[:64 * 512].ljust(64 * 512, b'\0')
    f[b + 512:b + 512 + 64 * 512] = t; f[b + 512 + 64 * 512:b + 512 + 128 * 512] = t; open(name, 'wb').write(f); U = set(range(first, data))
    for i in range(2, c + 2):
        if used[i]: U |= set(range(data + (i - 2) * spc, data + (i - 1) * spc))
    return bytes(f), U


def changed(cow):
    """what is in the file of the changed sectors"""
    d = open(cow, 'rb').read(); return {struct.unpack_from('<I', d, 516 * i)[0]: d[516 * i + 4:516 * i + 516] for i in range(len(d) // 516)}


def meanwhile(F, f, *a, **k):
    """f() while the FPGA goes on"""
    r = []; bad = []
    def g():
        try: r.append(f(*a, **k))
        except Exception as e: bad.append(e)
    t = threading.Thread(target=g, daemon=True); t.start()
    while t.is_alive(): F.poll(0.002)
    if bad: raise bad[0]
    return r[0]


def filled(F, t=30):
    e = time.monotonic() + t
    while not json.loads(meanwhile(F, web, '/state')).get('filled'): F.poll(0.02); assert time.monotonic() < e, 'the image is not sent'
    F.poll(0.1)


def linked(F, t=60):
    """until the server knows the FPGA"""
    e = time.monotonic() + t; v = 0
    while v != 2:
        try: v = json.loads(meanwhile(F, web, '/stat'))['ver']
        except OSError: pass                                                               # (a busy computer)
        F.poll(0.02); assert time.monotonic() < e, 'no link'


# ------------------------------------------------------------------------------------------------------------------------------------------------------ parts
def basic():
    F = Fpga(P); a = T + '/a.img'; img, used = image(a, 24, 1); sec = lambda l: img[512 * l:512 * l + 512]
    p = start(a, '--no-preload', '--ahead', '32')
    for l in [R.randrange(0, 24 * 2048) for _ in range(150)]: assert F.read(l) == sec(l), l
    m = F.waits; l0 = 9000
    for l in range(l0, l0 + 400): assert F.read(l) == sec(l); l % 8 or F.poll(0.0002)       # (the PC takes 190 us for 4 KB, and longer than that to ask for the next ones)
    assert F.waits - m <= 400 // 64 + 3, F.waits - m; print(f'PASS wanted sectors, read-ahead: 400 sectors in turn with {F.waits - m} requests')
    # writes, some twice, some lost on the way; then what is in the file after a kill -9, and that the new program goes on
    truth = {}; F.loss = 0.05
    for i in range(1500):
        l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); truth[l] = d
        if i % 50 == 0: F.drain()
    F.drain(); F.loss = 0; time.sleep(1.2); stop(p, signal.SIGKILL); i0 = F.id
    for i in range(40): l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); truth[l] = d                          # (nobody listens)
    p = start(a, '--no-preload', '--ahead', '0'); F.poll(0.6); assert F.id == i0 and not F.q
    for l, d in truth.items(): assert F.read(l) == d, l
    base = dict(truth); print('PASS writes with lost packets, killed server')
    # clean end and start: same number, the FPGA keeps its sectors, unconfirmed writes arrive
    for i in range(30): l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); base[l] = d
    F.drain(); i0 = F.id; stop(p); assert not F.q
    for i in range(20): l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); base[l] = d
    n = len(F.mem); p = start(a); F.poll(0.4); assert F.id == i0 and len(F.mem) >= n, 'the disk is the same'; F.drain(); print('PASS clean restart: same disk number, writes made meanwhile have arrived')
    # everything in use is sent in advance
    t = time.monotonic(); filled(F); miss = [l for l in used if l not in F.mem]; assert not miss, (len(miss), miss[:5]); bad = [l for l in F.mem if F.mem[l] != base.get(l, sec(l))]; assert not bad, bad[:5]
    print(f'PASS image in advance: {len(F.mem) / 2048:.1f} MB in {time.monotonic() - t:.1f} s ({F.drop} refused)')
    # the FPGA is configured again: empty memory, numbers from 0
    F.reset(); F.poll(0.5); F.write(5000, b'x' * 512); F.drain(); assert F.read(5001) == base.get(5001, sec(5001)); F.poll(0.6); filled(F)
    assert not [l for l in used if l not in F.mem]; base[5000] = b'x' * 512; print('PASS FPGA configured again: writes from number 0, memory filled again')
    # input: keys and mouse in order, nothing lost with 20 % loss
    F.input = []; F.loss = 0.2; web('/type', {'text': 'aB1', 'delay': 0.001}); v = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); X = Y = Z = 0
    for i in range(200):
        x, y, z = R.randrange(-300, 300), R.randrange(-300, 300), R.randrange(-1, 2); X += x; Y += y; Z -= z; view(v, dx=x, dy=y, dz=z, b=i // 20 % 4)
        if i % 5 == 0: F.poll(0.001)
    view(v, k='KeyQ', d=1); view(v, release=1); F.poll(3)
    F.loss = 0; F.poll(0.1); keys = b''.join(d[8:8 + d[6]] for d in F.input); assert keys == bytes.fromhex('1c f0 1c 12 32 f0 32 f0 12 16 f0 16 15 f0 15'), keys.hex(); q = [struct.unpack('<hhbB', d[:6]) for d in F.input if d[5] & 0x80]
    assert (sum(a[0] for a in q), sum(a[1] for a in q), sum(a[2] for a in q)) == (X, Y, Z), 'movement'; b = [a[3] & 7 for a in q]; b = [x for i, x in enumerate(b) if i == 0 or x != b[i - 1]]; assert b == [0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 0] or b == [0, 1, 2, 3, 0, 1, 2, 3, 0, 1], b
    v.settimeout(1); view(v, state=1); st = json.loads(v.recv(2048)); assert st['w'] == 800 and st['v'] == 2 and st['leds'] == 2; print(f'PASS input: {len(keys)} key bytes, {len(q)} mouse packets for 200 events, order and sums right with 20 % loss')
    # another disk
    b2 = T + '/b.img'; img2, _ = image(b2, 16, 2); F.write(700, b'y' * 512); F.drain(); stop(p); base[700] = b'y' * 512; p = start(b2, '--no-preload'); F.poll(0.5); assert not F.q and F.size == 16 * 2048
    for l in [R.randrange(0, 16 * 2048) for _ in range(60)]: assert F.read(l) == img2[512 * l:512 * l + 512]
    stop(p); assert open(b2, 'rb').read() == img2 and open(a, 'rb').read() == img; got = changed(T + '/a.cow'); bad = [l for l in got if got[l] != base[l]]; assert not bad, bad[:5]; F.k.close()
    print('PASS another disk; images untouched, changed sectors in the .cow file')


class Pc:
    """a PC that reads and writes a few sectors here and there and knows what has to be on its disk"""
    def __init__(s, F, img, lo=1000, hi=3000): s.F, s.img, s.new, s.lo, s.hi = F, img, {}, lo, hi

    def write(s, n):
        for _ in range(n): l = R.randrange(s.lo, s.hi); d = R.randbytes(512); s.F.write(l, d); s.new[l] = d

    def right(s, l): return s.new.get(l, s.img[512 * l:512 * l + 512])

    def check(s, n):
        for _ in range(n): l = R.randrange(s.lo, s.hi); assert s.F.read(l) == s.right(l), f'sector {l} is wrong'

    def saved(s, cow, when):
        got = changed(cow) if os.path.exists(cow) else {}; bad = [l for l, d in s.new.items() if got.get(l) != d]; assert not bad, f'{when}: {len(bad)} of {len(s.new)} sectors the PC has written are not in the file: {bad[:4]}'
        bad = [l for l in got if got[l] != s.right(l)]; assert not bad, f'{when}: sectors in the file the PC has not written: {bad[:4]}'


def killed():
    """a confirmed write is in the file, however the server ends; the next one goes on with the same disk, so that nothing the PC has written meanwhile is lost"""
    F = Fpga(P); a = T + '/k.img'; c = Pc(F, image(a, 8, 3)[0]); p = start(a, '--no-preload'); c.write(100); F.drain(); stop(p, signal.SIGKILL); c.saved(T + '/k.cow', 'kill -9 right after the last answer'); i0 = F.id
    c.write(300); p = start(a, '--no-preload'); F.drain(); assert F.id == i0, 'another number: the FPGA has forgotten what the PC had written'; c.check(100); stop(p, signal.SIGKILL); c.saved(T + '/k.cow', 'writes made while nobody listened')
    p = start(a, '--no-preload'); c.write(50); F.drain(); stop(p); c.saved(T + '/k.cow', 'clean end'); p = start(a, '--no-preload'); c.write(5); F.drain(); stop(p, signal.SIGKILL); c.saved(T + '/k.cow', 'killed soon after a clean start'); F.k.close()
    print('PASS killed at any time: everything confirmed is in the file, the rest arrives later, same disk number')


def again():
    """the FPGA is configured again while the server runs on: the numbers of its writes start at 0 (bitstreams before 3390d2a), at the same number as before, or anywhere; those of the input packets at 0"""
    F = Fpga(P); a = T + '/n.img'; c = Pc(F, image(a, 8, 4)[0]); p = start(a, '--no-preload'); F.poll(0.3); v = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    for i in range(12):                                                                    # (still: the first writes come before the first report of the state)
        F.first = 0 if i < 6 else F.tail if i < 9 else None; c.write(1 + i % 3); F.drain(); F.reset(); F.still = i % 6 > 2; c.write(1 + i % 6 // 2); F.drain(); F.still = False; c.saved(T + '/n.cow', f'round {i}: FPGA configured again after {1 + i % 3} writes')
    for i in range(3): view(v, k='KeyA', d=1); view(v, k='KeyA', d=0); F.poll(0.1)
    assert F.in_no >= 3; F.away = True; F.poll(0.1); view(v, k='KeyB', d=1); view(v, k='KeyB', d=0); F.poll(0.1); F.reset(); F.away = False; F.poll(0.6); F.input = []; view(v, k='KeyC', d=1); view(v, k='KeyC', d=0); F.poll(0.5)
    k = b''.join(d[8:8 + d[6]] for d in F.input); assert k == bytes.fromhex('21 f0 21'), f'keys after the FPGA was configured again: {k.hex()}'
    F.input = []; F.away = True; F.poll(0.05); view(v, k='KeyD', d=1); F.poll(0.1); F.in_no += 7; F.away = False; view(v, k='KeyD', d=0); F.poll(0.5); k = b''.join(d[8:8 + d[6]] for d in F.input); assert k == bytes.fromhex('23 f0 23'), f'keys after the numbers were out of step: {k.hex()}'
    stop(p); F.k.close(); v.close(); print('PASS FPGA configured again after the first writes, during input: no write lost, keys go on')


def overtaken():
    """a network that doubles packets and lets one overtake another (not the direct cable: the FPGA sends in order, and a sector it repeats has the numbers of that moment): the late copy of a packet is not taken for a new start of the
    FPGA. A sector written twice keeps the second contents, for each kind of late packet; then every packet comes again, up to 40 ms late, while the PC writes, the server is killed, the FPGA configured again"""
    F = Fpga(P); a = T + '/o.img'; img, _ = image(a, 8, 41); c = Pc(F, img); cow = T + '/o.cow'; p = start(a, '--no-preload'); linked(F); F.poll(0.3); kind = lambda k: [x for x in F.kept if x[4] == k]; wrong = []
    def write(l): d = R.randbytes(512); F.write(l, d); c.new[l] = d; F.drain(); return d
    for what in ('the write', 'a question, then the write', 'the state, then the write', 'an old write, 300 writes later'):
        F.kept = []; l = 5000 + len(wrong) + R.randrange(1000); F.mem.clear(); F.own.clear(); F.read(l ^ 512); F.state(); write(l); old = kind(3)[:1]; first = {'a': kind(1)[:1], 't': kind(0x41)[:1]}; first = first['a'] if 'question' in what else first['t'] if 'state' in what else []
        for i in range(300 if '300' in what else 3): write(l + 1 + i % 7)
        write(l); F.kept = None; F.poll(0.02); F.copy(*first, *old); F.poll(0.1); write(l + 9); F.poll(0.1)
        if changed(cow)[l] != c.new[l]: wrong.append(what)
        c.new[l] = changed(cow)[l]                                                         # (so that the next one is looked at by itself)
    F.kept = []; l = 6500; F.poll(0.02)                                                    # three writes at once, all confirmed, and nothing newer has come since: the late copy names the same first write as all the others
    for x in (l, l + 1, l): d = R.randbytes(512); F.write(x, d); c.new[x] = d
    F.drain(); old = kind(3)[:1]; F.kept = None; F.copy(*old); F.poll(0.1)
    if changed(cow)[l] != c.new[l]: wrong.append('the write, whose number the server still takes for the first one that waits')
    assert not wrong, 'the image has the old contents of a sector again after a late copy of: ' + '; '.join(wrong)
    # everything twice
    Q = []; send = F.k.sendto; n = [0, 0]
    class Net:                                                                             # (the socket of the model: each packet again some time later)
        def sendto(s, d, h): Q.append((time.monotonic() + R.random() ** 3 * 0.04, d, h)); n[0] += 1; return send(d, h)
        def recvfrom(s, k):
            now = time.monotonic()
            for x in [x for x in Q if x[0] <= now]: Q.remove(x); send(*x[1:]); n[1] += 1
            return real.recvfrom(k)
        def __getattr__(s, k): return getattr(real, k)
    real = F.k; F.k = Net(); l0 = 7000
    for r in range(8):
        for i in range(250):
            l = l0 + R.randrange(12); d = R.randbytes(512); F.write(l, d); c.new[l] = d
            if i % 9 == 0: F.drain()
            if i % 5 == 0: q = l0 + 20 + R.randrange(5000); assert F.read(q) == c.right(q), q
        F.drain()
        if r % 3 == 1: stop(p, signal.SIGKILL); p = start(a, '--no-preload')               # (what is late comes to the next server)
        if r % 3 == 2:
            e = time.monotonic() + 0.06
            while time.monotonic() < e: F.poll(0.005)
            F.reset(); F.still = r > 4; write(l0); F.still = False
        c.saved(cow, f'everything twice, round {r}')
    F.poll(0.1); stop(p); c.saved(cow, 'everything twice, at the end'); real.close(); print(f'PASS late copies of packets: {n[1]} of {n[0]} came twice, no sector has old contents again')


def disc(name, n, seed, first=0):
    """an image with n blocks that say whose they are; there is a hole in the file before block first"""
    with open(T + '/' + name, 'wb') as f: f.truncate(n * 2048); f.seek(16 * 2048); f.write((b'\1CD001\1'.ljust(40, b'\0') + b'DISC_%d' % seed).ljust(2048)); f.seek(max(first, 17) * 2048); f.write(blocks(seed, max(first, 17), n - max(first, 17)))
    return T + '/' + name


def blocks(seed, b, n): return b''.join(struct.pack('<II', seed, i) * 256 for i in range(b, b + n))


def ready(F):
    """what the drive says until it is ready, four times at most"""
    L = []
    while len(L) < 4 and (q := F.cd(0)[0])[0]: L.append(q[1:])
    return L


def address():
    """of this computer in its network; without a network 127.0.0.1"""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as k:
        try: k.connect(('10.255.255.255', 9)); return k.getsockname()[0]                   # (nothing is sent)
        except OSError: return '127.0.0.1'


def cdrom():
    """the CD-ROM drive is there or not (--cd); a disc is put in and taken out, by the PC too; its state, the log; what is refused changes nothing; nothing is left over at the end"""
    F = Fpga(P); a = T + '/cd.img'; img, _ = image(a, 8, 21); c = Pc(F, img); A, B = disc('a.iso', 700, 1), disc('b.iso', 900, 2); tmp = T + '/tmp'; os.mkdir(tmp); env = dict(env={**os.environ, 'TMPDIR': tmp}, cwd=T); log = lambda: (time.sleep(0.05), open(T + '/log').read())[1]
    def hand(o=None, **h):
        try: return json.loads(meanwhile(F, web, '/cd', o, **h))
        except urllib.error.HTTPError as e: return e.code
    # no drive: a wanted sector with bit 27 can only be one far behind the end of the disk. The number of the medium in it is not a number of writes
    F.first = 0; p = start(a)
    while not F.id: F.poll(0.001)
    F.med = 500; assert F.read(CD + 9) == bytes(512); F.med = 0; filled(F); assert F.known <= 0, f'a sector with bit 27: pieces say now that they have {F.known} writes more than there are'; assert F.cd_on == 0 and hand() == {'drive': False} and hand({'insert': A}) == 409 and 'cd' not in json.loads(meanwhile(F, web, '/state'))
    c.check(20); c.write(20); F.drain(); stop(p)
    # an empty one
    p = start(a, '--no-preload', '--cd', '-', **env); F.poll(0.4); assert F.cd_on == 1, 'the FPGA is not told that there is a drive'; assert ready(F) == [NONE] * 4; q, d = F.cd(0x12, 0, 0, 0, 36); assert q[0] == 0 and d[8:12] == b'KU5P'; s = hand(); assert s['drive'] and s['disc'] is None and s['tray'] == 'closed' and s['commands'] == 5, s
    # a disc: the PC hears of it, reads it
    s = hand({'insert': A}); assert (s['disc'], s['name'], s['mb'], s['tracks']) == (A, 'DISC_1', 1.4, 1), s; assert ready(F) == [NONE, NEW] and F.cd(0x25)[1] == struct.pack('>II', 699, 2048); data = open(A, 'rb').read(); assert f"[CD] {A} is in the drive: 'DISC_1', 1 MB, 1 track\n" in log()
    for b, n in ((0, 1), (1, 16), (17, 32), (49, 32), (81, 32), (16, 1), (650, 50), (3, 100)): q, d = F.cd(*READ(b, n)); assert q[0] == 0 and d == data[2048 * b:2048 * (b + n)], (b, n, q)
    # out, in and in while the PC is in the middle of a command: the rest of it comes from the disc it has begun with
    assert F.cd(*READ(60, 4))[0][0] == 0; m = F.med; F.cds.clear(); F.own.clear()
    for o in ({'eject': True}, {'insert': B}, {'insert': B}, {'insert': A}, {'insert': B}): hand(o)
    d = b''.join(F.read(CD + 240 + i) for i in range(16)); assert d == data[60 * 2048:64 * 2048], f'the disc was changed in the middle of a command: data of disc {d[0]}'; assert F.med == m; hand({'insert': A}); assert ready(F) == [NONE, NEW]
    assert F.cd(*READ(690, 20))[0] == (2, 5, 0x21, 0); assert json.loads(meanwhile(F, web, '/state'))['cd']['disc'] == A
    # out by hand; by the PC, and in again; locked
    s = hand({'eject': True}); assert s['disc'] is None and s['tray'] == 'open' and f'[CD] the tray is open, {A} is out\n' in log() and ready(F)[0] == OPEN; hand({'insert': B}); assert ready(F) == [NONE, NEW]
    assert F.cd(0x1B, 0, 0, 0, 2)[0][0] == 0; s = hand(); assert s['disc'] is None and s['tray'] == 'open' and f'[CD] the PC has opened the tray, {B} is out\n' in log(); assert F.cd(0x1B, 0, 0, 0, 3)[0][0] == 0 and hand()['disc'] == B and f'[CD] the PC has closed the tray: {B} is in' in log() and ready(F) == [NONE, NEW]
    F.cd(0x1E, 0, 0, 0, 1); assert hand()['locked']; open(T + '/empty.iso', 'wb'); evil = 'http://evil.example'
    # what is refused
    for o in ({'insert': 'b.iso'}, {'insert': T + '/none.iso'}, {'insert': T + '/empty.iso'}, {'insert': 5}, {'eject': False}, {}, [1]): x = hand(o); assert x == 400, (o, x)
    for h in (dict(Origin=evil), dict(Host=f'evil.example:{W}'), dict(Host=f'evil.example:{W}', Origin=f'{evil}:{W}')):
        for o in ({'insert': A}, {'eject': True}, None): x = hand(o, **h); assert x == 403, f'{o} from {h}: {x}'
    me = address()
    if me != '127.0.0.1':
        try: socket.create_connection((me, W), 1).close(); assert False, f'other computers can reach the web port at {me}'
        except OSError: pass
    s = json.loads(meanwhile(F, web, '/cd?eject=1&insert=' + A)); assert s['disc'] == B and ready(F) == [], f'a GET (any page can cause one, with a picture) has changed the disc: {s}'
    # any command gets an answer; a write with bit 27 is confirmed, but goes nowhere
    for _ in range(250):
        q = bytearray(R.randbytes(12)); q[0] = R.choice((0, 1, 3, 0x12, 0x15, 0x1A, 0x1B, 0x1E, 0x25, 0x28, 0x2B, 0x42, 0x43, 0x44, 0x46, 0x4A, 0x51, 0x55, 0x5A, 0xA8, 0xBB, 0xBD, 0xBE, q[0]))
        if q[0] in (0x28, 0xA8, 0xBE): q[2:5] = bytes(3); q[6:10] = bytes((0, 0, 9, 0x10)) if q[0] == 0xBE else bytes((0, 0, 0, 9)) if q[0] == 0xA8 else bytes((0, 0, 9, 0))
        F.cd(*q)
    F.head += 1; F.q.append((CD + 5, b'w' * 512)); F.drain(); assert p.poll() is None and 'Traceback' not in log(), log()[-900:]
    # a folder: an image is made of it, and removed at the end
    if os.path.exists('/usr/bin/hdiutil'):
        os.mkdir(T + '/My Disc'); x = R.randbytes(100000); open(T + '/My Disc/A long name.bin', 'wb').write(x); s = hand({'insert': T + '/My Disc'}); assert s['disc'] == T + '/My Disc' and s['name'] == 'MY_DISC' and os.listdir(tmp), s; ready(F)
        n = int.from_bytes(F.cd(0x25)[1][:4], 'big') + 1; assert x in b''.join(F.cd(*READ(b, min(32, n - b)))[1] for b in range(0, n, 32)), 'the file in the folder is not on the disc'
    stop(p); assert not os.listdir(tmp), f'left over: {os.listdir(tmp)}'; assert CD + 5 not in changed(T + '/cd.cow'); c.saved(T + '/cd.cow', 'at the end')
    # a disc from the beginning; another server while the PC is on: the disc may be another one
    F.reset(); p = start(a, '--no-preload', '--cd', A); F.poll(0.4); assert ready(F) == [], 'the disc was in the drive before the PC was switched on'; assert F.cd(*READ(20, 8))[1] == blocks(1, 20, 8); stop(p, signal.SIGKILL); p = start(a, '--no-preload', '--cd', B); assert ready(F) == [NONE, NEW] and F.cd(*READ(20, 8))[1] == blocks(2, 20, 8); stop(p)
    open(T + '/bad.cue', 'w').write('FILE\nTRACK\n'); p = start(a, '--no-preload', '--cd', T + '/bad.cue'); F.poll(0.3); assert ready(F) == [NONE] * 4 and 'the drive stays empty' in log() and hand({'insert': T + '/bad.cue'}) == 400; c.check(20); stop(p)
    with open(T + '/big.img', 'wb') as f: f.truncate(65 << 30)
    for x in ([a, '--cd', T + '/none.iso'], [T + '/big.img', '--cd', '-']): p = start(*x, wait=False); assert p.wait(5), x; L.remove(p)
    F.k.close(); print('PASS CD-ROM drive: there or not, disc in and out by hand and by the PC, state, log, wrong and foreign requests, 250 random commands, a folder')


class Slot(Fpga):
    """the FPGA with a card in its slot (soc/net/ku5_card.sv): the disk is the card's, a host without a disk does not change that. No writes go to the host"""
    def reset(s): super().reset(); s.id, s.size = 0x20261224, 3670016; s.told = []; s.strange = 0

    def hear(s, d):
        m, ty, sub, seq, lba, fl = H.unpack_from(d)
        if ty == 5: s.told.append((lba, fl)); s.cd_on = sub & 1; return
        s.strange += ty == 7 or ty == 6 and lba < CD; super().hear(d)


def without():
    """--no-disk: the PC has its disk from the card. The server says 0 sectors, number 0, sends no sector of a disk and confirms nothing; keys, mouse, texts, state and CD-ROM drive as always; also when the FPGA has no disk at all.
    A server with a disk says it when the PC runs from the card"""
    A = disc('w.iso', 700, 5); before = set(os.listdir(T))
    for K in (Slot, Fpga):
        F = K(P); p = start(None, '--cd', A, cwd=T); F.poll(0.6); assert p.poll() is None; told = F.told if type(F) is Slot else [(F.size, F.id)]; assert told and set(told) == {(0, 0)} and F.cd_on == 1, told
        F.input = []; meanwhile(F, web, '/type', {'text': 'Hello', 'delay': 0.002}); view(k := socket.socket(socket.AF_INET, socket.SOCK_DGRAM), dx=3, dy=0, b=1); view(k, dx=0, dy=0, b=0); F.poll(0.3); k.close(); assert typed(keys(F)) == ('Hello', set()) and 1 in buttons(F) and buttons(F)[-1] == 0, (typed(keys(F)), buttons(F))
        if type(F) is Slot:                                                                # (without any disk the FPGA does not show the PC a CD-ROM drive either)
            ready(F)
            for b, n in ((20, 8), (400, 32), (690, 10)): q, d = F.cd(*READ(b, n)); assert q[0] == 0 and d == blocks(5, b, n), (b, q)
        assert json.loads(meanwhile(F, web, '/state'))['cd']['disc'] == A; assert meanwhile(F, web, '/disk?lba=0&n=2') == bytes(1024); t = time.monotonic(); stop(p); assert time.monotonic() - t < 3, 'the server waits for writes that never come'
        assert type(F) is Fpga or F.strange == 0, f'{F.strange} packets about a disk'; F.k.close()
    a = T + '/w.img'; image(a, 8, 22); n = os.path.getsize(T + '/log'); F = Slot(P); p = start(a); F.poll(1.5); log = lambda: open(T + '/log').read()[n:]; assert 'from the card' not in log(); F.poll(2.5); assert log().count('The PC runs from the card') == 1; F.poll(1.0); assert log().count('from the card') == 1 and F.told[-1] == (16384, F.told[-1][1]) and F.strange == 0; stop(p); F.k.close()
    for x in ('w.img', 'w.cow', 'w.cow.id', 'ku5.hot'): os.path.exists(T + '/' + x) and os.unlink(T + '/' + x)
    assert set(os.listdir(T)) - before <= {'log'}, set(os.listdir(T)) - before
    for x in ([], ['--disk', A, '--no-disk']): assert subprocess.run([sys.executable, '-B', SERVER, *x], capture_output=True).returncode == 2, x
    print('PASS --no-disk: the disk stays the card\'s; keys, mouse, state, CD-ROM drive')


def discs():
    """the disc is changed while the PC reads, packets get lost, the disk is at work at the same time: each command has the data of one disc, and nothing of a new one comes before the PC has been told"""
    F = Fpga(P); a = T + '/ds.img'; c = Pc(F, image(a, 8, 22)[0]); D = [disc(f'd{i}.iso', 1500, 10 + i) for i in range(4)]; p = start(a, '--no-preload', '--cd', D[0]); F.poll(0.3); end = []; last = [10]; n = collections.Counter(); W_ = []
    def hand():
        r = random.Random(5)
        while not end: time.sleep(0.02 + r.random() * 0.1); i = r.randrange(4); web('/cd', {'insert': D[i]}); last.append(10 + i)
    h = threading.Thread(target=hand, daemon=True); h.start(); at = 17; seen = 10; news = []
    while n['read'] < 400:
        F.loss = 0.1 * (n['read'] > 150); k = R.choice((1, 4, 16, 32)); at = at if at + k < 1500 and R.random() < 0.8 else R.randrange(17, 1400); t = time.monotonic(); q, d = F.cd(*READ(at, k)); W_.append((time.monotonic() - t) / k)
        if q[0]: assert q[1:] in (NONE, NEW), q; news.append(q[1:]); n['told'] += 1
        else:
            who = struct.unpack_from('<I', d)[0]; assert d == blocks(who, at, k), f'blocks {at} to {at + k - 1}: data of several discs'; assert who == seen or news[-2:] == [NONE, NEW], f'disc {who} after disc {seen}, and the PC was not told: {news}'; n['changes'] += who != seen; seen = who; news = []; n['read'] += 1; at += k
        c.write(R.randrange(4)); c.check(R.randrange(2))
    F.loss = 0; end.append(1); meanwhile(F, h.join); ready(F); assert F.cd(*READ(50, 1))[1] == blocks(last[-1], 50, 1), 'the disc put in last is not in the drive'; F.drain(); c.check(100); stop(p); c.saved(T + '/ds.cow', 'at the end'); assert n['changes'] > 5, n; F.k.close(); W_.sort()
    print(f'PASS disc changed {n["changes"]} times during {n["read"]} commands, 10 % lost, the disk at work: {F.cd_waits} waits, {W_[len(W_) // 2] * 1e3:.1f} ms a block')


def answer(F, lba):
    """the PC wants a sector of its disk: ms until it is here by the time stamps of the kernel, so that this program's own slowness does not count; None if it was kept from running while it asked"""
    F.k.setsockopt(socket.SOL_SOCKET, 0x0400 if sys.platform == 'darwin' else 29, 1); F.rd_no += 1; F.miss += 1; t0 = time.time(); F.tx(1, 2, F.rd_no, lba, F.fl()); t1 = time.time(); again = t1 + 0.016; ms = None
    while ms is None:
        now = time.time(); assert now < t1 + 5, f'sector {lba} never came'
        if now > again: F.tx(1, 2, F.rd_no, lba, F.fl()); again += 0.016
        select.select([F.k], [], [], 0.0003)
        for _ in range(256):
            try: d, x, _, _ = F.k.recvmsg(2048, 64)
            except BlockingIOError: break
            F.hear(d)
            if ms is None and d[4] == 6 and int.from_bytes(d[8:12], 'little') == lba & ~1: s, u = struct.unpack('<qi', x[0][2][:12]); ms = (s + u * 1e-6 - t0) * 1e3
    return ms if t1 - t0 < 0.0001 else None


def server(m, a, **k):
    """the server in this program: disk, link with its loop, CD-ROM drive"""
    d = m.Disk(a, os.path.splitext(a)[0] + '.cow'); l = m.Link(d, '127.0.0.1', '127.0.0.1', P, fpga_port=P + 1, **k); l.cd = m.Cdrom(l); m.say = lambda *x: open(T + '/log', 'a').write(' '.join(map(str, x)) + '\n'); t = threading.Thread(target=l.loop, daemon=True); t.start(); return l, t


def displaced():
    """the CD takes places of the disk in the memory of the FPGA, and the other way round: everything comes back right, also what the PC has written; the image goes on being sent, and nothing twice"""
    m = program(); F = Fpga(P); a = T + '/y.img'; zone = 16384 * 128; sec = lambda l: struct.pack('<Q', l * 0x9E3779B97F4A7C15 % 2 ** 64) * 64; A = disc('y.iso', 2400, 3)       # (row 16384 of the disk and row 0 of the CD share a place)
    with open(a, 'wb') as f: f.truncate(1100 << 20); f.seek(zone * 512); f.write(b''.join(sec(l) for l in range(zone, zone + 9600)))
    l, t = server(m, a, preload=False); l.cd.insert(A); F.poll(0.4); truth = {}; assert ready(F) == []
    for i in range(12):
        for _ in range(60): x = zone + R.randrange(9500); d = R.randbytes(512); F.write(x, d); truth[x] = d
        if i % 2: F.drain()
        b = R.randrange(17, 1800); q = [F.cd(*READ(b + 32 * j, 32))[1] for j in range(R.randrange(1, 16))]; assert b''.join(q) == blocks(3, b, 32 * len(q)), 'the CD is wrong'
        for _ in range(40):
            x = zone + R.randrange(9500)
            for y in range(x, x + 8): assert F.read(y) == truth.get(y, sec(y)), f'sector {y} of the disk is wrong after the CD had its place'
    F.drain(); F.poll(0.3); F.cd(*READ(40, 32)); F.poll(0.4); assert l.n_sent == l.n_seen == F.piece, f'{l.n_sent} pieces sent, the FPGA has counted {F.piece}'; k = {F.place(b) for b in F.own.values() if type(b) is tuple}; assert k and not k & set(l.own), 'places of the CD are taken for places of the disk'
    x = [b for b in l.own.values() if b * 64 < len(l.there) and any(l.there[b * 64:b * 64 + 64]) and F.own.get(F.place(b)) != b]; assert not x, f'the server thinks that these 64 KB of the disk are there: {x[:5]}'; assert len(l.there) < l.disk.size // 2 + 200
    l.close(t); l.disk.close(); l.cd.close(); got = changed(T + '/y.cow'); assert all(got[x] == d for x, d in truth.items()); F.k.close()
    F = Fpga(P); a = T + '/yy.img'; img, used = image(a, 30, 23); p = start(a, '--cd', A); n = 0
    while not F.id: F.poll(0.001)
    while len(F.mem) < 0.9 * len(used): b = R.randrange(17, 2300); assert F.cd(*READ(b, 16))[1] == blocks(3, b, 16); n += 1
    filled(F); miss = [x for x in used if x not in F.mem]; assert not miss, f'{len(miss)} of {len(used)} sectors were not sent'; assert F.twice < 100, f'{F.twice} KB of the image were sent twice because of the CD'; stop(p); F.k.close(); print(f'PASS disk and CD take places from each other: all right; image sent beside {n} CD commands, {F.twice} KB twice')


def slow():
    """an image on a disk that sleeps: the disk of the PC and web requests are served meanwhile, the command is carried out once although it is repeated all the time; an image that makes trouble; the end while it is being read"""
    F = Fpga(P); a = T + '/sl.img'; img, _ = image(a, 8, 24); w = T + '/slow.py'; T_ = []; A = disc('s.iso', 900, 4)
    open(w, 'w').write(f'import sys, time; sys.path.insert(0, {os.path.dirname(SERVER)!r}); import ku5_atapi as a, ku5_server as s; r = a.Disc.read\ndef read(*x): time.sleep(0.8); return r(*x)\na.Disc.read = read; s.main()\n')
    def work():
        x = answer(F, R.randrange(16000)); F.mem.clear(); F.own.clear()
        if x is not None: T_.append(x)
    p = start(a, '--no-preload', '--cd', A, program=w); F.poll(1.2); ready(F); F.cds.clear(); assert F.cd(*READ(100, 8), work=work)[1] == blocks(4, 100, 8); stop(p); T_.sort(); n = len(T_)
    assert n > 50 and T_[n // 2] < 1 and T_[n * 99 // 100] < 4 and T_[-1] < 40, f'the disk beside a slow CD: {n} sectors, median {T_[n // 2]:.2f}, 99 % {T_[n * 99 // 100]:.2f}, worst {T_[-1]:.2f} ms'
    F.reset(); m = program(); N = []; wait = [1.3]; K = []; S_ = []; l, t = server(m, a, preload=False); w = m.web(m.Pc(l), W); x = l.cd.insert(A); assert not F.poll(0.4) and ready(F) == []; real = x.read
    def read(b, n): N.append(b); time.sleep(wait[0]); return real(b, n)
    def work():
        s = R.randrange(16000); assert F.read(s) == img[512 * s:512 * s + 512]; K.append(s); F.mem.clear(); F.own.clear()
    def look(): time.sleep(0.4); t0 = time.monotonic(); s = json.loads(web('/state')); S_.append((time.monotonic() - t0, s['cd']['disc']))
    x.read = read; h = threading.Thread(target=look, daemon=True); h.start(); F.deaf = 1; q, d = F.cd(*READ(100, 8), work=work); assert q[0] == 0 and d == blocks(4, 100, 8); F.poll(0.1)
    assert N == [100], f'read {len(N)} times: {N}'; assert len(K) > 20, f'{len(K)} sectors of the disk in 1.3 s'; assert S_ and S_[0][0] < 0.5 and S_[0][1] == x.path, S_
    # an answer gets lost, then the cable is out for more than a second: still the same command, "no disc" is not left out
    y = l.cd.insert(disc('s2.iso', 900, 4)); F.deaf = 1; G = []
    def out():
        F.poll(0.0005)
        if not F.deaf and not G: G.append(1); time.sleep(1.2)
    assert F.cd(0, work=out)[0][1:] == NONE and ready(F) == [NEW], 'a command was carried out twice'; x = y; real = x.read; x.read = read
    N.clear(); wait[0] = 0.25; F.cds.clear(); F.own.clear(); assert F.read(CD + 4 * 400) == blocks(4, 400, 1)[:512]; F.poll(0.8); assert len(N) <= 2, f'a sector wanted from a slow image was read {len(N)} times'
    def broken(b, n): raise ValueError('nobody expects this')
    x.read = broken; assert F.cd(*READ(300, 8))[0] == (2, 4, 0x44, 0); x.read = real; assert ready(F) == [] and F.cd(*READ(300, 8))[1] == blocks(4, 300, 8); x.read = broken; F.own.clear(); F.cds.clear(); assert F.read(CD + 4 * 700) == bytes(512); x.read = real
    x.read = read; wait[0] = 6; F.tx(0x21, 2, F.cd_no + 1, 0, 0, bytes(READ(500, 1)).ljust(12, b'\0') + struct.pack('<HH', 0xFFFE, F.med)); F.poll(0.1); t0 = time.monotonic(); l.close(t); l.disk.close(); l.cd.close(); w.shutdown(); w.server_close(); assert time.monotonic() - t0 < 4, 'the end waits for the image'; F.k.close()
    print(f'PASS slow image: {n} sectors of the disk in the meantime, median {T_[n // 2]:.2f} ms, 99 % {T_[n * 99 // 100]:.2f} ms, worst {T_[-1]:.2f} ms; each command carried out once, any error answered')


def two():
    """two servers with the same .cow file: the second one waits for the end of the first"""
    F = Fpga(P); a = T + '/t.img'; c = Pc(F, image(a, 8, 5)[0], 1000, 1012); p = start(a, '--no-preload'); c.write(20); F.drain(); i0 = F.id           # (sectors written twice: at its end a server writes the file anew then)
    q = start(a, '--no-preload', '--port', str(P + 5), '--fpga-port', str(P + 6), '--web-port', str(P + 7), '--view-port', str(P + 8), wait=False); e = time.monotonic() + 1.5
    while time.monotonic() < e and q.poll() is None: F.poll(0.02)
    stop(q); c.write(20); F.drain(); stop(p, signal.SIGKILL); c.saved(T + '/t.cow', 'a second server with the same file came and went')
    p = start(a, '--no-preload'); c.write(5); F.drain(); q = start(a, '--no-preload', wait=False); F.poll(0.7); c.write(5); F.drain(); stop(p); c.write(5); F.drain(10); assert F.id == i0; stop(q, signal.SIGKILL); c.saved(T + '/t.cow', 'the second server went on after the end of the first')
    F.k.close(); print('PASS two servers with one .cow file: one after the other')


def rivals():
    """a second server for the same FPGA with another image does not start: both would tell the FPGA their disk four times a second, and each time it forgets everything"""
    F = Fpga(P); a, b = T + '/v.img', T + '/w.img'; c = Pc(F, image(a, 8, 5)[0]); image(b, 8, 6); p = start(a, '--no-preload'); c.write(5); F.drain(); ids = {F.id}; e = time.monotonic() + 1.5
    q = start(b, '--no-preload', '--bind', '0.0.0.0', '--web-port', str(P + 7), '--view-port', str(P + 8), '--wait', '0.3', wait=False)
    while time.monotonic() < e: F.poll(0.02); ids.add(F.id)
    assert len(ids) == 1 and q.poll() not in (None, 0), f'two servers at one FPGA: numbers of the disk {[f"{i:x}" for i in ids]}'; L.remove(q); c.write(5); F.drain(); c.check(50)
    q = start(b, '--no-preload', '--port', str(P + 5), '--fpga-port', str(P + 1), '--wait', '0.3', wait=False); e = time.monotonic() + 1.5                    # (the port of its web page is taken: it must not have said anything to the FPGA before it notices)
    while time.monotonic() < e: F.poll(0.02); ids.add(F.id)
    assert len(ids) == 1 and q.poll() not in (None, 0), f'the port of the web page is taken: numbers of the disk {[f"{i:x}" for i in ids]}'; L.remove(q)
    stop(p); c.saved(T + '/v.cow', 'at the end'); F.k.close(); print('PASS a second server for the same FPGA does not start')


def full():
    """no room for the changed sectors (here: a limit for the size of files): the server goes on answering, confirms nothing it could not save, and nothing is lost"""
    import resource
    F = Fpga(P); a = T + '/f.img'; c = Pc(F, image(a, 8, 7)[0], 1000, 1500); room = lambda n: dict(preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (516 * n + 200,) * 2))
    for end, sig in ((500, signal.SIGKILL), (1000, signal.SIGTERM)):
        p = start(a, '--no-preload', **room(end - 400)); n = 0
        try: c.write(500); F.drain(1.5)
        except AssertionError: n = len(F.q)
        assert p.poll() is None, 'the server has ended'; assert n >= 400, f'{n} writes wait: at least {400 - n} were confirmed without being in the file'; c.check(50); stop(p, sig); p = start(a, '--no-preload'); F.drain(); stop(p, signal.SIGKILL); c.saved(T + '/f.cow', 'after there was room again')
    p = start(a, '--no-preload', **room(len(c.new) // 2)); i0 = F.id; F.poll(0.3); stop(p); assert not os.path.exists(T + '/f.cow.tmp') and 'f.cow.tmp: File too large' in open(T + '/log').read(); p = start(a, '--no-preload'); F.poll(0.3); assert F.id == i0; c.check(50); stop(p); c.saved(T + '/f.cow', 'no room at the end, where every sector is written once'); F.k.close()
    print('PASS no room on the disk: reads go on, writes wait and arrive later')


def stopped():
    """the end of the server (SIGTERM) while the PC writes all the time"""
    F = Fpga(P); a = T + '/s.img'; c = Pc(F, image(a, 8, 8)[0], 1000, 9000)
    for i in range(5):
        p = start(a, '--no-preload'); c.write(700); p.send_signal(signal.SIGTERM); e = time.monotonic() + 15
        while p.poll() is None:
            assert time.monotonic() < e, 'the server does not end'
            if F.head - F.tail < 500: c.write(1)
            F.poll(0.0005)
        L.remove(p); got = changed(T + '/s.cow'); q = {l for l, _ in F.q}; bad = [l for l, d in c.new.items() if l not in q and got.get(l) != d]; assert not bad, f'round {i}: {len(bad)} confirmed sectors are not in the file'
    p = start(a, '--no-preload'); F.drain(); stop(p); c.saved(T + '/s.cow', 'at the end'); F.k.close(); print(f'PASS server ended {i + 1} times while the PC was writing ({F.n_wr} writes)')


def torn():
    """what a power failure of this computer leaves: zeros at the end of the .cow file (they would be the partition table), a record cut off; a packet that is too short; an image that somebody has changed after the .cow file was made"""
    F = Fpga(P); a = T + '/z.img'; w = T + '/z.cow'; img, _ = image(a, 8, 9); c = Pc(F, img, 0, 3000); p = start(a, '--no-preload'); c.write(200); F.drain(); i0 = F.id; stop(p, signal.SIGKILL)
    if os.path.exists(w + '.id') and 'boot' in (o := json.load(open(w + '.id'))): json.dump({**o, 'boot': 'the one before'}, open(w + '.id', 'w'))
    with open(w, 'ab') as f: f.write(bytes(516 * 3) + b'\1\2\3\4' + bytes(100))
    F.reset(); p = start(a, '--no-preload'); F.poll(0.3); assert F.id != i0, 'after a power failure the last writes may be missing: the FPGA has to forget its sectors'; assert F.read(0) == c.right(0), 'the partition table is gone'; c.check(100)
    F.head += 1; F.sent += 1; F.q.append((2000, b'short')); F.tx(3, 2, F.sent - 1, 2000, F.fl(), b'short'); F.poll(0.005); F.q[-1] = (2000, b's' * 512); c.new[2000] = F.mem[2000] = b's' * 512; c.write(20); F.drain(); stop(p, signal.SIGKILL); c.saved(w, 'after a short packet')
    os.utime(a, ns=(1, 10 ** 18)); p = start(a, '--no-preload', wait=False); e = time.monotonic() + 3
    while p.poll() is None and time.monotonic() < e: F.poll(0.02)
    assert p.poll() not in (None, 0), 'an image that was changed after its .cow file was made is used with it'; L.remove(p); p = start(a, '--no-preload', '--keep-cow'); F.reset(); F.poll(0.3); c.check(100); stop(p); c.saved(w, 'at the end'); F.k.close()
    print('PASS zeros and half a record at the end of the .cow file, a short packet, a changed image')


def ends():
    """the last sector of an image with an odd number of sectors, sectors behind the end of the disk (the controller does not look): they have to be answered, the PC hangs otherwise"""
    F = Fpga(P); a = T + '/e.img'; img, _ = image(a, 4, 10); n = 4 * 2048 + 1; img += R.randbytes(512); open(a, 'wb').write(img); p = start(a, '--no-preload'); F.poll(0.3); assert F.size == n
    for l in (n - 1, n - 2, n, n + 1, n + 7, n + 200, 0xFFFFFFF, 5): d = F.read(l, 1.0); assert d == img[512 * l:512 * l + 512].ljust(512, b'\0'), f'sector {l} of {n}'
    d = R.randbytes(512); F.write(n - 1, d); F.write(n + 5, d); F.drain(); F.mem = {}; F.own = {}; assert F.read(n - 1) == d; stop(p); assert changed(T + '/e.cow') == {n - 1: d}, 'a sector behind the end is in the file'; F.k.close()
    print('PASS last sector of an odd number, sectors behind the end of the disk')


def runs():
    """files whose clusters begin at an odd sector: all of them is sent in advance; also a disk without a partition table"""
    for i, first in enumerate((62, 63)):
        F = Fpga(P); a = T + f'/r{i}.img'; img, used = image(a, 8, 11, first); p = start(a); F.poll(0.2); filled(F); miss = [l for l in used if l not in F.mem]; assert not miss, f'partition at {first}: {len(miss)} of {len(used)} sectors in use were not sent: {miss[:5]}'; stop(p); F.k.close()
    F = Fpga(P); a = T + '/r.img'; img = bytearray(R.randbytes(4 << 20)); img[446:510] = bytes(64); img[510:512] = b'\x55\xaa'; open(a, 'wb').write(img); p = start(a); F.poll(0.2); filled(F); assert len(F.mem) == 8192, f'no partitions: {len(F.mem)} of 8192 sectors sent'; stop(p); F.k.close()
    print('PASS image in advance: clusters at odd sectors, no partition table')


def holes():
    """what gets lost on the way while the image is sent is sent again; the server notices when the FPGA lacks something it should have"""
    F = Fpga(P); a = T + '/h.img'; img, used = image(a, 30, 12); lack = lambda: [l for l in used if l not in F.mem]
    p = start(a)
    while len(F.mem) < 3000: F.poll(0.005)
    n = len(F.mem); F.away = True; F.poll(0.7); F.away = False; filled(F); m = lack(); assert n < len(used), n; assert not m, f'the cable was out for 0.7 s: {len(m)} of {len(used)} sectors were never sent'; stop(p)
    F.reset(); F.loss = 0.02; p = start(a); F.poll(0.3); filled(F); F.loss = 0; m = lack(); assert not m, f'2 % lost: {len(m)} of {len(used)} sectors were never sent'
    F.poll(0.3); n = F.piece; F.poll(0.5); assert F.piece == n, 'it goes on sending'
    for l in range(20000, 21000): F.mem.pop(l, None)
    n = F.waits
    for l in range(20000, 21000): assert F.read(l) == img[512 * l:512 * l + 512]; l % 8 or F.poll(0.0002)
    assert F.waits - n <= 1000 // 64 + 4, f'500 KB the FPGA has lost, read in turn: {F.waits - n} waits'; stop(p); F.k.close(); print(f'PASS nothing is missing after a loss: cable out, 2 % lost; 500 KB forgotten: {F.waits - n} waits')


def program(name='srv'):
    """the server as a module"""
    import importlib.util
    s = importlib.util.spec_from_file_location(name, SERVER); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); return m


class Flaky:
    """a network port with a full queue, or without an address, whenever bad() says so"""
    def __init__(s, k): s.k, s.bad, s.t = k, lambda: 0, 0.0
    def sendto(s, d, a):
        e = s.bad()
        if e: raise OSError(e, os.strerror(e))
        return s.k.sendto(d, a)
    def recvfrom(s, n): r = s.k.recvfrom(n); s.t = time.monotonic(); return r
    def __getattr__(s, n): return getattr(s.k, n)


def queue():
    """ENOBUFS (the queue of the network port is full because of the image that is being sent) and no address: what the PC waits for is tried again at once, nothing of the image is left out"""
    import errno
    m = program(); F = Fpga(P); a = T + '/q.img'; img, used = image(a, 24, 13); d = m.Disk(a); l = m.Link(d, '127.0.0.1', '127.0.0.1', P, fpga_port=P + 1, preload=False); l.k = Flaky(l.k); t = threading.Thread(target=l.loop, daemon=True); t.start(); F.poll(0.4)
    l.k.bad = lambda: errno.ENOBUFS if time.monotonic() - l.k.t < 0.001 else 0; W = []
    for i in range(40): s = R.randrange(0, 24 * 2048) & ~127; t0 = time.monotonic(); assert F.read(s) == img[512 * s:512 * s + 512]; W.append(time.monotonic() - t0); F.poll(0.004)
    W.sort(); assert W[20] < 0.009, f'queue full for a millisecond after each question: the answer takes {W[20] * 1e3:.1f} ms'
    l.cd = m.Cdrom(l); l.cd.insert(disc('q.iso', 700, 6)); F.poll(0.3); assert ready(F) == []; V_ = []
    for i in range(40): b = R.randrange(17, 660); t0 = time.monotonic(); assert F.cd(*READ(b, 32))[1] == blocks(6, b, 32); V_.append(time.monotonic() - t0)
    V_.sort(); assert V_[20] < 0.03, f'64 KB of the CD take {V_[20] * 1e3:.0f} ms'
    l.k.bad = lambda: errno.EADDRNOTAVAIL if time.monotonic() % 0.1 > 0.05 else 0; l.preload = True; e = time.monotonic() + 30
    while not l.done: F.poll(0.01); assert time.monotonic() < e
    l.k.bad = lambda: 0; F.poll(0.2); miss = [x for x in used if x not in F.mem]; assert not miss, f'address of the port gone now and then: {len(miss)} of {len(used)} sectors were never sent'
    l.run = False; t.join(5); l.k.close(); l.cd.close(); F.k.close(); print(f'PASS queue of the network port full: answer after {W[20] * 1e3:.1f} ms; address gone while the image is sent: nothing left out')


def numbers():
    """the FPGA has been running for long and the server is started again: its pieces are taken (not as older than a write), the numbers of the writes go over 65535"""
    F = Fpga(P); a = T + '/m.img'; img, used = image(a, 16, 14); c = Pc(F, img); p = start(a, '--no-preload'); F.poll(0.3); stop(p)
    for n in (20000, 65300):
        F.head = F.tail = F.sent = n; F.old = n - 5000; F.mem = {}; F.own = {}; F.drop = 0; p = start(a); F.poll(0.2); filled(F); miss = [l for l in used if l not in F.mem]; assert not miss, f'after {n} writes and a restart of the server {len(miss)} of {len(used)} sectors are not there, {F.drop} pieces refused'
        F.known = -9; F.mem = {}; F.own = {}; c.write(700); c.check(100); assert F.known <= 0, f'pieces say they have {F.known} writes more than the PC has made'; F.drain(); stop(p, signal.SIGKILL); c.saved(T + '/m.cow', f'writes {n} to {F.head}')
    F.k.close(); print('PASS server started again after 20000 writes, numbers of the writes over 65535')


def late():
    """how long the PC waits for a sector while the image is sent: with a table of 24 MB (FAT32, nearly empty) in it, with web requests"""
    import array
    a = T + '/l.img'; n = 9 << 20; half = 6 << 20; fs = 47000; t = array.array('I', bytes(fs * 512)); m = bytearray(512); b = bytearray(512); F = Fpga(P)
    for i in range(len(t) // 200): t[i] = 0x0FFFFFFF
    struct.pack_into('<BBBBBBBBII', m, 446, 0x80, 0, 0, 0, 12, 0, 0, 0, 63, half - 63); struct.pack_into('<BBBBBBBBII', m, 462, 0, 0, 0, 0, 0x83, 0, 0, 0, half, n - half); struct.pack_into('<HBHBHHBHHHII', b, 11, 512, 1, 32, 2, 0, 0, 0xF8, 0, 63, 255, 63, half - 63); struct.pack_into('<I', b, 36, fs); m[510:] = b[510:] = b'\x55\xaa'
    with open(a, 'wb') as f: f.truncate(n * 512); f.write(m); f.seek(63 * 512); f.write(b); f.seek(95 * 512); f.write(t.tobytes())
    p = start(a); W = []; stop_ = []
    while not F.id: F.poll(0.001)
    def load():
        while not stop_:
            try: web('/disk?lba=1000000&n=16384'); web('/stat'); time.sleep(0.02)
            except OSError: pass
    h = threading.Thread(target=load, daemon=True); h.start(); e = time.monotonic() + 60
    while len(W) < 500:
        assert time.monotonic() < e and p.poll() is None, f'{len(W)} answers in 60 s'
        F.poll(R.random() * 0.006); want = R.randrange(half, n) & ~127
        if want in F.mem: continue
        x = answer(F, want)
        if x is not None: W.append(x)
    B = []
    for _ in range(40):                                                                    # the place of the sector is taken by something else, and it is wanted again
        want = R.randrange(half, n) & ~127; answer(F, want); F.poll(0.001); F.mem.clear(); F.own.clear(); x = answer(F, want)
        if x is not None: B.append(x)
    B.sort(); assert B[len(B) // 2] < 4, f'the same sector wanted again at once: {B[len(B) // 2]:.1f} ms'
    stop_.append(1); h.join(6); stop(p); F.k.close(); W.sort(); m = len(W); assert W[m // 2] < 1 and W[m * 99 // 100] < 4 and W[-1] < 40, f'median {W[m // 2]:.2f}, 99 % {W[m * 99 // 100]:.2f}, worst {W[-1]:.2f} ms'
    print(f'PASS answer for a wanted sector while the image is sent: median {W[m // 2]:.2f} ms, 99 % {W[m * 99 // 100]:.2f} ms, worst {W[-1]:.2f} ms ({F.piece >> 10} MB beside it)')


class World:
    """clock, network and FPGA for ku5_look.py, in a time of their own: what a busy computer does in between makes no difference. The FPGA has one queue of 16 packets (what comes when it is full is lost) and needs <each> seconds
    for an answer, the way takes <way> in each direction, <loss> of the packets get lost, a question needs <cost> to be sent"""
    def __init__(s, way=150e-6, each=5e-6, loss=0.0, cost=4e-6): s.way, s.each, s.loss, s.cost = way, each, loss, cost; s.t = s.busy = 0.0; s.q = collections.deque(); s.come = collections.deque(); s.asked = s.full = s.most = 0; s.dead = False; s.ctl = object(); s.v = 0; s.notes = b''; s.m = Shared(4096 + 512 * 512); s.m.world = s
    def monotonic(s): s.t += 1e-7; return s.t
    def sleep(s, d): s.t += d

    def select(s, r, w, x, wait):
        assert wait >= 0; e = s.t + wait; s.serve()
        if s.notes: return [s], [], []
        if s.come and s.come[0][0] <= e: s.t = max(s.t, s.come[0][0]); return [s], [], []
        s.t = e; return [], [], []

    def sendto(s, d, to):
        assert d[:6] == b'KU5P\x42\0' and len(d) == 16; s.t += s.cost; s.asked += 1; a = s.t + s.way
        if s.dead or R.random() < s.loss: return
        while s.q and s.q[0] <= a: s.q.popleft()
        s.most = max(s.most, len(s.q) + 1)
        if len(s.q) == 16: s.full += 1; return
        s.busy = max(s.busy, a) + s.each; s.q.append(s.busy)
        if R.random() >= s.loss: s.come.append((s.busy + s.way, d[6:12], s.v))

    def serve(s):
        """what the loop of the server does with an answer when it comes, see Look.put there"""
        while s.come and s.come[0][0] <= s.t:
            _, k, v = s.come.popleft(); l = int.from_bytes(k[2:], 'little')
            if k[:2] == s.m[:2]: i = 4096 + 512 * (l >> 4 & 511); s.m[i:i + 512] = struct.pack('<II', l, v) * 64; s.notes += k

    def recv(s, n):
        s.serve(); r, s.notes = s.notes, b''
        if not r: raise BlockingIOError
        return r


class Shared(bytearray):
    """the memory both programs have. Before the number of the part changes, the server has taken what came until then"""
    def __setitem__(s, k, v):
        if k == slice(None, 2): s.world.serve()
        super().__setitem__(k, v)


def asking():
    """ku5_look.py: which questions it asks and when. Fast, with loss, with an FPGA that is slow, with answers that need seconds, without any answer; no old answer for a new one; the queue of the FPGA always has room for what the PC waits for"""
    import importlib.util
    s = importlib.util.spec_from_file_location('ku5_look', os.path.dirname(os.path.abspath(SERVER)) + '/ku5_look.py'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
    def run(mb, **k):
        """so many MB: virtual seconds, questions for a piece, most packets in the queue"""
        w = World(**k); m.time = m.select = w; r = m.Reader(w.ctl, w.m, w); r.k = w; n = int(mb * 2048); t = w.t
        for a in range(0, n, m.N):
            assert r.part(a, min(m.N, n - a), None), f'no answer: {k}'; j = min(m.N, n - a); assert w.m[4096:4096 + 512 * j] == b''.join(struct.pack('<II', 16 * (a + i), 0) * 64 for i in range(j)), f'wrong contents at {a}: {k}'
        assert not w.full, f'{w.full} packets lost in the full queue: {k}'; return w.t - t, w.asked / n, w.most
    A = run(16); assert A[0] < 0.9 and A[1] == 1, A                                         # (the cable as it is, 0.3 ms there and back: 128 MB in less than 7 s)
    B = [run(4, cost=7e-7, way=w, each=e) for w in (1e-5, 5e-5, 150e-6) for e in (5e-6, 8e-6)]; assert max(b[2] for b in B) <= 12 and all(b[1] == 1 for b in B), B        # (a short way, a slower FPGA, questions as close as the cable allows: room is left)
    C = run(4, loss=0.05); assert C[1] < 1.6 and C[0] < 4, C
    D = run(1, each=2e-3); assert D[1] < 1.2 and D[0] < 5, D
    E = run(0.5, way=1.0); assert E[1] < 3 and E[0] < 300, E                                # (the computer has no time for the server: 2 s for an answer)
    G = run(0.5, way=1.0, loss=0.02); assert G[1] < 3 and G[0] < 400, G
    w = World(way=4e-3); m.time = m.select = w; r = m.Reader(w.ctl, w.m, w); r.k = w                                                       # the same lines again and again, from memory that changes, and answers that come twice
    for w.v in range(1, 200): r.rto = 0.005; assert r.part(0, 3, None); v = [struct.unpack_from('<I', w.m, 4100 + 512 * i)[0] for i in range(3)]; assert v == [w.v] * 3, f'an old answer was taken: {v}, now it is {w.v}'; w.t += 6e-3
    w = World(); w.dead = True; m.time = m.select = w; r = m.Reader(w.ctl, w.m, w); r.k = w; assert not r.part(0, 100, None) and 5 < w.t < 9 and w.asked < 200, (w.t, w.asked)
    w.dead = False; t = w.t; assert r.part(0, 100, None) and w.t - t < 5, w.t - t           # (and here it is again)
    print(f'PASS questions of ku5_look.py: 128 MB in {A[0] * 8:.1f} s, at most {max(b[2] for b in [A] + B)} of 16 places in the queue; 5 % loss: {C[1]:.2f} questions for a piece, {4 / C[0]:.0f} MB/s; 2 ms for each answer: {D[1]:.2f}; 2 s for an answer: {E[1]:.2f}')


def looks():
    """GET /look, the memory of the FPGA for other programs: whole, with lost packets, from an FPGA that is slow for once, while the image is sent, wrong questions, no answer, a client that goes away; it asks from the address of the server; the program that does it
    ends with the server however that ends, and is started again; how long the PC waits for a sector meanwhile"""
    program().prompt(); F = Fpga(P); a = T + '/u.img'; img, used = image(a, 24, 31); F.ram = R.randbytes(4 << 20); url = lambda q: urllib.request.urlopen(f'http://127.0.0.1:{W}/look?{q}', timeout=120).read(); g = lambda q: meanwhile(F, url, q)
    def code(q):
        try: g(q); return 200
        except urllib.error.HTTPError as e: return e.code
    def helper(): r = subprocess.run(['pgrep', '-P', str(p.pid)], capture_output=True, text=True).stdout.split(); assert len(r) == 1, r; return int(r[0])
    def lives(h): return subprocess.run(['ps', '-o', 'stat=', '-p', str(h)], capture_output=True, text=True).stdout.strip()[:1] not in ('', 'Z')
    me = address(); F.host = me, P; p = start(a, '--no-preload', '--bind', me); linked(F); assert g('line=64&n=30') == F.ram[2048:2048 + 30 * 512] and F.host[0] == me, 'the questions do not come from the address of the server'; stop(p)
    F.reset(); F.host = '127.0.0.1', P; p = start(a, '--no-preload'); linked(F)
    t0 = time.monotonic(); assert g('line=0&n=8192') == F.ram, 'memory'; t0 = time.monotonic() - t0; n0 = F.n_look; F.loss = 0.05; F.n_look = 0; assert g('line=0x10000&n=2048') == F.ram[2 << 20:3 << 20], 'memory with loss'; F.loss = 0; n1 = F.n_look
    assert g('line=131056&n=1') == F.ram[-512:] and g('line=65408&n=20') == F.ram[65408 * 32:65408 * 32 + 20 * 512]                                # (the last one; across the end of a part)
    F.slow = 0.002; F.n_look = 0; assert g('line=0&n=256') == F.ram[:1 << 17] and F.n_look < 3 * 256, F.n_look; F.slow = 0
    b = [code(q) for q in ('line=1&n=1', 'line=0&n=0', 'n=1', 'line=x', 'line=0&n=4194305', 'line=0x3fffff0&n=2', 'line=-16&n=1')]; assert b == [400] * 7, b
    F.away = True; assert code('line=0&n=4') == 504; F.away = False; F.poll(0.3); assert g('line=16&n=3') == F.ram[512:2048]
    k = socket.create_connection(('127.0.0.1', W), 5); k.sendall(b'GET /look?line=0&n=20000 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n'); F.poll(0.3); k.close(); F.poll(0.3); assert g('line=16&n=3') == F.ram[512:2048], 'after a client that went away'
    r = meanwhile(F, raw, b'GET /look?line=0&n=5 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nGET /look?line=32&n=2 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n'); x = r.split(b'\r\n\r\n', 1)[1]; assert x[:2560] == F.ram[:2560] and x[2560:].split(b'\r\n\r\n', 1)[1] == F.ram[1024:2048], 'two requests on one connection'
    h = helper(); os.kill(h, signal.SIGKILL); F.poll(0.2); assert g('line=0&n=9') == F.ram[:4608] and helper() != h, 'started again'
    # the end, and the beginning: the image is sent at the same time
    h = helper(); stop(p, signal.SIGKILL); e = time.monotonic() + 5
    while lives(h): time.sleep(0.05); assert time.monotonic() < e, 'the program goes on without the server'
    F.reset(); p = start(a); linked(F); assert g('line=0&n=8192') == F.ram, 'while the image is sent'; h = helper(); filled(F); miss = [l for l in used if l not in F.mem]; assert not miss, f'{len(miss)} of {len(used)} sectors were not sent'
    stop(p); assert not lives(h)
    # how long the PC waits for a sector beside it
    p = start(a, '--no-preload'); linked(F)
    W_ = [[], []]; end = []
    for busy in (0, 1):
        def load():
            while not end:
                try: url('line=0&n=8192')
                except OSError: pass
        th = threading.Thread(target=load, daemon=True); end.clear(); busy and th.start(); e = time.monotonic() + 120; F.n_look = 0
        while len(W_[busy]) < 300:
            assert time.monotonic() < e and p.poll() is None; F.poll(R.random() * 0.004); l = R.randrange(24 * 2048); F.mem.clear(); F.own.clear(); x = answer(F, l); assert F.mem[l] == img[512 * l:512 * l + 512]
            if x is not None: W_[busy].append(x)
        end.append(1)
        while th.is_alive(): F.poll(0.005)
        W_[busy].sort()
    A, B = W_; assert B[150] < 1 and B[297] < 4 and B[-1] < 40, f'the disk beside /look: median {B[150]:.2f}, 99 % {B[297]:.2f}, worst {B[-1]:.2f} ms; without it {A[150]:.2f}, {A[297]:.2f}, {A[-1]:.2f}'; n2 = F.n_look
    stop(p); F.k.close(); print(f'PASS memory over HTTP: 4 MB in {t0:.2f} s with {n0} questions, 1 MB with 5 % loss with {n1}; answer for a sector meanwhile ({n2} looks): median {B[150]:.2f} ms, 99 % {B[297]:.2f}, worst {B[-1]:.2f} (without: {A[150]:.2f}, {A[297]:.2f}, {A[-1]:.2f})')


def aside():
    """things that take long or go wrong beside the disk: a terminal that has been stopped (nobody reads what the server prints), a .hot file with half a number, one that cannot be written"""
    F = Fpga(P); a = T + '/o.img'; c = Pc(F, image(a, 64, 15)[0], 0, 64 * 2048 - 8); open(T + '/o.hot', 'wb').write(bytes(4 * 100 + 3)); r, w = os.pipe(); p = start(a, '--no-preload', '--ahead', '0', '--hot', T + '/o.hot', stdout=w, stderr=w); F.poll(0.3)
    for i in range(3000): F.tx(0x20, 32, 0, 0, 0, b'x' * 32); i % 50 or F.poll(0.001)
    c.check(50); c.write(50); F.drain(); os.unlink(T + '/o.hot'); os.mkdir(T + '/o.hot.tmp')
    for l in range(0, 5000 * 8, 8): F.read(l)
    c.check(20); assert p.poll() is None; os.close(r); os.close(w); F.tx(0x20, 3, 0, 0, 0, b'end'); c.check(20); stop(p); c.saved(T + '/o.cow', 'at the end'); F.k.close(); print('PASS a stopped terminal, a closed one, a .hot file with half a number, one that cannot be written')


def keys(F): return b''.join(d[8:8 + d[6]] for d in F.input)


def typed(b):
    """the text of a stream of key codes, as a PC with a US keyboard reads it; and the keys that are down at its end"""
    sys.path.insert(0, os.path.dirname(SERVER)); from ku5_keys import CHARS, KEYS
    C = {(KEYS[k], s): c for c, (k, s) in reversed(CHARS.items())}; t = ''; down = set(); i = 0
    while i < len(b):
        e = b[i] == 0xE0; i += e; u = b[i] == 0xF0; i += u; k = (0xE0, b[i]) if e else (b[i],); i += 1; (down.discard if u else down.add)(k)
        if not u and k not in ((0x12,), (0x59,)): t += C.get((k, (0x12,) in down or (0x59,) in down), '?')
    return t, down


def buttons(F): return [struct.unpack('<hhbB', d[:6])[3] & 7 for d in F.input if d[5] & 0x80]


def sticks():
    """keys and buttons go up when the program that holds them ends, when a request is wrong, when the server ends; two texts at once stay two texts; no datagram can stop the server"""
    F = Fpga(P); a = T + '/i.img'; image(a, 8, 16); p = start(a, '--no-preload'); F.poll(0.4); new = lambda: socket.socket(socket.AF_INET, socket.SOCK_DGRAM); v = new(); u = new()
    for m in (b'{"x":1,"y":1,"b":"1x"}', b'{"dx":1e999}', b'{"dx":1,"dy":1,"b":[]}', b'[' * 4000, b'"k"', b'[1]', b'7', b'\xff\xfe', b'{"k":["a"],"d":1}', b'{"x":NaN,"y":1e999,"b":0}', b'{"dx":1e300,"dy":-1e300,"b":0}'): v.sendto(m, ('127.0.0.1', V))
    F.poll(0.6); F.input = []; view(v, k='KeyA', d=1); view(v, k='KeyA', d=0); F.poll(0.4); assert p.poll() is None and typed(keys(F)) == ('a', set()), f'after wrong datagrams: {keys(F).hex()}'
    F.input = []; v.settimeout(3)          # as KU5View does it: it asks for the state all the time, and somebody types slowly (the first question together with a key ended the thread until 27 December 2026)
    for c in 'abc':
        view(v, state=1); F.poll(0.1); assert json.loads(v.recvfrom(4096)[0])['v'] == 2; view(v, k='Key' + c.upper(), d=1); view(v, k='Key' + c.upper(), d=0); F.poll(0.7)
    assert typed(keys(F)) == ('abc', set()), f'keys between questions for the state: {typed(keys(F))}'
    F.input = []; view(v, k='ShiftLeft', d=1); view(v, k='KeyW', d=1); view(v, dx=1, dy=0, b=1); F.poll(2.0); assert len(typed(keys(F))[1]) == 2 and buttons(F)[-1] == 1, 'a program that lives and holds keys was disturbed'
    v.close(); F.poll(1.5); assert not typed(keys(F))[1] and buttons(F)[-1] == 0, f'the program that held them has ended: {typed(keys(F))[1]} still down, buttons {buttons(F)[-1]}'
    F.input = []
    for o in ({'text': 'A', 'delay': -1}, {'text': 'B', 'delay': 'x'}):
        try: meanwhile(F, web, '/type', o)
        except Exception: pass
    F.poll(0.3); assert not typed(keys(F))[1], f'a text with a wrong delay leaves keys down: {typed(keys(F))}'
    F.input = []; A, B = 'Hello World ' * 3, '{["|"]} ' * 4; h = [threading.Thread(target=web, args=('/type', {'text': t, 'delay': 0.002})) for t in (A, B)]; [x.start() for x in h]
    while any(x.is_alive() for x in h): F.poll(0.005)
    F.poll(0.2); t = typed(keys(F))[0]; assert t in (A + B, B + A), f'two texts at once: {t!r}'
    F.input = []; x = threading.excepthook; threading.excepthook = lambda *a: 0; h = threading.Thread(target=lambda: web('/type', {'text': 'ABCDEFGH' * 40, 'delay': 0.01}), daemon=True); h.start(); view(u, dx=0, dy=0, b=2); F.poll(0.4); p.send_signal(signal.SIGTERM); e = time.monotonic() + 10
    while p.poll() is None and time.monotonic() < e: F.poll(0.005)
    assert p.poll() is not None; L.remove(p); F.poll(0.1); assert len(typed(keys(F))[0]) > 3 and not typed(keys(F))[1] and buttons(F)[-1] == 0, f'the server has ended while a text was typed: {typed(keys(F))[1]} still down, buttons {buttons(F)[-1]}'
    h.join(5); threading.excepthook = x; F.k.close(); u.close(); print('PASS no key and no button sticks: program ended, wrong requests, end of the server; two texts at once')


def raw(m):
    """a request as it is, and everything that comes back until the server closes the connection or says nothing for half a second"""
    k = socket.create_connection(('127.0.0.1', W), 2); k.settimeout(0.5); k.sendall(m); r = b''
    try:
        while True:
            d = k.recv(65536); r += d
            if not d: break
    except OSError: pass
    k.close(); return r


def strangers():
    """a page of another site in the user's browser can neither type into the PC nor read its disk; programs and the page of the server itself can; wrong requests get an answer"""
    F = Fpga(P); a = T + '/x.img'; img, _ = image(a, 8, 17); p = start(a, '--no-preload'); F.poll(0.4); evil = 'http://evil.example'
    def code(path, o=None, **h):
        try: meanwhile(F, web, path, o, **{k.replace('_', '-'): v for k, v in h.items()}); return 200
        except urllib.error.HTTPError as e: return e.code
    t = {'text': 'a', 'delay': 0.001}; F.input = []
    for h in (dict(Origin=evil), dict(Origin='null'), dict(Origin=f'http://127.0.0.1:{W + 1}'), dict(Host=f'evil.example:{W}'), dict(Host=f'evil.example:{W}', Origin=f'http://evil.example:{W}')): c = code('/type', t, **h); assert c == 403, f'{h}: {c}'
    for path in ('/disk?lba=0&n=1', '/look?line=0&n=1', '/', '/state', '/screenshot.png'): c = code(path, Host=f'evil.example:{W}'); assert c == 403, f'{path} for another name of this computer: {c}'
    b = b'POST /type HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 12\r\n\r\n{"text":"b"}'; r = meanwhile(F, raw, f'POST /type HTTP/1.1\r\nHost: 127.0.0.1:{W}\r\nOrigin: {evil}\r\nContent-Length: {len(b)}\r\n\r\n'.encode() + b); assert r.count(b'HTTP/1.1') == 1, 'a request inside of the refused one was carried out'
    F.poll(0.3); assert not F.input, f'another site has typed: {typed(keys(F))}'
    for h in ({}, dict(Origin=f'http://127.0.0.1:{W}'), dict(Host=f'localhost:{W}', Origin=f'http://localhost:{W}')): c = code('/type', t, **h); assert c == 200, f'{h}: {c}'
    r = meanwhile(F, raw, b'POST /type HTTP/1.0\r\nContent-Type: application/json\r\nContent-Length: 12\r\n\r\n{"text":"c"}'); assert r[9:12] == b'200', r; F.poll(0.3); assert typed(keys(F)) == ('aaac', set())          # (the last one as the older KU5View sends it)
    assert meanwhile(F, web, '/disk?lba=100&n=20') == img[51200:61440]
    for path, o in (('/move', {}), ('/move', {'x': 'a', 'y': 1}), ('/type', [1]), ('/type', {'text': 'a', 'delay': 'b'}), ('/hid', {'t': 'm', 'dx': 'q'}), ('/disk', None), ('/disk?lba=-8&n=1', None), ('/disk?lba=x&n=1', None), ('/mouse', {'dx': 1e999})): c = code(path, o); assert c == 400 or path == '/mouse', f'{path} {o}: {c}'
    for m in (b'POST /type HTTP/1.1\r\nContent-Length: x\r\n\r\n', b'POST /type HTTP/1.1\r\nContent-Length: -1\r\n\r\n', b'POST /type HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n'): r = meanwhile(F, raw, m); assert r[9:12] == b'400', (m, r[:40])
    stop(p); F.k.close(); print('PASS requests of other sites are refused, programs and the own page are served, wrong requests answered')


def page():
    """the script of the web page, in node with stand-ins for the browser's parts: one request after the other also when the answers come late, movement added up, everything released when the pointer is given back"""
    node = shutil.which('node')
    if not node: print('(no node: the script of the page is not tested)'); return
    m = program(); s = m.PAGE[m.PAGE.index('<script>') + 8:m.PAGE.index('</script>')]; js = '''
const L = [], W = []; let now = 0, most = 0; const el = {requestPointerLock() { document.pointerLockElement = el; document.onpointerlockchange?.() }}, H = {};
globalThis.document = {getElementById: () => el, pointerLockElement: null, addEventListener: (t, f) => H[t] = f}; globalThis.window = {}; Object.defineProperty(globalThis, 'navigator', {value: {sendBeacon: (u, b) => L.push('beacon ' + b)}});
globalThis.setInterval = () => 0; globalThis.fetch = (u, o) => { now++; most = Math.max(most, now); const e = JSON.parse(o.body); return new Promise(r => setTimeout(() => { now--; L.push(e); r() }, W.length % 2 ? 1 : 6, W.push(0))) };
SCRIPT
const key = (t, c) => H[t]({code: c, preventDefault() {}}), wait = ms => new Promise(r => setTimeout(r, ms));
(async () => { key('keydown', 'KeyX'); el.onclick(); key('keydown', 'KeyA'); key('keyup', 'KeyA'); for (let i = 0; i < 9; i++) document.onmousemove({movementX: 3, movementY: 2}); document.onwheel({deltaY: -120}); document.onmousedown({button: 2}); key('keydown', 'KeyW'); await wait(80);
document.pointerLockElement = null; document.onpointerlockchange?.(); key('keyup', 'KeyW'); document.onmouseup({button: 2}); await wait(30); window.onpagehide?.(); el.onclick(); key('keydown', 'KeyS'); await wait(20); window.onpagehide?.(); console.log(JSON.stringify({L, most})) })()'''.replace('SCRIPT', s)
    r = subprocess.run([node, '-'], input=js, capture_output=True, text=True, timeout=20); assert r.returncode == 0, r.stderr; r = json.loads(r.stdout); k = lambda c, d: {'t': 'k', 'c': c, 'd': d}; mv = lambda x, y, z, b: {'t': 'm', 'dx': x, 'dy': y, 'dz': z, 'b': b}
    want = [k('KeyA', 1), k('KeyA', 0), mv(27, -18, 0, 0), mv(0, 0, 1, 0), mv(0, 0, 0, 2), k('KeyW', 1), {'t': 'r'}, k('KeyS', 1), 'beacon {"t":"r"}']; assert r['L'] == want and r['most'] == 1, r; print('PASS script of the web page: in order, one request at a time, released with the pointer')


def owner():
    """whose packets, whose files: a sector sent by somebody else in the network, MSDOS.SYS changed once and not at every start, a .cow file of another image, given as the image, full of old records; nohup"""
    F = Fpga(P); a = T + '/j.img'; w = T + '/j.cow'; img = bytearray(image(a, 16, 20)[0]); data = 63 + 1 + 128 + 32; text = b'[Paths]\r\nWinDir=C:\\WINDOWS\r\n[Options]\r\nBootMenu=1\r\nAutoScan=1\r\n;\r\n;' + b'x' * 600; img[512 * (data - 32):512 * data] = b'WIN98      \x08'.ljust(32, b'\0') + b'MSDOS   SYS'.ljust(26, b'\0') + struct.pack('<HI', 2, len(text)) + bytes(31 * 512 + 448); img[512 * data:512 * data + 512] = text[:512]
    open(a, 'wb').write(img); c = Pc(F, bytes(img), 5000, 5100); boot = lambda **k: start(a, '--no-preload', logo=True, **k); p = boot(preexec_fn=lambda: signal.signal(signal.SIGHUP, signal.SIG_IGN)); F.poll(0.4); d = F.read(data)
    assert d == text[:512].replace(b'BootMenu=1', b'BootMenu=0').replace(b'AutoScan=1', b'AutoScan=0').replace(b'\r\n;\r\n', b'\r\nLogo=0\r\nBootDelay=0\r\n;\r\n')[:512], d; me = address()
    k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); k.bind((me, 0)); k.sendto(H.pack(M, 3, 0, 0, 0, 0) + bytes(512), ('127.0.0.1', P)); F.poll(0.2); F.mem.pop(0, None); assert F.read(0) == c.right(0), f'a packet from {me} has overwritten the partition table'; k.close()
    p.send_signal(signal.SIGHUP); F.poll(0.3); assert p.poll() is None, 'nohup'; stop(p, signal.SIGKILL); n = os.path.getsize(w); p = boot(); F.poll(0.3); stop(p, signal.SIGKILL); assert os.path.getsize(w) == n, 'the same MSDOS.SYS is written again at every start'; i0 = F.id
    c.write(3); open(w, 'ab').write(b''.join(struct.pack('<I', 5200 + i % 10) + struct.pack('<Q', i) * 64 for i in range(60000))); p = boot(); F.drain(); c.write(3); F.drain(); assert os.path.getsize(w) < 100 * 516 and F.id == i0; assert F.read(5203) == struct.pack('<Q', 59993) * 64; stop(p); got = changed(w); assert all(got[l] == d for l, d in c.new.items())
    b = T + '/j.raw'; open(b, 'wb').write(img[:8 << 20])
    for x in ([b], [w, '--cow', w]): p = start(*x, wait=False); e = p.wait(5); assert e, f'{x} is served'; L.remove(p)
    assert changed(w) == got; F.k.close(); print('PASS packets of others, MSDOS.SYS, a .cow file of another image or given as the image or full of old records, nohup')


class Old(Fpga):
    """an FPGA with the old link (soc/net/udp_disk_hid_client.sv, bitstreams up to s29): 4 KB at a time, one sector at a time, key and mouse bytes into queues of 32 + 64 bytes that nobody guards; a byte needs 0.9 ms"""
    def reset(s): s.mem = {}; s.size = 0; s.seq = 0; s.want = None; s.part = {}; s.ok = False; s.b = {0x10: b'', 0x11: b''}; s.n = {0x10: 0.0, 0x11: 0.0}; s.t = {0x10: 0.0, 0x11: 0.0}; s.full = 0; s.ids = set()

    def work(s): pass

    def hear(s, d):
        m, ty, sub, seq, lba, fl = H.unpack_from(d); d = d[16:]; s.ids.add(ty)
        if ty == 5: s.size = lba
        elif ty == 2 and (seq, lba) == s.want and len(d) == 1024: s.part[sub] = d
        elif ty == 4 and (seq, lba) == s.want: s.ok = True
        elif ty in s.b: now = time.monotonic(); s.n[ty] = max(0.0, s.n[ty] - (now - s.t[ty]) / 0.0009) + sub; s.t[ty] = now; s.b[ty] += d[:sub]; s.full += s.n[ty] > 63

    def read(s, lba):
        s.seq += 1; s.want = (s.seq & 0xFFFF, lba); s.part = {}; e = time.monotonic() + 3; again = 0
        while len(s.part) < 4:
            now = time.monotonic(); assert now < e, f'sector {lba} never came'
            if now >= again: again = now + 0.025; s.tx(1, 0, s.seq, lba, 0)
            s.poll(0.0005)
        return b''.join(s.part[i] for i in range(4))[512 * (lba & 7):][:512]

    def write(s, lba, d):
        s.seq += 1; s.want = (s.seq & 0xFFFF, lba); s.ok = False; e = time.monotonic() + 3; again = 0
        while not s.ok:
            now = time.monotonic(); assert now < e, f'sector {lba}: the write was never confirmed'
            if now >= again: again = now + 0.025; s.tx(3, 0, s.seq, lba, 0, d)
            s.poll(0.0005)


def older():
    """bitstreams with version 1 of the link: disk, kill -9, places for the pointer as the window sends them, without overrunning the queues of the FPGA"""
    F = Old(P); a = T + '/1.img'; img, _ = image(a, 8, 19); c = Pc(F, img); p = start(a); F.poll(0.3); F.loss = 0.03; c.check(60); c.write(150); c.check(60); F.loss = 0; stop(p, signal.SIGKILL); c.saved(T + '/1.cow', 'kill -9 with the old link'); p = start(a, '--cd', '-'); F.poll(0.3); c.check(40); v = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    assert json.loads(meanwhile(F, web, '/stat'))['ver'] == 1; F.b[0x11] = b''; F.full = 0; meanwhile(F, web, '/click', {'x': 700, 'y': 500}); view(v, x=100, y=100, b=0); view(v, k='KeyA', d=1); view(v, k='KeyA', d=0); F.poll(0.8); meanwhile(F, web, '/type', {'text': 'The quick brown fox', 'delay': 0.001}); F.poll(1.0)
    q = [F.b[0x11][i:i + 3] for i in range(0, len(F.b[0x11]), 3)]; x, y = 400, 300; down = []
    for b in q:
        x = max(0, min(799, x + b[1] - (b[0] << 4 & 256))); y = max(0, min(599, y - b[2] + (b[0] << 3 & 256)))
        if b[0] & 7 and not (down and down[-1][2]): down.append((x, y, 1))
        elif not b[0] & 7 and down: down[-1] = down[-1][:2] + (0,)
    assert not F.full, f'the queues for key and mouse bytes were overrun {F.full} times'; assert down == [(700, 500, 0)] and (x, y) == (100, 100), (down, x, y); assert typed(F.b[0x10]) == ('aThe quick brown fox', set()), typed(F.b[0x10]); assert not F.ids - {2, 4, 5, 0x40, 0x10, 0x11}, F.ids
    stop(p); F.k.close(); v.close(); print(f'PASS old link (version 1): disk, killed server, {len(q)} mouse reports and {len(F.b[0x10])} key bytes without overrunning its queues')


def pointer():
    """places and movement: the pointer is brought to the corner again when it is not known where it is; the wheel; sums"""
    F = Fpga(P); a = T + '/w.img'; image(a, 8, 18); p = start(a, '--no-preload'); F.poll(0.4); v = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); ev = lambda: [struct.unpack('<hhbB', d[:6]) for d in F.input if d[5] & 0x80]
    def at():                                                                              # where the pointer of a PC is that begins in the middle of 800 x 600
        x, y = at.p
        for dx, dy, _, _ in ev(): x, y = max(0, min(799, x + dx)), max(0, min(599, y - dy))
        return x, y
    at.p = 400, 300; F.input = []; meanwhile(F, web, '/move', {'x': 100, 'y': 200}); F.poll(0.1); assert at() == (100, 200), at(); assert max(abs(v) for e in ev() for v in e[:2]) <= 40, 'the way to the corner has steps of that size, too'; n = len(ev()); meanwhile(F, web, '/move', {'x': 110, 'y': 190}); F.poll(0.1); assert at() == (110, 190) and len(ev()) == n + 1
    for path, o in (('/hid', {'t': 'm', 'dx': 50, 'dy': 20}), ('/mouse', {'dx': 30, 'dy': -10})): meanwhile(F, web, path, o); meanwhile(F, web, '/move', {'x': 300, 'y': 310}); F.poll(0.1); assert at() == (300, 310), f'after {path} the pointer goes to {at()}, not to (300, 310)'
    F.input = []; at.p = 5, 5; F.mouse_on = False; F.poll(0.6); F.mouse_on = True; F.poll(0.6); at.p = 400, 300; meanwhile(F, web, '/move', {'x': 20, 'y': 30}); F.poll(0.1); assert at() == (20, 30), f'after a restart of Windows the pointer goes to {at()}, not to (20, 30)'
    # a long way is made of steps no larger than those of a hand, on a straight line, no faster than one step in 5 ms; the button only at the end of it; keys do not wait for it
    n = len(ev()); T0 = time.monotonic(); meanwhile(F, web, '/move', {'x': 780, 'y': 510}); dt = time.monotonic() - T0; F.poll(0.1); q = ev()[n:]; x = y = 0; assert at() == (780, 510), at()
    for dx, dy, _, _ in q: x += dx; y -= dy; assert max(abs(dx), abs(dy)) <= 40 and abs(y - x * 480 / 760) < 4, (dx, dy, x, y)
    assert len(q) >= 19 and 0.08 < dt < 0.6, (len(q), dt); n = len(F.input); meanwhile(F, web, '/click', {'x': 10, 'y': 20}); F.poll(0.1); x, y = 780, 510
    for d in F.input[n:]:
        dx, dy, _, f = struct.unpack('<hhbB', d[:6]); x += dx; y -= dy; assert not f & 7 or (x, y) == (10, 20), f'the button goes down at {x}, {y}'
    assert [e[3] & 7 for e in ev()][-2:] == [1, 0]; n = len(F.input); view(v, x=790, y=20, b=0); time.sleep(0.02); view(v, k='KeyQ', d=1); view(v, k='KeyQ', d=0); F.poll(0.6); k = [i for i, d in enumerate(F.input[n:]) if d[6]]; assert k and k[0] < len(F.input) - n - 5, (k, len(F.input) - n)
    F.input = []; view(v, dx=0, dy=0, dz=1, b=0); F.poll(0.1); meanwhile(F, web, '/hid', {'t': 'm', 'dz': 1, 'b': 0}); F.poll(0.1); assert [e[2] for e in ev()] == [-1, -1], f'wheel away from the user: {ev()} (-1: the IntelliMouse says so for up)'
    F.input = []; X = 0
    for i in range(300): d = R.randrange(-9000, 9000); X += d; view(v, dx=d, dy=-d, b=0)
    F.poll(1); assert (sum(e[0] for e in ev()), sum(e[1] for e in ev())) == (X, -X); F.input = []; view(v, x=5, y=6, b=1); view(v, x=7, y=6, b=0); F.poll(0.6); b = [e[3] & 7 for e in ev()]; assert b[-1] == 0 and 1 in b
    stop(p); F.k.close(); v.close(); print('PASS places, movement and wheel of the mouse')


def chaos():
    """a disk of 2 GB, where the ends share places in the FPGA's memory; the PC reads and writes at both ends while everything happens in any order: kill -9, end and start of the server, the FPGA configured again, lost packets,
    the cable out, a second server, another disc in the CD-ROM drive (its blocks share these places, too), another server in the middle of a CD command. Every sector read is compared, and at the end the files.
    KU5_CHAOS=<seed>:<events> for other runs"""
    seed, events = map(int, os.environ.get('KU5_CHAOS', '1:26').split(':')); Z = 3 << 17; E = [disc(f'e{i}.iso', Z + 1500, 30 + i, Z) for i in (0, 1)]; cur = 0; C = random.Random(seed); F = Fpga(P); a = T + '/c.img'; far = 28672 * 128; n = 4 << 20; zone = 6000; sec = lambda l: struct.pack('<Q', l * 0x9E3779B97F4A7C15 % 2 ** 64) * 64; m = bytearray(sec(0))
    struct.pack_into('<BBBBBBBBII', m, 446, 0x80, 0, 0, 0, 0x83, 0, 0, 0, 1, zone); struct.pack_into('<BBBBBBBBII', m, 462, 0, 0, 0, 0, 0x83, 0, 0, 0, far, zone); m[478:510] = bytes(32); m[510:] = b'\x55\xaa'; truth = {0: [bytes(m)]}; base = {}; count = collections.Counter()
    with open(a, 'wb') as f:
        f.truncate(n * 512); f.write(m); f.write(b''.join(sec(l) for l in range(1, zone))); f.seek(far * 512); f.write(b''.join(sec(l) for l in range(far, far + zone)))
    def right(l): return truth.get(l) or [sec(l)]                                          # what a sector may be (truth), what it may be at the host without the writes in the queue (base)
    def pick(): return C.choice((0, far)) + (C.randrange(zone - 70) if C.random() < 0.5 else C.randrange(300))
    def confirm():                                                                         # what has left the queue is confirmed
        while len(sent) > len(F.q): l, d = sent.popleft(); base[l] = [d]
    def read(l):
        d = F.read(l, 6); confirm(); assert d in right(l), f'sector {l} is wrong ({"not what the PC has written" if l in truth else "not from the image"}) after {last}'; truth[l] = [d]
        if all(x != l for x, _ in F.q): base[l] = [d]
    def write(l): d = C.randbytes(512); F.write(l, d, 6); sent.append((l, d)); confirm(); truth[l] = [d]
    def cdread():
        b = Z + C.randrange(1400); k = C.choice((1, 2, 16, 32)); count['read from the disc'] += 1
        for _ in range(4):
            q, d = F.cd(*READ(b, k), t=8); confirm()
            if not q[0]: assert cur is not None and d == blocks(30 + cur, b, k), f'blocks {b} to {b + k - 1} of the CD are wrong after {last}'; return
            assert q[1:] in (NONE, NEW, OPEN), q
        assert cur is None, f'the drive is not ready after {last}'
    def inside(): return '--cd', '-' if cur is None else E[cur]
    def work(k):
        for _ in range(k):
            if C.random() < 0.2: cdread(); continue
            l = pick(); w = C.random() < 0.45
            for i in range(C.choice((1, 1, 2, 8, 40))): write(l + i) if w else read(l + i); count['written' if w else 'read'] += 1
    def alone(k):                                                                          # nobody serves the disk: only what goes without
        for _ in range(k):
            l = pick()
            if F.id and len(F.q) < 500 and not F.used(l >> 7): write(l); count['written alone'] += 1
    sent = collections.deque(); last = []; p = start(a, *inside()); work(20)
    for _ in range(events):
        e = C.choice(('kill', 'kill', 'term', 'term', 'conf', 'conf', 'loss', 'away', 'second', 'both', 'disc', 'disc', 'middle')); last = last[-3:] + [e]; count[e] += 1
        if e == 'disc': cur = C.choice((0, 1, 1, None)); meanwhile(F, web, '/cd', dict(eject=True) if cur is None else dict(insert=E[cur]))
        if e == 'middle':                                                                  # (the new server knows nothing of the command, or gets a question for a sector of it first)
            t = C.random() * 0.01
            def swap(): nonlocal p; time.sleep(t); p.kill(); p.wait(); L.remove(p); p = start(a, *inside())
            h = threading.Thread(target=swap); h.start()
            while h.is_alive(): cdread()
        if e in ('kill', 'both'): p.kill(); p.wait(); L.remove(p); alone(C.randrange(30))
        if e == 'term':
            p.send_signal(signal.SIGTERM); t = time.monotonic() + 15
            while p.poll() is None: alone(C.randrange(3)); F.poll(0.001); confirm(); assert time.monotonic() < t
            L.remove(p); alone(C.randrange(30))
        if e in ('conf', 'both'):                                                          # what was still in the queue may be on the disk or not
            confirm()
            for l in {l for l, _ in F.q}: base[l] = truth[l] = base.get(l, [bytes(m) if l == 0 else sec(l)]) + [d for x, d in F.q if x == l]
            sent.clear(); F.first = C.choice((None, None, 0, F.tail, F.head)); F.reset(); F.still = C.random() < 0.3
        if e in ('kill', 'term', 'both'): p = start(a, *inside(), *C.choice(((), ('--no-preload',), ('--ahead', '0'))))
        if e == 'loss': F.loss = 0.08; work(4); F.loss = 0
        if e == 'away': F.away = True; F.poll(C.random() * 0.2); F.away = False
        if e == 'second': q = start(a, '--port', str(P + 5), '--web-port', str(P + 6), '--view-port', str(P + 7), wait=False); work(3); stop(q, signal.SIGKILL)
        work(C.randrange(3, 14)); F.still = False; bad = [l for l, d in F.mem.items() if (l in truth or l < zone or 0 <= l - far < zone) and d not in right(l)]; assert not bad, f'in the memory of the FPGA after {last}: {bad[:5]}'
    F.drain(10); confirm(); stop(p); got = changed(T + '/c.cow'); f = open(a, 'rb')
    for l in truth: f.seek(512 * l); d = got.get(l) or f.read(512); assert d in truth[l], f'sector {l} in the files is wrong at the end ({last})'
    f.close(); F.k.close(); print('PASS everything in any order: ' + ', '.join(f'{v} {k}' for k, v in sorted(count.items())))


class Slow(Exception): pass


def onward():
    """how many pieces are sent for one that is read: what else runs on this computer can only make it more, so three attempts with a new server each, and the limits hold for the best; wrong data are wrong at once"""
    for k in range(3):
        try: return onward1()
        except Slow as e: print(f'     attempt {k + 1}: {e}')
    raise AssertionError('three times too many pieces')


def onward1():
    """a PC that reads one sector after the other faster than the line brings them (found on the board: 3 MB/s in the first 40 s after a start, 95 % of the pieces were copies): nothing that is on its way is sent again, the PC
    waits for the line only; two such files at once; a piece that got lost on the way is there again long before the FPGA repeats its question"""
    a = T + '/on.img'; img, _ = image(a, 48, 5); sec = lambda l: img[512 * l:512 * l + 512]; F = Fpga(P); p = start(a, '--no-preload'); linked(F); F.poll(0.3); F.line = 60e-6
    def go(starts, n):
        c, t = F.piece, time.monotonic()
        for l in range(n):
            for b in starts: assert F.read(b + l) == sec(b + l), b + l
        t = time.monotonic() - t; F.poll(0.2); return (F.piece - c) * 2 / (n * len(starts)), t
    def check(x, lim, what):
        if x[0] >= lim: stop(p); F.k.close(); os.path.exists(T + '/on.cow') and os.remove(T + '/on.cow'); raise Slow(f'{what}: {x[0]:.2f} pieces sent for each one that was read')
    A = go([4096], 8192); check(A, 1.4, 'one file')                                     # (and up to 1 MB more behind the end)
    B = go([20480, 40961], 6144); check(B, 1.6, 'two files')
    m = F.miss; F.loss = 0.02; C = min(go([60000 + 8192 * i], 4096) for i in range(3)); F.loss = 0.0; check(C, 2.4, '2 % loss')      # (the best of three: it depends on how exactly the computer keeps short times; 2.2 to 2.7 with one and the same program)
    print(f'PASS reading on and on over a slow line: {A[0]:.2f} pieces sent for each one read, {4 / A[1]:.1f} of {1e-3 / F.line:.1f} MB/s; two files {B[0]:.2f}; 2 % loss {C[0]:.2f}, {2 / C[1]:.1f} MB/s'); stop(p)


PARTS = [basic, cdrom, without, discs, displaced, slow, killed, again, overtaken, two, rivals, full, stopped, torn, ends, runs, holes, queue, numbers, late, onward, asking, looks, aside, sticks, strangers, page, pointer, owner, older, chaos]


def together():
    """all parts, four at a time (KU5_JOBS), each in a process of its own (2 minutes one after the other); those that measure times alone at the end"""
    from concurrent.futures import ThreadPoolExecutor
    run = lambda f: subprocess.run([sys.executable, '-B', os.path.abspath(__file__), f.__name__], capture_output=True, text=True); bad = 0
    with ThreadPoolExecutor(int(os.environ.get('KU5_JOBS', 4))) as x: L = [(f, x.submit(run, f)) for f in PARTS if f not in (late, looks)]; L = [(f, r.result()) for f, r in L]
    for f, r in L + [(f, run(f)) for f in (late, looks)]:
        o = r.stdout.strip().split('\n'); print('\n'.join(l for l in o if l != 'test_ku5_server: PASS'), flush=True); bad += r.returncode != 0
        if r.returncode: print(f'FAILED: {f.__name__}\n' + r.stderr[-3000:], flush=True)
    return bad


if __name__ == '__main__':
    if not sys.argv[1:]:
        shutil.rmtree(T); bad = together(); print(f'test_ku5_server: {"PASS" if not bad else f"FAILED ({bad})"}'); sys.exit(bad != 0)
    try:
        for f in PARTS:
            if f.__name__ in sys.argv[1:]: R.seed(7); f()
        print('test_ku5_server: PASS')
    except BaseException:
        try: print(web('/state'))
        except Exception as e: print(e)
        print(open(T + '/log').read()[-1500:] if os.path.exists(T + '/log') else ''); raise
    finally:
        for p in L: p.kill()
        shutil.rmtree(T)
