"""cdcheck.py <bitstream> [image]: the CD-ROM drive in Windows 98 on the board. Two discs made of folders (a big file of random numbers, small files with long names, folders); Windows copies the first one to D: in a DOS box, the host compares
what arrived byte by byte; then another disc while Windows runs (also while a file of the first one was open a moment ago), again compared; a disc taken out; pictures cd_<n>.png"""
import os, labpath; labpath.cd('board')
import hashlib, random, shutil, subprocess, sys, time
sys.path.insert(0, '.')
from bd import B
from gfile import Guest
bit = sys.argv[1]; img = sys.argv[2] if len(sys.argv) > 2 else 'img/lab.img'; PY = [sys.executable, '-B']; r = random.Random(3); D = labpath.LAB + '/cd'; bad = 0; K = labpath.W + '/ku5'
def disc(n, mb, small):
    p = f'{D}/{n}'; shutil.rmtree(p, ignore_errors=True); os.makedirs(f'{p}/Folder with a long name/deep'); F = {}
    def put(f, d): open(f'{p}/{f}', 'wb').write(d); F[f] = d
    put(f'BIG{n}.BIN', r.randbytes(mb << 20)); put('README.TXT', f'disc {n}\r\n'.encode())
    for i in range(small): put(f'Folder with a long name/{"deep/" if i % 3 == 0 else ""}Small file number {i} of disc {n}.dat', r.randbytes(r.randrange(1, 20000)))
    return p, F
A, FA = disc('A', 24, 60); C, FC = disc('C', 8, 25)
def shell(*a, t=120): return subprocess.run([K, *a], capture_output=True, text=True, timeout=t)
def tree(g, d, p=''):
    for n, ln, isdir, c, size, when in g.ls(d):
        if n in ('.', '..'): continue
        if isdir: yield from tree(g, f'{d}/{n}', p + (ln or n) + '/')
        else: yield p + (ln or n), f'{d}/{n}'
def copied(F, n):
    global bad
    b.type(f'deltree /y cdt\nmd cdt\n', 0.02); time.sleep(3); b.type('cdc\n', 0.02); t0 = time.time(); t = ''
    while time.time() - t0 < 240:
        time.sleep(2)
        try: t = Guest().read('CDC.TXT').decode('latin1')
        except Exception: continue
        if f'end {n}' in t or 'end' in t.split('\n')[-2:][0]: break
    time.sleep(2); b.snap(f'cd_{n}.png'); g = Guest(); H = {k.lower(): p for k, p in tree(g, 'CDT')}; miss = [f for f in F if f.lower() not in H]; wrong = [f for f in F if f.lower() in H and g.read(H[f.lower()]) != F[f]]; bad += bool(miss or wrong)
    print(f'disc {n}: {len(F)} files, {sum(map(len, F.values())) / 1e6:.1f} MB in {time.time() - t0 - 2:.0f} s: {len(miss)} missing {miss[:2]}, {len(wrong)} wrong {wrong[:2]}; {[l.strip() for l in t.splitlines() if l.strip()][-3:]}', flush=True)
print(subprocess.run(PY + ['start.py', bit, '--image', img, '--fresh', '--cd', A], capture_output=True, text=True).stdout.strip().split('\n')[-1], flush=True); b = B(); time.sleep(8); b.snap('cd_desk.png')
subprocess.run(PY + ['opendos.py'], capture_output=True)
for l in ('d:', 'cd \\', 'copy con cdc.bat', '@del cdc.txt', '@echo.|time>>cdc.txt', '@xcopy e:\\ d:\\cdt\\ /s /e /y >>cdc.txt', '@echo.|time>>cdc.txt', '@echo end>>cdc.txt'): b.type(l + '\n', 0.03); time.sleep(0.4)
b.key('F6', delay=0.3); b.key('Enter', delay=1.0); copied(FA, 'A')
print('change:', (lambda x: (x.stdout + x.stderr).strip()[:200])(shell('cd', C))); time.sleep(3); b.type('dir e:\n', 0.02); time.sleep(3); b.snap('cd_dir.png'); copied(FC, 'C')
print('eject:', (lambda x: (x.stdout + x.stderr).strip()[:200])(shell('eject'))); time.sleep(3); b.type('dir e:\n', 0.02); time.sleep(4); b.snap('cd_none.png'); b.key('KeyF', delay=1); b.key('KeyA', delay=1); b.snap('cd_none2.png')
print('put back:', (lambda x: (x.stdout + x.stderr).strip()[:200])(shell('cd', A))); time.sleep(3); b.type('d:\ncd \\\n', 0.02); copied(FA, 'A2'); b.type('deltree /y cdt\ndel cdc.txt\nexit\n', 0.02); print('cdcheck:', 'FAILED' if bad else 'PASS'); sys.exit(bad > 0)
