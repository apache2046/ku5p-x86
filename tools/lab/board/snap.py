"""snap.py take <name> [--key] [--wait seconds] [--test] [--sim tb_ckpt] [--hold]: a snapshot of the running machine for the RTL simulator: lab/ck/<name>.ram .regs .vram
snap.py go                    lets a machine that waits go on
snap.py <png>                 photographs the board's screen

In Windows SNAP.EXE has to be resident (tools/lab/guest/snap.c, e.g. "start /m d:\\snap /t=40", then the program): it stops the machine at an instruction of the running program, after <t> seconds or when
Scroll Lock is pressed (--key does that), puts everything into the DDR4 and waits. This program then reads 128 MB and the 4 MB of the display through the server's /look (tools/ku5_server.py, bitstream with the new
link; another server: KU5_WEB=<port>), lets the machine go on (not with --hold), and compares every megabyte with the sum that the processor has made of it. Do not move the mouse meanwhile.
--test: a proof that the state is complete: the machine then runs the test in SNAP.EXE, and its memory is read again (<name>_t: the same state for the simulator, with the test; <name>_t.after: the memory of the
board). The simulator has to come to the same 128 MB. --sim <tb_ckpt> does --test and this comparison:
  tb_ckpt --ram <name>_t.ram --regs <name>_t.regs --warm 0 --insns 99999999 --quiet --dump-ram <name>_t.sim; sim/snap_ckpt.py --compare <name>_t.sim <name>_t.after"""
import labpath
import http.client, json, os, struct, subprocess, sys, time, urllib.error, urllib.request
sys.path.insert(0, labpath.W + '/sim'); PORT = int(os.environ.get('KU5_WEB', 8652)); MB = 1 << 20


def web(path, o=None, t=300):
    for i in (1, 2, 3):
        try: return urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{PORT}{path}', json.dumps(o).encode() if o is not None else None), timeout=t).read()
        except urllib.error.HTTPError as e:
            if e.code != 504 or i == 3: raise SystemExit(f'{path}: the server says {e.code} {e.reason} {e.read()[:200].decode(errors="replace")}')
            print('no answer from the FPGA, once more', flush=True)
        except urllib.error.URLError as e: raise SystemExit(f'no server at port {PORT}: {e.reason}')
        except (http.client.HTTPException, OSError) as e:                                  # (the FPGA did not answer any more in the middle of it, or nothing came for five minutes)
            if o is not None or i == 3: raise SystemExit(f'{path}: {type(e).__name__} {e}')
            print(f'{path}: {type(e).__name__}, once more', flush=True)


def look(addr, n):
    """n bytes of the DDR4 from byte address addr on (both multiples of 512)"""
    d = bytearray()
    while len(d) < n:
        k = min(n - len(d), 4 * MB); r = web(f'/look?line={addr + len(d) >> 5}&n={k >> 9}')
        if len(r) != k: raise SystemExit(f'{len(r)} bytes instead of {k}')
        d += r
    return d


def note():
    """(physical address of the block, number, state) from the note at 4F0h, or None"""
    m, p, n, st = struct.unpack_from('<4sIII', look(0x400, 512), 0xF0); return (p, n, st) if m == b'SNAP' else None


def ready(old, t, what):
    """waits for a snapshot with another number than old"""
    e = time.monotonic() + t
    while time.monotonic() < e:
        x = note()
        if x and x[2] == 2 and x[1] != old: return x
        time.sleep(0.2)
    raise SystemExit(f'no snapshot within {t:.0f} s: is SNAP.EXE resident, and did {what}?')


def key(k): web('/hotkey', {'keys': [k], 'hold': 0.05})


def go():
    """Esc, until the note is gone"""
    x = note()
    if not x: print('no machine is waiting'); return
    for _ in range(20):
        key('Escape'); e = time.monotonic() + 2
        while time.monotonic() < e:
            if not note(): print('the machine goes on'); return
            time.sleep(0.1)
    raise SystemExit('the machine does not go on (it does by itself after the time given with /wait, 300 s)')


def memory(C, x):
    """all memory of the stopped machine, checked; what does not agree is read once more"""
    h = look(x[0], 4096); n, = struct.unpack_from('<I', h, C.F['MEM']); q, = struct.unpack_from('<I', h, C.F['SEQ'])
    if h[:16] != b'KU5P-SNAPSHOT-1\0' or q != x[1] or not 1 <= n <= 128: raise SystemExit(f'the block at {x[0]:x} (number {q}, {n} MB) does not belong to the note (number {x[1]}): modified lines did not reach the DDR4')
    t = time.monotonic(); m = look(0, n * MB); t = time.monotonic() - t; s = C.Snap(m); print(f'{s.text()}\n{n} MB in {t:.1f} s ({n / t:.0f} MB/s)')
    s.undo(); w = s.wrong()
    if w:
        print(f'megabytes {w} do not agree with the sums, once more')
        for i in w: m[i * MB:i * MB + MB] = look(i * MB, MB)
        s = C.Snap(m, x[0]); s.undo(); w = s.wrong()
    if w is None: raise SystemExit('the block has no sums: modified lines did not reach the DDR4')
    return m, w


def sim(C, tb, o):
    """the simulator from <o>_t: the same memory and results as the board after the test?"""
    print('the simulator runs the test ...', flush=True); r = subprocess.run(['nice', '-n', '15', tb, '--ram', o + '_t.ram', '--regs', o + '_t.regs', '--warm', '0', '--insns', '99999999', '--quiet', '--dump-ram', o + '_t.sim'], capture_output=True, text=True)
    if 'memory written' not in r.stdout: raise SystemExit(f'the simulator did not get to the end of the test: {r.stdout[-600:]}{r.stderr[-600:]}')
    d, x, y = C.compare(bytearray(open(o + '_t.sim', 'rb').read()), bytearray(open(o + '_t.after', 'rb').read())); t = ' '.join(f'{v:08x}' for v in x)
    if d or x != y: raise SystemExit(f'NOT THE SAME: {len(d)} bytes of the memory differ ({" ".join(f"{i:x}" for i in d[:8])} ...), results {t}, board ' + ' '.join(f'{v:08x}' for v in y))
    print(f'PASS after the test board and simulator have the same memory and results: {t}')


def main():
    sys.stdout.reconfigure(line_buffering=True); a = sys.argv[1:]; tb = os.path.abspath(a[a.index('--sim') + 1]) if '--sim' in a else None
    if tb and not os.path.exists(tb): raise SystemExit(f'{tb} is not there (tools/lab/sim/ckb.py builds it)')
    if tb: a.append('--test')
    if len(a) == 1 and a[0].endswith('.png'):
        labpath.cd('board')
        from bd import B
        print(B().snap(a[0])); return
    if a == ['go']: go(); return
    if not a or a[0] != 'take' or len(a) < 2: raise SystemExit(__doc__)
    import snap_ckpt as C
    st = json.loads(web('/state'))
    if st.get('ver') != 2: raise SystemExit('the server has no FPGA with the new link')
    n = a[1]; wait = float(a[a.index('--wait') + 1]) if '--wait' in a else 120; os.makedirs(labpath.LAB + '/ck', exist_ok=True); o = labpath.LAB + '/ck/' + n; x = note()
    if x and x[2] == 2: print('a machine is waiting already')
    else:
        if '--key' in a: key('ScrollLock')
        x = ready(None, wait, 'the time or the key come')
    bad = None; err = None
    try:
        m, bad = memory(C, x); v = look(128 * MB, 4 * MB)
        if '--test' in a and not bad:
            key('F5'); y = ready(x[1], 60, 'F5 arrive'); m2, b2 = memory(C, y); open(o + '_t.after', 'wb').write(m2)
            if b2: raise SystemExit(f'after the test megabytes {b2} do not agree')
    except BaseException as e: err = e; print(f'*** {e or type(e).__name__}')           # (whatever happens, the machine must not be left standing)
    if '--hold' not in a: go()
    if err: raise SystemExit('no snapshot')
    if bad:
        open(o + '.bad', 'wb').write(m); raise SystemExit(f'NOT GOOD: megabytes {bad} are not what the processor saw; the memory is in {o}.bad')
    C.convert(bytearray(m), o, board=True, phys=x[0]); open(o + '.vram', 'wb').write(v); print(f'PASS every megabyte as the processor saw it: {o}.ram .regs .vram')
    if '--test' in a: C.convert(m, o + '_t', board=True, test=True, phys=x[0]); print(f'for the simulator: {o}_t.ram .regs; it has to come to {o}_t.after')
    if tb: sim(C, tb, o)


if __name__ == '__main__': main()
