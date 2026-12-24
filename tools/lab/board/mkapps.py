"""mkapps.py [new image [source image]]: second test disk with the applications of docs/WIN98-NOTES.md 7.2 and the Diablo timedemo (default board/img/apps.img): clone of lab.img, on D: as few as necessary of PAL, WAR2, WAR1, BENCH, DIABLO left out,
dl_apps/<name>/put copied to D:\\<NAME> (what does not fit is left out and reported), APPS.BAT; every file is read back and compared. WAV and AVI files are deleted on the guest right after their checksum, a complete run would write 100 MB.
Reference checksums (QEMU, 22 December 2026) go to lab/apps/<name>/ref/{mmx,nommx}_*, where apps2.py looks for them. Sources, licences, how dl_apps is made again: docs/research/apps.md"""
import labpath
import filecmp, glob, hashlib, os, re, shutil, subprocess, sys, tempfile
L = labpath.LAB; A = L + '/dl_apps'; SRC = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else L + '/board/img/lab.img'; o = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else L + '/board/img/apps.img'); w = o + '.new'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); CL = 32768; ROOM = 45 << 20
N = {'winamp': 'WINAMP', 'mplayer': 'MPLAYER', 'mpeg2dec': 'MPEG2DEC', 'lame': 'LAME', 'xvid': 'XVID', 'crafty': 'CRAFTY', 'prime95': 'PRIME95', 'dosbench': 'DOSBENCH', 'vdub': 'VDUB', 'dxdemo': 'DXDEMO', 'wmp': 'WMP', 'zsnes': 'ZSNES', 'win98saver': 'SAVERS', 'second': 'SECOND', 'omniscent': 'OMNISCNT'}
REF = '''winamp   RESULT.TXT D:\\WINAMP\\OUT\\001_HUSTLE.wav 21284396 6594c278 21284396 6594c278
mplayer  BENCH.LOG  MP3.WAV      21284396 221bbd24 21284396 bb9ac51f
mplayer  MD5.LOG    VCD.MD5      47856    77a9f429 47856    1d3b7c02
mplayer  MD5.LOG    DX.MD5       47952    766d7c18 47952    be188754
mplayer  MD5.LOG    VCDS.MD5     47904    cf901ff3 47904    cf901ff3
mplayer  MD5.LOG    DXS.MD5      47952    766d7c18 47952    766d7c18
mplayer  MD5.LOG    VCDM.MD5     47904    cf901ff3 47904    bd3430cd
mplayer  MD5.LOG    DXM.MD5      47952    766d7c18 47952    be188754
mpeg2dec RESULT.TXT YUV.MD5      41806    bf24971b 41806    4e2ad7d5
mpeg2dec RESULT.TXT YUVC.MD5     41806    bf24971b 41806    bf24971b
mpeg2dec RESULT.TXT RGB16.MD5    41806    88404b8c 41806    91dd698c
mpeg2dec RESULT.TXT RGB32.MD5    41806    c24c0303 41806    4bc50f62
mpeg2dec RESULT.TXT RGB16C.MD5   41806    88404b8c 41806    88404b8c
xvid     RESULT.TXT XB0.TXT      2324     0bb5d842 4040     61334a14
xvid     RESULT.TXT XB1.TXT      1273     3409b9ab 2405     5234d94a
xvid     RESULT.TXT XB2.TXT      722723   2c5120c0 439224   1dfd1721
xvid     RESULT.TXT XB7.TXT      2841     6c16caa6 5690     94fafd88
xvid     RESULT.TXT XB8.TXT      197      a4ac9f09 395      dc52fec3
xvid     RESULT.TXT YUVA.MD5     36090    969051f8 36090    f058fd50
xvid     RESULT.TXT YUVC.MD5     36090    969051f8 36090    969051f8
xvid     RESULT.TXT R16A.MD5     36090    c9acaf38 36090    b39c6cca
xvid     RESULT.TXT R32A.MD5     36090    0c07e360 36090    8c304251
xvid     RESULT.TXT ENCA.M4V     50207    cc362865 51313    7858b008
xvid     RESULT.TXT ENCC.M4V     50207    cc362865 50207    cc362865
xvid     RESULT.TXT ENCQ.M4V     50610    ab29e6cb 51086    24597fe6
lame     RESULT.TXT H128.MP3     321409   c88d34a9 321409   c88d34a9
lame     RESULT.TXT HV4.MP3      337868   a27ed12b 337868   a27ed12b
lame     RESULT.TXT HDEC.WAV     3534568  c2e34a1d 3534568  c2e34a1d
vdub     RESULT.TXT F1.AVI       27656932 61f377dd 27656932 16beaf93
vdub     RESULT.TXT F2.AVI       9132772  b4f8bed3 9132772  faf892cb
vdub     RESULT.TXT F3.AVI       17703652 82fa5fc6 17703652 cd5d5f18
prime95  RESULT.TXT SELFTEST.TXT 2752     f2564f38 2752     f2564f38
prime95  RESULT.TXT LL.TXT       328      3864e073 328      3864e073'''       # program, result file, output file, size and CRC32 without MMX, size and CRC32 with MMX (Prime95 has no MMX code)
def m(*a): r = subprocess.run([a[0], '-i', w + '@@314572800', *a[1:]], env=E, capture_output=True, text=True, errors='replace', stdin=subprocess.DEVNULL); assert r.returncode == 0, (a[:6], r.stderr[-400:]); return r.stdout
def free(): return int(re.sub(r'\D', '', m('mdir', '::/').strip().split('\n')[-1]))
def files(d): return sorted(os.path.relpath(os.path.join(r, f), d) for r, _, fs in os.walk(d) for f in fs if f != '.DS_Store')
def room(d): return CL * sum(1 + sum(-(-os.path.getsize(os.path.join(r, f)) // CL) for f in fs) for r, _, fs in os.walk(d))
def edit(f, g): t = open(f, newline='').read(); n = g(t); assert n != t, f; open(f, 'w', newline='').write(n)
assert os.path.realpath(o) not in (os.path.realpath(SRC), os.path.realpath(L + '/board/img/lab.img')), 'never lab.img itself'; assert not os.path.exists(o[:-4] + '.cow'), 'an overlay of the old image is there: ' + o[:-4] + '.cow'
T = tempfile.mkdtemp(prefix='mkapps_', dir=A)
try:
    # what was made by dl_apps/_tools/all.py must still be the same
    S = dict(reversed(l.split('  ', 1)) for l in open(A + '/_meta/put.sha256').read().strip().split('\n')); bad = [f for f, h in S.items() if not os.path.exists(f'{A}/{f}') or hashlib.sha256(open(f'{A}/{f}', 'rb').read()).hexdigest() != h]; assert not bad, ('changed or missing', bad[:5])
    for n in N: shutil.copytree(f'{A}/{n}/put', f'{T}/{n}')
    edit(T + '/winamp/WADEC.BAT', lambda t: t + 'DEL OUT\\*.WAV\r\n'); edit(T + '/mplayer/BENCH.BAT', lambda t: t + 'DEL MP3.WAV\r\n')
    edit(T + '/vdub/RUN.BAT', lambda t: re.sub(r'(GO\.EXE R RESULT\.TXT 3600 - VIRTDUB\.EXE /s D:\\VDUB\\(F\d)\.VCF /x\r\n)', r'\1GO.EXE C RESULT.TXT \2.AVI\r\nDEL \2.AVI\r\n', t.replace('GO.EXE C RESULT.TXT F1.AVI F2.AVI F3.AVI\r\n', '')))
    if os.path.exists(w): os.remove(w)
    r = subprocess.run(['cp', '-c', SRC, w]); assert r.returncode == 0; have = m('mdir', '-b', '::/').upper(); need = sum(room(f'{T}/{n}') for n in N); out = []
    for d in ('PAL', 'WAR2', 'WAR1', 'BENCH', 'DIABLO'):
        if free() >= need + ROOM: break
        if f'::/{d}/' in have: m('mdeltree', '::/' + d); out.append(d)
    print('left out of', os.path.basename(SRC) + ':', ' '.join(out) or 'nothing'); put = []
    for n, d in N.items():
        if n == 'dxdemo' and 'DIABLO' in out: print('  DXDEMO left out: no DIABLO'); continue
        if free() < room(f'{T}/{n}') + ROOM: print(f'  {d} left out: no room'); continue
        if f'::/{d}/' in have: m('mdeltree', '::/' + d)
        m('mmd', '::/' + d); m('mcopy', '-s', '-o', '-m', *[f'{T}/{n}/{x}' for x in sorted(os.listdir(f'{T}/{n}')) if x != '.DS_Store'], f'::/{d}/'); put.append((n, d))
    m('mcopy', '-o', '-m', labpath.W + '/tools/lab/guest/APPS.BAT', '::/'); k = 0; bad = []
    for n, d in put:
        m('mcopy', '-s', '-n', f'::/{d}', T + '/back_' + n); F = files(f'{T}/{n}'); k += len(F); B = files(f'{T}/back_{n}'); bad += [f'{d}/{x}' for x in F if x not in B or not filecmp.cmp(f'{T}/{n}/{x}', f'{T}/back_{n}/{x}', False)] + [f'{d}/{x} too much' for x in B if x not in F]
        print(f'  D:\\{d:9}{len(F):4} files {sum(os.path.getsize(f"{T}/{n}/{x}") for x in F) / 1048576:6.1f} MiB')
    assert not bad, ('differs after reading back', bad[:8]); os.replace(w, o)
finally: shutil.rmtree(T, ignore_errors=True); os.path.exists(w) and os.remove(w)
R = {}
for l in REF.split('\n'): n, f, x, z0, c0, z1, c1 = l.split(); R.setdefault((n, 'nommx_' + f), []).append(f'  {x}  size {z0}  crc32 {c0}'); R.setdefault((n, 'mmx_' + f), []).append(f'  {x}  size {z1}  crc32 {c1}')
for p in ('nommx', 'mmx'): R['crafty', p + '_RESULT.TXT'] = ['Total nodes: 58581811']
for (n, f), t in R.items(): os.makedirs(f'{L}/apps/{n}/ref', exist_ok=True); open(f'{L}/apps/{n}/ref/{f}', 'w').write('\n'.join(t) + '\n')
for f in glob.glob(A + '/_ref/*/mmx_*'): n = f.split('/')[-2]; os.makedirs(f'{L}/apps/{n}/ref', exist_ok=True); shutil.copyfile(f, f'{L}/apps/{n}/ref/{os.path.basename(f)}')      # result texts of Prime95 and the MMX speed test
w = o; print(f'ready: {o}: {k} files read back and equal, {free() / 1e6:.0f} MB free on D:; references in {L}/apps')
