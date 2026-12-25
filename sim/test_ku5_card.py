#!/usr/bin/env python3
"""
test_ku5_card.py: the card tool: the program tools/ku5_card.py against the RTL of its bitstream (soc/cardtool) with an independent model of a card
(sim/sd_card_model.h) behind it, over real UDP packets. "make card-tool" builds and runs it.   python3 sim/test_ku5_card.py [name ...]
"""
import concurrent.futures as cf, json, os, random, subprocess, sys, tempfile, threading, time, traceback
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.dirname(HERE) + '/tools'); sys.dont_write_bytecode = True
import ku5_card as K, mkcard

QUICK = dict(t_ocr=2e8, acc_min=2e7, acc_max=1e8, busy_min=1e6, busy_max=8e6, t_erase=1e9)       # (picoseconds; the simulation is slow)


class Sim:
    def __init__(s, **o):
        s.p = subprocess.Popen([HERE + '/tb_card_tool', '0', *(f'{k}={v}' for k, v in {**QUICK, **o}.items())], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True); s.port = int(s.p.stdout.readline().split()[1]); s.log = []; s.lk = threading.Lock()
        s.b = K.Board('127.0.0.1', s.port, 20); s.b.pat = 0.01; s.b.t_wait = 0.1; s.c = K.Card(s.b, lambda *a: s.log.append(' '.join(map(str, a))))

    def do(s, t):
        with s.lk:
            s.p.stdin.write(t + '\n'); s.p.stdin.flush()
            while True:
                r = s.p.stdout.readline()
                if not r: raise RuntimeError('the simulation has ended')
                if r.startswith('ERROR'): s.log.append(r.strip()); continue
                return r.strip()

    def set(s, **o):
        for k, v in o.items(): s.do(f'set {k}={v}')

    def stat(s): return json.loads(s.do('stat'))
    def get(s, a, n): return bytes.fromhex(s.do(f'get {a} {n}'))

    def end(s, errors=0):
        r = s.stat(); s.b.close(); s.p.stdin.write('quit\n'); s.p.stdin.flush(); s.p.wait(10)
        assert r['errors'] == errors, (r['errors'], 'errors of the host found by the card', [l for l in s.log if l.startswith('ERROR')][:4], s.log[-8:])
        return r


def noise(n, seed): return random.Random(seed).randbytes(n)


def kinds():
    """every kind of card: version 1 without high speed, 2 GB with byte addresses, SDHC, SDXC; the registers are read right"""
    for o, kind, size, mhz in ((dict(v2=0, hc=0, sectors=1984 * 512, cmd6=0, can_hs=0), 'SDSC', 1015808, 25), (dict(hc=0, sectors=3911680), 'SDSC', 3911680, 50), (dict(sectors=15523840), 'SDHC', 15523840, 50), (dict(sectors=249737216, can_hs=0), 'SDXC', 249737216, 25), (dict(ncr=64, sectors=62333952), 'SDHC', 62333952, 50)):
        s = Sim(**o); s.do('fill 5'); s.c.start(); i = s.c.about(); assert (i['kind'], i['sectors'], i['mhz']) == (kind, size, mhz), i
        assert i['name'] == 'TEST1' and i['serial'] == '12345678' and i['made'] == '2026-12' and i['speed_class'] == 10 and i['uhs_grade'] == 3 and i['au_mb'] == 4, i
        for a in (0, 1234, size - 8): assert bytes(s.c.read(a, 8)) == s.get(a, 8), (kind, a)
        r = s.end(); assert '24' not in r['cmd'] and '25' not in r['cmd'] and '38' not in r['cmd'], 'reading has written'


def nothing():
    """no card in the slot: an error at once, no hang; put in later: found"""
    s = Sim(); s.do('remove')
    try: s.c.start(); assert 0, 'a card without a card'
    except K.Gone: pass
    assert s.b.ask(K.STATE)['empty']; s.do('insert'); s.c.start(); assert not s.b.ask(K.STATE)['empty'] and s.c.about()['sectors'] == 62333952; s.end()


def speed():
    """the window of the sampling times contains the ones that are used, for the slowest and the fastest card and I/O blocks the calculation allows; the speed is that of the clock"""
    for o in (dict(t_od=14000, t_oh=2500, tx_clk=4800, tx_cmd=4800, rx=4000), dict(t_od=14000, t_oh=2500, tx_clk=2200, tx_cmd=2200, rx=1500), dict(t_od=6000, t_oh=2500, tx_clk=3500, tx_cmd=3500, rx=2000)):
        s = Sim(**o); s.do('fill 5'); s.c.start(); v = {}
        for sp in (K.MHZ25, K.MHZ50):
            w = s.c.window(sp, 6); good = K.around(w, s.c.taps[sp]); assert w[s.c.taps[sp]] == 6, (o, sp, w); v[sp] = good
            s.c.start(sp); t = s.c.burst(0, 256); r = 256 * 512 / t / 1e6; assert (9.5 if sp == K.MHZ25 else 17) < r < (12.5 if sp == K.MHZ25 else 25), r
        assert len(v[K.MHZ25]) >= 4, v; s.end(); print('  ', o, 'good sampling times at 25 / 50 MHz:', v[1], v[2])


def margin():
    """the time at which the card changes its lines is found to one step of 4 ns, for any delay"""
    def one(x):
        i, (tx, rx, od) = x; s = Sim(tx_clk=tx, tx_cmd=tx, rx=rx, t_od=od, t_oh=od - 300, ncr=1 + i % 3); s.c.start(); d = -(-(tx + rx + od) // 4000)
        for sp, T in ((K.MHZ25, 10), (K.MHZ50, 5)):
            e, t = K.eye(s.c, sp, 6); assert (e, t) == ((d - 1) % T + 1, T), f'{tx + rx + od} ps, period of {T} steps: found {e} instead of {(d - 1) % T + 1}'
        s.end()
    with cf.ThreadPoolExecutor(6) as ex: list(ex.map(one, enumerate(((2200, 1500, 5000), (3000, 2000, 4500), (3000, 2000, 7300), (4000, 2500, 8800), (4800, 3000, 11000), (4800, 3000, 13900)))))


def writing():
    """an image with data, holes and an end that is not a multiple of anything: what is on the card afterwards is the file, also where it was full before; cards that erase to ones; a slow one"""
    Q = 1 << 10; K.CHUNK = 96 * Q

    def one(o):
        s = Sim(**o); s.c.start(); img = bytearray(noise(100 * Q, 1) + bytes(700 * Q) + noise(205 * Q, 2) + bytes(256 * Q) + noise(Q, 3)); f = tempfile.NamedTemporaryFile(); f.write(img); f.flush(); out = []
        s.do('fill 9'); assert K.write_image(s.c, f.name, out=out.append, step=32 * Q), out                           # (the card is full of something else)
        n = len(img) // 512; got = b''.join(s.get(a, min(1024, n - a)) for a in range(0, n, 1024)); assert got == bytes(img), 'the card has something else than the file'
        assert ('zeros in the file are not written' in ' '.join(out)) == (o.get('au_erased', 0) == 0), out; r = s.stat(); assert r['written'] == n if o.get('au_erased') else r['written'] < n * 0.6, r
        img[400 * Q] ^= 1; f.seek(0); f.write(img); f.flush(); out.clear(); assert not K.verify_image(s.c, f.name, out.append) and f'sector 800 on' in out[0], out; s.end()
    # a KB gets lost on the way into the ring, and nobody reports it: the program stops at this piece
    s = Sim(); s.c.start(); real = s.b.fill; k = [0]

    def lossy(kb, data):
        k[0] += 1; d = bytearray(data)
        if k[0] == 4: d[-1024:] = bytes(1024)
        real(kb, d)
    s.b.fill = lossy; f = tempfile.NamedTemporaryFile(); f.write(noise(600 * Q, 5)); f.flush()
    try: K.write_image(s.c, f.name, out=lambda *a: 0, step=32 * Q); assert 0, 'a wrong block was not noticed'
    except K.CardError as e: assert 'something else than what was just written' in str(e), e
    assert s.stat()['written'] < 1000, s.stat(); s.end()
    with cf.ThreadPoolExecutor(4) as ex: list(ex.map(one, (dict(), dict(au_erased=255), dict(long_one=40, t_long=3e9), dict(hc=0, sectors=3911680))))
    K.CHUNK = 4 << 20


def dry():
    """the program does not get to run for a while, and the FPGA has written everything it has: it waits (version 1 sent old contents of the ring, with a right CRC: found on the board); with a bitstream of version 1 the program never lets it come to that"""
    for old in (False, True):
        s = Sim(busy_min=1e5, busy_max=1e6); s.do('fill 3'); real, state = s.b.fill, s.b.state; k = [0]

        def as_old(d): r = state(d); r['version'] = 1; return r

        def late(kb, data):
            if s.b.st['run']:
                e = time.time() + 30
                while s.b.ask(K.STATE)['run'] and s.b.st['pos'] < s.b.st['lim']: assert time.time() < e, 'the FPGA does not write what it has'; time.sleep(0.01)
                time.sleep(0.1); st = s.b.ask(K.STATE); assert st['pos'] <= st['lim'], f'the FPGA has {st["lim"]} blocks and has written {st["pos"]}'; k[0] += 1
            real(kb, data)
        if old: s.b.state = as_old
        s.b.fill = late; s.c.start(); assert s.b.st['version'] == 1 + (not old); d = noise(3072 * 512, 77); s.c.write(9000, d); g = b''.join(s.get(9000 + a, 512) for a in range(0, 3072, 512))
        w = [i for i in range(3072) if g[i * 512:i * 512 + 512] != d[i * 512:i * 512 + 512]]; assert not w and not s.c.retries, (len(w), 'wrong sectors', w[:8], s.c.retries); assert (k[0] == 0) if old else (k[0] > 20), k
        # reading: the ring is full, and the program comes late with every new limit: the FPGA stops the clock of the card in the CRC of the last block that has room (it is not counted yet) and writes nothing over what has not been fetched
        ask = s.b.ask; k[0] = 0

        def slow(ty, *a, **o):
            if ty == K.LIMIT:
                e = time.time() + 30
                while ask(K.STATE)['pos'] < s.b.st['lim'] - 1: assert s.b.st['run'] and time.time() < e, 'the FPGA does not fill the ring'; time.sleep(0.01)
                time.sleep(0.05); st = ask(K.STATE); assert st['pos'] == st['lim'] - 1 and st['run'], f'the FPGA may read {st["lim"]} blocks and has read {st["pos"]}'; k[0] += 1
            return ask(ty, *a, **o)
        s.b.ask = slow; assert bytes(s.c.read(9000, 3072)) == d and not s.c.retries and k[0] > 10, k; s.b.ask = ask; s.end()


def faults():
    """damaged blocks and answers, blocks the card refuses, commands it does not hear, packets lost in the network: everything is done again until it is right"""
    s = Sim(); s.do('fill 3'); s.c.start(); s.set(flip_data=300, flip_cmd=200, drop_cmd=200, refuse=200, loss=300); d = noise(1 << 19, 4); s.c.write(5000, d); r = bytes(s.c.read(5000, 1024)); q = bytes(s.c.read(100000, 1024)); s.set(flip_data=0, flip_cmd=0, drop_cmd=0, refuse=0, loss=0)
    assert r == d == s.get(5000, 1024); assert q == s.get(100000, 1024); x = s.end(); assert x['faults'] > 5 and x['lost'] > 3 and s.c.retries > 5, (x, s.c.retries); print(f'   {x["faults"]} faults of the card, {x["lost"]} packets lost, {s.c.retries} new starts')
    # only packets get lost, but many: each one of the 1024 with data counts (with few losses it is luck whether one of these is among them)
    s = Sim(busy_min=1e5, busy_max=1e6); s.do('fill 3'); s.c.start(); s.set(loss=60); d = noise(1 << 20, 9); s.c.write(9000, d); s.set(loss=0); g = b''.join(s.get(9000 + a, 512) for a in range(0, 2048, 512)); w = sum(g[i:i + 512] != d[i:i + 512] for i in range(0, 1 << 20, 512)); assert w == 0, f'{w} wrong sectors after lost packets'
    s.set(loss=60); r = bytes(s.c.read(9000, 2048)); s.set(loss=0); assert r == d, 'read wrongly with lost packets'; x = s.end(); assert x['lost'] > 20, x; print(f'   {x["lost"]} more packets lost, no wrong sector')


def pulled():
    """the card is pulled out in the middle of writing and of reading and put in again: the work goes on, nothing is missing; without the card it ends with an error"""
    s = Sim(); s.do('fill 3'); s.c.start(); d = noise(1 << 19, 6); rnd = random.Random(5)

    def hand():
        for _ in range(4): time.sleep(0.15 + 0.3 * rnd.random()); s.do('remove'); time.sleep(0.1); s.do('insert')
    t = threading.Thread(target=hand); t.start()
    for i in range(4): s.c.write(70000 + 1024 * i, d); assert bytes(s.c.read(70000 + 1024 * i, 1024)) == d == s.get(70000 + 1024 * i, 1024)
    t.join(); assert s.c.retries >= 2, s.c.retries; s.do('remove'); t0 = time.time()
    try: s.c.read(0, 8); assert 0, 'read without a card'
    except K.CardError: assert time.time() - t0 < 60
    s.end()


def limits():
    """a card that stays busy for ever, one that never gets ready, an image that is too large, a file that is no image"""
    s = Sim(); s.c.start(); s.set(long_one=1, t_long=1e14); s.b.slow = 3; t0 = time.time()
    try: s.c.part_out(100, memoryview(noise(4096, 1))); assert 0, 'busy for ever'
    except K.CardError as e: print('  ', e)
    assert time.time() - t0 < 60; s.b.close(); s.p.kill(); s = Sim(sectors=2048 * 1024); s.c.start(); f = tempfile.NamedTemporaryFile(); f.truncate(3 << 30)
    try: K.write_image(s.c, f.name, out=lambda *a: 0); assert 0
    except SystemExit as e: assert 'needs' in str(e)
    assert s.stat()['cmd'].get('38') is None, 'erased although the image is too large'
    r = subprocess.run([sys.executable, HERE + '/../tools/ku5_card.py', 'write', '/dev/null', '--ip', '127.0.0.1', '--port', str(s.port), '--yes'], capture_output=True, text=True); assert r.returncode == 2 and 'not an image file' in r.stderr, r.stderr; s.end()


def program():
    """the program itself, every command as it is typed: its exit code, what it prints, what it leaves on the card"""
    s = Sim(sectors=2048 * 1024, t_od=6000, tx_clk=2200, tx_cmd=2200, rx=1500); s.do('fill 5'); D = tempfile.TemporaryDirectory(); f = D.name + '/'; img = bytearray(noise(1 << 17, 8)); img[512:1024] = mkcard.header([('Windows 98', 16384, 3670016), ('Linux', 3694592, 2000)], 1, 10, False, 7); open(f + 'a.img', 'wb').write(img)

    def run(*a, code=0, has=(), stdin=''):
        r = subprocess.run([sys.executable, '-B', HERE + '/../tools/ku5_card.py', *a, '--ip', '127.0.0.1', '--port', str(s.port), '--slow', '20'], capture_output=True, text=True, input=stdin); o = r.stdout + r.stderr
        assert r.returncode == code and 'Traceback' not in o and all(x in o for x in has), (a, r.returncode, o[-1500:]); return o
    run('info', has=['"TEST1"', 'now 50 MHz', 'sector 0:']); run('list', code=1, has=['not made by mkcard.py']); run('verify', f + 'a.img', code=1, has=['DIFFERENT: 256 sectors', 'RESULT: compared: FAILED']); old = s.get(0, 2)
    run('write', f + 'a.img', code=1, stdin='no\n', has=['HAS SOMETHING ELSE ON IT', 'nothing was changed']); assert s.get(0, 2) == old
    o = run('write', f + 'a.img', stdin='yes\n', has=['erased:', 'written:', 'the card has exactly what is in the file']); assert o.count('RESULT: written and compared: all right') == 2 and o.endswith('all right\n'), o[-500:]; assert s.get(0, 256) == bytes(img)
    run('list', has=['1  Windows 98', 'from sector 16384, 1792 MB', '2  Linux', '(starts by itself)']); run('verify', f + 'a.img'); run('read', '3', '5', f + 'r'); assert open(f + 'r', 'rb').read() == img[3 * 512:8 * 512]
    o = run('speed', '--mb', '1', has=['25 MHz: 1 MB in one piece', '50 MHz: 1 MB in one piece', '50 MHz: 4 KB anywhere', '50 MHz: the card changes its lines 8..12 ns after the edge', '(20 ns) is 8..12 ns behind a change and 8..12 ns before the next one']); print('\n'.join('   ' + l for l in o.split('\n') if 'MHz:' in l))
    run('info', '--tap', '4', has=['now 50 MHz']); run('info', '--speed', '25', has=['now 25 MHz']); run('erase', '--yes', has=['erased:']); assert s.get(0, 256) == bytes(1 << 17); s.do('remove'); run('info', code=1, has=['no card answers']); s.end()


def main():
    T = [program, dry, kinds, nothing, speed, margin, writing, faults, pulled, limits]; T = [t for t in T if len(sys.argv) < 2 or t.__name__ in sys.argv[1:]]; bad = 0
    for t in T:
        t0 = time.time()
        try: t(); print(f'ok    {t.__name__:10s} {time.time() - t0:5.1f} s  {t.__doc__.split(":")[0]}', flush=True)
        except Exception: bad += 1; print(f'WRONG {t.__name__:10s} {time.time() - t0:5.1f} s\n{traceback.format_exc()}', flush=True)
    print(f'test_ku5_card: {"FAILED" if bad else "PASS"} ({len(T) - bad}/{len(T)})'); sys.exit(bool(bad))


if __name__ == '__main__': main()
