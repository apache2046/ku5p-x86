"""test_view.py [part ...]: checks of KU5View without the board and without a window on the screen (mkview.py first; python of .build/lab/venv). Parts, all but 'live' if none is named:
picture   a random picture in the middle of a black 1280x720 frame, for every window size of the board: cropped to exactly that window, every dot equal
live      the picture that is on the board now, the window's path against /screenshot.png of the host program (port 8652). Up to s29 with the old host program that is the board's frame buffer, which has nothing to do
          with the capture card: this finds exchanged colours. ku5_server.py takes it from the capture, too
scaler    which dot of the PC's picture is where in the frame: KU5View's arithmetic against the rule, and against the scaler itself (simulated by Verilator, if there is one), every dot of the frame
place     which dot is under the pointer: the picture has the place of each dot as its colour, macOS draws the window's layer into a file, and the dot seen there must be the one that is reported
control   keys, pointer, buttons, wheel, menus, windows that come and go: test_view.m makes the events, a stand-in of the host program on another UDP port writes down what comes
old       the same over HTTP, when nobody answers on the UDP port
cpu       the time of the processor
The pictures come from shared memory of this program, not from the capture card."""
import http.server, json, os, re, shutil, socket, struct, subprocess, sys, tempfile, threading, time, numpy as np
from multiprocessing import shared_memory
from PIL import Image
D = os.path.dirname(os.path.abspath(__file__)); W = os.path.normpath(D + '/../..'); A = W + '/.build/KU5View.app/Contents/MacOS/ku5view'; O = W + '/.build/test_view'; B = O + '/test_view'; NICE = ['nice', '-n', '15']
os.makedirs(O, exist_ok=True); mono = lambda: time.clock_gettime(time.CLOCK_MONOTONIC); r = np.random.default_rng(2); n_ok = n_bad = 0


def check(name, ok, *more):
    """a name that ends with ':' is printed with its details in any case"""
    global n_ok, n_bad; n_ok += bool(ok); n_bad += not ok; print('ok   ' if ok else 'WRONG', name, *(more if not ok or name.endswith(':') else ()), flush=True)


# ---------------------------------------------------------------- the others: host program, old host program, capture; and the window
class Board:
    """stands in for tools/ku5_server.py: answers questions for the state, writes down everything else with its time"""
    def __init__(s, port=0, **st):
        s.k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.k.bind(('127.0.0.1', port)); s.port = s.k.getsockname()[1]; s.log = []; s.asked = 0; s.quiet = False; s.ev = threading.Event()
        s.st = dict(v=2, w=800, h=600, leds=2, cx=0, cy=0, con=True, mouse=True); s.st.update(st); threading.Thread(target=s.loop, daemon=True).start()

    def loop(s):
        while 1:
            d, a = s.k.recvfrom(4096); t = mono(); e = json.loads(d)
            if 'state' in e:
                s.asked += 1
                if not s.quiet: s.k.sendto(json.dumps(s.st).encode(), a)
            elif 'sync' in e: s.ev.set()
            elif 'end' in e: s.k.close(); s.ev.set(); return
            else: s.log.append((t, e))

    def tell(s, m):
        s.ev.clear()
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as q: q.sendto(m, ('127.0.0.1', s.port))
        s.ev.wait(5)

    def take(s): s.tell(b'{"sync":1}'); l, s.log = s.log, []; return [e for _, e in l]                    # what has come since the last time
    def timed(s): s.tell(b'{"sync":1}'); l, s.log = s.log, []; return l
    def end(s): s.tell(b'{"end":1}')


class Old(http.server.BaseHTTPRequestHandler):
    """stands in for the HTTP side of the host program"""
    L = []
    def do_POST(s): Old.L.append((s.path, json.loads(s.rfile.read(int(s.headers['Content-Length']))))); s.send_response(204); s.end_headers()
    def log_message(s, *a): pass


class Pictures:
    """stands in for uvcrgb serve"""
    SIZE = 16384 + 32 * 1920 * 1080 * 3

    def __init__(s):
        s.name = f'/ku5view-test-{os.getpid()}'; s.m = shared_memory.SharedMemory(name=s.name[1:], create=True, size=s.SIZE); s.b = np.frombuffer(s.m.buf, np.uint8); s.n = 0; s.run = True
        struct.pack_into('<IIII', s.m.buf, 16, 1280, 720, 1280 * 720 * 3, 1); s.t = threading.Thread(target=s.beat, daemon=True); s.t.start()

    def beat(s):
        while s.run: struct.pack_into('<d', s.m.buf, 72, mono() + 5); time.sleep(0.1)                 # (ahead: a busy machine may stop this program for seconds)

    def put(s, bgr): s.n += 1; o = 16384 + s.n % 32 * 1920 * 1080 * 3; s.b[o:o + 1280 * 720 * 3] = bgr; struct.pack_into('<Qd', s.m.buf, 80 + 16 * (s.n % 32), s.n, mono()); struct.pack_into('<Q', s.m.buf, 0, s.n)
    def close(s): s.run = False; s.t.join(); del s.b; s.m.close(); s.m.unlink()


class View:
    """test_view.m: carries out commands, without a pause between them, and gives the answer to the last one"""
    def __init__(s, udp, http=None): s.p = subprocess.Popen([B, str(udp), str(http or web.server_port), pics.name], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

    def __call__(s, *lines):
        s.p.stdin.write(';'.join(lines) + '\n'); a = s.p.stdout.readline().rstrip('\n')
        if a.startswith(('unknown', 'A WINDOW')) or s.p.poll() is not None: raise RuntimeError(f'{lines}: {a}')
        return a

    def end(s): s.p.stdin.close(); return s.p.wait(20)


def free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as k: k.bind(('127.0.0.1', 0)); return k.getsockname()[1]


def build():
    c = subprocess.run([*NICE, 'clang', '-O2', '-fobjc-arc', '-Wall', '-Wno-unused', '-Wno-deprecated-declarations', '-o', B, D + '/test_view.m', *(x for f in ('Cocoa', 'QuartzCore', 'IOSurface', 'Metal', 'Accelerate') for x in ('-framework', f))], capture_output=True, text=True)
    if c.returncode or 'warning' in c.stderr: sys.exit(c.stderr[-3000:])


# ---------------------------------------------------------------- the picture
def picture():
    with tempfile.TemporaryDirectory() as T:
        for w, h in ((512, 384), (640, 400), (640, 480), (720, 400), (800, 600), (960, 600), (960, 720), (1024, 720), (1280, 700), (1280, 720)):
            p = r.integers(1, 256, (h, w, 3), dtype=np.uint8); a = np.zeros((720, 1280, 3), np.uint8); y, x = (720 - h) // 2, (1280 - w) // 2; a[y:y + h, x:x + w] = p; a[..., ::-1].tofile(T + '/a.raw')
            o = subprocess.run([A, '--test', T + '/o.png', T + '/a.raw'], capture_output=True, text=True); q = np.asarray(Image.open(T + '/o.png').convert('RGB')); e = int(np.abs(q.astype(int) - p).max()) if q.shape == p.shape else 999
            check(f'picture {w}x{h}:', o.returncode == 0 and e <= 1, o.stdout.strip().replace('\n', '; '), 'drawn', q.shape[1::-1], 'largest difference', e)


def live():
    import io, urllib.request
    fb = lambda: np.asarray(Image.open(io.BytesIO(urllib.request.urlopen('http://127.0.0.1:8652/screenshot.png', timeout=15).read())).convert('RGB')).astype(int)
    for k in range(6):
        with tempfile.TemporaryDirectory() as T: a = fb(); subprocess.run([A, '--test', T + '/o.png'], capture_output=True); v = np.asarray(Image.open(T + '/o.png').convert('RGB')).astype(int); b = fb()
        if np.array_equal(a, b) and v.shape == a.shape: break
        time.sleep(0.5)
    e = [100 * (np.abs(x - v).max(2) < 9).mean() for x in (a, a[..., ::-1])] if v.shape == a.shape else [0, 0]
    check(f'live against the frame buffer {a.shape[1]}x{a.shape[0]}:', e[0] > 99.9 and e[1] < 99, f'{e[0]:.2f} % of the dots equal; with red and blue exchanged {e[1]:.2f} % (wrong, too, if something moves or the picture is grey)')


# ---------------------------------------------------------------- the scaler of the board
MODES = ((320, 200), (320, 240), (400, 300), (512, 384), (640, 400), (640, 480), (800, 600), (1024, 768), (1280, 1024), (720, 400), (640, 350), (320, 400), (320, 480), (400, 600))      # (the last three: 320x200, 320x240, 400x300 of the S3 driver, every row twice)
EDGES = ((426, 240), (427, 240), (426, 241), (640, 360), (641, 360), (640, 361), (640, 700), (641, 700), (1024, 720), (1024, 721), (640, 768), (643, 481))           # (where the rule changes; odd sizes)


def rule(w, h):
    """the rule of soc/pc_video_scaler_720p.sv: column and row of the PC's picture at each dot of the frame, -1 in the border"""
    zx, zy = (3, 3) if w <= 426 and h <= 240 else (2, 2) if w <= 640 and h <= 360 else (2, 1) if h > w and w <= 640 else (1, 1)
    R = np.array([i for i in range(h) if h <= 720 or i % 16 != 15]); a, b = w * zx, len(R) * zy; x, y, n = (1280 - a) // 2, max(0, (720 - b) // 2), min(b, 720); m = np.full((720, 1280, 2), -1)
    m[y:y + n, x:x + a, 0] = np.arange(a) // zx; m[y:y + n, x:x + a, 1] = R[np.arange(n) // zy][:, None]; return m


def coded(m): q = np.where(m[..., 0] < 0, 0, (m[..., 1] + 1) << 12 | (m[..., 0] + 1)); return np.stack([q & 255, q >> 8 & 255, q >> 16], 2).astype(np.uint8).reshape(-1)          # a frame with places as colours (blue, green, red)


def flip(a, n):
    """n = 1: another colour in the middle"""
    a[3 * (360 * 1280 + 640)] ^= n; return a


def scaler():
    v = View(free_port()); sim = O + '/scaler/scalermap' if shutil.which('verilator') else None
    if sim:
        g = subprocess.run([*NICE, 'verilator', '--cc', '--exe', '--build', '-j', '2', '-O3', '--x-assign', 'fast', '-CFLAGS', '-O3', '-Wno-fatal', '-Wno-lint', '--timescale-override', '1ns/1ps', '--top-module', 'pc_video_scaler_720p', '-Mdir', O + '/scaler', '-o', 'scalermap',
                            W + '/soc/pc_video_scaler_720p.sv', D + '/scalermap.cpp'], capture_output=True, text=True)
        if g.returncode: check('the scaler can be built', False, g.stderr[-2000:]); sim = None
    for w, h in MODES + EDGES:
        v(f'map {w} {h} {O}/map'); a = np.fromfile(O + '/map', np.int16).reshape(720, 1280, 2); n = int((a != rule(w, h)).any(2).sum()); t = f'{int((a[..., 0] >= 0).sum())} dots of the picture in the frame, {n} differ from the rule'
        if sim and w <= 1024 and h <= 768:                                                 # (it takes no larger ones)
            subprocess.run([*NICE, sim, str(w), str(h), O + '/sim'], check=True); b = np.fromfile(O + '/sim', np.uint32).reshape(720, 1280).astype(int); k = int((np.stack([(b & 4095) - 1, (b >> 12) - 1], 2) != a).any(2).sum()); n += k; t += f', {k} from the simulated scaler'
        check(f'scaler {w}x{h}:', n == 0, t)
    v.end()


def place():
    f = Board(); v = View(f.port)
    for w, h in MODES:
        m = rule(w, h); f.st.update(w=w, h=h); pics.put(coded(m)); v('fresh', 'active 1'); v('cmd k') if '⌨' not in v('title') else 0; v('run 300'); ys, xs = np.nonzero(m[..., 0] >= 0); x0, y0 = xs.min(), ys.min(); cw, ch = xs.max() - x0 + 1, ys.max() - y0 + 1; bad = k = 0; far = 0
        for what, sx, sy in (('exact', cw, ch), ('exact', 2 * cw, 2 * ch), ('all', 1280, 720), ('exact', cw + 90, ch), ('exact', cw, ch + 61), ('blended', cw // 2, ch // 2), ('blended', cw * 5 // 7, ch * 5 // 7 + 40), ('blended', cw * 13 // 9 + 31, ch * 13 // 9)):
            v(f'crop {int(what != "all")}'); z = v(f'size {sx} {sy}').split()[:2]; assert z == [str(sx), str(sy)], z
            v(f'draw {O}/drawn'); q = np.fromfile(O + '/drawn', np.uint8).reshape(sy, sx, 4).astype(int); q = q[..., 2] << 16 | q[..., 1] << 8 | q[..., 0]; yy, xx = np.nonzero(q); L, T, R, U = xx.min(), yy.min(), xx.max() + 1, yy.max() + 1
            far = max(far, *(abs(a - b) for a, b in zip([float(x) for x in v('area').split()], (L, T, R - L, U - T)))); s = min(sx / cw, sy / ch)
            for x, y in [(int(x), int(y)) for x, y in zip(r.integers(0, sx, 120), r.integers(0, sy, 120))] + [(L, T), (R - 1, T), (L, U - 1), (R - 1, U - 1), (0, 0), (sx - 1, sy - 1)]:
                e, px, py = (int(i) for i in v(f'at {x} {y}').split()); c = q[y, x]
                if what != 'blended': k += 1; bad += not ((e == 1 and (py + 1) << 12 | (px + 1) == c) if c else e == 0); continue
                X, Y = int((x + 0.5 - (sx - cw * s) / 2) // s + x0), int((y + 0.5 - (sy - ch * s) / 2) // s + y0)                        # (no dot has a colour of its own here: the arithmetic of the enlargement, one dot of tolerance)
                if x0 < X < x0 + cw - 1 and y0 < Y < y0 + ch - 1: k += 1; d = m[Y - 1:Y + 2, X - 1:X + 2].reshape(-1, 2); bad += not (e == 1 and d[:, 0].min() <= px <= d[:, 0].max() and d[:, 1].min() <= py <= d[:, 1].max())
        check(f'place {w}x{h}:', bad == 0 and k > 800 and far <= 1.01, f'{k} places in 8 windows, {bad} wrong; the area without the Mac\'s pointer is off by {far:.2f} points at most')
    v.end()


# ---------------------------------------------------------------- control.   Flags of the modifier keys as macOS has them: what is down, and on which side
SHIFT, RSHIFT, CTRL, RCTRL, ALT, RALT, CMD, CAPS = 0x20002, 0x20004, 0x40001, 0x42000, 0x80020, 0x80040, 0x100008, 0x10000; UP = dict(release=1); W12 = 'run 12'                     # (12 ms: what waits has been sent, and the next movement may go at once)
COMBOS = {'Ctrl+Alt+Del': 'ControlLeft AltLeft Delete', 'Alt+Tab': 'AltLeft Tab', 'Alt+F4': 'AltLeft F4', 'Print Screen': 'PrintScreen', 'Windows 键': 'MetaLeft'}
def to(x, y, b=0): return dict(x=x, y=y, b=b)
def by(dx=0, dy=0, dz=0, b=0): return dict(dx=dx, dy=dy, dz=dz, b=b)
def keys(s): return [dict(k=k[1:], d=int(k[0] == '+')) for k in s.split()]


class Session:
    """a window of 800x600 points that shows 800x600 dots"""
    def __init__(s, f, http=None): s.f = f; s.v = View(f if isinstance(f, int) else f.port, http); pics.put(coded(rule(800, 600))); s.v('fresh', 'size 800 600', 'run 100')
    def __call__(s, name, want, *lines): s.v(*lines); g = s.f.take(); check(name, g == want, '\n      came  ', g, '\n      wanted', want)
    def title(s, name, part): t = s.v('title'); check(name, part in t if part else '⌨' not in t, t)
    def area(s, name, want='none'): a = s.v('area'); check(name, a == want, a)
    def do(s, *lines): s.v(*lines); s.f.take()


def host_keys():
    """the names of keys the host program knows"""
    sys.path.insert(0, W + '/tools')
    try: from ku5_keys import KEYS; return set(KEYS)
    except ImportError: from ku5_udp_server import DOM_CODE_TO_PS2_SET2 as K; return set(K) | {'NumLock', 'PrintScreen', 'ScrollLock', 'Pause', 'ContextMenu'}                  # (before ku5_server.py)


def control():
    f = Board(); s = Session(f); v = s.v; ALL = '0.00 0.00 800.00 600.00'; CAPSLOCK = keys('+CapsLock -CapsLock')
    s('off at the start: nothing is sent', [], 'active 1', 'move 10 10', 'move 20 20', 'down 1 20 20', 'up 1 20 20', 'wheel 1 0', 'key 0 1 0', 'key 0 0 0', f'flags 56 {SHIFT}', 'flags 56 0', 'out -1 5', 'run 300'); check('... nor asked', f.asked == 0); s.title('... the title says nothing', '')
    s('Cmd-K: control, the pointer of the PC comes at once', [to(30, 40)], 'move 30 40', 'cmd k', 'run 30'); s.title('... the title shows it', '控制中'); s.area('... no pointer of the Mac over the picture', ALL)

    # the pointer
    s('a movement is sent at once', [to(400, 300)], 'move 400 300'); s('... the next one not before 4 ms', [], 'move 401 300', 'move 402 301'); s('... then the latest place', [to(402, 301)], W12); s('... the same place not again', [], 'move 402 301', W12)
    s('left click: first the movement, then the button', [to(403, 301), to(500, 200), to(500, 200, 1), to(500, 200)], 'move 403 301', 'move 500 200', 'down 1 500 200', 'up 1 500 200', W12)
    s('right and middle button; others are not sent', [to(500, 200, 2), to(500, 200, 6), to(500, 200, 4), to(500, 200)], 'down 2 500 200', 'down 4 500 200', 'up 2 500 200', 'up 4 500 200', 'down 8 500 200', 'up 8 500 200')
    s('drag beyond the edges and back', [to(10, 599), to(10, 599, 1), to(0, 599, 1), to(0, 300, 1), to(5, 6, 1), to(799, 0, 1), to(799, 0)], 'down 1 10 599', W12, 'move -50 700', W12, 'move -90 300', W12, 'move 5 6', W12, 'move 2000 -9', W12, 'up 1 2100 -9', W12)
    s('the pointer leaves: to the edge, then nothing', [to(700, 300), to(799, 310)], 'move 700 300', W12, 'out 805 310', W12, 'move 900 400', 'wheel 1 0', 'down 1 900 400', 'up 1 900 400', W12); s('... and comes back', [to(790, 310)], 'move 790 310', W12)
    s('a window with black borders: no clicks and no wheel there', [to(0, 300)], 'size 1000 600', 'move 50 300', 'down 1 50 300', 'up 1 50 300', 'wheel 1 0', W12); s('... the picture begins at 100', [to(1, 300)], 'down 1 99 300', 'up 1 99 300', 'move 101 300', W12); s.do('size 800 600', 'run 20')
    s('wheel: one step for a notch, however fast', [to(9, 9), by(dz=1), by(dz=1), by(dz=-1)], 'move 9 9', 'wheel 0.1 0', 'wheel 7 0', 'wheel -0.3 0'); s('... with a button down', [to(9, 9, 1), by(dz=1, b=1), to(9, 9)], 'down 1 9 9', 'wheel 1 0', 'up 1 9 9')
    s('trackpad: a step for 40 points, a new gesture starts from 0', [by(dz=1), by(dz=2), by(dz=-4), by(dz=-1)], 'wheel 15 1 1', 'wheel 15 1 2', 'wheel 15 1 2', 'wheel 100 1 2', 'wheel -200 1 2', 'wheel 39 1 1', 'wheel -39 1 1', 'wheel -2 1 2')

    # keys
    s('a key, repeated', keys('+KeyA +KeyA +KeyA -KeyA'), 'key 0 1 0', 'key 0 1 0', 'key 0 1 0', 'key 0 0 0', 'key 0 0 0')
    s('modifier keys, left and right', keys('+ShiftLeft +KeyI -KeyI +ShiftRight -ShiftLeft -ShiftRight +ControlRight +AltRight -AltRight -ControlRight'), f'flags 56 {SHIFT}', f'key 34 1 {SHIFT}', f'key 34 0 {SHIFT}', f'flags 60 {SHIFT | RSHIFT}', f'flags 56 {RSHIFT}', 'flags 60 0', f'flags 62 {RCTRL}', f'flags 61 {RCTRL | RALT}', f'flags 61 {RCTRL}', 'flags 62 0')
    s('Ctrl+Alt+Del', keys('+ControlLeft +AltLeft +Delete -Delete -ControlLeft -AltLeft'), f'flags 59 {CTRL}', f'flags 58 {CTRL | ALT}', f'key 117 1 {CTRL | ALT}', f'key 117 0 {CTRL | ALT}', f'flags 59 {ALT}', 'flags 58 0'); s('events that do not tell the side', keys('+ShiftLeft -ShiftLeft'), 'flags 56 0x20000', 'flags 56 0')
    v(*(f'key {c} {d} 0' for c in range(128) for d in (1, 0))); g = f.take(); names = [e['k'] for e in g[::2]]; known = host_keys()
    need = {'NumLock', 'PrintScreen', 'ScrollLock', 'Pause', 'ContextMenu'} | {f'F{i}' for i in range(1, 13)} | {'Key' + chr(i) for i in range(65, 91)} | {f'{x}{i}' for x in ('Digit', 'Numpad') for i in range(10)}; check('every key: down and up, with a name the host knows', g == [e for n in names for e in keys(f'+{n} -{n}')] and set(names) <= known and need <= set(names), set(names) - known, need - set(names))
    v(f'flags 56 {SHIFT}', f'key 0 1 {SHIFT}', f'flags 55 {SHIFT | CMD}'); g = f.take(); check('Cmd goes down: what is held goes up', g[:2] == keys('+ShiftLeft +KeyA') and sorted(g[2:], key=str) == keys('-KeyA -ShiftLeft'), g)
    s('... combinations with Cmd stay with the Mac', [], f'key 8 1 {SHIFT | CMD}', f'flags 55 {SHIFT}', f'key 8 0 {SHIFT}'); s('... Shift is still down when the next letter comes', keys('+ShiftLeft +KeyB -KeyB -ShiftLeft'), f'key 11 1 {SHIFT}', f'key 11 0 {SHIFT}', 'flags 56 0')
    s('Cmd+Option+Esc: no Alt for the PC, whatever goes up first', [], f'flags 55 {CMD}', f'flags 58 {CMD | ALT}', f'key 53 1 {CMD | ALT}', f'flags 55 {ALT}', 'flags 58 0'); s('... Alt alone, afterwards', keys('+AltLeft -AltLeft'), f'flags 58 {ALT}', 'flags 58 0')
    s('Caps Lock: a press for each change of the light', CAPSLOCK * 2, f'flags 57 {CAPS}', f'flags 57 {CAPS}', 'flags 57 0'); s('Shift and click', [to(50, 50)] + keys('+ShiftLeft') + [to(50, 50, 1), to(50, 50)] + keys('-ShiftLeft'), W12, 'move 50 50', f'mods {SHIFT}', 'down 1 50 50', 'up 1 50 50', 'flags 56 0')

    # the window is in front, or not
    s('the window loses the keyboard: the last movement, then everything goes up', keys('+KeyA') + [to(60, 60), to(60, 60, 1), to(61, 61, 1), to(62, 62, 1), UP], W12, 'key 0 1 0', 'move 60 60', W12, 'down 1 60 60', 'move 61 61', 'move 62 62', 'active 0', 'run 20')
    s.title('... the title shows a pause', '控制暂停'); s.area('... the Mac\'s pointer is back'); n = f.asked; s('... nothing more is sent', [], 'key 0 0 0', 'up 1 62 62', 'key 1 1 0', 'key 1 0 0', 'move 70 70', 'wheel 1 0', 'down 1 70 70', 'up 1 70 70', 'run 500'); check('... nor asked', f.asked == n)
    s('in front again: the place is sent, modifier keys pressed for the Mac are not', [to(70, 70)], f'mods {SHIFT | ALT}', 'active 1', 'run 20', f'flags 56 {ALT}', 'flags 58 0', W12); s.title('... the title', '控制中'); back = [UP, to(70, 70)]
    s('Caps Lock has changed meanwhile: the PC follows', back + CAPSLOCK, 'active 0', f'mods {CAPS}', 'active 1', 'run 20'); f.st['leds'] = 6; s('... and back', back + CAPSLOCK, 'active 0', 'mods 0', 'active 1', 'run 20')
    s('... no press when it has not changed on the Mac', back, 'active 0', 'active 1', 'run 20'); s('... nor when the PC is right already', back, 'active 0', f'mods {CAPS}', 'active 1', 'run 20'); f.st['leds'] = 2; s('... nor then', back, 'active 0', 'mods 0', 'active 1', 'run 20')
    s('control is switched on, and Caps Lock is on', back + CAPSLOCK, 'cmd k', f'mods {CAPS}', 'cmd k', 'run 20'); s('... off', CAPSLOCK, 'flags 57 0'); s('a menu is opened: keys go up', keys('+KeyA') + [UP], 'key 0 1 0', 'menu 半尺寸', 'key 0 0 0'); s.do('size 800 600', 'run 20')

    # game mode
    s('Cmd-G: movement', [UP, by(3, 4), by(2, -4)], 'cmd g', W12, 'by 3 -4', 'by 1 0', 'by 0 2', 'by 1 2', W12); check('... the pointer is captured', v('held') == '1'); s.title('... the title', '游戏模式'); s.area('... no area without the Mac\'s pointer')
    s('... buttons and wheel', [by(5, -5), by(1, -1), by(b=1), by(dz=1, b=1), by(2, 0, b=1), by()], 'by 5 5', 'by 1 1', 'down 1 0 0', 'wheel 1 0', W12, 'by 2 0', 'up 1 0 0', W12)
    s('Control+Option leaves it, no lonely Alt for the PC', keys('+ControlLeft') + [UP, to(80, 80)], 'move 80 80', f'flags 59 {CTRL}', f'flags 58 {CTRL | ALT}', f'flags 59 {ALT}', 'flags 58 0', W12); s.title('... control goes on', '控制中')
    s('it ends when the window loses the keyboard', [UP, by(1, -1), UP, to(80, 80), to(85, 85)], 'cmd g', 'by 1 1', 'active 0', W12, 'active 1', W12, 'move 85 85', W12); s('Cmd-K: off', keys('+KeyA') + [UP], 'key 0 1 0', 'cmd k', 'key 0 0 0', 'move 90 90', 'run 300'); s.title('... the title', '')
    s('Cmd-G from there', [by(1, -1)], 'cmd g', 'run 30', 'by 1 1', W12); s.title('... the title', '游戏模式'); s('Cmd-G again leaves it', [UP, to(80, 80)], 'move 80 80', 'cmd g', W12)

    # menu
    M = v('menus'); check('the menu: control, game mode, their keys', '[键盘鼠标控制板子|k|1|1]' in M and re.search(r'\[游戏模式[^|]*⌃⌥[^|]*\|g\|0\|1\]', M) and '⌘ 组合键' in M, M)
    for state in ('on', 'off'):
        for t, k in COMBOS.items():
            v(f'menu 发送 {t}', 'run 150'); l = f.timed(); k = k.split(); check(f'menu: {t}, control {state}', [e for _, e in l] == keys(' '.join('+' + x for x in k) + ' ' + ' '.join('-' + x for x in k[::-1])) and l[len(k)][0] - l[len(k) - 1][0] > 0.05, l)
        if state == 'on': s.do('cmd k', 'run 1200')
    s('control on again', [to(80, 80)], 'cmd k', 'run 30')

    # pace: 1000 events in 100 ms; then everything in any order
    v(W12); t = float(v('burst 1000 100')); v(W12); l = f.timed(); g = [1000 * (b[0] - a[0]) for a, b in zip(l, l[1:])]
    check(f'1000 movements in {t:.0f} ms:', t / 8 < len(l) <= t / 4 + 3 and l[-1][1] == to(100 + 999 % 400, 100 + 999 % 300) and np.median(g) > 3.5, f'{len(l)} sent, {np.median(g):.1f} ms between them, the last one is the last')
    q = np.random.default_rng(5); s.do('move 1 1', W12); btn = 0; want, typed, steps = [], [], []; last = to(1, 1); t = mono()
    for i in range(1500):
        k = q.integers(0, 10); x, y = int(q.integers(0, 800)), int(q.integers(0, 600))
        if k < 6: v(f'move {x} {y}'); last = to(x, y, btn)
        elif k == 6: b = int(q.choice([1, 2, 4])); btn ^= b; v(f'{"down" if btn & b else "up"} {b} {x} {y}'); last = to(x, y, btn); want.append(last)
        elif k == 7: v('wheel 1 0'); steps.append(last)
        elif k == 8: c = int(q.integers(0, 3)); v(f'key {c} 1 0', f'key {c} 0 0'); n = ('KeyA', 'KeyS', 'KeyD')[c]; typed += keys(f'+{n} -{n}')
        else: v(f'run {int(q.integers(1, 7))}')
    v(W12); t = 1000 * (mono() - t); g = f.take(); now = to(1, 1); changes, turned = [], []; before = True; moves = 0
    for e in g:
        if 'x' in e:
            if e['b'] != now['b']: changes.append(e); before &= (now['x'], now['y']) == (e['x'], e['y'])
            else: moves += 1
            now = e
        elif 'dz' in e: turned += [now] * e['dz']
    check('1500 events in any order: every change of a button, where it was', changes == want and len(want) > 100, len(changes), len(want)); check('... the pointer was there before', before); check('... the last place is the last one', now == last, now, last); check('... all keys', [e for e in g if 'k' in e] == typed)
    check('... all steps of the wheel, where they were', turned == steps); check('... not too often:', moves <= t / 4 + len(want) + len(steps) + 1, f'{moves} movements in {t:.0f} ms')
    for b in (1, 2, 4): v(f'up {b} 400 300')

    # the PC and the host program change
    s.do('move 400 300', W12); f.st.update(w=640, h=480); pics.put(coded(rule(640, 480))); s('the PC changes its picture: nothing is sent by itself', [], 'run 300'); s('... the new places count', [to(20, 40), to(639, 479)], 'move 100 100', W12, 'move 719 539', W12)
    for i in range(20): pics.put(flip(coded(rule(640, 480)), i & 1)); v('run 100')                       # (the window cuts the wider border off after 1.5 s, if the picture changes at all)
    s('... also when the window shows less of the frame', [to(80, 80)], 'move 100 100', W12); s.area('... area', ALL)
    f.st['mouse'] = False; v('run 400'); s.area('the PC does not listen to a mouse: the Mac\'s pointer stays'); f.st['mouse'] = True; v('run 400'); s.area('... it does again', ALL)
    f.quiet = True; v('run 2200'); s.title('the host program is silent: title', '没有应答'); s.area('... the Mac\'s pointer is back'); f.quiet = False; v('run 500'); s.title('... it speaks again', '控制中'); s.area('... area', ALL)
    port = f.port; f.end(); v('run 300'); s.title('the host program has ended', '没有应答'); s.f = f = Board(port, w=640, h=480); v('run 500'); s.title('... a new one', '控制中'); s('... gets the events', [to(16, 16)] + keys('+KeyA -KeyA'), 'move 20 20', W12, 'key 0 1 0', 'key 0 0 0')
    check('the program ends', v.end() == 0); check('... and leaves nothing pressed', f.take() == [UP])

    # an FPGA with the old link does not tell the size of its picture; nobody at all
    f = Board(v=1, w=0, h=0, leds=0, mouse=False, con=False); s = Session(f); s('version 1 of the link: the pointer is captured, movement as datagrams', [by(2, -2)] + keys('+ControlLeft') + [UP], 'active 1', 'cmd k', 'run 30', 'by 2 2', W12, f'flags 59 {CTRL}', f'flags 58 {CTRL | ALT}', 'by 1 1', W12); s.title('... Control+Option ends it', ''); s.v.end()
    f = Board(v=0, w=0, h=0, leds=0, mouse=False, con=False); s = Session(f); s('the board has not reported yet: keys only', keys('+KeyA -KeyA'), 'active 1', 'move 5 5', 'cmd k', 'run 30', 'move 6 6', 'key 0 1 0', 'key 0 0 0'); s.title('... the title', '板子没有应答')
    f.st.update(v=2, w=800, h=600, mouse=True); s('... it does: the pointer comes', [to(6, 6)], 'run 300'); s.title('... the title', '控制中'); s.v.end()
    p = free_port(); s = Session(p, free_port()); s.v('active 1', 'move 5 5', 'cmd g', 'run 200'); s.title('nobody is there: the title says so', '没有应答'); check('... Cmd-G does not capture the pointer', s.v('held') == '0'); s.v('cmd k', 'cmd k', 'run 200', 'cmd g', 'run 50'); check('... nor after Cmd-K', s.v('held') == '0'); s.f = Board(p); s('... until somebody comes', [to(5, 5), to(6, 6)], 'run 500', 'move 6 6', W12); s.title('... title', '控制中'); s.v.end(); s.f.take(); s.v = View(s.f.port); s('the program ends just after a combination from the menu: its keys go up', keys('+AltLeft +F4 -F4 -AltLeft'), 'menu 发送 Alt+F4', 'run 20', 'quit')


def old():
    for what, f, wait in (('no UDP port', None, 100), ('a UDP port that never answers', Board(), 900)):
        if f: f.quiet = True
        Old.L.clear(); s = Session(f or free_port()); v = s.v; v('active 1', 'key 0 1 0', 'key 0 0 0', 'by 5 5', 'cmd k')
        if f: v('run 2500'); s.title('a busy host program gets 3 s', '正在连接')
        v(f'run {wait}'); s.title(f'{what}: HTTP', '⌃⌥ 释放'); check('... the pointer is captured', v('held') == '1')
        v('key 4 1 0', 'key 4 0 0', f'flags 56 {SHIFT}', f'key 34 1 {SHIFT}', f'key 34 0 {SHIFT}', 'flags 56 0', 'run 60', 'by 300 -40', 'run 60', 'by -3 7', 'run 60', 'down 1 0 0', 'up 1 0 0', 'run 60', 'key 53 1 0', f'flags 59 {CTRL}', f'flags 58 {CTRL | ALT}', 'key 0 1 0')
        s.title('... Control+Option ends it', ''); v('menu 发送 Ctrl+Alt+Del', f'run {wait + 2500 * bool(f)}'); v.end(); L = list(Old.L); m = [e for u, e in L if u == '/hid' and e['t'] == 'm']; g = [('+' if e['d'] else '-') + e['c'] for u, e in L if u == '/hid' and e['t'] == 'k']
        check('... keys in order, nothing left pressed, nothing from before and after', ' '.join(g[:8]) == '+KeyH -KeyH +ShiftLeft +KeyI -KeyI -ShiftLeft +Escape +ControlLeft' and sorted(g[8:]) == ['-ControlLeft', '-Escape'], g)
        check('... movement adds up, at most 127 in a packet', (sum(e['dx'] for e in m), sum(e['dy'] for e in m)) == (297, 33) and max(abs(e['dx']) for e in m) <= 127, m); check('... click', [e['b'] for e in m if not e['dx'] and not e['dy']] == [1, 0], m); check('... menu', [e['keys'] for u, e in L if u == '/hotkey'] == [['ControlLeft', 'AltLeft', 'Delete']], L[-3:])


def cpu():
    """60 different pictures a second.   (Without a screen: the compositor's part is missing)"""
    f = Board(); s = Session(f); v = s.v; v('active 1'); run = True; two = [flip(coded(rule(800, 600)), i) for i in (0, 1)]

    def feed():
        t = mono(); i = 0
        while run: pics.put(two[i & 1]); i += 1; t += 1 / 60; time.sleep(max(0, t - mono()))
    h = threading.Thread(target=feed); h.start(); v('run 500'); u = [float(v('cpu 4000 0'))]; v('cmd k', 'run 300'); u += [float(v(f'cpu 4000 {n}')) for n in (0, 125, 1000)]; run = False; h.join(); v.end()
    check('processor:', u[2] - u[0] < 3, 'control off %.1f %%, on %.1f %%, with 125 movements a second %.1f %%, with 1000 %.1f %%' % tuple(u))


PARTS = dict(picture=picture, live=live, scaler=scaler, place=place, control=control, old=old, cpu=cpu); todo = sys.argv[1:] or [p for p in PARTS if p != 'live']
if set(todo) - set(PARTS): sys.exit(__doc__)
build(); web = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Old); threading.Thread(target=web.serve_forever, daemon=True).start(); pics = Pictures()
try:
    for p in todo: PARTS[p]()
finally: pics.close(); web.shutdown()
print(f'{n_ok} right, {n_bad} wrong'); sys.exit(n_bad != 0)
