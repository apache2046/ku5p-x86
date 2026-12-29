#!/usr/bin/env python3
"""
test_disk_tools.py: tools/lab/voodoo/vdprep.py (disks with the driver of the 3D card) and tools/lab/board/fsckimg.py (check of both file systems) with small images made here in a temporary
directory (KU5_LAB): no real image is opened. hdiutil and fsck_msdos are stand-ins in front of PATH that answer as told ($FAKE); where macOS has the real ones, fsckimg.py runs with these, too,
on an image made here. What went wrong once: a driver or its file was lost with the C: of another disk; the earlier image was gone or a damaged one took its place, with exit code 0.
"""
import hashlib, os, re, shutil, struct, subprocess, sys, tempfile, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); VD, FS = ROOT + '/tools/lab/voodoo/vdprep.py', ROOT + '/tools/lab/board/fsckimg.py'
C, D = 32256, 314572800; END = D + (8 << 20); E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); EARLIER = b'the earlier result'
# FAKE: "<image name>=<what>": attach (does not work), s1 / s2 (only this partition is there), none, error (exit code 8 and a text), silent (exit code 8, no text), said (a text, exit code 0), detach (does not work)
FAKE = '''import os, sys
a = sys.argv[1:]; T = os.path.dirname(os.path.abspath(__file__)); n, _, k = os.environ.get('FAKE', '').partition('=')
if a[1] == 'attach': open(T + '/attached', 'w').write(os.path.basename(a[-1]))
if os.path.exists(T + '/attached') and open(T + '/attached').read() != n: k = ''
if a[1] == 'attach':
    if k == 'attach': print('hdiutil: attach failed', file=sys.stderr); sys.exit(1)
    print('/dev/disk999 FDisk_partition_scheme'); [print(f'/dev/disk999{s} DOS_FAT_16') for s in ('s1', 's2') if k not in ('none', 's1', 's2') or s == k]
elif a[1] == 'detach': assert a[-1] == '/dev/disk999'; sys.exit(k == 'detach')
else:
    assert a[0] == 'fsck_msdos' and a[1] == '-n' and a[2] in ('/dev/rdisk999s1', '/dev/rdisk999s2'); print('** ' + a[2]); print({'error': 'ERROR of the stand-in', 'said': 'Found orphan cluster(s), lost', 'silent': ''}.get(k, '10 files, 1000 KiB free (10 clusters)')); sys.exit(8 if k in ('error', 'silent') else 0)
'''


def sh(*a, ok=True): r = subprocess.run(a, env=E, stdin=subprocess.DEVNULL, capture_output=True); assert r.returncode == 0 or not ok, (a, r.stderr); return r
def put(f, p, d, part=C):
    q = p.split('/')[:-1]; [sh('mmd', '-i', f'{f}@@{part}', '::/' + '/'.join(q[:i + 1]), ok=False) for i in range(len(q)) if sh('mdir', '-b', '-i', f'{f}@@{part}', '::/' + '/'.join(q[:i + 1]), ok=False).returncode]
    open(T + '/x', 'wb').write(d); sh('mcopy', '-D', 'o', '-i', f'{f}@@{part}', T + '/x', '::/' + p)
def get(f, p, part=C): r = sh('mtype', '-i', f'{f}@@{part}', '::/' + p, ok=False); return r.stdout if r.returncode == 0 else None
def clone(a, b): any(subprocess.run(['cp', o, a, b], capture_output=True).returncode == 0 for o in ('-c', '--sparse=always')) or shutil.copyfile(a, b)


def blank(f):
    """the partitions of our images, with a small D:"""
    with open(f, 'wb') as w:
        w.truncate(END); P = ((C, (D - C) // 512, 16), (D, (END - D) // 512, 1))
        for i, (o, n, c) in enumerate(P): w.seek(446 + 16 * i); w.write(struct.pack('<B3xB3xII', 128 * (i == 0), 14, o // 512, n))
        w.seek(510); w.write(b'\x55\xaa')
    for o, n, c in P: sh('mformat', '-i', f'{f}@@{o}', '-T', str(n), '-c', str(c), '::')
    put(f, 'WINDOWS/SYSTEM/USER.DLL', b'the same on all disks')


def disk(name, ini, files, d=()):
    f = I + name; os.path.exists(f) and os.remove(f); clone(T + '/blank', f); put(f, 'WINDOWS/SYSTEM.INI', ini if isinstance(ini, bytes) else b'[boot]\r\nx=1\r\n[drivers32]\r\n' + b''.join(l.encode() + b'\r\n' for l in ini) + b'\r\n[misc]\r\ny=OTHER.DLL\r\n')
    for k, v in files.items(): put(f, k if '/' in k else 'WINDOWS/SYSTEM/' + k, v)
    for k, v in dict(d).items(): put(f, k, v, D)
    return f


def fresh(ini=('VIDC.GOOD=GOOD.DLL',), files={'GOOD.DLL': b'good'}, new=(), have={}):
    """the disk with the driver, another disk x, an earlier result vd_x.img; nothing else"""
    for f in os.listdir(I): os.remove(I + f)
    disk('vd_games_d.img', new, {'DRIVER.VXD': b'3D', **have}, {'WHOSE.TXT': b'D: of games_d'}); disk('x.img', ini, files, {'WHOSE.TXT': b'D: of x'}); open(OUT, 'wb').write(EARLIER)


def state(): return {f: (os.stat(I + f).st_ino, os.stat(I + f).st_mtime_ns, os.stat(I + f).st_size) for f in os.listdir(I)}
def env(fake): return dict(os.environ, KU5_LAB=T + '/lab', PATH=T + '/bin:' + os.environ['PATH'], FAKE=fake, TMPDIR=T)
def vd(*names, fake=''): r = subprocess.run([sys.executable, '-B', VD, *names], env=env(fake), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60); return r.returncode, r.stdout + r.stderr
def fs(*names, fake='', path=None): r = subprocess.run([sys.executable, '-B', FS, *(I + n for n in names)], env=dict(os.environ) if path else env(fake), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120); return r.returncode, r.stdout + r.stderr


def good(what, *names):
    c, o = vd(*(names or ('x',))); assert c == 0, (what, 'exit code', c, o); assert not [f for f in os.listdir(I) if f.startswith('vdprep_')], (what, 'temporary files are left'); return o


def refused(what, *names, fake='', changed=()):
    """exit code, and every file except those in changed is the one that was there before"""
    a = state(); c, o = vd(*(names or ('x',)), fake=fake); b = state(); assert c != 0, (what, 'exit code 0', o); assert set(a) == set(b), (what, 'other files', set(a) ^ set(b)); assert 'Traceback' not in o, (what, o)
    for f in a: assert a[f] == b[f] or f in changed, (what, f + ' was replaced or changed'); assert f.startswith('vd_x.') is False or open(I + f, 'rb').read(100) == EARLIER, (what, f)
    return o


def sha(d): return f'{len(d)} bytes, sha256 {hashlib.sha256(d).hexdigest()[:16]}'
def lines(f): return re.search(r'(?s)\[drivers32\]\r\n(.*?)\r\n\r?\n?\[', get(f, 'WINDOWS/SYSTEM.INI').decode())[1].split('\r\n')


def checker():
    """fsckimg.py: exit code 0 only after two checks without a fault; the word that deskicons.py and swapdrive.py count"""
    fresh(); n = 'x.img'; c, o = fs(n); assert c == 0 and o.count('clean') == 2 and o.count('KiB free') == 2, o
    for k, t, clean in (('attach', 'not attached', 0), ('none', 'NOT CHECKED', 0), ('s1', 's2 NOT CHECKED', 1), ('s2', 's1 NOT CHECKED', 1), ('error', 'NOT CLEAN', 0), ('said', 'NOT CLEAN', 0), ('silent', 'NOT CLEAN', 0), ('detach', 'NOT DETACHED', 2)):
        c, o = fs(n, fake=n + '=' + k); assert c != 0 and t in o and o.count('clean') == clean, (f'fsckimg.py, {k}', 'exit code', c, o)
    for a in ((n, 'vd_games_d.img'), ('vd_games_d.img', n)): c, o = fs(*a, fake=n + '=error'); assert c != 0 and o.count('clean') == 2, ('fsckimg.py, one of two images', c, o)
    c, o = fs(); assert c != 0, 'fsckimg.py without an image: exit code 0'


def drivers():
    """entries of [drivers32], the files, their contents"""
    bin_ = b'fixture-ok-\x00\x1a\x90\r\n'; both = {'VERS.DLL': b'base-v1', 'BASE.DLL': b'present'}
    fresh(['VIDC.MKVC=GOOD.DLL', 'VIDC.KEEP=COMMON.DLL', 'vidc.vers=VERS.DLL', 'VIDC.DIFF=ALT.DLL', 'VIDC.EXTRA=VERS.DLL', r'msacm.path=C:\WINDOWS\SYSTEM\PATH.AX', 'msacm.win=INWIN.ACM', r'msacm.deep="C:\CODECS\NEW ONE\DEEP.ACM"', r'VIDC.ONX=D:\CODEC\X.DLL', 'VIDC.GONE=GONE.DRV', 'wavemapper=*.drv', 'midimapper=*.drv', r'VIDC.SAME=C:\WINDOWS\SYSTEM\BASE.DLL'],
          {'GOOD.DLL': bin_, 'COMMON.DLL': b'needed', 'VERS.DLL': b'fixture-v2', 'ALT.DLL': b'alt', 'PATH.AX': b'path', 'WINDOWS/INWIN.ACM': b'in windows', 'CODECS/NEW ONE/DEEP.ACM': b'deep', 'UNUSED.OCX': b'nobody names it', 'BASE.DLL': b'present'},
          ['VIDC.KEEP=common.dll', 'VIDC.VERS=VERS.DLL', 'VIDC.DIFF=BASE.DLL', 'VIDC.GONE=GONE.DRV', 'wavemapper=*.drv', r'msacm.path=C:\WINDOWS\SYSTEM\PATH.AX', 'VIDC.SAME=BASE.DLL', 'VIDC.OWN=ONLYNEW.DLL'], both)
    put(I + 'x.img', 'CODEC/X.DLL', b'on D:', D); src = state()['x.img']; o = good('drivers'); w = lambda n: get(OUT, n if '/' in n else 'WINDOWS/SYSTEM/' + n)
    assert (w('GOOD.DLL'), w('WINDOWS/INWIN.ACM'), w('CODECS/NEW ONE/DEEP.ACM')) == (bin_, b'in windows', b'deep'), ('key and file missing', w('GOOD.DLL'), w('WINDOWS/INWIN.ACM'), w('CODECS/NEW ONE/DEEP.ACM'))
    assert (w('COMMON.DLL'), w('PATH.AX')) == (b'needed', b'path'), ('an entry that both have, without its file', w('COMMON.DLL'), w('PATH.AX'))
    assert w('VERS.DLL') == b'base-v1' and re.search(r'CONFLICT.*VERS\.DLL.*' + sha(b'base-v1') + '.*' + sha(b'fixture-v2'), o), ('the same file name with other contents', w('VERS.DLL'), o)
    assert w('ALT.DLL') is None and re.search(r'CONFLICT.*VIDC\.DIFF=BASE\.DLL.*' + sha(b'present') + r'.*VIDC\.DIFF=ALT\.DLL.*' + sha(b'alt'), o), ('the same key with another file', o)
    assert re.search(r'note: VIDC\.GONE', o) and 'NOT IN ORDER' not in o and not re.search(r'CONFLICT.*(SAME|KEEP|PATH|GONE|wavemapper)', o), ('false alarm', o); assert re.search(r'that are missing:.*ALT\.DLL.*UNUSED\.OCX', o), ('the list of missing program files', o)
    want = ['VIDC.MKVC=GOOD.DLL', 'VIDC.EXTRA=VERS.DLL', 'msacm.win=INWIN.ACM', r'msacm.deep="C:\CODECS\NEW ONE\DEEP.ACM"', r'VIDC.ONX=D:\CODEC\X.DLL', 'midimapper=*.drv', 'VIDC.KEEP=common.dll', 'VIDC.VERS=VERS.DLL', 'VIDC.DIFF=BASE.DLL', 'VIDC.GONE=GONE.DRV', 'wavemapper=*.drv', r'msacm.path=C:\WINDOWS\SYSTEM\PATH.AX', 'VIDC.SAME=BASE.DLL', 'VIDC.OWN=ONLYNEW.DLL']
    assert lines(OUT) == want, ('[drivers32]', lines(OUT)); assert state()['x.img'] == src and w('DRIVER.VXD') == b'3D' and w('*.drv') is None and get(OUT, 'WHOSE.TXT', D) == b'D: of x', 'the wrong halves'
    # a file that is nowhere: the entry is not taken over, no new disk; also where the two name different files and that of the new C: is nowhere
    for a, b in ((['VIDC.NONE=NOMATCH.DRV'], []), (['VIDC.K=ALT.DLL'], ['VIDC.K=NOMATCH.DRV']), ([r'VIDC.E=E:\NOMATCH.DRV'], [])): fresh(['VIDC.GOOD=GOOD.DLL'] + a, {'GOOD.DLL': b'good', 'ALT.DLL': b'alt'}, b); o = refused('a file that is nowhere', changed=['vd_games_d.img']); assert re.search('NOT IN ORDER.*NOMATCH', o), o
    # an empty section: the next one does not belong to it; the new C: has no such section; no SYSTEM.INI at all
    fresh(b'[drivers32]\r\n[misc]\r\ny=NOMATCH.DLL\r\n', {}); assert 'NOMATCH' not in good('an empty section')
    fresh(new=b'[boot]\r\nx=1'); good('no section'); assert get(OUT, 'WINDOWS/SYSTEM.INI') == b'[boot]\r\nx=1\r\n[drivers32]\r\nVIDC.GOOD=GOOD.DLL\r\n' and w('GOOD.DLL') == b'good', get(OUT, 'WINDOWS/SYSTEM.INI')
    fresh(); sh('mdel', '-i', f'{I}x.img@@{C}', '::/WINDOWS/SYSTEM.INI'); assert 'SYSTEM.INI' in refused('no SYSTEM.INI', changed=['vd_games_d.img'])


def publish():
    """the earlier result stays until the new one is in order; nothing else is touched"""
    near = ('vd_x.notes', 'vd_x.old.img', 'vd_x.cow.id', 'vd_x2.img')
    def beside(*more): fresh(); [open(I + n, 'wb').write(EARLIER) for n in near + more]
    beside(); a = state(); good('files with similar names'); b = state(); assert set(a) == set(b) and all(a[n] == b[n] for n in near) and get(OUT, 'WINDOWS/SYSTEM/GOOD.DLL') == b'good', ('files with similar names', set(a) - set(b))
    for k in ('error', 'silent', 's1', 'attach'): beside(); assert 'NOT PUT IN PLACE' in refused('the check of the new disk fails: ' + k, fake='vd_x.img=' + k, changed=['vd_games_d.img'])
    for k in ('error', 'silent', 's2'): beside(); assert 'NOT PUT IN PLACE' in refused('the check of the disk with the driver fails: ' + k, fake='vd_games_d.img=' + k)
    for n in ('vd_x.cow', 'x.cow', 'vd_games_d.cow'): beside(n); assert n in refused('changes that are not merged', *(['x'] if n[0] == 'x' or 'x' in n else []))
    beside(); refused('there is no such image', 'nothing'); refused('one of two images is missing', 'x', 'nothing'); fresh(); clone(I + 'x.img', I + 'games_d.img'); refused('the disk with the driver as its own result', 'games_d')
    # one of two is not in order: the other one is made all the same
    fresh(); disk('z.img', ['VIDC.NONE=NOMATCH.DRV'], {}); c, o = vd('z', 'x'); assert c != 0 and not os.path.exists(I + 'vd_z.img') and get(OUT, 'WINDOWS/SYSTEM/GOOD.DLL') == b'good', o


def short():
    """an image that ends before its partitions do; the loop that copies ends in any case (a program that imports vdprep.py, as vdicons.py does, gets the finished disk and its functions)"""
    for n in ('x.img', 'vd_games_d.img'):
        for z in (D + 4096, D - (1 << 20), 0): fresh(); os.truncate(I + n, z); assert 'cut off' in refused(f'{n} of {z} bytes') or z == 0
    fresh(); f = open(I + 'x.img', 'r+b'); f.seek(446 + 24); f.write(struct.pack('<I', D // 512 + 1)); f.close(); assert 'other partitions' in refused('other partitions')
    fresh(); a = state(); f = open(T + '/short', 'wb'); f.write(b'1' * 5000); f.close(); clone(T + '/short', T + '/to')
    p = f"import sys; sys.argv = ['vdprep.py']; sys.path.insert(0, {os.path.dirname(VD)!r}); import vdprep as v; assert v.b.endswith('/vd_games_d.img') and v.get(v.b, v.C, 'AUTOEXEC.BAT') and v.E and v.D == {D}; v.put(v.b, v.D, 'NEW.TXT', b'put'); v.clean(v.b); v.copy({T + '/short'!r}, {T + '/to'!r}, 5000)\n"
    p += f"try: v.copy({T + '/short'!r}, {T + '/to'!r}, 5001)\nexcept v.Bad as e: print('refused:', e)"
    try: r = subprocess.run([sys.executable, '-B', '-c', p], env=env(''), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=20)
    except subprocess.TimeoutExpired: raise AssertionError('a source that is too short: the loop does not end') from None
    assert r.returncode == 0 and 'refused:' in r.stdout, r.stdout + r.stderr; assert get(I + 'vd_games_d.img', 'NEW.TXT', D) == b'put' and state()['x.img'] == a['x.img'] and open(OUT, 'rb').read() == EARLIER


def driver_disk():
    """what vdprep.py is for: marks of a clean shutdown, AUTOEXEC.BAT, the games with Glide"""
    fresh(); b = I + 'vd_games_d.img'; put(b, 'AUTOEXEC.BAT', b'@echo off\r\n\x1a')
    for f, x, l in ((b, 'UT/SYSTEM/UNREAL~1.INI', 'unrealtournament.exe'), (I + 'x.img', 'UNREAL/SYSTEM/UNREAL.INI', 'unreal.exe')): put(f, x, b'[Engine.Engine]\r\nGameRenderDevice=SoftDrv.SoftwareRenderDevice\r\nx=1\r\n', D); put(f, 'UTBENCH.BAT' if 'UT/' in x else 'UNREAL.BAT', f'\\grun 60 {l} a.unr\r\n'.encode(), D)
    with open(b, 'r+b') as h: h.seek(C + 512 + 2); h.write(b'\xff\x7f')          # (the first FAT begins behind the boot sector: not shut down)
    good('the disk with the driver'); good('a second time'); h = open(b, 'rb'); h.seek(C + 512 + 2); assert h.read(2) == b'\xff\xff', 'mark of a clean shutdown'; h.close(); assert get(b, 'AUTOEXEC.BAT') == get(OUT, 'AUTOEXEC.BAT') == b'@echo off\r\nSET FX_GLIDE_NO_SPLASH=1\r\n', get(b, 'AUTOEXEC.BAT')
    for f, x, y, l in ((b, 'UT/SYSTEM/UTGL.INI', 'UTGLBEN.BAT', b'unrealtournament.exe ini=utgl.ini'), (OUT, 'UNREAL/SYSTEM/UNREALGL.INI', 'UNREALGL.BAT', b'unreal.exe ini=unrealgl.ini')): assert get(f, x, D) == b'[Engine.Engine]\r\nGameRenderDevice=GlideDrv.GlideRenderDevice\r\nx=1\r\n' and get(f, y, D) == b'\\grun 60 ' + l + b' a.unr\r\n', (x, get(f, x, D), get(f, y, D))


def real():
    """fsckimg.py with the programs of macOS, on an image made here (attached read-only, not mounted, no rights needed)"""
    if sys.platform != 'darwin' or not (shutil.which('hdiutil') and shutil.which('fsck_msdos')): return 'the programs of macOS are not here'
    fresh(); c, o = fs('x.img', path=1)
    if 'not attached' in o: return 'hdiutil cannot be used here: ' + o.strip()[-80:]
    assert c == 0 and o.count('clean') == 2 and o.count('KiB free') == 2, ('fsckimg.py with the real programs', c, o)
    with open(I + 'x.img', 'r+b') as h:                                 # a cluster that is in use and belongs to no file
        b = h.seek(D) and h.read(512); rs, nf, fz = struct.unpack_from('<H', b, 14)[0], b[16], struct.unpack_from('<H', b, 22)[0]
        for k in range(nf): h.seek(D + (rs + k * fz) * 512 + 2 * 3000); h.write(b'\xff\xff')
    c, o = fs('x.img', path=1); assert c != 0 and o.count('clean') == 1 and 'NOT CLEAN' in o, ('a lost cluster, fsckimg.py with the real programs', c, o); return 'with the programs of macOS, too'


if __name__ == '__main__':
    if not all(shutil.which(p) for p in ('mtools', 'mcopy', 'mformat', 'mtype', 'mdir', 'mmd', 'mdel')): print('SKIPPED: test_disk_tools needs mtools'); sys.exit(0)
    t0 = time.time()
    with tempfile.TemporaryDirectory(prefix='disk_tools_') as T:
        T = os.path.realpath(T); I = T + '/lab/board/img/'; OUT = I + 'vd_x.img'; os.makedirs(I); os.makedirs(T + '/bin'); open(T + '/bin/fake.py', 'w').write(FAKE)
        for n in ('hdiutil', 'fsck_msdos'): open(f'{T}/bin/{n}', 'w').write(f'#!/bin/sh\nexec "{sys.executable}" -B "{T}/bin/fake.py" {n} "$@"\n'); os.chmod(f'{T}/bin/{n}', 0o755)
        blank(T + '/blank'); checker(); drivers(); publish(); short(); driver_disk(); how = real()
    print(f'test_disk_tools: PASS ({time.time() - t0:.0f} s; fsckimg.py {how})')
