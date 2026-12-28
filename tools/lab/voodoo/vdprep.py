"""vdprep.py [other images, e.g. games_a lab]: finishes the test disk with the driver (img/vd_games_d.img): marks of a clean shutdown, no 3dfx logo at the start of every program (only on this disk),
Unreal Tournament with Glide (UTGL.INI, UTGLBEN.BAT: same demo and size as UTBENCH.BAT), Unreal (UNREALGL.BAT where the game is); then img/vd_<other>.img = that image with the C: of vd_games_d"""
import glob, os, re, struct, subprocess, sys, tempfile
import labpath
I = labpath.LAB + '/board/img/'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); C, D = 32256, 314572800; T = tempfile.mkdtemp(prefix='vdprep_')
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
def names(img): return {x.strip().upper() for x in subprocess.run(['mdir', '-b', '-a', '-i', f'{img}@@{C}', '::/WINDOWS/SYSTEM/'], env=E, capture_output=True).stdout.decode('latin1').split('\n') if x.strip()}
def carry(old, new):
    """what the games of this disk had put on its own C: (Worms 2 ends with an error at the start of a game without its video decoder: file and line VIDC.MKVC in SYSTEM.INI)"""
    x, y = (get(i, C, 'WINDOWS/SYSTEM.INI').decode('latin1') for i in (old, new)); sec = lambda t: re.search(r'(?is)\[drivers32\]\r?\n(.*?)(?=\r?\n\[|\Z)', t)[1]; have = {l.split('=')[0].strip().lower() for l in sec(y).splitlines() if '=' in l}
    add = [l.strip() for l in sec(x).splitlines() if '=' in l and l.split('=')[0].strip().lower() not in have]
    for l in add:
        n = os.path.basename(l.split('=')[1].strip().replace('\\', '/')); d = get(old, C, 'WINDOWS/SYSTEM/' + n)
        if d and get(new, C, 'WINDOWS/SYSTEM/' + n) is None: put(new, C, 'WINDOWS/SYSTEM/' + n, d)
    if add: i = y.index('\n', y.lower().index('[drivers32]')) + 1; put(new, C, 'WINDOWS/SYSTEM.INI', (y[:i] + ''.join(l + '\r\n' for l in add) + y[i:]).encode('latin1')); print('   taken over:', add)
    gone = sorted(n for n in names(old) - names(new) if n.endswith(('.DLL', '.OCX', '.DRV', '.AX', '.VXD', '.ACM'))); print('   program files of the old C: that are missing:', gone or 'none')
b = I + 'vd_games_d.img'; assert not os.path.exists(b[:-4] + '.cow'), 'changes not merged'
clean(b); a = get(b, C, 'AUTOEXEC.BAT') or b''
if b'FX_GLIDE' not in a: put(b, C, 'AUTOEXEC.BAT', a.rstrip(b'\r\n\x1a') + b'\r\nSET FX_GLIDE_NO_SPLASH=1\r\n')
print(get(b, C, 'AUTOEXEC.BAT').decode('latin1').replace('\r', '')); games(b)
for n in sys.argv[1:]:
    o = f'{I}vd_{n}.img'; [os.remove(x) for x in glob.glob(o[:-4] + '.*')]; subprocess.run(['cp', '-c', f'{I}{n}.img', o], check=True)
    with open(b, 'rb') as s, open(o, 'r+b') as h:
        left = D
        while left: x = s.read(min(left, 1 << 22)); h.write(x); left -= len(x)
    # (the master boot record belongs to C:'s disk; both images have the same partitions)
    m = [open(x, 'rb').read(512)[446:510] for x in (f'{I}{n}.img', b)]; assert m[0] == m[1], 'other partitions'; carry(f'{I}{n}.img', o); games(o); print(subprocess.run(['python3', '-B', labpath.W + '/tools/lab/board/fsckimg.py', o], capture_output=True, text=True).stdout.strip())
print(subprocess.run(['python3', '-B', labpath.W + '/tools/lab/board/fsckimg.py', b], capture_output=True, text=True).stdout.strip())
