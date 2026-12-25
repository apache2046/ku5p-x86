"""qbd.py: a Windows 98 guest in QEMU with the interface of bd.py (key, type, click, move, snap, mouse), so that the scripts for the board can be tried without the board.
As a program (images and pictures in LAB/games_vm; no network, SB16 without sound output, 128 MB, nice 19):
  qbd.py new NAME IMAGE          clone of an image (cp -c)            qbd.py start NAME [--snap] [--vga cirrus|std] [--cdrom FILE] [--cpu C]     qbd.py quit NAME
  qbd.py do NAME action...       Key+Key | seconds | =text (\\n = Enter) | @x,y (click) | @@x,y (double) | #x,y (right click) | !x,y (move) | ~dx,dy (move from where it is, not by way of the corner: maps that scroll at the edge stay) | click dclick rclick down up (buttons, where it is) | hold:Key+Key:seconds | snap:name | still:seconds (until the picture does not change for that long, at most 100 s) | desk (until the desktop is there, at most 150 s)
  qbd.py off NAME                shut Windows down (Ctrl+Esc, U, Enter) and end QEMU when the picture says that it is off
"""
import labpath
import json, os, re, socket, subprocess, sys, time
V = labpath.LAB + '/games_vm'
QC = {'Escape': 'esc', 'Enter': 'ret', 'Space': 'spc', 'Tab': 'tab', 'Backspace': 'backspace', 'Delete': 'delete', 'Insert': 'insert', 'Home': 'home', 'End': 'end', 'PageUp': 'pgup', 'PageDown': 'pgdn',
      'ArrowUp': 'up', 'ArrowDown': 'down', 'ArrowLeft': 'left', 'ArrowRight': 'right', 'ControlLeft': 'ctrl', 'ControlRight': 'ctrl_r', 'AltLeft': 'alt', 'AltRight': 'alt_r', 'ShiftLeft': 'shift', 'ShiftRight': 'shift_r', 'MetaLeft': 'meta_l', 'MetaRight': 'meta_r',
      'Minus': 'minus', 'Equal': 'equal', 'BracketLeft': 'bracket_left', 'BracketRight': 'bracket_right', 'Semicolon': 'semicolon', 'Quote': 'apostrophe', 'Backquote': 'grave_accent', 'Backslash': 'backslash',
      'Comma': 'comma', 'Period': 'dot', 'Slash': 'slash', 'NumpadAdd': 'kp_add', 'NumpadSubtract': 'kp_subtract', 'NumpadEnter': 'kp_enter', 'CapsLock': 'caps_lock', 'Pause': 'pause'}
QC |= {'Key' + c.upper(): c for c in 'abcdefghijklmnopqrstuvwxyz'} | {'Digit' + c: c for c in '0123456789'} | {f'F{i}': f'f{i}' for i in range(1, 13)} | {f'Numpad{i}': f'kp_{i}' for i in range(10)}
CH = {' ': ('spc', 0), '\n': ('ret', 0), '\t': ('tab', 0), '-': ('minus', 0), '_': ('minus', 1), '=': ('equal', 0), '+': ('equal', 1), '[': ('bracket_left', 0), ']': ('bracket_right', 0), ';': ('semicolon', 0), ':': ('semicolon', 1),
      "'": ('apostrophe', 0), '"': ('apostrophe', 1), '`': ('grave_accent', 0), '~': ('grave_accent', 1), '\\': ('backslash', 0), '|': ('backslash', 1), ',': ('comma', 0), '<': ('comma', 1), '.': ('dot', 0), '>': ('dot', 1), '/': ('slash', 0), '?': ('slash', 1)}
CH |= {c: (c, 0) for c in 'abcdefghijklmnopqrstuvwxyz0123456789'} | {c.upper(): (c, 1) for c in 'abcdefghijklmnopqrstuvwxyz'} | {c: (str((i + 1) % 10), 1) for i, c in enumerate('!@#$%^&*()')}


class B:
    def __init__(s, name, no=1):
        """no 2: the second socket of the guest, for a program that looks at the picture while another one plays"""
        s.name = name; s.no = no; s.s = socket.socket(socket.AF_UNIX); s.s.settimeout(120); s.s.connect(f'{V}/{name}.qmp' + ('' if no == 1 else str(no))); s.f = s.s.makefile('rw'); s.f.readline(); s.q('qmp_capabilities')
    def q(s, c, **a):
        s.f.write(json.dumps({'execute': c, 'arguments': a}) + '\n'); s.f.flush()
        while True:
            r = json.loads(s.f.readline())
            if 'return' in r: return r['return']
            if 'error' in r: raise RuntimeError(r['error'])
    def ev(s, *e): s.q('input-send-event', events=list(e))
    def _k(s, c, down):
        """one key event, and wait until the guest has fetched it (interrupt 1): on a busy host QEMU's keyboard queue of 16 bytes overflows and letters are lost"""
        n = s.irq(1); s.ev({'type': 'key', 'data': {'down': down, 'key': {'type': 'qcode', 'data': c}}}); t = time.time()
        while time.time() - t < 12 and s.irq(1) <= n: time.sleep(0.004)
    def key(s, *k, delay=0.3, hold=0.07):
        c = [QC[x] for x in k]
        for x in c: s._k(x, True); time.sleep(0.02)
        time.sleep(hold)
        for x in c[::-1]: s._k(x, False); time.sleep(0.02)
        time.sleep(delay)
    def type(s, t, delay=0.035):
        for x in t:
            c, sh = CH[x]
            if sh: s._k('shift', True); time.sleep(0.02)
            s._k(c, True); time.sleep(0.03); s._k(c, False)
            if sh: time.sleep(0.02); s._k('shift', False)
            time.sleep(delay)
    def irq(s, n): m = re.search(rf'\n\s*{n}: (\d+)', s.q('human-monitor-command', **{'command-line': 'info irq'}).split('isa-i8259')[-1]); return int(m[1]) if m else 0
    def irq12(s): return s.irq(12)
    def served(s, n0, most=12):
        """wait until the guest has fetched the mouse packet (3 or 4 interrupts): QEMU adds up motion that is not fetched yet, on a slow host the way to the corner would be mixed with the way back"""
        t = time.time()
        while time.time() - t < most and s.irq12() < n0 + 3: time.sleep(0.01)
        time.sleep(0.004)
    def rel(s, dx, dy): n = s.irq12(); s.ev(*[{'type': 'rel', 'data': {'axis': a, 'value': int(v)}} for a, v in (('x', dx), ('y', dy))]); s.served(n)
    def flush(s, n=2):
        for _ in range(n): s.rel(0, 0)
    def btn(s, n, down): i = s.irq12(); s.ev({'type': 'btn', 'data': {'down': down, 'button': n}}); s.served(i)
    def mouse(s, dx, dy, reset_corner=False, click=False, double_click=False, click_btn=1, **k):
        if reset_corner:
            for _ in range(12): s.rel(-110, -110)
            s.flush()
        while dx or dy: a, c = max(-100, min(100, dx)), max(-100, min(100, dy)); s.rel(a, c); dx -= a; dy -= c
        s.flush()
        n = {1: 'left', 2: 'right', 3: 'middle'}[click_btn]
        for _ in range(2 if double_click else 0): s.btn(n, True); time.sleep(0.09); s.btn(n, False); time.sleep(0.09)
        if click: s.btn(n, True); time.sleep(0.8); s.btn(n, False); time.sleep(0.1)
    def where(s):
        """the pointer in a still picture: nudged by 6 points, the place that changes is the pointer (12 to 60 rows high: not the text cursor or the clock). None when more than the pointer moves"""
        w, h, a = s.pic(); s.rel(6, 0); t = time.time(); r = None
        while time.time() - t < 3:
            time.sleep(0.12); W, H, b = s.pic()
            if (w, h) != (W, H): break
            r = [y for y in range(h) if a[3 * w * y:3 * w * (y + 1)] != b[3 * w * y:3 * w * (y + 1)]] if a != b else None
            if r and len(r) >= 12: break
        s.rel(-6, 0)
        if not r or not 12 <= len(r) <= 60 or r[-1] - r[0] > 60: return None
        X = [k // 3 for y in r for k in range(3 * w) if a[3 * w * y + k] != b[3 * w * y + k]]; return None if max(X) - min(X) > 80 else (min(X), r[0])
    def move(s, x, y):
        s.mouse(0, 0, reset_corner=True); s.mouse(round(x), round(y)); time.sleep(0.2)
        for _ in range(4):          # on a busy host the guest drops a packet of 100 points now and then
            p = s.where() if 0 < x < 1100 else None
            if not p or abs(p[0] - x) <= 24 and abs(p[1] - y) <= 24: break
            s.mouse(round(x) - p[0], round(y) - p[1]); time.sleep(0.2)
    def click(s, x, y, double=False, btn=1): s.move(x, y); time.sleep(0.6); s.mouse(0, 0, click=not double, double_click=double, click_btn=btn)
    def snap(s, f):
        f = os.path.abspath(f); s.q('screendump', filename=f, format='png'); d = open(f, 'rb').read(33); return str(int.from_bytes(d[16:20], 'big')), str(int.from_bytes(d[20:24], 'big'))
    def pic(s): f = f'{V}/{s.name}.tmp{s.no}.ppm'; s.q('screendump', filename=f); d = open(f, 'rb').read(); h = d.split(b'\n', 3); w, n = map(int, h[1].split()); return w, n, h[3]
    def still(s, sec, most=100, rows=24):
        """until fewer than rows lines of the picture change for sec seconds (a blinking text cursor or the clock does not count)"""
        t0 = t = time.time(); p = s.pic()
        while time.time() - t < sec and time.time() - t0 < most:
            time.sleep(0.5); n = s.pic()
            if n[:2] != p[:2] or sum(n[2][k:k + 3 * n[0]] != p[2][k:k + 3 * n[0]] for k in range(0, 3 * n[0] * n[1], 3 * n[0])) >= rows: p = n; t = time.time()
        return round(time.time() - t0)
    def desk(s):
        """is the taskbar of Windows there (800x600), or a DOS box on the full screen?"""
        w, h, d = s.pic(); k = 3 * (574 * w + 300); return (w, h) == (800, 600) and sum(180 <= x <= 202 for x in d[k:k + 390]) > 300          # the strip above the buttons; the grey 192 is 184 in the 16-bit colour of QEMU
    def desktop(s, most=600):
        """wait for the desktop after a start or a game: taskbar and icons there and the picture still for 12 s (keys that come earlier open icons and menus at random)"""
        t = time.time()
        while time.time() - t < most:
            if s.desk():
                w, h, d = s.pic(); g = d[3 * (300 * w + 790):3 * (300 * w + 791)]
                if sum(d[3 * (y * w + x):3 * (y * w + x) + 3] != g for y in range(20, 440, 3) for x in range(4, 72, 3)) > 500: s.still(12, 60); return round(time.time() - t) if s.desk() else s.desktop(most - (time.time() - t))
            time.sleep(1)
        return None
    def stat(s): return {'ver': 1}


def act(b, A, d='.'):
    """one list of actions; the same words as gkey.py; returns the names of the pictures"""
    P = []
    for k in A:
        if isinstance(k, (int, float)) or k.replace('.', '').isdigit(): time.sleep(float(k))
        elif k[0] == '=': b.type(k[1:].replace('\\n', '\n'), 0.03)
        elif k[:2] == '@@': b.click(*map(int, k[2:].split(',')), double=True)
        elif k[0] == '@': b.click(*map(int, k[1:].split(',')))
        elif k[0] == '#': b.click(*map(int, k[1:].split(',')), btn=2)
        elif k[0] == '!': b.move(*map(int, k[1:].split(',')))
        elif k[0] == '~': b.mouse(*map(int, k[1:].split(',')))
        elif k in ('down', 'up'): b.btn('left', k == 'down'); time.sleep(0.3)
        elif k in ('click', 'dclick', 'rclick'): b.mouse(0, 0, click=k != 'dclick', double_click=k == 'dclick', click_btn=2 if k == 'rclick' else 1)
        elif k.startswith('hold:'): b.key(*k.split(':')[1].split('+'), hold=float(k.split(':')[2]))
        elif k == 'desk': print('desktop after', b.desktop(150), 's', flush=True)
        elif k.startswith('still:'): print('still after', b.still(float(k[6:])), 's', flush=True)
        elif k.startswith('snap:'): f = f'{d}/{k[5:]}.png'; P.append(f); print(k[5:], 'x'.join(b.snap(f)), flush=True)
        else: b.key(*k.split('+'), delay=0.4)
    return P


def start(name, snap=False, vga='cirrus', cdrom=None, cpu='pentium2,-apic'):
    k = f'{V}/{name}.qmp'; os.path.exists(k) and os.unlink(k)
    # -nodefaults: no CD-ROM and no floppy drive, as on the board
    c = ['nice', '-n', os.environ.get('QEMU_NICE', '19'), '/opt/homebrew/bin/qemu-system-i386', '-nodefaults', '-name', name, '-cpu', cpu, '-m', '128',
         '-drive', f'file={V}/{name}.img,format=raw,if=ide,index=0,cache=unsafe', *(['-snapshot'] if snap else []), *(['-cdrom', cdrom] if cdrom else []),
         '-vga', vga, '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220', '-device', 'adlib,audiodev=snd0,iobase=0x220', '-nic', 'none', '-rtc', 'base=localtime', '-display', 'none', '-qmp', f'unix:{k},server=on,wait=off', '-qmp', f'unix:{k}2,server=on,wait=off', '-pidfile', f'{V}/{name}.pid', *os.environ.get('QEMU_MORE', '').split()]          # (QEMU_MORE: further options)
    subprocess.Popen(c, stdin=subprocess.DEVNULL, stdout=open(f'{V}/{name}.log', 'w'), stderr=subprocess.STDOUT, start_new_session=True)
    for _ in range(100):
        time.sleep(0.2)
        if os.path.exists(k): return B(name)
    raise SystemExit(open(f'{V}/{name}.log').read())


def off(name, most=200):
    """Windows switches the virtual machine off itself (APM): QEMU ends"""
    b = B(name); b.key('Escape', delay=0.5); b.key('ControlLeft', 'Escape', delay=2); b.key('KeyU', delay=3); b.key('KeyS', delay=0.7); b.key('Enter', delay=1); t = time.time()
    while time.time() - t < most:
        time.sleep(1)
        if not os.path.exists(f'{V}/{name}.pid'): print('off after', round(time.time() - t), 's'); return True
    print('NOT OFF', b.snap(f'{V}/shots/{name}_off.png')); return False


if __name__ == '__main__':
    os.makedirs(V + '/shots', exist_ok=True); a = sys.argv[1:]; c, n = a[:2]; o = lambda k, d=None: a[a.index(k) + 1] if k in a else d
    if c == 'new': assert not os.path.exists(f'{V}/{n}.pid'), n + ' runs'; os.path.exists(f'{V}/{n}.img') and os.unlink(f'{V}/{n}.img'); subprocess.run(['cp', '-c', os.path.abspath(a[2]), f'{V}/{n}.img'], check=True); print('new', n)
    if c == 'start': start(n, '--snap' in a, o('--vga', 'cirrus'), o('--cdrom'), o('--cpu', 'pentium2,-apic')); print('started', n)
    if c == 'do': act(B(n), a[2:], V + '/shots')
    if c == 'off': off(n)
    if c == 'quit':
        try: B(n).q('quit')
        except (OSError, ValueError) as e: print(e)
