"""vm.py : QEMU guests for the Linux image (files below .build/lab/linux/run)
  vm.py start NAME PROFILE [more qemu options]      detached, nice 10.  PROFILE build: 4 processors, 2 GB, Pentium II;  board: the processor of the board, 128 MB
  vm.py sh NAME TIMEOUT 'command'                   run a command in the root shell on the serial line, print its output and exit code
  vm.py script NAME TIMEOUT FILE [args]             the same for a script file (through the shared directory)
  vm.py log NAME [N]                                the last N lines of the serial line
  vm.py wait NAME REGEX TIMEOUT                     wait until the serial log matches
  vm.py shot NAME FILE.png                          picture of the screen
  vm.py keys NAME STEP ...                          key, key*N, ~SECONDS, =text, @picture.png, m:DX,DY  b:N (mouse)
  vm.py mon NAME 'command' ...
  vm.py job LABEL FILE [args]  (runs share/FILE in the build guest in the background, output share/log/LABEL.log)    vm.py jobwait LABEL SECONDS
  vm.py kill NAME | list"""
import os, re, signal, socket, subprocess, sys, time
W = os.path.abspath(os.path.dirname(os.path.abspath(__file__)) + '/../../../..'); L = W + '/.build/lab/linux'; D = L + '/run'; SHARE = L + '/share'
os.makedirs(D, exist_ok=True); os.makedirs(SHARE, exist_ok=True)
CORE = 'base,vendor=GenuineIntel,family=5,model=8,stepping=12,level=1,fpu=on,pse=on,tsc=on,cx8=on,pge=on,cmov=on,mmx=on'
PROF = {'build': ['-M', 'pc,acpi=on', '-cpu', 'pentium2', '-m', '2048', '-smp', '4', '-accel', 'tcg,thread=multi,tb-size=512', '-nic', 'none', '-display', 'none'],
        'board': ['-M', 'pc-i440fx-9.0,acpi=off,hpet=off', '-cpu', CORE, '-m', '128', '-smp', '1', '-accel', 'tcg,thread=single', '-nic', 'none', '-display', 'none', '-rtc', 'base=localtime']}


def path(n, e): return f'{D}/{n}.{e}'


def start(n, prof, more):
    for e in ('mon', 'ser'):
        if os.path.exists(path(n, e)): os.unlink(path(n, e))
    c = ['nice', '-n', '10', '/opt/homebrew/bin/qemu-system-i386', '-name', 'lnx_' + n, *PROF[prof], '-monitor', f'unix:{n}.mon,server=on,wait=off',
         '-chardev', f'socket,id=s0,path={n}.ser,server=on,wait=off,logfile={n}.log,logappend=off', '-serial', 'chardev:s0', '-pidfile', path(n, 'pid')]
    if prof == 'build': c += ['-virtfs', f'local,path={SHARE},mount_tag=host,security_model=none,id=host']
    c += more
    with open(path(n, 'out'), 'w') as o: p = subprocess.Popen(c, cwd=D, stdin=subprocess.DEVNULL, stdout=o, stderr=o, start_new_session=True)
    time.sleep(2)
    if p.poll() is not None: print('ended:', open(path(n, 'out')).read()); return 1
    print('started', n, 'pid', p.pid); return 0


def conn(n, e):
    s = socket.socket(socket.AF_UNIX); cwd = os.getcwd(); os.chdir(D)
    try: s.connect(f'{n}.{e}')
    finally: os.chdir(cwd)
    return s


def mon(n, *cmds):
    s = conn(n, 'mon'); s.settimeout(30); o = b''
    def rd():
        b = b''
        while not b.endswith(b'(qemu) '):
            x = s.recv(65536)
            if not x: break
            b += x
        return b
    rd()
    for c in cmds: s.sendall(c.encode() + b'\n'); o += rd().partition(b'\n')[2].replace(b'(qemu) ', b'')
    s.close(); return re.sub(rb'\x1b\[[0-9;]*[A-Za-z]', b'', o).decode(errors='replace')


def shot(n, p):
    t = path(n, 'ppm'); p = os.path.abspath(p)
    if os.path.exists(t): os.unlink(t)
    mon(n, f'screendump {t}'); time.sleep(0.5)
    subprocess.run([W + '/.build/lab/venv/bin/python', '-c', f'from PIL import Image; i=Image.open({t!r}); i.save({p!r}); print({p!r}, i.size)'], check=False)


KEYS = {' ': 'spc', '\\': 'backslash', '/': 'slash', '.': 'dot', ',': 'comma', '-': 'minus', '=': 'equal', ':': 'shift-semicolon', ';': 'semicolon', '_': 'shift-minus', '"': 'shift-apostrophe', "'": 'apostrophe',
        '>': 'shift-dot', '<': 'shift-comma', '|': 'shift-backslash', '&': 'shift-7', '*': 'shift-8', '(': 'shift-9', ')': 'shift-0', '$': 'shift-4', '!': 'shift-1', '#': 'shift-3', '~': 'shift-grave_accent', '+': 'shift-equal', '?': 'shift-slash', '{': 'shift-bracket_left', '}': 'shift-bracket_right', '[': 'bracket_left', ']': 'bracket_right', '%': 'shift-5', '@': 'shift-2', '^': 'shift-6', '`': 'grave_accent', '\n': 'ret'}


def keys(n, steps):
    for st in steps:
        if st.startswith('t:'): st = '=' + st[2:]
        if re.match(r'x\d+:', st): st = st.split(':')[1] + '*' + st[1:].split(':')[0]
        if st.startswith('s:'): time.sleep(float(st[2:]))
        elif st[0] == '~' and len(st) > 1: time.sleep(float(st[1:]))
        elif st[0] == '@': shot(n, st[1:])
        elif st.startswith('m:'): x, y = st[2:].split(','); mon(n, f'mouse_move {x} {y}'); time.sleep(0.1)
        elif st.startswith('b:'): mon(n, f'mouse_button {st[2:]}'); time.sleep(0.15)
        elif st[0] == '=':
            for ch in st[1:]: mon(n, 'sendkey ' + (KEYS.get(ch) or ('shift-' + ch.lower() if ch.isupper() else ch))); time.sleep(0.06)
        else:
            k, _, c = st.partition('*')
            for _ in range(int(c or 1)): mon(n, 'sendkey ' + k); time.sleep(0.2)


def sh(n, tmo, cmd, show=True):
    """one line for the shell on the serial line; the answer ends with a mark"""
    s = conn(n, 'ser'); m = f'{os.getpid()}{int(time.time()) % 100000}'; s.settimeout(1.0); t = time.time(); b = b''
    s.sendall(f'{cmd}; echo "__E""ND{m}:$?"\n'.encode()); rx = re.compile(rf'__END{m}:(\d+)'.encode())
    while time.time() - t < tmo:
        try: x = s.recv(65536)
        except socket.timeout: continue
        if not x: break
        b += x; q = rx.search(b)
        if q:
            s.close(); o = b[:q.start()].decode(errors='replace').replace('\r', '')
            if show: print(o)
            print(f'[exit {q.group(1).decode()}, {time.time() - t:.0f} s]'); return int(q.group(1)), o
    s.close(); print(b.decode(errors='replace')[-3000:]); print(f'[no end after {time.time() - t:.0f} s]'); return -1, ''


def log(n): return re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', open(path(n, 'log'), errors='replace').read()).replace('\r', '')


def job(label, script, *args):
    f = f'{SHARE}/log/{label}.log'; os.makedirs(SHARE + '/log', exist_ok=True)
    if os.path.exists(f): os.unlink(f)
    sh('build', 60, f'(S=$SECONDS; bash /host/{script} {" ".join(args)}; echo JOBEND $? $((SECONDS-S))) > /host/log/{label}.log 2>&1 < /dev/null & true', show=False)


def jobtail(label, n=25):
    f = f'{SHARE}/log/{label}.log'; return '\n'.join(open(f, errors='replace').read().replace('\r', '\n').splitlines()[-n:]) if os.path.exists(f) else ''


def jobwait(label, tmo):
    t = time.time()
    while time.time() - t < tmo:
        q = re.search(r'^JOBEND (\d+)', jobtail(label, 3), re.M)
        if q: return int(q.group(1))
        time.sleep(1)
    return -1


def main():
    a = sys.argv[1:]; c = a[0]
    if c == 'list':
        for f in sorted(os.listdir(D)):
            if f.endswith('.pid'):
                p = int(open(D + '/' + f).read() or 0)
                try: os.kill(p, 0); print(f[:-4], p, 'running')
                except OSError: print(f[:-4], p, 'gone')
        return 0
    n = a[1]
    if c == 'job': job(*a[1:]); return 0
    if c == 'jobwait': r = jobwait(n, float(a[2])); print(jobtail(n)); return r
    if c == 'start': return start(n, a[2], a[3:])
    if c == 'sh': r, _ = sh(n, float(a[2]), a[3]); return 0 if r == 0 else 1
    if c == 'script':
        t = os.path.basename(a[3]); x = open(a[3]).read()
        if os.path.realpath(a[3]) != os.path.realpath(f'{SHARE}/{t}'): open(f'{SHARE}/{t}', 'w').write(x)
        r, _ = sh(n, float(a[2]), f'bash /host/{t} ' + ' '.join(a[4:])); return 0 if r == 0 else 1
    if c == 'log': print('\n'.join(log(n).splitlines()[-int(a[2] if len(a) > 2 else 40):]))
    if c == 'wait':
        t = time.time()
        while time.time() - t < float(a[3]):
            q = re.search(a[2], log(n))
            if q: print(f'{q.group(0)!r} after {time.time() - t:.0f} s'); return 0
            time.sleep(1)
        print('not seen; last lines:'); print('\n'.join(log(n).splitlines()[-15:])); return 1
    if c == 'shot': shot(n, a[2])
    if c == 'keys': keys(n, a[2:])
    if c == 'mon': print(mon(n, *a[2:]))
    if c == 'kill': os.kill(int(open(path(n, 'pid')).read()), signal.SIGTERM); print('ended')
    return 0


if __name__ == '__main__': sys.exit(main())
