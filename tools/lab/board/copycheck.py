"""copycheck.py [rounds] [kill]: is what Windows writes really on the disk? Windows runs. Each round: a DOS box copies a big file (StarCraft's BROODAT.MPQ, 23.5 MB; D: of the test image has 90 MB free) and a tree of small ones, compares them itself (FC),
then the host reads both through the disk server (image plus the changes the PC sent) and compares them byte by byte. With 'kill' the disk server is killed (-9) in the middle of the copy and started again."""
import os, labpath; labpath.cd('board')
import hashlib, signal, subprocess, sys, time
sys.path.insert(0, '.')
from bd import B
from gfile import Guest
N = next((int(a) for a in sys.argv[1:] if a.isdigit()), 1); KILL = 'kill' in sys.argv; b = B(); PY = [sys.executable, '-B']; bad = 0
def ps(): return [l.split(None, 1) for l in subprocess.run(['pgrep', '-fl', 'ku5_server.py --disk'], capture_output=True, text=True).stdout.strip().split('\n') if l]
def tree(g, d, p=''):
    for n, ln, isdir, c, size, when in g.ls(d):
        if n in ('.', '..'): continue
        if isdir: yield from tree(g, f'{d}/{n}', p + n + '/')
        else: yield p + n, f'{d}/{n}', size
subprocess.run(PY + ['opendos.py'], capture_output=True)
for r in range(N):
    b.type('d:\ncd \\\ndeltree /y ccc\nmd ccc\ndel cc.txt\n', 0.02); time.sleep(2); t0 = time.time(); b.type('copy /b bw\\broodat.mpq ccc\\x.bin\nxcopy c:\\windows\\help ccc\\help\\ /s /e /y >nul\nfc /b bw\\broodat.mpq ccc\\x.bin >cc.txt\necho end>>cc.txt\n', 0.02)
    if KILL:
        time.sleep(4); p = ps(); print('  server killed in the middle of the copy, disk', b.stat() if p else '?', flush=True); cmd = subprocess.run(['ps', '-o', 'command=', '-p', p[0][0]], capture_output=True, text=True).stdout.strip().split(); [os.kill(int(q[0]), signal.SIGKILL) for q in p]; time.sleep(3)
        i = next(k for k, x in enumerate(cmd) if x.endswith('ku5_server.py')); subprocess.Popen(['/opt/homebrew/bin/python3', '-B', '-u', labpath.W + '/tools/ku5_server.py', *cmd[i + 1:]], cwd=labpath.W, stdin=subprocess.DEVNULL, stdout=open('server_run.log', 'a'), stderr=subprocess.STDOUT, start_new_session=True)
    t = ''
    while time.time() - t0 < 300:
        time.sleep(3)
        try: t = Guest().read('CC.TXT').decode('latin1')
        except Exception: continue
        if 'end' in t: break
    dt = time.time() - t0; fc = 'no differences' in t; time.sleep(3); g = Guest(); c = Guest(part=32256); x, y = g.read('BW/BROODAT.MPQ'), g.read('CCC/X.BIN'); same = x == y; A = {n: (p, s) for n, p, s in tree(c, 'WINDOWS/HELP')}; C = {n: (p, s) for n, p, s in tree(g, 'CCC/HELP')}
    wrong = [n for n in A if n not in C or c.read(A[n][0]) != g.read(C[n][0])]; ok = fc and same and not wrong and len(A) > 50; bad += not ok
    print(f'round {r}: {dt:.0f} s; the PC compares {len(x) / 1e6:.1f} MB: {"no differences" if fc else "DIFFERENT " + t[-200:]!r}; the host: {"equal" if same else "DIFFERENT"} ({hashlib.md5(y).hexdigest()[:8]}); {len(A)} small files, {len(wrong)} wrong {wrong[:4]}', flush=True)
b.type('deltree /y ccc\ndel cc.txt\n', 0.02); print('copycheck: ' + ('FAILED' if bad else 'PASS')); sys.exit(bad > 0)
