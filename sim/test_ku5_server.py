#!/usr/bin/env python3
"""test_ku5_server.py: tools/ku5_server.py against a model of the FPGA's side (UDP on this computer): sectors wanted and written, read-ahead, the whole image sent in advance, lost packets, the server killed and started again,
the FPGA configured again, another disk, numbered input, its memory read over HTTP, both programs' files. Prints PASS for each part."""
import json, os, random, shutil, signal, socket, struct, subprocess, sys, tempfile, threading, time, urllib.error, urllib.request
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); H = struct.Struct('<IBBHII'); M = 0x5035554B; R = random.Random(7); T = tempfile.mkdtemp(prefix='ku5srv'); W, V = 18652, 18653


class Fpga:
    """the store as a dictionary of sectors, the write queue, the input counter"""
    def __init__(s, port):
        s.k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.k.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20); s.k.bind(('127.0.0.1', port + 1)); s.k.settimeout(0.0005); s.host = ('127.0.0.1', port); s.loss = s.slow = 0.0; s.ram = R.randbytes(4 << 20); s.n_look = s.n_info = 0; s.reset()

    def reset(s): s.mem = {}; s.id = 0; s.q = []; s.head = s.tail = 0; s.piece = s.miss = s.drop = 0; s.in_no = 0; s.input = []; s.size = 0; s.sent = 0; s.rd_no = 0

    def tx(s, ty, sub, seq, lba, fl, d=b''):
        if R.random() >= s.loss: s.k.sendto(H.pack(M, ty, sub, seq & 0xFFFF, lba, fl) + d, s.host)

    def busy(s, t):
        e = time.monotonic() + t
        while time.monotonic() < e: pass

    def fl(s): return (s.id & 0xFFFF) << 16 | s.tail & 0xFFFF

    def state(s):
        d = struct.pack('<HHHHIIIIIHHI', 0, 0, s.tail & 0xFFFF, s.head & 0xFFFF, s.id, 0, s.head, s.miss, s.piece, s.drop, 0, 0) + struct.pack('<BBBBHHhhBBHIII', 3, 2, 0, 0, 800, 600, 10, 20, 1, 0, 0, 5, 6, 164383562); s.tx(0x41, 2, s.in_no, 0, 0, d)

    def poll(s, t=0.0):
        e = time.monotonic() + t; e2 = e + 0.01
        while time.monotonic() < e2:
            try: d = s.k.recv(2048)
            except (TimeoutError, BlockingIOError):
                if time.monotonic() >= e: return
                continue
            if R.random() < s.loss: continue
            m, ty, sub, seq, lba, fl = H.unpack_from(d); d = d[16:]
            if ty == 5:
                s.size = lba; s.n_info += 1
                if fl != s.id: s.id = fl; s.mem = {}; s.q = []; s.head = s.tail = 0
            elif ty == 6:
                s.piece += 1
                if fl >> 16 != s.id & 0xFFFF: s.drop += 1; continue
                assert len(d) == 1024 and lba % 2 == 0
                for i in (0, 1): s.mem.setdefault(lba + i, d[512 * i:512 * i + 512])
            elif ty == 7:
                if fl >> 16 == s.id & 0xFFFF:
                    n = seq - s.tail & 0xFFFF
                    if 0 < n <= s.head - s.tail: s.tail += n; s.q = s.q[n:]
            elif ty == 0x40: s.state()
            elif ty == 0x42: a = (lba & ~15) * 32 % len(s.ram); s.n_look += 1; s.busy(s.slow); s.tx(0x43, 0, seq, lba, s.fl(), s.ram[a:a + 512])
            elif ty == 0x12:
                if seq == (s.in_no + 1) & 0xFFFF: s.in_no = seq; s.input.append(d)
                s.state()

    def read(s, lba, t=30.0):
        e = time.monotonic() + t; ask = 0
        while lba not in s.mem:
            now = time.monotonic(); assert now < e, f'sector {lba} never came'
            if now > ask and s.id: ask = now + 0.02; s.miss += 1; s.rd_no += 1; s.tx(1, 2, s.rd_no, lba, s.fl())
            s.poll()
        return s.mem[lba]

    def write(s, lba, d): s.mem[lba] = d; s.q.append((lba, d)); s.head += 1; s.tx(3, 2, s.head - 1, lba, s.fl(), d)

    def drain(s, t=30.0):
        e = time.monotonic() + t; again = time.monotonic() + 0.02
        while s.q:
            s.poll(); now = time.monotonic(); assert now < e, f'{len(s.q)} writes not confirmed'
            if now > again:
                again = now + 0.02
                for i, (l, d) in enumerate(s.q[:64]): s.tx(3, 2, s.tail + i, l, s.fl(), d)


def start(img, *a):
    p = subprocess.Popen([sys.executable, '-B', ROOT + '/tools/ku5_server.py', '--disk', img, '--bind', '127.0.0.1', '--port', str(P), '--fpga-ip', '127.0.0.1', '--fpga-port', str(P + 1), '--web-port', str(W), '--view-port', str(V), '--logo', *a], stdout=subprocess.DEVNULL, stderr=open(T + '/log', 'a')); e = time.monotonic() + 60
    while True:
        try: web('/state'); return p
        except OSError: assert time.monotonic() < e and p.poll() is None, 'the server does not start'; time.sleep(0.05)


def until(F, f, t=60):
    """the FPGA works until f() is true"""
    e = time.monotonic() + t
    while not f(): F.poll(0.01); assert time.monotonic() < e, 'too late'


def stop(p, sig=signal.SIGTERM): p.send_signal(sig); p.wait(5)


def web(path, o=None, t=5): return urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{W}{path}', json.dumps(o).encode() if o is not None else None), timeout=t).read()


def meanwhile(F, f):
    """f() in a thread while the FPGA answers"""
    r = []; t = threading.Thread(target=lambda: r.append(f())); t.start()
    while t.is_alive(): F.poll(0.001)
    return r[0]


def code(path):
    try: web(path, t=20); return 200
    except urllib.error.HTTPError as e: return e.code


def filled(F, used, k):
    """until the server has sent all files; k: pieces the FPGA had before. What is not there must have been lost on the way (this computer is busy); number of lost packets, missing sectors"""
    t = time.monotonic(); n = -1
    while not json.loads(meanwhile(F, lambda: web('/state', t=60))).get('filled') or time.monotonic() - t < 0.6: assert time.monotonic() - t < 300
    while n != F.piece: n = F.piece; F.poll(0.5)
    lost = json.loads(meanwhile(F, lambda: web('/state', t=60)))['sent'] - (F.piece - k); miss = [l for l in used if l not in F.mem]; assert len(miss) <= 2 * lost, (len(miss), miss[:5], lost); return lost, miss


def image(name, mb, seed):
    """a FAT16 disk with a few files (clusters in use), random contents"""
    r = random.Random(seed); n = mb * 2048; f = bytearray(r.randbytes(n * 512)); struct.pack_into('<BBBBBBBBII', f, 446, 0x80, 0, 0, 0, 6, 0, 0, 0, 63, n - 63); f[510:512] = b'\x55\xaa'; b = 63 * 512; spc = 4; data = 63 + 1 + 2 * 64 + 32
    f[b:b + 512] = bytes(512); struct.pack_into('<HBHBHHBH', f, b + 11, 512, spc, 1, 2, 512, 0, 0xF8, 64); f[b + 510:b + 512] = b'\x55\xaa'; c = (n - data) // spc; used = [i % 7 < 3 for i in range(c + 2)]; t = b''.join(struct.pack('<H', 0xFFFF if u else 0) for u in used)[:64 * 512].ljust(64 * 512, b'\0')
    f[b + 512:b + 512 + 64 * 512] = t; f[b + 512 + 64 * 512:b + 512 + 128 * 512] = t; open(name, 'wb').write(f); U = set(range(0, 0)) | set(range(63, data))
    for i in range(2, c + 2):
        if used[i]: U |= set(range(data + (i - 2) * spc, data + (i - 1) * spc))
    return bytes(f), U


def main():
    global P
    P = 18650; F = Fpga(P); a = T + '/a.img'; img, used = image(a, 24, 1); sec = lambda l: img[512 * l:512 * l + 512]
    p = start(a, '--no-preload', '--ahead', '32')
    for _ in range(300): R.random()
    for l in [R.randrange(0, 24 * 2048) for _ in range(150)]: assert F.read(l) == sec(l), l
    m = F.miss; l0 = 9000
    for l in range(l0, l0 + 400): assert F.read(l) == sec(l)
    assert F.miss - m <= 400 // 64 + 3, F.miss - m; print(f'PASS wanted sectors, read-ahead: 400 sectors in turn with {F.miss - m} requests')
    # writes, some twice, some lost on the way; then what is in the file after a kill -9, and that the new program goes on
    truth = {}; F.loss = 0.05
    for i in range(1500):
        l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); truth[l] = d
        if i % 50 == 0: F.drain()
    F.drain(); F.loss = 0; until(F, lambda: os.path.getsize(T + '/a.cow') >= 516 * F.head); stop(p, signal.SIGKILL); i0 = F.id
    for i in range(40): l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); truth[l] = d                          # (nobody listens)
    k = F.n_info; p = start(a, '--no-preload', '--ahead', '0'); until(F, lambda: F.n_info > k); assert F.id != i0, 'after a kill the number of the disk has to change'; assert not F.q
    for l in list(truth)[:0]: pass
    print('PASS writes with lost packets, killed server')
    # after a kill the last writes nobody had confirmed are gone; everything confirmed is there
    ok = 0
    for l, d in truth.items(): ok += F.read(l) == d
    assert ok >= len(truth) - 40, (ok, len(truth)); base = {l: F.mem[l] for l in truth}
    # clean end and start: same number, the FPGA keeps its sectors, unconfirmed writes arrive
    for i in range(30): l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); base[l] = d
    F.drain(); i0 = F.id; stop(p); assert not F.q
    for i in range(20): l = R.randrange(1000, 3000); d = R.randbytes(512); F.write(l, d); base[l] = d
    n = len(F.mem); k = F.n_info; k1 = F.piece; p = start(a); until(F, lambda: F.n_info > k); F.poll(0.4); assert F.id == i0 and len(F.mem) >= n, 'the disk is the same'; F.drain(); print('PASS clean restart: same disk number, writes made meanwhile have arrived')
    # everything in use is sent in advance
    t = time.monotonic(); lost, miss = filled(F, used, k1); bad = [l for l in F.mem if F.mem[l] != base.get(l, sec(l))]; assert not bad, bad[:5]
    for l in miss: assert F.read(l) == base.get(l, sec(l))
    print(f'PASS image in advance: {len(F.mem) / 2048:.1f} MB in {time.monotonic() - t:.1f} s ({F.drop} refused, {lost} packets lost)')
    # the FPGA is configured again: empty memory, numbers from 0
    F.reset(); until(F, lambda: F.id); n0 = json.loads(meanwhile(F, lambda: web('/state')))['sent'] - F.piece; m = F.miss; F.write(5000, b'x' * 512); F.drain(); assert F.read(5001) == base.get(5001, sec(5001)); filled(F, used, -n0)
    base[5000] = b'x' * 512; print('PASS FPGA configured again: writes from number 0, memory filled again')
    # input: keys and mouse in order, nothing lost with 20 % loss
    F.input = []; F.loss = 0.2; web('/type', {'text': 'aB1', 'delay': 0.001}); v = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s = lambda **o: v.sendto(json.dumps(o).encode(), ('127.0.0.1', V)); X = Y = Z = 0
    for i in range(200):
        x, y, z = R.randrange(-300, 300), R.randrange(-300, 300), R.randrange(-1, 2); X += x; Y += y; Z -= z; s(dx=x, dy=y, dz=z, b=i // 20 % 4)
        if i % 5 == 0: F.poll(0.001)
    s(k='KeyQ', d=1); s(release=1); until(F, lambda: b''.join(d[8:8 + d[6]] for d in F.input).endswith(b'\x15\xf0\x15')); F.loss = 0; F.poll(0.5); keys = b''.join(d[8:8 + d[6]] for d in F.input); assert keys == bytes.fromhex('1c f0 1c 12 32 f0 32 f0 12 16 f0 16 15 f0 15'), keys.hex(); q = [struct.unpack('<hhbB', d[:6]) for d in F.input if d[5] & 0x80]
    assert (sum(a[0] for a in q), sum(a[1] for a in q), sum(a[2] for a in q)) == (X, Y, Z), 'movement'; b = [a[3] & 7 for a in q]; b = [x for i, x in enumerate(b) if i == 0 or x != b[i - 1]]; assert b == [0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 0] or b == [0, 1, 2, 3, 0, 1, 2, 3, 0, 1], b
    v.settimeout(20); s(state=1); st = json.loads(v.recv(2048)); assert st['w'] == 800 and st['v'] == 2 and st['leds'] == 2; print(f'PASS input: {len(keys)} key bytes, {len(q)} mouse packets for 200 events, order and sums right with 20 % loss')
    # the memory of the FPGA: whole, with 5 % loss, a small piece at the end of a megabyte, wrong questions, no answer at all; sectors are served while it is read
    F.n_look = 0; t = time.monotonic(); d = meanwhile(F, lambda: web('/look?line=0&n=8192', t=60)); t = time.monotonic() - t; assert d == F.ram, 'memory'; n0 = F.n_look; F.loss = 0.05
    d = meanwhile(F, lambda: web('/look?line=0x10000&n=2048', t=60)); F.loss = 0; assert d == F.ram[2 << 20:3 << 20], 'memory with loss'; n1 = F.n_look - n0
    d = meanwhile(F, lambda: web('/look?line=65520&n=1')); assert d == F.ram[65520 * 32:65536 * 32]
    r = []; th = threading.Thread(target=lambda: r.append(web('/look?line=0&n=4096', t=60))); th.start(); m = 0
    while th.is_alive(): l = R.randrange(0, 24 * 2048); F.mem.pop(l, None); assert F.read(l) == base.get(l, sec(l)); m += 1
    assert r[0] == F.ram[:2 << 20] and m, m
    bad = [meanwhile(F, lambda q=q: code('/look?' + q)) for q in ('line=1&n=1', 'line=0&n=0', 'n=1', 'line=x', 'line=0&n=65537', 'line=0x3fffff0&n=2')]; assert bad == [400] * 6, bad
    F.loss = 1.0; assert meanwhile(F, lambda: code('/look?line=0&n=4')) == 504; F.loss = 0
    F.slow = 0.002; F.n_look = 0; ts = time.monotonic(); d = meanwhile(F, lambda: web('/look?line=0&n=256', t=90)); ts = time.monotonic() - ts; F.slow = 0; assert d == F.ram[:256 * 512] and F.n_look < 3 * 256, F.n_look      # (an FPGA that is slow for once)
    print(f'PASS memory: 4 MB in {t:.2f} s with {n0} questions, 1 MB with 5 % loss with {n1}, {m} sectors served meanwhile, 128 KB from a slow FPGA in {ts:.1f} s with {F.n_look}')
    # another disk
    b2 = T + '/b.img'; img2, _ = image(b2, 16, 2); F.write(700, b'y' * 512); stop(p); base[700] = b'y' * 512; p = start(b2, '--no-preload'); until(F, lambda: F.size == 16 * 2048); F.poll(0.3); assert not F.q
    for l in [R.randrange(0, 16 * 2048) for _ in range(60)]: assert F.read(l) == img2[512 * l:512 * l + 512]
    stop(p); assert open(b2, 'rb').read() == img2 and open(a, 'rb').read() == img; d = open(T + '/a.cow', 'rb').read(); got = {struct.unpack_from('<I', d, 516 * i)[0]: d[516 * i + 4:516 * i + 516] for i in range(len(d) // 516)}; bad = [l for l in got if l != 700 and got[l] != base[l]]; assert not bad, bad[:5]
    print('PASS another disk; images untouched, changed sectors in the .cow file'); print('test_ku5_server: PASS'); shutil.rmtree(T)


if __name__ == '__main__':
    try: main()
    except BaseException:
        try: print(web('/state'))
        except Exception as e: print(e)
        print(open(T + '/log').read()[-1500:]); subprocess.run(['pkill', '-f', f'ku5_server.py --disk {T}']); raise
