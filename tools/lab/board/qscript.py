"""qscript.py GUEST script.py [arguments]: runs a script for the board unchanged against a Windows 98 guest in QEMU (qbd.py), for example  SLOW=3 python3 -B qscript.py gb wingames.py qemu tribes,mtm
What the script gets instead of the board: bd.B is qbd.B(GUEST); start.py starts the guest afresh (its writes are thrown away afterwards); gfile.Guest reads files from the image of the guest; opendos.py runs in this process;
the JTAG probe (ku5_jtag_probe.py --fps N) is answered by counting the different pictures of the guest over N seconds (half drawn pictures count too: this says that something moves, not how fast the game is).
Every other program and every network connection is refused, so that nothing can reach the real board. Results and pictures of the script: LAB/games_vm/qlab/board (res64/, frames/).
A slow host: the clock of the guest falls behind (to less than half the speed when the host is busy) and GRUN.EXE ends a program minutes later than the script expects, therefore the look for the DOS box ('wg.png' in wingames.py, dosbox.open_box) waits until the desktop is back; SLOW=n makes the pauses in every script n times as long"""
import labpath
import hashlib, json, os, runpy, subprocess, sys, threading, time, types, urllib.request
REAL = labpath.LAB; Q = REAL + '/games_vm/qlab'; HERE = os.path.dirname(os.path.abspath(__file__)); guest, script, args = sys.argv[1], sys.argv[2], sys.argv[3:]
import qbd
V = qbd.V = REAL + '/games_vm'                  # the images stay where they are, the results of the script go to qlab
for d in ('board/frames', 'board/res64', 'board/img'): os.makedirs(f'{Q}/{d}', exist_ok=True)
open(Q + '/board/server_run.log', 'a').close(); os.path.lexists(Q + '/venv') or os.symlink(REAL + '/venv', Q + '/venv'); labpath.LAB = Q; labpath.PY = Q + '/venv/bin/python'
run0, popen0, sleep0 = subprocess.run, subprocess.Popen, time.sleep; slow = float(os.environ.get('SLOW', '1')); own = os.path.basename(script) in ('wingames.py', 'newgames.py'); new = os.path.basename(script) == 'newgames.py'      # these read SLOW themselves; newgames.py starts from the bare desktop and waits itself


def desk(p):
    """the taskbar of Windows at 800x600, or a DOS box on the full screen"""
    w, h, d = p; k = 3 * (574 * w + 300); return (w, h) == (720, 400) or (w, h) == (800, 600) and sum(180 <= x <= 202 for x in d[k:k + 390]) > 300          # (as qbd.B.desk)
def isbox(p): return p[:2] == (800, 600) and 0.15 < p[2].count(b'\0\0\0') / 480000 < 0.62


class G(qbd.B):
    def back(s, most=900):
        t = time.time()
        while not desk(s.pic()) and time.time() - t < most: sleep0(1)
        if time.time() - t > 2: print(f'   (waited {time.time() - t:.0f} s for the desktop)', flush=True)
        s.still(6, 30)
        if isbox(s.pic()): s.click(400, 250); sleep0(1.5); s.click(400, 300); sleep0(1.5)          # QEMU: the first click after a full screen program is lost
    def key(s, *k, delay=0.3, hold=0.07): super().key(*k, delay=delay * (slow if delay >= 0.8 else 1), hold=hold)
    def snap(s, f):
        if os.path.basename(f) in ('wg.png', 'dosbox_w.png') and not new: s.back()
        return super().snap(f)


cur = [None]
def ready(b):
    """the desktop, and one DOS box: on a slow guest the scripts would open several before the first one is there"""
    b.desktop(500)
    for _ in range(0 if new else 3):
        if isbox(b.pic()) or not desk(b.pic()): return b
        b.key('ControlLeft', 'Escape', delay=3); b.key('KeyR', delay=4); b.type('command\n'); t = time.time()
        while not isbox(b.pic()) and time.time() - t < 60: sleep0(1)
        sleep0(3)
    return b
def conn(port=None): cur[0] = cur[0] or ready(G(guest)); return cur[0]
M = types.ModuleType('bd'); M.B = conn; sys.modules['bd'] = M


class Files:
    def __init__(s, port=None, part=314572800): s.d = 'C:/' if part == 32256 else 'D:/'
    def read(s, path):
        sys.path.append(REAL + '/dl_games/_tools'); from img import Img
        try: return Img(f'{V}/{guest}.img').read(s.d + path)
        except subprocess.CalledProcessError: raise FileNotFoundError(path)
F = types.ModuleType('gfile'); F.Guest = Files; sys.modules['gfile'] = F; os.path.lexists(Q + '/games_ref') or os.symlink(REAL + '/games_ref', Q + '/games_ref')
import dosbox                                   # its test for the desktop: the green 0/128/128 is 0/120/120 in the 16-bit colour of QEMU
dosbox.desktop = lambda a: a.shape[:2] == (600, 800) and (abs(a - [0, 128, 128]).max(axis=2) < 14).mean() > 0.35

import run as runpy_                            # the same for the grey of its Run dialog: 192 is 184
def dialog(b):
    import numpy as np; from PIL import Image
    f = labpath.LAB + '/board/run_w.png'; s = b.snap(f); a = np.asarray(Image.open(f).convert('RGB')).astype(int); h = a.shape[0]; r = a[h - 185:h - 45, 14:340]; return a.shape[1] >= 640 and (np.abs(r - 192).max(axis=2) < 12).mean() > 0.5 and (r.sum(axis=2) > 740).mean() > 0.05
runpy_.dialog = dialog


def nonet(*a, **k): raise RuntimeError('no network here: ' + str(a[:1]))
urllib.request.urlopen = nonet


class Probe:
    """different pictures a second, over the guest's second QMP socket"""
    def __init__(s, sec): s.sec = float(sec); s.n = s.k = 0; s.t = threading.Thread(target=s.go); s.t.start(); s.returncode = 0
    def go(s):
        b = qbd.B(guest, 2); old = None; t = time.time()
        while time.time() - t < s.sec: h = hashlib.md5(b.pic()[2]).digest(); s.k += 1; s.n += h != old; old = h
        s.dt = time.time() - t; b.s.close()
    def out(s): f = round((s.n - 1) / s.dt, 2); return f'=== SUMMARY ({s.dt:.2f}s): avg_uniq_fps={f:.2f} fps  QEMU, no board, {s.k} pictures looked at ===\nPMU_JSON ' + json.dumps(dict(mode='fps', seconds=round(s.dt, 3), mhz=None, valid=False, reason='QEMU, no board', events_per_clock=None, mips=None, fps=f, vs=None, fps_reason='', counters={})) + '\n'
    def communicate(s, *a, **k): s.t.join(); return s.out(), ''
    def wait(s, *a): s.t.join(); return 0


class Dump:
    """--dump: instructions retired; here the program counter of the guest, so that 'alive' in moregames.py means something"""
    returncode = 0; n = 0
    def communicate(s, *a, **k):
        sleep0(0.7); r = conn().q('human-monitor-command', **{'command-line': 'info registers'}); Dump.n += 1; h = int(hashlib.md5(r.encode()).hexdigest()[:8], 16); return f'ret_insns={h}\n', ''


def fresh():
    """a fresh start of Windows; what the guest writes is thrown away"""
    if cur[0]:
        try: cur[0].q('quit')
        except (OSError, ValueError): pass
        cur[0] = None; sleep0(3)
    elif os.path.exists(f'{V}/{guest}.pid'):
        try: qbd.B(guest).q('quit')
        except (OSError, ValueError): pass
        sleep0(3)
    qbd.start(guest, snap=True).s.close(); t = time.time(); cur[0] = ready(G(guest)); print(f'   (Windows started in {time.time() - t:.0f} s)', flush=True)


def fake(a):
    a = [str(x) for x in a] if isinstance(a, (list, tuple)) else [str(a)]
    if any(x.endswith('ku5_jtag_probe.py') for x in a): return Probe(a[a.index('--fps') + 1]) if '--fps' in a else Dump()
    if any(x.endswith('opendos.py') for x in a): runpy.run_path(HERE + '/opendos.py', run_name='__main__'); return None
    if any(x.endswith('start.py') for x in a): fresh(); return None
    raise RuntimeError('not allowed in QEMU: ' + ' '.join(a)[:200])


def mine(a): return isinstance(a, list) and (a[0].startswith('/opt/homebrew/bin/m') or a[:2] + a[3:4] == ['nice', '-n', '/opt/homebrew/bin/qemu-system-i386'])       # mtools for gfile, and QEMU itself
def run(a, *r, **k):
    if mine(a): return run0(a, *r, **k)
    p = fake(a); return subprocess.CompletedProcess(a, 0, p.communicate()[0] if p else '', '')


subprocess.run = run; subprocess.Popen = lambda a, *r, **k: popen0(a, *r, **k) if mine(a) else fake(a)
f = script if os.path.exists(script) else HERE + '/' + script; sys.argv = [f] + args; sys.path.insert(0, HERE); print('guest', guest, '| script', os.path.basename(f), ' '.join(args), '| results in', Q + '/board', flush=True)
g = {'__name__': '__main__', '__file__': f}
if slow != 1 and not own: T = types.ModuleType('time'); T.__dict__.update(time.__dict__); T.sleep = lambda x: sleep0(x * slow if x >= 3 else x); sys.modules['time'] = T      # only the pauses of the script itself (qbd has the real module)
exec(compile(open(f).read(), f, 'exec'), g)
