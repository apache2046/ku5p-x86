"""addtests.py SOURCE.img NEW.img: a clone of an installed Windows 2000/XP disk with test programs. C:\\T: our own checks (drawing against a reference, x87 sums in the DOS box, a copy of 50 MB with comparison, times) and T1.BAT,
C:\\D: the applications with checksums of tools/lab/board/mkapps.py (from board/img/desk_vd_apps.img; T1.BAT makes it drive D: with SUBST, T2.BAT runs them).
T0.BAT: pointer without acceleration (bd.py clicks at the right places then), automatic logon (Administrator, password ku5)
addtests.py --results IMAGE.img [DIR]: the results of a run on the board (image and its .cow), compared with the references of the applications"""
import os, re, shutil, struct, subprocess, sys, tempfile
import labpath
L = labpath.LAB; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); APPS = ('WINAMP', 'MPLAYER', 'MPEG2DEC', 'LAME', 'XVID', 'CRAFTY', 'PRIME95', 'DOSBENCH', 'VDUB')
def m(cmd, img, *a, off=32256, bad=False):
    r = subprocess.run([cmd, '-i', f'{img}@@{off}', *a], env=E, capture_output=True, text=True, errors='replace', stdin=subprocess.DEVNULL)
    if r.returncode and not bad: sys.exit(f'{cmd} {a[:4]}: {r.stderr[-300:]}')
    return r.stdout
T0 = '''regedit /s C:\\T\\MOUSE.REG
net user Administrator ku5
regedit /s C:\\T\\LOGON.REG
'''
T1 = '''cd \\t
echo start %date% %time% > C:\\T\\TIMES.TXT
GDICHK.EXE 3000 C:\\T\\GDI1.TXT 1
echo gdi, the mode of the desktop %time% >> C:\\T\\TIMES.TXT
GDICHK.EXE 1500 C:\\T\\GDI2.TXT 2 640 480 16
GDICHK.EXE 1500 C:\\T\\GDI3.TXT 3 1024 768 16
echo gdi, two other modes %time% >> C:\\T\\TIMES.TXT
X87SUM.COM > C:\\T\\X87.TXT
echo x87 in the DOS box %time% >> C:\\T\\TIMES.TXT
copy /b "C:\\WINNT\\Driver Cache\\i386\\driver.cab" C:\\T\\D1.CAB
echo copy of driver.cab %time% >> C:\\T\\TIMES.TXT
fc /b "C:\\WINNT\\Driver Cache\\i386\\driver.cab" C:\\T\\D1.CAB > C:\\T\\FC.TXT
echo comparison %time% >> C:\\T\\TIMES.TXT
del C:\\T\\D1.CAB
ver > C:\\T\\VER.TXT
mem >> C:\\T\\VER.TXT
echo finished >> C:\\T\\TIMES.TXT
'''
T2 = '''subst D: C:\\D
D:
cd \\
call D:\\APPS.BAT
'''
LOGON = '''REGEDIT4

[HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon]
"AutoAdminLogon"="1"
"DefaultUserName"="Administrator"
"DefaultPassword"="ku5"
'''
def results(img, d=None):
    cow = img[:-4] + '.cow'; t = tempfile.mkdtemp(dir=L + '/nt5'); w = t + '/disk.img'; subprocess.run(['cp', '-c', img, w], check=True); b = open(cow, 'rb').read() if os.path.exists(cow) else b''
    with open(w, 'r+b') as f:
        for i in range(len(b) // 516): f.seek(struct.unpack('<I', b[i * 516:i * 516 + 4])[0] * 512); f.write(b[i * 516 + 4:i * 516 + 516])
    d = d or f'{L}/nt5/res_' + os.path.basename(img)[:-4]; os.makedirs(d, exist_ok=True)
    m('mcopy', w, '-o', '-n', '::/T/*.TXT', d + '/', bad=True)
    c = lambda x: dict(re.findall(r'(\S+)\s+size \d+\s+crc32 ([0-9a-f]{8})', x)); ok = tot = 0; m('mcopy', w, '-o', '-n', '::/D/APPSLOG.TXT', d + '/', bad=True)
    for n in APPS:
        for f in ('RESULT.TXT', 'MD5.LOG', 'BENCH.LOG', 'LL.TXT', 'SELFTEST.TXT', 'XB0.TXT'):
            o = f'{d}/{n}_{f}'; m('mcopy', w, '-o', '-n', f'::/D/{n}/{f}', o, bad=True); r = f'{L}/apps/{n.lower()}/ref/mmx_{f}'
            if not os.path.exists(o): continue
            a = c(open(o, errors='replace').read()); q = c(open(r, errors='replace').read()) if os.path.exists(r) else {}; k = [x for x in a if q.get(x.split('\\')[-1], q.get(x)) != a[x]]; tot += len(a); ok += len(a) - len(k)
            if a: print(f'{n} {f}: {len(a)} checksums, different: {k or "none"}')
    shutil.rmtree(t); print(f'{ok} of {tot} checksums right'); print(d)
    for x in ('TIMES', 'X87', 'FC'): print(f'--- {x}'); os.path.exists(f'{d}/{x}.TXT') and print(open(f'{d}/{x}.TXT', encoding='gbk', errors='replace').read()[-900:])
    for x in ('GDI1', 'GDI2', 'GDI3'): os.path.exists(f'{d}/{x}.TXT') and print(x, open(f'{d}/{x}.TXT', errors='replace').read().strip().split('\n')[-1])
def add(s, o):
    if os.path.exists(o[:-4] + '.cow'): sys.exit('there are changed sectors of an older image: ' + o[:-4] + '.cow')
    subprocess.run(['cp', '-c', s, o + '.new'], check=True); w = o + '.new'; t = tempfile.mkdtemp(dir=L + '/nt5')
    try:
        A = L + '/board/img/desk_vd_apps.img'; e = open(A, 'rb').read(512)[446:510]; off = [struct.unpack('<I', e[i * 16 + 8:i * 16 + 12])[0] * 512 for i in range(4) if e[i * 16 + 4]][1]; os.makedirs(t + '/D'); os.makedirs(t + '/T')
        for n in APPS: m('mcopy', A, '-s', '-n', '-m', '::/' + n, t + '/D/', off=off)
        shutil.copy(labpath.W + '/tools/lab/guest/APPS.BAT', t + '/D/')
        for f in ('GDICHK.EXE', 'X87SUM.COM', 'MOUSE.REG', 'COLORS.EXE', 'SNAP.EXE', 'MODECHK.EXE'): shutil.copy(f'{L}/guest/{f}', t + '/T/')
        win = 'WINDOWS' if m('mdir', w, '-b', '::/WINDOWS/EXPLORER.EXE', bad=True) else 'WINNT'          # (XP has another directory)
        for f, x in (('T0.BAT', T0), ('T1.BAT', T1.replace('WINNT', win)), ('T2.BAT', T2), ('LOGON.REG', LOGON)): open(f'{t}/T/{f}', 'w', newline='').write(x.replace('\n', '\r\n'))
        m('mcopy', w, '-s', '-o', '-m', t + '/D', t + '/T', '::/'); print(m('mdir', w, '::/').strip().split('\n')[-1].strip()); os.replace(w, o); print(o)
    finally: shutil.rmtree(t); os.path.exists(w) and os.remove(w)
if __name__ == '__main__':
    a = sys.argv[1:]
    if len(a) < 2: sys.exit(__doc__)
    results(*a[1:]) if a[0] == '--results' else add(*map(os.path.abspath, a[:2]))
