"""snapqemu.py [--image <Windows 98 disk>] [--tb <tb_ckpt>] [--new] [--only win,v86,dpmi] [--slow <factor>]: SNAP.EXE (guest/snap.c) in Windows 98 under QEMU, and from there into the RTL simulator (default image: lab/board/img/base.img; it is only read,
Windows works on a copy-on-write clone in lab/snap). Boots once and keeps the state of the desktop (--new: again). --slow: all waiting times so many times longer, for a busy computer. Programs that keep known values in all registers are stopped and have to end well:
  SPIN    Windows program: hot key, the test in SNAP.EXE (F5), a second snapshot, SNAP ends         DSPIN  DOS program in V86 mode         DPSPIN  DOS program in 32-bit protected mode (DPMI)
With --tb the simulator starts from every one of them and has to come back to the stopped instruction; from the first it also runs the test: all 128 MB have to be equal to those of QEMU."""
import labpath
import glob, json, os, re, shutil, socket, struct, subprocess, sys, time
sys.path.insert(0, labpath.W + '/sim'); import snap_ckpt as C
L = labpath.LAB + '/snap'; G = labpath.LAB + '/guest'; SRC = labpath.W + '/tools/lab/guest'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); SOCK = f'/tmp/snapqemu_{os.getpid()}.sock'; MB = 1 << 20; SLOW = float(sys.argv[sys.argv.index('--slow') + 1]) if '--slow' in sys.argv else 1.0


def nap(t): time.sleep(t * SLOW)


class Vm:
    """QEMU, controlled over QMP; what comes out of port E9h is in lab/snap/e9.txt"""
    def __init__(s, load=None):
        s.p = subprocess.Popen(['nice', '-n', '15', 'qemu-system-i386', '-name', 'snapqemu', '-cpu', 'pentium2,-apic', '-m', '128', '-drive', f'file={L}/w98.qcow2,format=qcow2,if=ide', '-drive', f'file={L}/floppy.img,format=raw,if=floppy,readonly=on', '-boot', 'c', '-vga', 'std',
                                '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220', '-nic', 'none', '-display', 'none', '-debugcon', f'file:{L}/e9.txt', '-qmp', f'unix:{SOCK},server,nowait', *(['-loadvm', load] if load else [])], stdout=subprocess.DEVNULL, stderr=open(L + '/qemu.log', 'w'))
        for _ in range(100):
            time.sleep(0.2)
            try: s.s = socket.socket(socket.AF_UNIX); s.s.connect(SOCK); break
            except OSError: pass
        else: raise SystemExit('QEMU did not start: ' + open(L + '/qemu.log').read())
        s.f = s.s.makefile('rwb', buffering=0); s.f.readline(); s.q('qmp_capabilities')

    def q(s, ex, **a):
        s.f.write((json.dumps({'execute': ex, 'arguments': a}) + '\n').encode())
        while True:
            d = json.loads(s.f.readline())
            if 'return' in d: return d['return']
            if 'error' in d: raise RuntimeError(d['error'])

    def hmp(s, c): return s.q('human-monitor-command', **{'command-line': c})
    def key(s, k, t=0.06): s.hmp(f'sendkey {k} {int(t * 1000)}'); nap(t + 0.05)
    def text(s, t): [s.key({' ': 'spc', '\n': 'ret', '\\': 'backslash', ':': 'shift-semicolon', '.': 'dot', '/': 'slash', '=': 'equal'}.get(c, c), 0.03) for c in t]
    def e9(s): return open(L + '/e9.txt', errors='replace').read()
    def upto(s, t, sec=90, n=1):
        e = time.monotonic() + sec * SLOW
        while s.e9().count(t) < n:
            if time.monotonic() > e: s.q('screendump', filename=L + '/failed.ppm'); raise SystemExit(f'"{t}" did not come; port E9h: {s.e9()}\npicture: {L}/failed.ppm')
            time.sleep(0.2)
    def mem(s, name): s.q('pmemsave', val=0, size=128 * MB, filename=f'{L}/{name}.mem'); return f'{L}/{name}.mem'
    def run(s, cmd, files, bat):
        """a floppy with the files, then the batch file from it"""
        f = f'{L}/fl_{time.time():.0f}.img'; floppy(f); open(L + '/RUN.BAT', 'w', newline='').write('@echo off\r\n' + bat.replace('\n', '\r\n') + '\r\n'); subprocess.run(['mcopy', '-i', f, *files, L + '/RUN.BAT', '::/'], check=True, env=E); s.hmp(f'change floppy0 {f} raw read-only')
        for _ in range(4):                                                                  # (on a busy computer the dialog may not have been open yet)
            s.key('meta_l-r'); nap(1.2); s.text(cmd + '\n'); e = time.monotonic() + 40 * SLOW
            while not s.e9() and time.monotonic() < e: time.sleep(0.2)
            if s.e9(): return
            s.key('esc'); s.key('esc')
    def quit(s):
        try: s.q('quit')
        except (RuntimeError, ValueError, OSError): pass
        s.p.wait(10); [os.unlink(f) for f in glob.glob(L + '/fl_*.img')]


def floppy(f): open(f, 'wb').write(bytes(1474560)); subprocess.run(['mformat', '-i', f, '-f', '1440', '::'], check=True, env=E)


def prepare(img):
    for f in ('w98.img', 'w98.qcow2'):
        if os.path.exists(f'{L}/{f}'): os.unlink(f'{L}/{f}')
    subprocess.run(['cp', '-c', img, L + '/w98.img'], check=True); subprocess.run(['mdel', '-i', L + '/w98.img@@32256', '::/WINDOWS/Start Menu/Programs/StartUp/S3CHECK.EXE'], env=E, capture_output=True)
    subprocess.run(['qemu-img', 'create', '-q', '-f', 'qcow2', '-b', L + '/w98.img', '-F', 'raw', L + '/w98.qcow2'], check=True); floppy(L + '/floppy.img'); v = Vm(); nap(90)
    for _ in range(3): v.key('esc'); nap(6)                                         # (new hardware: the monitor)
    v.q('stop'); r = v.hmp('savevm desk').strip(); v.q('screendump', filename=L + '/desk.ppm'); v.quit(); print('prepared:', r or 'desktop saved', L + '/desk.ppm')


def rtl(tb, name, test=None):
    """starts the simulator from a snapshot"""
    m = bytearray(open(f'{L}/{name}.mem', 'rb').read()); s, w = C.convert(bytearray(m), f'{L}/{name}'); assert w == [], w; k = 200000
    r = subprocess.run(['nice', '-n', '15', tb, '--ram', f'{L}/{name}.ram', '--regs', f'{L}/{name}.regs', '--warm', '0', '--insns', str(k), '--quiet', '--pc-trace', f'{L}/{name}.pc', str(k)], capture_output=True, text=True); d = open(f'{L}/{name}.pc', 'rb').read(); p = struct.unpack(f'<{len(d) // 4}I', d); blk = s.u('SELF')
    i = next((j for j, x in enumerate(p) if not blk <= x < blk + 0x28000), None); assert i is not None and i < 60 and p[i] == s.reg('EIP'), (r.stdout, i, [hex(x) for x in p[:60]]); assert 'CKPT OK' in r.stdout, r.stdout; print(f'PASS RTL {name}: after {i} instructions back at {p[i]:x}, {k} instructions')
    if test:
        C.convert(m, f'{L}/{name}_t', test=True); r = subprocess.run(['nice', '-n', '15', tb, '--ram', f'{L}/{name}_t.ram', '--regs', f'{L}/{name}_t.regs', '--warm', '0', '--insns', '99999999', '--quiet', '--dump-ram', L + '/rtl.mem'], capture_output=True, text=True)
        d, x, y = C.compare(bytearray(open(L + '/rtl.mem', 'rb').read()), bytearray(open(f'{L}/{test}.mem', 'rb').read())); assert d == [] and x == y and any(x), (len(d), [hex(i) for i in d[:8]], x, y); print('PASS RTL: the test of snap.c;', re.search(r'after (\d+ instructions, \d+ cycles)', r.stdout)[1] + ': all 128 MB and the results are those of QEMU')


def windows(F):
    """hot key, test, second snapshot, SNAP ends"""
    v = Vm('desk')
    try:
        v.run('a:\\run.bat', F, 'start /m a:\\snap.exe /n=2 /wait=600\na:\\spin.exe 40'); v.upto('SNAP: resident'); v.upto('SPIN: loop'); nap(3); v.key('scroll_lock', 0.1); v.upto('SNAP ready 00000001'); v.mem('win'); v.key('f5', 0.1); v.upto('SNAP ready 00000002'); v.mem('win2'); v.key('esc', 0.1); v.upto('went on')
        nap(3); v.key('scroll_lock', 0.1); v.upto('SNAP ready 00000003'); v.mem('win3'); v.key('esc', 0.1); v.upto('SNAP: ends after 2 snapshots'); v.upto('all values kept', 1000); print('PASS Windows program:', re.search(r'SPIN: \d.*', v.e9())[0])
    finally: v.quit()


def dos(F, n, p, r):
    """/any takes all V86 code, and in ring 3 what lies in the range r. A program with a DOS extender has to start after SNAP"""
    v = Vm('desk')
    try:
        v.run('a:\\run.bat', F, f'start /m a:\\snap.exe /any /eip={r} /n=1 /wait=600\na:\\spin.exe 8\na:\\{p.lower()}.com'); v.upto(f'{p} starts'); assert v.e9().index('SNAP: resident') < v.e9().index(f'{p} starts')
        nap(3); v.key('scroll_lock', 0.1); v.upto('SNAP ready 00000001'); v.mem(n); v.key('esc', 0.1); v.upto('SNAP: ends after 1'); v.upto(f'{p}: all values kept', 1000); print(f'PASS {p}')
    finally: v.quit()


def check(n):
    """the memory, and the values the program had in its registers"""
    s = C.Snap(bytearray(open(f'{L}/{n}.mem', 'rb').read())); s.undo(); assert s.wrong() == [], n; x = [s.reg(i) for i in ('EBX', 'ECX', 'EDX', 'ESI', 'EDI', 'EBP')]; print(f'  {n:5s}', s.text())
    assert x == ([0x11111111 * i for i in range(1, 7)] if n[0] == 'w' else [0x11112222, 0x33334444, 0x55556666, 0x77778888, 0x9999AAAA, 0xBBBBCCCC]), [hex(i) for i in x]


def main():
    sys.stdout.reconfigure(line_buffering=True); a = sys.argv[1:]; arg = lambda n, d=None: a[a.index(n) + 1] if n in a else d; os.makedirs(L, exist_ok=True); os.makedirs(G, exist_ok=True); only = arg('--only', 'win,v86,dpmi').split(',')
    subprocess.run([sys.executable, '-B', SRC + '/build.py', 'snap', 'spin'], check=True)
    for n in ('dspin', 'dpspin'): subprocess.run(['nasm', '-f', 'bin', '-o', f'{G}/{n.upper()}.COM', f'{SRC}/{n}.asm'], check=True)
    if '--new' in a or not os.path.exists(L + '/w98.qcow2'): prepare(arg('--image', labpath.LAB + '/board/img/base.img'))
    F = [G + '/' + n for n in ('SNAP.EXE', 'SPIN.EXE', 'DSPIN.COM', 'DPSPIN.COM')]
    if 'win' in only: windows(F); check('win'); check('win2'); check('win3')
    if 'v86' in only: dos(F, 'v86', 'DSPIN', 'ffffffff-ffffffff'); check('v86')
    if 'dpmi' in only: dos(F, 'dpmi', 'DPSPIN', '1cd-223'); check('dpmi')                    # (the loop of DPSPIN)
    if '--tb' in a: [rtl(os.path.abspath(arg('--tb')), n, 'win2' if n == 'win' else None) for n in only]
    print('snapqemu: PASS', ' '.join(only))


if __name__ == '__main__': main()
