#!/usr/bin/env python3
"""
test_disk_tools.py: tools/lab/voodoo/vdprep.py (disks with the driver of the 3D card) and tools/lab/board/fsckimg.py (check of both file systems) with small images made here in a temporary
directory (KU5_LAB): no real image is opened. hdiutil and fsck_msdos are stand-ins in front of PATH that answer as told ($FAKE); where macOS has the real ones, fsckimg.py runs with these, too,
on an image made here. What went wrong once: a driver or its file was lost with the C: of another disk; the earlier image was gone or a damaged one took its place, with exit code 0; the disk with the driver was
replaced through another spelling of its name; a file that could not be read was taken for one that is not there; a driver was hidden by another version, and the report said that it stays.
"""
import concurrent.futures, hashlib, multiprocessing, os, re, shutil, struct, subprocess, sys, tempfile, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); VD, FS = ROOT + '/tools/lab/voodoo/vdprep.py', ROOT + '/tools/lab/board/fsckimg.py'
C, D = 32256, 314572800; END = D + (8 << 20); E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); EARLIER = b'the earlier result'
# FAKE: "<image name>=<what>": attach (does not work), s1 / s2 (only this partition is there), none, error (exit code 8 and a text), silent (exit code 8, no text), said (a text, exit code 0), detach (does not work),
# cut / table / sector (all is said to be in order, but the image has got shorter, another partition table, a file system larger than its partition). UNREADABLE: "<image name>@@<partition> ::/<path>": there mtype and mdir fail, once
FAKE = dict(hdiutil="""#!/bin/sh
T=${0%/*}; k=${FAKE#*=}
if [ "$1" = attach ]; then for f in "$@"; do :; done; echo "${f##*/}" > "$T/attached"; fi
read a < "$T/attached"; [ "$a" = "${FAKE%%=*}" ] || k=
if [ "$1" = detach ]; then [ "$2" = -force ] && shift; [ "$2" = /dev/disk999 ] && [ "$k" != detach ]; exit; fi
case $k in attach) echo 'hdiutil: attach failed' >&2; exit 1;; cut) dd if=/dev/null of="$f" bs=512 seek=630000 2>/dev/null;; table) printf '\\100' | dd of="$f" bs=1 seek=470 conv=notrunc 2>/dev/null;;
sector) printf '\\377\\377' | dd of="$f" bs=1 seek=314572819 conv=notrunc 2>/dev/null;; esac
echo '/dev/disk999 FDisk_partition_scheme'; case $k in none|s2) ;; *) echo '/dev/disk999s1 DOS_FAT_16';; esac; case $k in none|s1) ;; *) echo '/dev/disk999s2 DOS_FAT_16';; esac
""", fsck_msdos="""#!/bin/sh
k=${FAKE#*=}; read a < "${0%/*}/attached"; [ "$a" = "${FAKE%%=*}" ] || k=
case "$*" in '-n /dev/rdisk999s1'|'-n /dev/rdisk999s2') ;; *) echo "ERROR: $*"; exit 9;; esac
echo "** $2"; case $k in error) echo 'ERROR of the stand-in'; exit 8;; said) echo 'Found orphan cluster(s), lost';; silent) exit 8;; *) echo '10 files, 1000 KiB free (10 clusters)';; esac
""", **{p: f"""#!/bin/sh
case "$*" in *"/$UNREADABLE") [ -e "$0.failed" ] || {{ : > "$0.failed"; echo '{p}: Input/output error' >&2; exit 1; }};; esac
exec '{shutil.which(p)}' "$@"
""" for p in ('mtype', 'mdir')})


def sh(*a, ok=True): r = subprocess.run(a, env=E, stdin=subprocess.DEVNULL, capture_output=True); assert r.returncode == 0 or not ok, (a, r.stderr); return r
def put(f, p, d, part=C):
    q = p.split('/')[:-1]; [sh('mmd', '-i', f'{f}@@{part}', '::/' + '/'.join(q[:i + 1]), ok=False) for i in range(len(q)) if sh('mdir', '-b', '-i', f'{f}@@{part}', '::/' + '/'.join(q[:i + 1]), ok=False).returncode]
    open(T + '/x', 'wb').write(d); sh('mcopy', '-D', 'o', '-i', f'{f}@@{part}', T + '/x', '::/' + p)
def get(f, p, part=C): r = sh('mtype', '-i', f'{f}@@{part}', '::/' + p, ok=False); return r.stdout if r.returncode == 0 else None
def clone(a, b): any(subprocess.run(['cp', o, a, b], capture_output=True).returncode == 0 for o in ('-c', '--sparse=always')) or shutil.copyfile(a, b)


def fats(f, part):
    """(places of the FATs, of the root directory, its size)"""
    with open(f, 'rb') as h: h.seek(part); b = h.read(512); rs, nf, re, fz = struct.unpack_from('<H', b, 14)[0], b[16], struct.unpack_from('<H', b, 17)[0], struct.unpack_from('<H', b, 22)[0]; return [part + (rs + k * fz) * 512 for k in range(nf)], part + (rs + nf * fz) * 512, re * 32
def chain(f, name, v, part=C):
    """the chain of clusters of a file in the root directory (name: 8 + 3 letters) goes on at v behind the first cluster"""
    A, r, n = fats(f, part)
    with open(f, 'r+b') as h: h.seek(r); d = h.read(n); c = struct.unpack_from('<H', d, d.index(name) + 26)[0]; [(h.seek(a + 2 * c), h.write(struct.pack('<H', v))) for a in A]


def blank(f, end=END):
    """the partitions of our images, with a small D:"""
    with open(f, 'wb') as w:
        w.truncate(end); P = ((C, (D - C) // 512, 16), (D, (end - D) // 512, 1))
        for i, (o, n, c) in enumerate(P): w.seek(446 + 16 * i); w.write(struct.pack('<B3xB3xII', 128 * (i == 0), 14, o // 512, n))
        w.seek(510); w.write(b'\x55\xaa')
    for o, n, c in P: sh('mformat', '-i', f'{f}@@{o}', '-T', str(n), '-c', str(c), '::')
    put(f, 'WINDOWS/SYSTEM/USER.DLL', b'the same on all disks')


def disk(name, ini, files, d=(), blank='/blank', made={}):
    f = I + name; os.path.lexists(f) and os.remove(f); k = repr((T, ini, files, d, blank))
    if k not in made:
        q = made[k] = f'{T}/made{len(made)}'; clone(T + blank, q); put(q, 'WINDOWS/SYSTEM.INI', ini if isinstance(ini, bytes) else b'[boot]\r\nx=1\r\n[drivers32]\r\n' + b''.join(l.encode() + b'\r\n' for l in ini) + b'\r\n[misc]\r\ny=OTHER.DLL\r\n')
        for p, v in files.items(): put(q, p if '/' in p else 'WINDOWS/SYSTEM/' + p, v)
        for p, v in dict(d).items(): put(q, p, v, D)
    clone(made[k], f); return f


def fresh(ini=('VIDC.GOOD=GOOD.DLL',), files={'GOOD.DLL': b'good'}, new=(), have={}, d={}, dnew={}):
    """the disk with the driver (new, have, dnew: its entries, files, files on D:), another disk x, an earlier result vd_x.img; nothing else"""
    for f in os.listdir(I): os.remove(I + f)
    disk('vd_games_d.img', new, {'DRIVER.VXD': b'3D', **have}, {'WHOSE.TXT': b'D: of games_d', **dnew}); disk('x.img', ini, files, {'WHOSE.TXT': b'D: of x', **d}); open(OUT, 'wb').write(EARLIER)


def state(): return {f: (os.lstat(I + f).st_ino, os.stat(I + f).st_mtime_ns, os.stat(I + f).st_size, open(I + f, 'rb').read(100)) for f in os.listdir(I)}
def env(fake, unreadable=''): return dict(os.environ, KU5_LAB=T + '/lab', PATH=T + '/bin:' + os.environ['PATH'], FAKE=fake, UNREADABLE=unreadable or 'nothing', TMPDIR=T)
def vd(*names, fake='', unreadable=''): [os.remove(f'{T}/bin/{p}.failed') for p in ('mtype', 'mdir') if os.path.exists(f'{T}/bin/{p}.failed')]; r = subprocess.run([sys.executable, '-B', VD, *names], env=env(fake, unreadable), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60); return r.returncode, r.stdout + r.stderr
def fs(*names, fake='', path=None): r = subprocess.run([sys.executable, '-B', FS, *(I + n for n in names)], env=dict(os.environ) if path else env(fake), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120); return r.returncode, r.stdout + r.stderr


def good(what, *names):
    c, o = vd(*(names or ('x',))); assert c == 0, (what, 'exit code', c, o); assert not [f for f in os.listdir(I) if f.startswith('vdprep_')], (what, 'temporary files are left'); return o


def refused(what, *names, fake='', changed=(), unreadable=''):
    """exit code, and every file except those in changed is the one that was there before"""
    a = state(); c, o = vd(*(names or ('x',)), fake=fake, unreadable=unreadable); b = state(); assert c != 0, (what, 'exit code 0', o); assert set(a) == set(b), (what, 'other files', set(a) ^ set(b)); assert 'Traceback' not in o, (what, o)
    for f in a: assert a[f] == b[f] or f in changed, (what, f + ' was replaced or changed')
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


def names():
    """a result that is one of the sources, under whatever name (the file counts, not the spelling): nothing at all is changed"""
    def no(what, *n): o = refused(what, *n); assert 'nothing was changed' in o, (what, o)
    fresh(); clone(I + 'x.img', I + 'games_d.img'); no('the disk with the driver as its own result', 'games_d')
    if os.path.exists(I + 'GAMES_D.img'): no('the disk with the driver as its own result, in capital letters', 'GAMES_D'); no('the same source twice, once in capital letters', 'x', 'X')
    no('the same source twice', 'x', 'x'); os.symlink('x.img', I + 'y.img'); no('the same source twice, by a link', 'x', 'y'); os.link(I + 'vd_games_d.img', I + 'z.img'); no('the disk with the driver as another disk', 'z')
    fresh(); disk('vd_x.img', (), {}, {'WHOSE.TXT': b'an independent disk'}); no('the result of one is the source of the next', 'x', 'vd_x'); no('the same, the other way round', 'vd_x', 'x')
    for f, n in (('x.img', 'its own source'), ('vd_games_d.img', 'the disk with the driver')):
        for l in (os.link, os.symlink): fresh(); os.remove(OUT); l(I + f, OUT); no(f'the result is a link to {n} ({l.__name__})')


def reads():
    """not there, cannot be read and empty are three things: a read that fails stops the work and nothing is replaced"""
    u, ut = 'UNREAL/SYSTEM/UNREAL.INI', 'UT/SYSTEM/UNREAL~1.INI'; g, x = b'[Engine.Engine]\r\nGameRenderDevice=Soft\r\n', b'unrealtournament.exe\r\nunreal.exe\r\n'; b = I + 'vd_games_d.img'
    fresh(new=['VIDC.KEEP=KEEP.DLL'], have={'KEEP.DLL': b'kept'}, d={u: g, 'UNREAL.BAT': x}, dnew={ut: g, 'UTBENCH.BAT': x}); put(b, 'AUTOEXEC.BAT', b'@ECHO OFF\r\nREM mine\r\n')
    for p, f in ((C, 'AUTOEXEC.BAT'), (D, ut), (D, 'UTBENCH.BAT')): o = refused('cannot be read: ' + f, unreadable=f'vd_games_d.img@@{p} ::/{f}'); assert f + ' cannot be read' in o, o
    for i, p, f in (('x.img', C, 'WINDOWS/SYSTEM.INI'), ('x.img', C, 'WINDOWS/SYSTEM/GOOD.DLL'), ('x.img', C, 'WINDOWS/SYSTEM/'), ('vd_x.img', C, 'WINDOWS/SYSTEM/KEEP.DLL'), ('vd_x.img', D, u), ('vd_x.img', D, 'UNREAL.BAT')):
        o = refused(f'cannot be read: {f} of {i}', unreadable=f'{i}@@{p} ::/{f}', changed=['vd_games_d.img']); assert f'{i}: {f} cannot be read' in o, o
    # without a stand-in: a damaged chain of clusters, in the words of the mtools that are here; in a damaged directory they "do not find" a file, so the source is checked first
    for v in (0, 0xffff): fresh(); put(b, 'AUTOEXEC.BAT', b'REM mine\r\n' * 2000); chain(b, b'AUTOEXECBAT', v); assert 'AUTOEXEC.BAT cannot be read' in refused(f'a file whose chain of clusters is damaged ({v:x})')
    fresh(); assert 'x.img: the check' in refused('a source with a damaged file system', fake='x.img=error', changed=['vd_games_d.img'])
    fresh(); put(b, 'AUTOEXEC.BAT', b''); good('an empty AUTOEXEC.BAT'); assert get(OUT, 'AUTOEXEC.BAT') == b'\r\nSET FX_GLIDE_NO_SPLASH=1\r\n', get(OUT, 'AUTOEXEC.BAT')
    fresh(d={u: b''}); refused('an empty UNREAL.INI', changed=['vd_games_d.img']); fresh(b'', {}); assert 'SYSTEM.INI is empty' in refused('an empty SYSTEM.INI', changed=['vd_games_d.img'])


def result():
    """the finished disk: what every entry finds there against what it found on the two disks before; partitions, boot sectors, length"""
    P = 'C:\\WINDOWS\\SYSTEM\\'
    def line(w, k, i, a, b): assert re.search(fr'(?m)^   {w}: {re.escape(k)} on {i}: [^;]*{a}; now {re.escape(k)}: [^;]*{b}$', o), (f'{w} {k}: not reported as it is', o)
    fresh([], {}, [r'VIDC.TEST=D:\CODEC\X.DLL'], dnew={'CODEC/X.DLL': b'only here'}); o = refused('a driver on the D: that is replaced', changed=['vd_games_d.img']); line('NOT IN ORDER', r'VIDC.TEST=D:\CODEC\X.DLL', 'vd_games_d.img', sha(b'only here'), 'no such file')
    # K, S: the file of the other disk hides that of the disk with the driver, or has the same contents; V: D: is replaced; F, W: only the other disk has them, both versions are kept, whatever comes first; L, N: had no file before
    old = ['VIDC.K=K.DLL', f'VIDC.K2={P}K.DLL', f'VIDC.S={P}S.DLL', r'VIDC.V=D:\CODEC\V.DLL', r'VIDC.W=C:\WINDOWS\F.DLL', 'VIDC.F=F.DLL', 'VIDC.L=LOST.DLL', 'VIDC.T=T.DLL', 'midimapper=*.drv']; seen = []
    for l in (old, old[::-1]):
        fresh(l, {'K.DLL': b'K of the game', 'S.DLL': b'S', 'F.DLL': b'F in SYSTEM', 'WINDOWS/F.DLL': b'F in WINDOWS', 'T.DLL': b'T of the game'}, ['VIDC.K=K.DLL', 'VIDC.S1=S.DLL', r'VIDC.V=D:\CODEC\V.DLL', 'VIDC.N=NEVER.DLL', 'VIDC.T=T.DLL', 'midimapper=midimap.drv'],
              {'WINDOWS/K.DLL': b'first K', 'WINDOWS/S.DLL': b'S', 'T.DLL': b'first T', 'MIDIMAP.DRV': b'midi'}, {'CODEC/V.DLL': b'V of the game'}, {'CODEC/V.DLL': b'first V'}); o = good('versions')
        line('CONFLICT', 'VIDC.K=K.DLL', 'vd_games_d.img', sha(b'first K'), sha(b'K of the game')); line('CONFLICT', r'VIDC.V=D:\CODEC\V.DLL', 'vd_games_d.img', sha(b'first V'), sha(b'V of the game')); line('CONFLICT', 'VIDC.T=T.DLL', 'x.img', sha(b'T of the game'), sha(b'first T'))
        line('note', 'VIDC.N=NEVER.DLL', 'vd_games_d.img', 'no such file', 'no such file'); assert 'note: VIDC.L=LOST.DLL on x.img: no such file; now (no line)' in o and re.search('CONFLICT: midimapper=', o) and o.count('CONFLICT') == 4 and o.count('note') == 2, ('what is reported', o)
        assert get(OUT, 'WINDOWS/SYSTEM/F.DLL') == b'F in SYSTEM' and get(OUT, 'WINDOWS/F.DLL') == b'F in WINDOWS' and get(OUT, 'WINDOWS/K.DLL') == b'first K', 'files of two versions'; seen.append((sorted(lines(OUT)), sorted(x for x in o.split('\n') if 'CONFLICT' in x or 'note' in x)))
    assert seen[0] == seen[1], ('the order of the lines changes the result', seen)
    for a, b in (('vd_games_d.img', 'x.img'), ('x.img', 'vd_games_d.img')): fresh(); disk(a, (), {}, blank='/longer'); o = refused(f'{a}: a longer D: than on {b}'); assert 'nothing was changed: x.img has other partitions' in o, o
    fresh(); f = open(I + 'x.img', 'r+b'); f.seek(D + 19); f.write(b'\xff\xff'); f.close(); assert 'boot sector' in refused('a file system that is larger than its partition')
    for k, w in (('cut', 'cut off'), ('table', 'other partitions'), ('sector', 'boot sector')):
        for i in ('vd_x.img', 'vd_games_d.img'): fresh(); o = refused(f'the finished {i}: {k}', fake=f'{i}={k}', changed=['vd_games_d.img'] if i == 'vd_x.img' else []); assert i + ' NOT PUT IN PLACE' in o and w in o, o


def drivers():
    """entries of [drivers32], the files, their contents"""
    bin_ = b'fixture-ok-\x00\x1a\x90\r\n'; both = {'VERS.DLL': b'base-v1', 'BASE.DLL': b'present'}
    fresh(['VIDC.MKVC=GOOD.DLL', 'VIDC.KEEP=COMMON.DLL', 'vidc.vers=VERS.DLL', 'VIDC.DIFF=ALT.DLL', 'VIDC.EXTRA=VERS.DLL', r'msacm.path=C:\WINDOWS\SYSTEM\PATH.AX', 'msacm.win=INWIN.ACM', r'msacm.deep="C:\CODECS\NEW ONE\DEEP.ACM"', r'VIDC.ONX=D:\CODEC\X.DLL', 'VIDC.GONE=GONE.DRV', 'wavemapper=*.drv', 'midimapper=*.drv', r'VIDC.SAME=C:\WINDOWS\SYSTEM\BASE.DLL'],
          {'GOOD.DLL': bin_, 'COMMON.DLL': b'needed', 'VERS.DLL': b'fixture-v2', 'ALT.DLL': b'alt', 'PATH.AX': b'path', 'WINDOWS/INWIN.ACM': b'in windows', 'CODECS/NEW ONE/DEEP.ACM': b'deep', 'UNUSED.OCX': b'nobody names it', 'BASE.DLL': b'present'},
          ['VIDC.KEEP=common.dll', 'VIDC.VERS=VERS.DLL', 'VIDC.DIFF=BASE.DLL', 'VIDC.GONE=GONE.DRV', 'wavemapper=*.drv', r'msacm.path=C:\WINDOWS\SYSTEM\PATH.AX', 'VIDC.SAME=BASE.DLL', 'VIDC.OWN=ONLYNEW.DLL'], both)
    put(I + 'x.img', 'CODEC/X.DLL', b'on D:', D); src = state()['x.img']; o = good('drivers'); w = lambda n: get(OUT, n if '/' in n else 'WINDOWS/SYSTEM/' + n)
    assert (w('GOOD.DLL'), w('WINDOWS/INWIN.ACM'), w('CODECS/NEW ONE/DEEP.ACM')) == (bin_, b'in windows', b'deep'), ('key and file missing', w('GOOD.DLL'), w('WINDOWS/INWIN.ACM'), w('CODECS/NEW ONE/DEEP.ACM'))
    assert (w('COMMON.DLL'), w('PATH.AX')) == (b'needed', b'path'), ('an entry that both have, without its file', w('COMMON.DLL'), w('PATH.AX'))
    assert w('VERS.DLL') == b'base-v1' and re.search(r'CONFLICT: vidc\.vers=.* on x\.img: .*' + sha(b'fixture-v2') + '; now .*' + sha(b'base-v1'), o), ('the same file name with other contents', w('VERS.DLL'), o)
    assert w('ALT.DLL') is None and re.search(r'CONFLICT: VIDC\.DIFF=ALT\.DLL on x\.img: .*' + sha(b'alt') + r'; now VIDC\.DIFF=BASE\.DLL: .*' + sha(b'present'), o), ('the same key with another file', o)
    assert re.search(r'note: VIDC\.GONE', o) and 'NOT IN ORDER' not in o and not re.search(r'CONFLICT.*(SAME|KEEP|PATH|GONE|wavemapper)', o), ('false alarm', o); assert re.search(r'that are missing:.*ALT\.DLL.*UNUSED\.OCX', o), ('the list of missing program files', o)
    want = ['VIDC.MKVC=GOOD.DLL', 'VIDC.EXTRA=VERS.DLL', 'msacm.win=INWIN.ACM', r'msacm.deep="C:\CODECS\NEW ONE\DEEP.ACM"', r'VIDC.ONX=D:\CODEC\X.DLL', 'midimapper=*.drv', 'VIDC.KEEP=common.dll', 'VIDC.VERS=VERS.DLL', 'VIDC.DIFF=BASE.DLL', 'VIDC.GONE=GONE.DRV', 'wavemapper=*.drv', r'msacm.path=C:\WINDOWS\SYSTEM\PATH.AX', 'VIDC.SAME=BASE.DLL', 'VIDC.OWN=ONLYNEW.DLL']
    assert lines(OUT) == want, ('[drivers32]', lines(OUT)); assert state()['x.img'] == src and w('DRIVER.VXD') == b'3D' and w('*.drv') is None and get(OUT, 'WHOSE.TXT', D) == b'D: of x', 'the wrong halves'
    # a file that is nowhere: the entry had none on its own disk either, it is listed and not taken over; where the other disk had a file for this key there is no new disk
    fresh(['VIDC.GOOD=GOOD.DLL', 'VIDC.NONE=NOMATCH.DRV', r'VIDC.E=E:\NOMATCH.DRV']); o = good('a file that is nowhere'); assert len(re.findall(r'note: .*NOMATCH.* on x\.img: no such file; now \(no line\)', o)) == 2 and lines(OUT) == ['VIDC.GOOD=GOOD.DLL'], (o, lines(OUT))
    fresh(['VIDC.K=ALT.DLL'], {'ALT.DLL': b'alt'}, ['VIDC.K=NOMATCH.DRV']); o = refused('the file of the entry that stays is nowhere', changed=['vd_games_d.img']); assert re.search('NOT IN ORDER.*NOMATCH', o), o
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
    beside(); refused('there is no such image', 'nothing'); refused('one of two images is missing', 'x', 'nothing')
    # one of two is not in order: the other one is made all the same
    fresh(); disk('z.img', b'', {}); c, o = vd('z', 'x'); assert c != 0 and not os.path.exists(I + 'vd_z.img') and get(OUT, 'WINDOWS/SYSTEM/GOOD.DLL') == b'good', o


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
    fresh(); b = I + 'vd_games_d.img'; put(b, 'AUTOEXEC.BAT', b'@echo off\r\nSET FX_GLIDE_SWAPINTERVAL=0\r\n\x1a')
    for f, x, l in ((b, 'UT/SYSTEM/UNREAL~1.INI', 'unrealtournament.exe'), (I + 'x.img', 'UNREAL/SYSTEM/UNREAL.INI', 'unreal.exe')): put(f, x, b'[Engine.Engine]\r\nGameRenderDevice=SoftDrv.SoftwareRenderDevice\r\nx=1\r\n', D); put(f, 'UTBENCH.BAT' if 'UT/' in x else 'UNREAL.BAT', f'\\grun 60 {l} a.unr\r\n'.encode(), D)
    with open(b, 'r+b') as h: h.seek(C + 512 + 2); h.write(b'\xff\x7f')          # (the first FAT begins behind the boot sector: not shut down)
    good('the disk with the driver'); good('a second time'); h = open(b, 'rb'); h.seek(C + 512 + 2); assert h.read(2) == b'\xff\xff', 'mark of a clean shutdown'; h.close(); assert get(b, 'AUTOEXEC.BAT') == get(OUT, 'AUTOEXEC.BAT') == b'@echo off\r\nSET FX_GLIDE_SWAPINTERVAL=0\r\nSET FX_GLIDE_NO_SPLASH=1\r\n', get(b, 'AUTOEXEC.BAT')
    for f, x, y, l in ((b, 'UT/SYSTEM/UTGL.INI', 'UTGLBEN.BAT', b'unrealtournament.exe ini=utgl.ini'), (OUT, 'UNREAL/SYSTEM/UNREALGL.INI', 'UNREALGL.BAT', b'unreal.exe ini=unrealgl.ini')): assert get(f, x, D) == b'[Engine.Engine]\r\nGameRenderDevice=GlideDrv.GlideRenderDevice\r\nx=1\r\n' and get(f, y, D) == b'\\grun 60 ' + l + b' a.unr\r\n', (x, get(f, x, D), get(f, y, D))


def real():
    """fsckimg.py with the programs of macOS, on an image made here (attached read-only, not mounted, no rights needed)"""
    if sys.platform != 'darwin' or not (shutil.which('hdiutil') and shutil.which('fsck_msdos')): return 'the programs of macOS are not here'
    fresh(); c, o = fs('x.img', path=1)
    if 'not attached' in o: return 'hdiutil cannot be used here: ' + o.strip()[-80:]
    assert c == 0 and o.count('clean') == 2 and o.count('KiB free') == 2, ('fsckimg.py with the real programs', c, o)
    with open(I + 'x.img', 'r+b') as h: [(h.seek(a + 2 * 3000), h.write(b'\xff\xff')) for a in fats(I + 'x.img', D)[0]]          # a cluster that is in use and belongs to no file
    c, o = fs('x.img', path=1); assert c != 0 and o.count('clean') == 1 and 'NOT CLEAN' in o, ('a lost cluster, fsckimg.py with the real programs', c, o); return 'with the programs of macOS, too'


def part(F):
    """some of the tests, in a directory of their own"""
    global T, I, OUT
    with tempfile.TemporaryDirectory(prefix='disk_tools_') as T:
        T = os.path.realpath(T); I = T + '/lab/board/img/'; OUT = I + 'vd_x.img'; os.makedirs(I); os.makedirs(T + '/bin')
        for n, s in FAKE.items(): open(f'{T}/bin/{n}', 'w').write(s); os.chmod(f'{T}/bin/{n}', 0o755)
        blank(T + '/blank'); blank(T + '/longer', END + (1 << 20)); return [f() for f in F]


if __name__ == '__main__':
    if not all(shutil.which(p) for p in ('mtools', 'mcopy', 'mformat', 'mtype', 'mdir', 'mmd', 'mdel')): print('SKIPPED: test_disk_tools needs mtools'); sys.exit(0)
    t0 = time.time()
    with concurrent.futures.ProcessPoolExecutor(3, multiprocessing.get_context('fork')) as p: how = list(p.map(part, ((names, reads, short), (result, driver_disk), (publish, drivers, checker, real))))[2][3]
    print(f'test_disk_tools: PASS ({time.time() - t0:.0f} s; fsckimg.py {how})')
