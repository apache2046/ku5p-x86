"""vdprep.py [other images, e.g. games_a lab]: finishes the test disk with the driver (img/vd_games_d.img): marks of a clean shutdown, no 3dfx logo at the start of every program (only on this disk),
Unreal Tournament with Glide (UTGL.INI, UTGLBEN.BAT: same demo and size as UTBENCH.BAT), Unreal (UNREALGL.BAT where the game is); then img/vd_<other>.img = that image with the C: of vd_games_d.
Every image is made in a directory of its own beside the others, checked with fsckimg.py and only then put in the place of the earlier one. Whatever is not in order (a driver without its file, errors in a file system,
an image that is cut off, changes in a .cow file that nobody has merged): the earlier image stays as it was, exit code 1"""
import atexit, hashlib, os, re, shutil, struct, subprocess, sys, tempfile
import labpath
I = labpath.LAB + '/board/img/'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); C, D = 32256, 314572800; T = tempfile.mkdtemp(prefix='vdprep_'); atexit.register(shutil.rmtree, T, True)
class Bad(Exception): pass
def get(img, part, f): r = subprocess.run(['mtype', '-i', f'{img}@@{part}', '::/' + f], env=E, capture_output=True); return r.stdout if r.returncode == 0 else None
def put(img, part, f, data): p = T + '/x'; open(p, 'wb').write(data); r = subprocess.run(['mcopy', '-D', 'o', '-i', f'{img}@@{part}', p, '::/' + f], env=E, capture_output=True, text=True); assert r.returncode == 0, r.stderr; print('  ', os.path.basename(img), f, len(data), 'bytes')
def clean(img):
    with open(img, 'r+b') as h:
        for part in (C, D):
            h.seek(part); b = h.read(512); bps, spc, rs, nf = struct.unpack_from('<HBHB', b, 11); fs = struct.unpack_from('<H', b, 22)[0]
            for k in range(nf): h.seek(part + (rs + k * fs) * bps + 2); v = struct.unpack('<H', h.read(2))[0]; h.seek(-2, 1); h.write(struct.pack('<H', v | 0xC000)); print(f'   FAT {k} at {part}: {v:04x} -> {v | 0xC000:04x}')
def games(img):
    for d, exe, n in (('UT/SYSTEM', 'UNREAL~1', 'ut'), ('UNREAL/SYSTEM', 'UNREAL', 'unreal')):
        t = get(img, D, f'{d}/{exe}.INI')
        if not t: continue
        t = t.decode('latin1'); k = len(re.findall(r'(?m)^GameRenderDevice=', t)); t = re.sub(r'(?m)^GameRenderDevice=[^\r\n]*', 'GameRenderDevice=GlideDrv.GlideRenderDevice', t); assert k == 1, (n, k)
        put(img, D, d + '/' + n.upper()[:6] + 'GL.INI', t.encode('latin1'))
        for a, o in ((('UTBENCH.BAT', 'UTGLBEN.BAT'),) if n == 'ut' else (('UNREAL.BAT', 'UNREALGL.BAT'),)):
            x = get(img, D, a)
            if x is None: print('   no', a); continue
            x = x.decode('latin1'); y = re.sub(r'(?i)(unrealtournament\.exe|unreal\.exe)', lambda m: m[0] + f' ini={n.upper()[:6].lower()}gl.ini', x); assert y != x, x; put(img, D, o, y.encode('latin1')); print(y.replace('\r', ''))
def folder(img, part, d): r = subprocess.run(['mdir', '-b', '-a', '-i', f'{img}@@{part}', f'::/{d}/'], env=E, capture_output=True); return {x.strip().upper() for x in r.stdout.decode('latin1').split('\n') if x.strip()} if r.returncode == 0 else None
def entries(t):
    """[drivers32] of SYSTEM.INI: key in small letters -> (line, value); of two lines with the same key the first one counts"""
    R = {}; on = False
    for l in t.split('\n'):
        l = l.strip(' \t\r\x1a'); k, _, v = (x.strip(' \t') for x in l.partition('='))
        if l.startswith('['): on = l.lower() == '[drivers32]'
        elif on and '=' in l and not l.startswith(';'): R.setdefault(k.lower(), (l, v))
    return R
def places(v):
    """where the file of an entry can be: [(partition, path)], without a path as Windows looks for it. None: the entry names no file (*.drv: Windows finds the name in the registry)"""
    m = re.match(r'"([^"]+)"|(.+?\.\w{1,3})(?=[\s,;]|$)|([^\s,;]+)', v); v = m[m.lastindex].replace('\\', '/') if m else ''
    if not v or '*' in v or '?' in v: return None
    if v[1:2] == ':': return [({'c': C, 'd': D}[v[0].lower()], v[2:].lstrip('/'))] if v[0] in 'cCdD' else []
    return [(C, d + v.lstrip('/')) for d in ('WINDOWS/SYSTEM/', 'WINDOWS/', '')]
def same(v, w): v, w = ((places(x) or [x])[0] for x in (v, w)); return str(v).lower() == str(w).lower()
def find(img, v): return next(((p, f, d) for p, f in places(v) or () if (d := get(img, p, f)) is not None), None)
def carry(old, new):
    """what the games of this disk had put on its own C: (Worms 2 ends with an error at the start of a game without its video decoder: file and line VIDC.MKVC in SYSTEM.INI). Entries, their files and the contents
    of these are looked at one by one: a file that is missing is copied, also for an entry that both have; where the two differ the new C: stays as it is, with a report. Returns what is not in order"""
    x, y = (get(i, C, 'WINDOWS/SYSTEM.INI') for i in (old, new)); add = []; bad = []
    if x is None or y is None: raise Bad('no WINDOWS/SYSTEM.INI on ' + ('the old C:' if x is None else 'the new C:'))
    y = y.decode('latin1'); A, B = entries(x.decode('latin1')), entries(y); what = lambda f: f'{len(f[2])} bytes, sha256 {hashlib.sha256(f[2]).hexdigest()[:16]}' if f else 'no such file'
    for k, (l, v) in A.items():
        m, w = B.get(k, (l, v)); a, b = find(old, w), find(new, w)       # w: the value that counts on the new C:, a and b: its file on both
        if not same(v, w): print(f'   CONFLICT, other file: {m} ({what(b or a)}) stays, the old C: has {l} ({what(find(old, v))})')
        if a and b and a[2] != b[2]: print(f'   CONFLICT, other contents: {m}: the file of the new C: ({what(b)}) stays, that of the old C: has {what(a)}')
        if a and not b:
            q = a[1].split('/')[:-1]
            for i in range(len(q)): folder(new, a[0], '/'.join(q[:i + 1])) is None and subprocess.run(['mmd', '-i', f'{new}@@{a[0]}', '::/' + '/'.join(q[:i + 1])], env=E, capture_output=True)
            put(new, *a); b = a
        if b or places(w) is None: k in B or add.append(l)
        elif k in B and same(v, w): print(f'   note: {m}: neither the old C: nor the new one has this file')
        else: print(f'   NOT IN ORDER: {m}: neither the old C: nor the new one has this file' + ('' if k in B else '; not taken over')); bad.append(f'{m} without its file')
    if add:
        y += '' if y.endswith('\n') else '\r\n'; h = re.search(r'(?im)^[ \t]*\[drivers32\][^\n]*\n', y); i = h.end() if h else len(y)
        put(new, C, 'WINDOWS/SYSTEM.INI', (y[:i] + ('' if h else '[drivers32]\r\n') + ''.join(l + '\r\n' for l in add) + y[i:]).encode('latin1')); print('   taken over:', add)
    n, m = (folder(i, C, 'WINDOWS/SYSTEM') for i in (old, new))
    if n is None or m is None: raise Bad('WINDOWS/SYSTEM cannot be read')
    gone = sorted(x for x in n - m if x.endswith(('.DLL', '.OCX', '.DRV', '.AX', '.VXD', '.ACM'))); print('   program files of the old C: that are missing:', gone or 'none'); return bad
def merged(*F):
    for f in F:
        if os.path.exists(f[:-4] + '.cow'): raise Bad('changes not merged: ' + os.path.basename(f)[:-4] + '.cow')
def whole(img):
    """a source has the two partitions at the places that all our images have, and does not end before they do"""
    if not os.path.exists(img): raise Bad('there is no ' + os.path.basename(img))
    with open(img, 'rb') as h: m = h.read(512).ljust(512, b'\0')
    P = [struct.unpack_from('<II', m, 454 + 16 * i) for i in range(4)]; end = max(a + n for a, n in P) * 512; z = os.path.getsize(img)
    if m[510:] != b'\x55\xaa' or [a * 512 for a, n in P if n] != [C, D] or sum(P[0]) * 512 > D: raise Bad(f'{os.path.basename(img)}: other partitions')
    if z < end: raise Bad(f'{os.path.basename(img)} is cut off: {z} bytes, its partitions need {end}')
def copy(src, dst, n):
    """the first n bytes (only what differs is written: the rest stays one with the image that dst is a clone of)"""
    with open(src, 'rb') as s, open(dst, 'r+b') as h:
        while n:
            x = s.read(min(n, 1 << 22)); y = h.read(len(x))
            if not x: raise Bad(f'{os.path.basename(src)} ends {n} bytes too early')
            if x != y: h.seek(-len(y), 1); h.write(x)
            n -= len(x)
def build(src, out, change):
    """a clone of src beside out (the same file system) is changed and checked and takes the place of out in one step; if anything goes wrong out has not been touched"""
    w = tempfile.mkdtemp(prefix='vdprep_', dir=I); t = w + '/' + os.path.basename(out)
    try:
        if subprocess.run(['cp', '-c', src, t], capture_output=True).returncode: shutil.copyfile(src, t)          # (-c: a clone, only on macOS)
        bad = change(t) or []; r = subprocess.run([sys.executable, '-B', labpath.W + '/tools/lab/board/fsckimg.py', t], capture_output=True, text=True); print((r.stdout + r.stderr).strip())
        if r.returncode: bad = bad + ['the check of the file systems did not succeed']
        if bad: raise Bad(', '.join(bad))
        with open(t, 'r+b') as h: os.fsync(h.fileno())
        merged(src, out); os.replace(t, out)
    finally: shutil.rmtree(w, True)
b = I + 'vd_games_d.img'
def finish(t):
    clean(t); a = get(t, C, 'AUTOEXEC.BAT') or b''
    if b'FX_GLIDE' not in a: put(t, C, 'AUTOEXEC.BAT', a.rstrip(b'\r\n\x1a') + b'\r\nSET FX_GLIDE_NO_SPLASH=1\r\n')
    print(get(t, C, 'AUTOEXEC.BAT').decode('latin1').replace('\r', '')); games(t)
def other(s):
    def f(t): copy(b, t, D); bad = carry(s, t); games(t); return bad     # (the master boot record belongs to C:'s disk; all images have the same partitions)
    return f
def main(N):
    J = [(b, b, finish)] + [(f'{I}{n}.img', f'{I}vd_{n}.img', other(f'{I}{n}.img')) for n in N]; bad = 0
    try:
        for s, o, _ in J[1:]:
            if o == b: raise Bad(os.path.basename(b) + ' is the source of the others')
        for s, o, _ in J: whole(s); merged(s, o)
    except Bad as e: sys.exit(f'nothing was changed: {e}')
    for s, o, f in J:
        try: build(s, o, f)
        except (Bad, AssertionError, OSError) as e:
            print(f'{os.path.basename(o)} NOT PUT IN PLACE, what was there before stays: {e}'); bad += 1
            if o == b: break
    if bad: sys.exit(1)
main(sys.argv[1:])                                                      # (vdicons.py and vdunreal.py import this file: they want the disk with the driver finished, too)
