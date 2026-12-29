"""vdprep.py [other images, e.g. games_a lab]: finishes the test disk with the driver (img/vd_games_d.img): marks of a clean shutdown, no 3dfx logo at the start of every program (only on this disk),
Unreal Tournament with Glide (UTGL.INI, UTGLBEN.BAT: same demo and size as UTBENCH.BAT), Unreal (UNREALGL.BAT where the game is); then img/vd_<other>.img = that image with the C: of vd_games_d.
Every image is made in a directory of its own beside the others, checked with fsckimg.py and only then put in the place of the earlier one. Whatever is not in order (a driver that has lost its file, a file that cannot
be read, errors in a file system, an image that is cut off or has other partitions, changes in a .cow file that nobody has merged): the earlier image stays as it was, exit code 1. An image that would be source and
result at the same time, under whatever name: nothing at all is changed.
Lines of the report about the drivers in SYSTEM.INI: NOT IN ORDER (had a file, has none now), CONFLICT (finds other contents than before; the disk is made all the same), note (had no file before)"""
import atexit, hashlib, os, re, shutil, struct, subprocess, sys, tempfile
import labpath
I = labpath.LAB + '/board/img/'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); C, D = 32256, 314572800; T = tempfile.mkdtemp(prefix='vdprep_'); atexit.register(shutil.rmtree, T, True)
class Bad(Exception): pass
def ask(p, img, part, f):
    """output of mtype or mdir. None: there is no such file, which mtools say in one line; whatever else goes wrong does not mean "not there": it stops the work. (An empty file is b'')"""
    r = subprocess.run([*p, '-i', f'{img}@@{part}', '::/' + f], env=E, capture_output=True)
    if r.returncode and not re.fullmatch(rb'(\S+: )?File "[^\n]*" not found\s*', r.stderr): raise Bad(f'{os.path.basename(img)}: {f} cannot be read: {r.stderr.decode("latin1").strip()} (exit code {r.returncode})')
    return None if r.returncode else r.stdout
def get(img, part, f): return ask(['mtype'], img, part, f)
def put(img, part, f, data): p = T + '/x'; open(p, 'wb').write(data); r = subprocess.run(['mcopy', '-D', 'o', '-i', f'{img}@@{part}', p, '::/' + f], env=E, capture_output=True, text=True); assert r.returncode == 0, r.stderr; print('  ', os.path.basename(img), f, len(data), 'bytes')
def clean(img):
    with open(img, 'r+b') as h:
        for part in (C, D):
            h.seek(part); b = h.read(512); bps, spc, rs, nf = struct.unpack_from('<HBHB', b, 11); fs = struct.unpack_from('<H', b, 22)[0]
            for k in range(nf): h.seek(part + (rs + k * fs) * bps + 2); v = struct.unpack('<H', h.read(2))[0]; h.seek(-2, 1); h.write(struct.pack('<H', v | 0xC000)); print(f'   FAT {k} at {part}: {v:04x} -> {v | 0xC000:04x}')
def games(img):
    for d, exe, n in (('UT/SYSTEM', 'UNREAL~1', 'ut'), ('UNREAL/SYSTEM', 'UNREAL', 'unreal')):
        t = get(img, D, f'{d}/{exe}.INI')
        if t is None: continue
        t = t.decode('latin1'); k = len(re.findall(r'(?m)^GameRenderDevice=', t)); t = re.sub(r'(?m)^GameRenderDevice=[^\r\n]*', 'GameRenderDevice=GlideDrv.GlideRenderDevice', t); assert k == 1, (n, k)
        put(img, D, d + '/' + n.upper()[:6] + 'GL.INI', t.encode('latin1'))
        for a, o in ((('UTBENCH.BAT', 'UTGLBEN.BAT'),) if n == 'ut' else (('UNREAL.BAT', 'UNREALGL.BAT'),)):
            x = get(img, D, a)
            if x is None: print('   no', a); continue
            x = x.decode('latin1'); y = re.sub(r'(?i)(unrealtournament\.exe|unreal\.exe)', lambda m: m[0] + f' ini={n.upper()[:6].lower()}gl.ini', x); assert y != x, x; put(img, D, o, y.encode('latin1')); print(y.replace('\r', ''))
def folder(img, part, d): x = ask(['mdir', '-b', '-a'], img, part, d + '/'); return None if x is None else {l.strip().upper() for l in x.decode('latin1').split('\n') if l.strip()}
def ini(img):
    x = get(img, C, 'WINDOWS/SYSTEM.INI')
    if not x: raise Bad(f'{os.path.basename(img)}: WINDOWS/SYSTEM.INI ' + ('is not there' if x is None else 'is empty'))
    return x.decode('latin1')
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
def find(img, v):
    """(partition, path, contents) of the file that an entry finds; where the entry names no file its value stands for one; None: no such file"""
    P = places(v); return (0, v, v.lower().encode('latin1')) if P is None else next(((p, f, d) for p, f in P if (d := get(img, p, f)) is not None), None)
def carry(old, new):
    """what the games of this disk had put on its own C: (Worms 2 ends with an error at the start of a game without its video decoder: file and line VIDC.MKVC in SYSTEM.INI): entries that the C: of b does not have,
    and files that an entry (that of b, where both have it) finds on the old C: and not on b. No file of b is replaced. An entry without a file is not taken over. What came out of it: compare()"""
    y = ini(new); A, B = entries(ini(old)), entries(y); add = []
    for k, (l, v) in A.items():
        w = B.get(k, (l, v))[1]; a = find(old, w)                        # (b and not new: what an earlier line has brought must not count, or the order of the lines decides)
        if a and a[0] == C and not find(b, w):
            q = a[1].split('/')[:-1]; [subprocess.run(['mmd', '-D', 's', '-i', f'{new}@@{C}', '::/' + '/'.join(q[:i + 1])], env=E, stdin=subprocess.DEVNULL, capture_output=True) for i in range(len(q))]; put(new, *a)
        if a and k not in B: add.append(l)
    if add:
        y += '' if y.endswith('\n') else '\r\n'; h = re.search(r'(?im)^[ \t]*\[drivers32\][^\n]*\n', y); i = h.end() if h else len(y)
        put(new, C, 'WINDOWS/SYSTEM.INI', (y[:i] + ('' if h else '[drivers32]\r\n') + ''.join(l + '\r\n' for l in add) + y[i:]).encode('latin1')); print('   taken over:', add)
    n, m = (folder(i, C, 'WINDOWS/SYSTEM') for i in (old, new))
    if n is None or m is None: raise Bad('there is no WINDOWS/SYSTEM')
    print('   program files of the old C: that are missing:', sorted(x for x in n - m if x.endswith(('.DLL', '.OCX', '.DRV', '.AX', '.VXD', '.ACM'))) or 'none')
def compare(t, old):
    """only the finished disk counts, not how it came about: what every entry of [drivers32] finds on it, against what the same key found on the two disks that it was made of (a file in WINDOWS/SYSTEM hides one of the
    same name in WINDOWS, and D: is that of the other disk). Stops the work if an entry had a file and has none now"""
    what = lambda f: 'no such file' if not f else f'{"C" if f[0] == C else "D"}:/{f[1]}, {len(f[2])} bytes, sha256 {hashlib.sha256(f[2]).hexdigest()[:16]}' if f[0] else 'no name of a file'
    R, *Q = ({k: (l, find(i, v)) for k, (l, v) in entries(ini(i)).items()} for i in (t, b, old)); bad = []
    for i, q in zip((b, old), Q):
        for k, (m, g) in q.items():
            l, f = R.get(k, ('(no line)', None))
            if f and g and f[2] == g[2]: continue
            print(f'   {"note" if not g else "CONFLICT" if f else "NOT IN ORDER"}: {m} on {os.path.basename(i)}: {what(g)}; now {l}: {what(f)}')
            if g and not f: bad.append(f'{m} has lost its file')
    if bad: raise Bad(', '.join(bad))
def merged(*F):
    for f in F:
        if os.path.exists(f[:-4] + '.cow'): raise Bad('changes not merged: ' + os.path.basename(f)[:-4] + '.cow')
def whole(img):
    """a source and a result have the two partitions at the places that all our images have, no file system is larger than its partition, and the file does not end before they do. Returns the partition table"""
    n = os.path.basename(img)
    if not os.path.exists(img): raise Bad('there is no ' + n)
    with open(img, 'rb') as h: m, *B = ((h.seek(o), h.read(512).ljust(512, b'\0'))[1] for o in (0, C, D))
    P = [(m[450 + 16 * i], *struct.unpack_from('<II', m, 454 + 16 * i)) for i in range(4)]; end = max(a + k for _, a, k in P) * 512; z = os.path.getsize(img)
    if m[510:] != b'\x55\xaa' or [a * 512 for _, a, k in P if k] != [C, D] or sum(P[0][1:]) * 512 > D: raise Bad(n + ': other partitions')
    if z < end: raise Bad(f'{n} is cut off: {z} bytes, its partitions need {end}')
    for x, (_, a, k) in zip(B, P):
        s = struct.unpack_from('<H', x, 19)[0] or struct.unpack_from('<I', x, 32)[0]
        if x[510:] != b'\x55\xaa' or x[11:13] != b'\0\2' or not 0 < s <= k: raise Bad(f'{n}: the boot sector at {a * 512} does not fit its partition ({s} sectors of {k})')
    return P
def copy(src, dst, n):
    """the first n bytes (only what differs is written: the rest stays one with the image that dst is a clone of)"""
    with open(src, 'rb') as s, open(dst, 'r+b') as h:
        while n:
            x = s.read(min(n, 1 << 22)); y = h.read(len(x))
            if not x: raise Bad(f'{os.path.basename(src)} ends {n} bytes too early')
            if x != y: h.seek(-len(y), 1); h.write(x)
            n -= len(x)
def check(img):
    r = subprocess.run([sys.executable, '-B', labpath.W + '/tools/lab/board/fsckimg.py', img], capture_output=True, text=True); print((r.stdout + r.stderr).strip())
    if r.returncode: raise Bad(os.path.basename(img) + ': the check of the file systems did not succeed')
def build(src, out, change):
    """a clone of src beside out (the same file system) is changed and checked and takes the place of out in one step; if anything goes wrong out has not been touched"""
    w = tempfile.mkdtemp(prefix='vdprep_', dir=I); t = w + '/' + os.path.basename(out)
    try:
        if subprocess.run(['cp', '-c', src, t], capture_output=True).returncode: shutil.copyfile(src, t)          # (-c: a clone, only on macOS)
        change(t); check(t)
        with open(t, 'r+b') as h: os.fsync(h.fileno())
        whole(t); merged(src, out); os.replace(t, out)
    finally: shutil.rmtree(w, True)
b = I + 'vd_games_d.img'
def finish(t):
    clean(t); a = get(t, C, 'AUTOEXEC.BAT') or b''
    if b'FX_GLIDE_NO_SPLASH' not in a.upper(): put(t, C, 'AUTOEXEC.BAT', a.rstrip(b'\r\n\x1a') + b'\r\nSET FX_GLIDE_NO_SPLASH=1\r\n')
    print(get(t, C, 'AUTOEXEC.BAT').decode('latin1').replace('\r', '')); games(t)
def other(s):
    def f(t): check(s); copy(b, t, D); carry(s, t); games(t); compare(t, s)      # (s: in a damaged directory mtools "do not find" a file that is there. The partition table is that of b; main() has compared them)
    return f
def main(N):
    J = [(b, b, finish)] + [(f'{I}{n}.img', f'{I}vd_{n}.img', other(f'{I}{n}.img')) for n in N]; bad = 0
    try:
        S = [s for s, _, _ in J]; P = [whole(s) for s in S]              # (the files are compared, not the names: capital letters, links)
        for i, s in enumerate(S):
            if P[i] != P[0]: raise Bad(f'{os.path.basename(s)} has other partitions than {os.path.basename(b)}')
            if any(os.path.samefile(s, x) for x in S[:i]): raise Bad(os.path.basename(s) + ' is there twice among the sources')
            for _, o, _ in J[1:]:
                if os.path.exists(o) and os.path.samefile(s, o): raise Bad(f'{os.path.basename(o)} would be replaced and is a source ({os.path.basename(s)})')
        for s, o, _ in J: merged(s, o)
    except (Bad, OSError) as e: sys.exit(f'nothing was changed: {e}')
    for s, o, f in J:
        try: build(s, o, f)
        except (Bad, AssertionError, OSError) as e:
            print(f'{os.path.basename(o)} NOT PUT IN PLACE, what was there before stays: {e}'); bad += 1
            if o == b: break
    if bad: sys.exit(1)
main(sys.argv[1:])                                                      # (vdicons.py and vdunreal.py import this file: they want the disk with the driver finished, too)
