#!/usr/bin/env python3
"""
ku5_card.py: the microSD card in the slot of the FPGA board, over the network cable of the PC. Needs the bitstream "card tool" (fpga/build_ku5_card.tcl) in the
FPGA; the server of the PC (ku5_server.py) must not run. This program never opens a disk of this computer: it knows image files and the slot of the board.

  python3 tools/ku5_card.py info                  what is in the slot: name, size, speed class. Reads only
  python3 tools/ku5_card.py speed [--mb 64]       reading speed at 25 and 50 MHz, and for which times of sampling the card is read without errors. Reads only
  python3 tools/ku5_card.py list                  the disks on a card made by mkcard.py. Reads only
  python3 tools/ku5_card.py read SECTOR COUNT FILE                               Reads only
  python3 tools/ku5_card.py verify card.img       compares the card with the file, byte by byte. Reads only
  python3 tools/ku5_card.py write card.img        ERASES the part of the card the file needs, writes it, compares. Everything that was there is lost
  python3 tools/ku5_card.py erase                 ERASES the whole card

  --ip 10.10.23.246   --speed 25|50 (default: 50 if the card can do it)   --tap N (time of sampling)   --no-verify   --yes (no question before a card with contents is erased)
"""
import argparse, os, random, select, socket, struct, sys, time

HDR = struct.Struct('<4sBBHII'); MAGIC = b'KU5C'; PORT = 8650
STATE, WRITE, REQUEST, READ, LIMIT = 0x51, 0x52, 0x53, 0x54, 0x55
RING = 512                                                                                 # blocks
SLOW, MHZ25, MHZ50 = 0, 1, 2
NONE, R48, R136, R3 = 0, 1, 2, 3
WHAT = {1: 'a block from the card had a wrong CRC', 2: 'the card sent no data in time', 3: 'the card did not say whether it took a block', 4: 'the card got a block with a wrong CRC', 5: 'the card could not write a block', 6: 'the card stayed busy'}
CHUNK = 4 << 20                                                                            # bytes for one command


class CardError(Exception): pass


class Gone(CardError):
    """no answer from the card"""


class Early(CardError):
    """not a word can be read at 50 MHz with this sampling time"""


def bits(b, hi, lo):
    """bits hi .. lo of a register, the first byte is the highest"""
    return int.from_bytes(b, 'big') >> lo & (1 << hi - lo + 1) - 1


class Board:
    """packets to the FPGA and back (soc/cardtool/card_net.sv); slow: factor for all patience (the simulation is slower than the board)"""
    def __init__(s, ip='10.10.23.246', port=PORT, slow=1.0):
        s.k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        for o in (socket.SO_RCVBUF, socket.SO_SNDBUF): s.k.setsockopt(socket.SOL_SOCKET, o, 4 << 20)
        s.k.connect((ip, port)); s.k.setblocking(False); s.slow = slow; s.seq = int.from_bytes(os.urandom(2), 'little'); s.ip = ip; s.again = 0; s.st = {}; s.t_wait = 0.03 * slow; s.pat = 1.0        # (pat: factor for the patience of the FPGA)

    def close(s): s.k.close()

    def put(s, d):
        while True:
            try: return s.k.send(d)
            except BlockingIOError: select.select([], [s.k], [], 0.01)
            except ConnectionRefusedError: raise CardError(f'nobody at {s.ip}')
            except OSError as e:
                if e.errno != 55: raise CardError(f'{s.ip}: {e.strerror}')                 # (55: no room in the queue of the network port)
                time.sleep(0.0005)

    def got(s, t):
        """the next packet, or None after t seconds"""
        e = time.monotonic() + t
        while True:
            try: return s.k.recv(2048)
            except BlockingIOError: pass
            except ConnectionRefusedError: raise CardError(f'nobody at {s.ip}')
            w = e - time.monotonic()
            if w <= 0 or not select.select([s.k], [], [], w)[0]: return None

    def state(s, d):
        """the 64 bytes behind the header"""
        w = struct.unpack_from('<16I', d, 16); f = w[0]
        s.st = dict(done=f & 255, run=f >> 8 & 1, late=f >> 9 & 1, bad=f >> 10 & 1, err=f >> 12 & 15, empty=f >> 16 & 1, dat=f >> 20 & 15, version=f >> 24, pos=w[1], ans=w[2] | w[3] << 32 | w[4] << 64 | w[5] << 96,
                    clocks=w[6] | (w[7] & 255) << 32, busy=w[8], lim=w[9], kb=w[11], crc=w[12] & 0xFFFF, full=w[12] >> 16)
        return s.st

    def first(s, t=20.0, say=lambda *a: None):
        """until the FPGA answers for the first time: after a bitstream has been loaded the network port needs up to 15 s"""
        e = time.monotonic() + t; told = False
        while True:
            try: return s.ask(STATE, tries=5)
            except CardError:
                if time.monotonic() > e: raise
                if not told: told = True; say(f'no answer yet (after loading the bitstream the network needs up to 15 s): waiting, {t:.0f} s at most')
                time.sleep(0.2)

    def ask(s, ty, addr=0, cnt=0, data=b'', tries=60):
        """one packet, its answer (the state)"""
        for i in range(tries):
            s.seq = s.seq + 1 & 0xFFFF; s.put(HDR.pack(MAGIC, ty, 0, s.seq, addr, cnt) + data); e = time.monotonic() + s.t_wait
            while (w := e - time.monotonic()) > 0:
                d = s.got(w)
                if d is None: break
                if len(d) >= 80 and d[:4] == MAGIC and d[4] == ty | 128 and d[6:8] == s.seq.to_bytes(2, 'little'): return s.state(d)
            s.again += 1
        raise CardError(f'no answer from the FPGA at {s.ip}. Is the bitstream of the card tool loaded, is the cable in, is ku5_server.py stopped?')

    def fill(s, kb, data):
        """KBs into the ring, 48 at a time without answers; then it is counted whether all have come"""
        n = len(data) >> 10; m = memoryview(data)
        for i in range(0, n, 48):
            c = min(48, n - i)
            for _ in range(50):
                a = s.st['kb']
                for j in range(i, i + c): s.put(HDR.pack(MAGIC, WRITE, 1, 0, (kb + j) % (RING // 2), 0) + m[j << 10:j + 1 << 10])
                if (s.ask(STATE)['kb'] - a) & 0xFFFFFFFF == c: break
                s.again += 1; time.sleep(0.002 * s.slow); s.ask(STATE)                     # (one got lost, or one of an earlier try came late: all of them once more)
            else: raise CardError('the network loses too much')

    def fetch(s, kb, n):
        """n KBs out of the ring, up to 64"""
        r = bytearray(n << 10); miss = set(range(n))
        for _ in range(50):
            L = sorted(miss)
            if len(L) == n: s.put(HDR.pack(MAGIC, READ, 0, 0, kb % (RING // 2), n)); left = n                # (the ring is a power of two: the address runs over its end by itself)
            else:
                for i in L[:12]: s.put(HDR.pack(MAGIC, READ, 0, 1, (kb + i) % (RING // 2), 1))
                left = min(12, len(L))
            while left:
                d = s.got(s.t_wait)
                if d is None: break
                if len(d) == 1104 and d[:4] == MAGIC and d[4] == READ | 128:
                    q, a = struct.unpack_from('<HI', d, 6); i = (a - kb) % (RING // 2)
                    if i in miss: r[i << 10:i + 1 << 10] = d[80:]; miss.discard(i); left -= 1; last = d
            if not miss: s.state(last); return r
            s.again += 1
        raise CardError('the network loses too much')


class Card:
    """what the commands of the card mean (SD Physical Layer Simplified Specification)"""
    def __init__(s, board, say=lambda *a: None):
        s.b = board; s.say = say; s.tag = 0; s.speed = SLOW; s.tap = 8; s.rca = 0; s.hc = False; s.taps = {SLOW: 8, MHZ25: 8, MHZ50: 5}; s.forced = False; s.order = [5, 6, 7]; s.retries = 0; s.up = False; s.most = MHZ50

    def go(s, idx, arg=0, kind=R48, busy=False, data=0, n=0, size=512, lim=0, base=0, sink=False, keep=False, setup=False, pat=1.0):
        """gives the FPGA a request; it is carried out from now on"""
        s.tag = s.tag % 255 + 1; w0 = idx | kind << 8 | busy << 10 | data << 12 | (size == 8) << 15 | (size == 64) << 16 | sink << 17 | setup << 18 | s.tag << 24
        s.b.ask(REQUEST, data=struct.pack('<8I', w0, arg, n, base, s.speed | s.tap << 4 | keep << 8, lim, max(1, min(65535, int(pat * s.b.pat * 3815))), 0))

    def done(s, t=1.5):
        e = time.monotonic() + t * s.b.slow + 0.5; st = s.b.st
        while st['done'] != s.tag or st['run']:
            if time.monotonic() > e: raise CardError('the FPGA does not come to an end with a command')
            if st['run'] and t > 2: time.sleep(0.001)
            st = s.b.ask(STATE)
        return st

    def cmd(s, idx, arg=0, kind=R48, need=True, **k):
        """a command and its answer; need: no answer is an error"""
        s.go(idx, arg, kind, **k); st = s.done(k.get('pat', 1.0) + 0.5)
        if st['late'] and need and kind != NONE: raise Gone(f'no answer to CMD{idx}')
        if st['bad']: raise CardError(f'damaged answer to CMD{idx}')
        if st['err']: raise CardError(f'CMD{idx}: {WHAT[st["err"]]}')
        if st['late']: return None
        r = st['ans']
        if kind == R48 and idx not in (3, 8) and r & 0xFDF80000 & ~(1 << 22 | 1 << 23): raise CardError(f'CMD{idx}: status {r:08x}')
        return r

    def app(s, idx, arg=0, kind=R48, **k): s.cmd(55, s.rca << 16); return s.cmd(idx, arg, kind, **k)

    def register(s, idx, arg, size, app=False):
        """a register that comes as a block of data"""
        if app: s.cmd(55, s.rca << 16)
        s.cmd(idx, arg, data=1, n=1, size=size, lim=RING); return bytes(s.b.fetch(0, 1)[:size])

    def start(s, most=None):
        """from the beginning until the card can be read; most: the highest speed. At 50 MHz with the first sampling time that works; after a failure from the beginning, slowly (it may be another card by now)"""
        if most is not None: s.most = most
        for _ in s.order:
            try: return s.begin()
            except Early as e: s.say(f'[CARD] sampling time {s.order[0]}: {e}'); s.order.append(s.order.pop(0))
            except CardError: s.order = [5, 6, 7]; raise
        raise CardError('the card cannot be read at 50 MHz (--speed 25 may work)')

    def begin(s):
        s.up = False; s.b.ask(STATE); s.tag = s.b.st['done']; s.speed, s.tap, s.rca = SLOW, 8, 0; s.go(0, setup=True, keep=True); s.done(); time.sleep(0.001)                # (100 clocks)
        for i in range(3):
            s.cmd(0, kind=NONE, keep=True); r = s.cmd(8, 0x1AA, need=False)
            if r is None or r & 0xFFF == 0x1AA: break
        else: raise CardError(f'CMD8 is answered with {r:08x}')
        v2 = r is not None; e = time.monotonic() + 1.5 * s.b.slow
        while True:
            r = s.app(41, 0x50FF8000 if v2 else 0x00FF8000, R3)
            if r >> 31: break
            if time.monotonic() > e: raise CardError('the card does not get ready')
        s.hc = v2 and bool(r >> 30 & 1); s.v2 = v2; s.ocr = r
        s.cid = s.cmd(2, kind=R136).to_bytes(16, 'big')
        while not s.rca: s.rca = s.cmd(3) >> 16
        s.csd = s.cmd(9, s.rca << 16, R136).to_bytes(16, 'big')
        s.speed, s.tap = MHZ25, s.taps[MHZ25]; s.cmd(7, s.rca << 16, busy=True); s.app(6, 2); s.cmd(16, 512)
        s.scr = s.register(51, 0, 8, True); s.ssr = s.register(13, 0, 64, True); s.can50 = False
        if s.scr[0] & 15 >= 1 and bits(s.csd, 95, 84) & 1 << 10:                           # version 1.1 and command class 10: CMD6
            s.sw = s.register(6, 0x00FFFFF1, 64); s.can50 = bool(s.sw[13] & 2)
            if s.can50 and s.most == MHZ50:
                if s.register(6, 0x80FFFFF1, 64)[16] & 15 != 1: raise CardError('the card does not change to high speed')
                s.speed, s.tap = MHZ50, s.taps[MHZ50]
                if not s.forced:                                                           # (5 is never too late, only too early for a slow card: soc/net/sd_reader.sv)
                    s.tap = s.order[0]
                    try: [s.register(6, 0x00FFFFFF, 64) for _ in range(3)]
                    except CardError as e: raise Early(e)
                    s.taps[MHZ50] = s.tap
        s.sectors = s.size(); s.up = True; return s

    def size(s):
        c = s.csd
        if c[0] >> 6 == 1: return (bits(c, 69, 48) + 1) * 1024
        return (bits(c, 73, 62) + 1) << bits(c, 49, 47) + 2 + bits(c, 83, 80) - 9

    def about(s):
        c, r, m = s.cid, s.ssr, bits(s.cid, 19, 8); v = s.scr[0] & 15; cl = {0: 0, 1: 2, 2: 4, 3: 6, 4: 10}.get(r[8]); au = r[10] >> 4
        t = 'SDUC' if s.csd[0] >> 6 == 2 else ('SDXC' if s.sectors > 67108864 else 'SDHC') if s.hc else 'SDSC'
        return dict(maker=c[0], oem=c[1:3].decode('latin1'), name=c[3:8].decode('latin1').strip('\0 '), revision=f'{c[8] >> 4}.{c[8] & 15}', serial=f'{bits(c, 55, 24):08x}', made=f'{2000 + (m >> 4)}-{m & 15:02d}', kind=t, sectors=s.sectors,
                    gb=round(s.sectors * 512 / 1e9, 2), sd_version='1.0' if v == 0 else '1.1' if v == 1 else '2' if not s.scr[2] >> 7 else '3 or later', speed_class=cl, uhs_grade=r[14] >> 4, video_class=r[15], app_class=r[21] & 15,
                    au_mb={**{i: 2 ** (i - 7) for i in range(1, 10)}, 10: 8, 11: 12, 12: 16, 13: 24, 14: 32, 15: 64}.get(au), high_speed=s.can50, mhz=[0.39, 25, 50][s.speed], erased='ones' if s.scr[1] & 0x80 else 'zeros')

    def again(s, f, *a):
        """f(...), and once more from the start of the card after an error"""
        for i in range(6):
            try:
                if not s.up: s.start()
                return f(*a)
            except CardError as e:
                s.retries += 1; s.up = False; s.say(f'[CARD] {e}; again')
                if i == 5: raise
                time.sleep(0.02 * s.b.slow * i)

    def stop(s, busy=True):
        try: return s.cmd(12, busy=busy, pat=2.0)
        except Gone: return None                                                           # (nothing to stop)

    def address(s, lba): return lba if s.hc else lba << 9

    # ---- reading ----
    def read(s, lba, n):
        """n sectors, an even number"""
        r = bytearray(n * 512); ok = 0

        def part(a, c):
            s.go(18, s.address(a), data=1, n=c, lim=min(c, RING)); st = s.b.st; got = 0; e = time.monotonic() + 1.0 * s.b.slow + 1
            while got < c:
                k = min(128, (st['pos'] if st['done'] == s.tag or st['run'] else 0) - got) & ~1
                if k <= 0:
                    if st['done'] == s.tag and not st['run'] and got >= st['pos'] & ~1:
                        s.check(st); raise CardError('the FPGA has stopped reading')
                    if time.monotonic() > e: raise CardError('no data')
                    st = s.b.ask(STATE); continue
                x = (a - lba + got) * 512; r[x:x + k * 512] = s.b.fetch(got >> 1, k >> 1); got += k; st = s.b.st; e = time.monotonic() + 1.0 * s.b.slow + 1; s.seen = a + got
                if got + RING > st['lim'] and st['lim'] < c: st = s.b.ask(LIMIT, data=struct.pack('<8I', 0, 0, 0, 0, 0, min(c, got + RING), 0, 0))
            s.stop(False)
        p = lba; s.seen = lba; end = lba + n; fails = 0
        while p < end:
            c = min(CHUNK // 512, end - p)
            try:
                if not s.up: s.start()
                part(p, c); p += c; fails = 0
            except CardError as e:
                fails = 0 if s.seen > p else fails + 1; p = s.seen; s.retries += 1; s.say(f'[CARD] sector {p}: {e}; again'); s.up = False
                if fails >= 6: raise
                time.sleep(0.05 * s.b.slow * fails)
        return r

    def check(s, st):
        if st['late']: raise Gone('no answer to a command')
        if st['bad']: raise CardError('damaged answer')
        if st['err']: raise CardError(WHAT[st['err']])
        if st['ans'] & 0xE0380000: raise CardError(f'status {st["ans"]:08x}')

    # ---- writing ----
    def write(s, lba, data):
        """an even number of sectors, in pieces of 4 MB; one command each. After an error the whole piece again: blocks the card has accepted may still be in its buffer only, and the new start empties that"""
        n = len(data) // 512; m = memoryview(data); p = fails = 0; c = CHUNK // 512
        while p < n:
            try:
                if not s.up: s.start()
                if s.b.st['version'] < 2: c = min(c, RING)                                 # (this bitstream sends old contents of its ring when that runs empty: everything has to be there before the command begins)
                k = min(c, n - p); s.part_out(lba + p, m[p * 512:(p + k) * 512]); p += k; fails = 0; c = CHUNK // 512
            except CardError as e:
                c = max(128, c // 2); fails += 1; s.retries += 1; s.say(f'[CARD] writing, piece from sector {lba + p} on: {e}; again'); s.up = False
                if fails >= 12: raise
                time.sleep(0.05 * s.b.slow * fails)

    def part_out(s, lba, m):
        n = len(m) // 512; k = min(n, RING); s.b.fill(0, m[:k * 512]); have = k; s.app(23, n); s.go(25, s.address(lba), data=2, n=n, lim=have); st = s.b.st; e = time.monotonic() + 2 * s.b.slow + 1; last = 0
        while True:
            if st['done'] == s.tag and not st['run']: break
            p = st['pos'] if st['run'] and st['pos'] >= last else last
            if p != last: last = p; e = time.monotonic() + 2 * s.b.slow + 1
            if p > have: raise CardError('the FPGA has written blocks it did not have')
            f = min(96, RING - (have - p), n - have) & ~1
            if f >= min(32, n - have) and f > 0: s.b.fill(have >> 1, m[have * 512:(have + f) * 512]); have += f; st = s.b.ask(LIMIT, data=struct.pack('<8I', 0, 0, 0, 0, 0, have, 0, 0))
            else: st = s.b.ask(STATE)
            if time.monotonic() > e: raise CardError('the card takes no more blocks')
        bad = st['late'] or st['bad'] or st['err'] or st['ans'] & 0xE0380000
        r = s.stop()
        if bad: s.check(st)
        if r is None: raise Gone('no answer at the end of writing')
        if st['pos'] != n: raise CardError(f'{st["pos"]} of {n} blocks were written')
        for _ in range(1000):                                                              # the card says that everything is stored
            r = s.cmd(13, s.rca << 16)
            if r >> 9 & 15 == 4 and r >> 8 & 1: return
            time.sleep(0.001)
        raise CardError('the card does not come to an end with writing')

    def erase(s, a, n, step=1 << 21):
        """sectors a .. a + n - 1"""
        while n > 0:
            c = min(step, n)

            def one():
                s.cmd(32, s.address(a)); s.cmd(33, s.address(a + c - 1)); s.cmd(38, busy=True, pat=15.0)
            s.again(one); a += c; n -= c

    # ---- tests that only read ----
    def burst(s, lba, n):
        """n sectors to nobody: seconds, by the clock of the FPGA"""
        s.go(18, s.address(lba), data=1, n=n, lim=1, sink=True); st = s.done(5 + n / 5000); s.stop(False); s.check(st); return st['clocks'] / 250e6

    def window(s, speed, tries=30):
        """for each time of sampling: how many of the tries were right. The 64 bytes of CMD6 come over all four lines and are always the same"""
        s.again(lambda: s.start(speed)); want = s.sw if speed == MHZ25 else s.register(6, 0x00FFFFFF, 64); r = {}; arg = 0x00FFFFF1 if speed == MHZ25 else 0x00FFFFFF; good = s.taps[speed]
        for t in range(1, 15):
            ok = 0
            for _ in range(tries):
                s.tap = t; x = None
                try: x = s.register(6, arg, 64)
                except CardError: pass
                ok += x == want
                if x != want:
                    s.tap = good
                    try: s.stop(False); s.cmd(13, s.rca << 16)
                    except CardError: s.again(lambda: s.start(speed))
                if ok == 0 and _ >= 4: break
            r[t] = ok
        s.tap = good; return r


def eye(c, speed, tries=12):
    """when the card changes its lines. That a sampling time gives no errors says little: behind the change every bit is simply taken a period later, and the start bit is found all the same. But the number of clocks
    from a command to the end of its answer tells in which period the first bit was seen (sd_remote.sv: clocks = T * (m + 56) + 1, the sample was taken at T * m + time of sampling). Seen first at the smallest of these
    times: the change is less than one step (4 ns) before it. Returns (n, T): the change is between n - 1 and n steps after the edge of the clock, the next one T later"""
    c.again(lambda: c.start(speed)); T, q, h = (10, 5, 5) if speed == MHZ25 else (5, 0, 2); good = c.taps[speed]; a = {}
    for t in range(1, 15):
        for _ in range(tries):
            c.tap = t
            try: c.cmd(13, c.rca << 16); n = c.b.st['clocks']
            except CardError:
                c.tap = good; c.again(lambda: c.start(speed)); continue
            if (n - 1) % T: continue
            m = (n - 1) // T - 56; k = -(-(q + t + 5 - h) // T); a[t] = min(a.get(t, 1 << 30), t + T * (m - k - 48))
    c.tap = good; return ((min(a.values()) - 1) % T + 1, T) if a else (None, T)


def around(w, t):
    """the sampling times without an error around t (they come again a period of the clock later)"""
    n = max(w.values()); a = b = t
    if w[t] != n or not n: return []
    while w.get(a - 1) == n: a -= 1
    while w.get(b + 1) == n: b += 1
    return list(range(a, b + 1))


def zero(b): return not b.count(0) < len(b)


def disks(head):
    """the header of mkcard.py (sector 1): (default, seconds, [(name, first sector, sectors)]) or None"""
    if head[:8] != b'KU5CARD1' or sum(struct.unpack('<128I', head)) & 0xFFFFFFFF: return None
    _, n, d, t, _ = struct.unpack_from('<HHBBH', head, 8); return d, t, [(head[32 + 28 * i:48 + 28 * i].rstrip(b'\0').decode('latin1'), *struct.unpack_from('<II', head, 48 + 28 * i)) for i in range(min(n, 16))]


class Show:
    """progress on one line; in a log file a line every 10 s"""
    def __init__(s, what, total): s.w, s.n, s.t0, s.t = what, total, time.monotonic(), 0.0; s.tty = sys.stderr.isatty()

    def __call__(s, k, more=''):
        now = time.monotonic()
        if now - s.t < (0.5 if s.tty else 10) and k < s.n: return
        s.t = now; e = max(now - s.t0, 1e-3); v = k / e; print(('\r' if s.tty else '') + f'{s.w} {k / 1048576:.0f} of {s.n / 1048576:.0f} MB, {v / 1e6:.1f} MB/s, {(s.n - k) / max(v, 1):.0f} s left {more}   ', end='' if s.tty and k < s.n else '\n', file=sys.stderr, flush=True)


def write_image(c, path, verify=True, ask=None, out=print, step=1 << 18):
    """erases what the file needs, writes everything that is not zero, reads it back. The return value: False if the card has something else. After every piece its last sectors and some others are
    compared at once: a fault that nobody reports shows after seconds, not after the whole card (version 1 of the bitstream had one)"""
    size = os.path.getsize(path)
    if size % 1024: raise SystemExit(f'{path}: {size} bytes, not a multiple of 1024')
    n = size // 512
    if n > c.sectors: raise SystemExit(f'{path} needs {size / 1e9:.2f} GB, the card has {c.sectors * 512 / 1e9:.2f} GB')
    if ask and not ask(): raise SystemExit('nothing was changed')
    t0 = time.monotonic(); c.erase(0, n); t1 = time.monotonic(); out(f'erased: {t1 - t0:.1f} s')
    blank = all(zero(c.read(a & ~1, 2)) for a in {0, n - 2, *(n * i // 23 for i in range(23))}); out('erased sectors are read as ' + ('zeros: zeros in the file are not written' if blank else 'something else: everything is written'))
    w = skip = 0
    with open(path, 'rb') as f:
        run = bytearray(); at = 0; show = Show('writing', size)

        def flush():
            nonlocal w
            if not run: return
            c.write(at, run); n = len(run) // 512
            for i in {n - 2, *(random.randrange(n // 2) * 2 for _ in range(2))}:
                if c.read(at + i, 2) != run[i * 512:i * 512 + 1024]: raise CardError(f'sector {at + i} has something else than what was just written there, and nobody has reported an error: stopped after {(w + len(run)) >> 20} MB. The card is not usable like this')
            w += len(run); run.clear()
        for p in range(0, size, step):
            d = f.read(min(step, size - p))
            if blank and zero(d): flush(); skip += len(d)
            else:
                if not run: at = p // 512
                run += d
                if len(run) >= CHUNK: flush()
            show(p + len(d), f'({skip >> 20} MB of zeros)')
        flush()
    t2 = time.monotonic(); out(f'written: {w / 1048576:.0f} MB in {t2 - t1:.1f} s ({w / 1e6 / max(t2 - t1, 1e-3):.1f} MB/s), {skip / 1048576:.0f} MB of zeros left out; {c.retries} errors repeated, {c.b.again} packets sent again')
    return verify_image(c, path, out) if verify else True


def verify_image(c, path, out=print):
    size = os.path.getsize(path); t = time.monotonic(); show = Show('comparing', size); bad = more = 0
    with open(path, 'rb') as f:
        for p in range(0, size, CHUNK):
            d = f.read(CHUNK); r = c.read(p // 512, len(d) // 512)
            if d != r:
                i = next(i for i in range(len(d)) if d[i] != r[i]); k = sum(d[j:j + 512] != r[j:j + 512] for j in range(0, len(d), 512)); more += 1; bad += k; more > 20 or out(f'\nDIFFERENT: {k} sectors from sector {(p + i) // 512} on (byte {i % 512}: {r[i]:02x}, in the file {d[i]:02x})')
            show(p + len(d))
    if more > 20: out(f'... and {more - 20} more places')
    e = time.monotonic() - t; out(f'{"DIFFERENT: " + str(bad) + " sectors" if bad else "the card has exactly what is in the file"}: {size / 1048576:.0f} MB compared in {e:.1f} s ({size / 1e6 / max(e, 1e-3):.1f} MB/s)'); return not bad


def result(ok, what):
    """the last line, on both outputs, so that no log can miss it; the exit code"""
    t = f'RESULT: {what}: ' + ('all right' if ok else 'FAILED, the card does not have what is in the file')
    print(t, flush=True); print(t, file=sys.stderr, flush=True); sys.exit(0 if ok else 1)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); a = ap.add_argument
    a('what', choices=['info', 'speed', 'list', 'read', 'verify', 'write', 'erase']); a('args', nargs='*'); a('--ip', default='10.10.23.246'); a('--port', type=int, default=PORT); a('--mb', type=int, default=64); a('--speed', type=int, choices=[25, 50], default=50)
    a('--tap', type=int); a('--no-verify', action='store_true'); a('--yes', action='store_true'); a('--slow', type=float, default=1.0, help='factor for all patience (simulation)'); a('-v', action='store_true')
    o = ap.parse_args(); need = dict(read=3, verify=1, write=1).get(o.what, 0)
    if len(o.args) != need: ap.error(f'{o.what} needs {need} arguments')
    if o.what in ('write', 'verify') and (o.args[0].startswith('/dev/') or not os.path.isfile(o.args[0])): ap.error(f'{o.args[0]} is not an image file')
    b = Board(o.ip, o.port, o.slow); c = Card(b, (lambda *x: print(*x, file=sys.stderr)) if o.v else lambda *x: None); most = MHZ50 if o.speed == 50 else MHZ25
    say = lambda *x: print(*x, flush=True)
    if o.tap is not None: c.taps[most] = o.tap; c.forced = True
    try:
        st = b.first(20.0, lambda *x: print(*x, file=sys.stderr)); print(f'FPGA: card tool, version {st["version"]}; the switch of the slot says: {"no card" if st["empty"] else "a card is in"}')
        try: c.start(most)
        except Gone as e: sys.exit(f'no card answers ({e})')
        i = c.about(); print(f'{i["kind"]} "{i["name"]}" (maker {i["maker"]:02x} {i["oem"]}, revision {i["revision"]}, serial {i["serial"]}, made {i["made"]}): {i["sectors"]} sectors, {i["gb"]} GB; SD version {i["sd_version"]}, class {i["speed_class"]}, '
                             f'UHS grade {i["uhs_grade"]}, video class {i["video_class"]}, application class {i["app_class"]}, unit {i["au_mb"]} MB, erased sectors: {i["erased"]}; high speed: {"yes" if i["high_speed"] else "no"}; now {i["mhz"]} MHz')
        if o.what == 'info': print('CID', c.cid.hex(), '\nCSD', c.csd.hex(), '\nSCR', c.scr.hex(), '\nSSR', c.ssr.hex()); m = c.read(0, 2); print('sector 0:', m[:16].hex(), '...', m[510:512].hex(), '(all zero)' if zero(m[:512]) else '')
        elif o.what == 'speed':
            n = min(o.mb * 2048, c.sectors) & ~1
            for sp in [MHZ25] + [MHZ50] * i['high_speed']:
                w = c.window(sp); c.again(lambda: c.start(sp)); f = 250e6 / (10 if sp == MHZ25 else 5) / 1e6; g = around(w, c.taps[sp])
                print(f'{f:.0f} MHz: ' + (f'without errors at sampling times {g[0]}..{g[-1]} ({4 * g[0]}..{4 * g[-1]} ns after the edge), used: {c.taps[sp]}' if g else f'ERRORS at the sampling time that is used ({c.taps[sp]})') + '; of 30 tries: ' + ' '.join(f'{t}:{k}' for t, k in w.items()))
                e, T = eye(c, sp); u = c.taps[sp]
                if e: d = (u - e) % T; print(f'{f:.0f} MHz: the card changes its lines {4 * e - 4}..{4 * e} ns after the edge, and {4 * T} ns later again; the time that is used ({4 * u} ns) is {4 * d}..{4 * d + 4} ns behind a change and {4 * (T - d) - 4}..{4 * (T - d)} ns before the next one')
                t = c.burst(0, n); print(f'{f:.0f} MHz: {n / 2048:.0f} MB in one piece: {n * 512 / t / 1e6:.2f} MB/s')
                L = [c.burst((c.sectors // 211 * k + 8 * k) & ~7, 8) for k in range(1, 201)]; L.sort(); print(f'{f:.0f} MHz: 4 KB anywhere, 200 times: {sum(L) / 200 * 1e6:.0f} us on average, {L[100] * 1e6:.0f} us median, {L[-1] * 1e6:.0f} us the longest')
        elif o.what == 'list':
            h = disks(bytes(c.read(0, 2)[512:]))
            if h is None: sys.exit('this card was not made by mkcard.py')
            for k, (nm, f, l) in enumerate(h[2]): print(f'{k + 1}  {nm:16s} from sector {f}, {l / 2048:.0f} MB' + ('   (starts by itself)' if k == h[0] else ''))
        elif o.what == 'read':
            f, n = int(o.args[0]), int(o.args[1]); d = c.read(f & ~1, (n + (f & 1) + 1) & ~1); open(o.args[2], 'wb').write(d[(f & 1) * 512:][:n * 512])
        elif o.what == 'verify': result(verify_image(c, o.args[0], say), 'compared')
        else:
            def ask():
                if o.yes: return True
                m = c.read(0, 2); print('the card ' + ('begins with zeros' if zero(m) else 'was made by mkcard.py' if disks(bytes(m[512:])) else 'HAS SOMETHING ELSE ON IT') + '. ' + ('All of it' if o.what == 'erase' else f'The first {os.path.getsize(o.args[0]) / 1048576:.2f} MB of it') + ' will be lost.')
                return input('Erase it? yes/no: ').strip().lower() == 'yes'
            if o.what == 'write': result(write_image(c, o.args[0], not o.no_verify, ask, say), 'written' + ('' if o.no_verify else ' and compared'))
            if not ask(): sys.exit('nothing was changed')
            t = time.monotonic(); c.erase(0, c.sectors); print(f'erased: {time.monotonic() - t:.1f} s')
    except CardError as e: print(f'RESULT: FAILED: {e}', flush=True); sys.exit(f'RESULT: FAILED: {e}')
    finally: b.close()


if __name__ == '__main__': main()
