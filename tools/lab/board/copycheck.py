"""copycheck.py [rounds] [kill]: is what Windows writes really on the disk? Windows runs. Each round: a DOS box copies a big file (StarCraft's BROODAT.MPQ, 23.5 MB; D: of the test image has 90 MB free) and a tree of small ones, compares them itself (FC),
then the host reads both through the disk server (image plus the changes the PC sent) and compares them byte by byte. With 'kill' the disk server is killed (-9) in the middle of the copy and started again."""
import os, labpath; labpath.cd('board')
import hashlib, json, signal, subprocess, sys, time, urllib.request
sys.path.insert(0, '.')
from bd import B
from gfile import Guest
N = next((int(a) for a in sys.argv[1:] if a.isdigit()), 1); KILL = 'kill' in sys.argv; b = B(); PY = [sys.executable, '-B']; bad = 0
def ps(): return [l.split(None, 1) for l in subprocess.run(['pgrep', '-fl', f'ku5_server.py --disk {os.getcwd()}/img/'], capture_output=True, text=True).stdout.strip().split('\n') if l]
def tree(g, d, p=''):
    for n, ln, isdir, c, size, when in g.ls(d):
        if n in ('.', '..'): continue
        if isdir: yield from tree(g, f'{d}/{n}', p + n + '/')
        else: yield p + n, f'{d}/{n}', size
subprocess.run(PY + ['opendos.py'], capture_output=True)
for r in range(N):
    if r == 0:                                       # a batch file: what is typed while a program runs goes beyond the 15 keys DOS keeps
        for l in ('d:', 'cd \\', 'copy con cc.bat', '@copy /b bw\\broodat.mpq ccc\\x.bin', '@xcopy c:\\windows\\help ccc\\help\\ /s /e /y >nul', '@fc /b bw\\broodat.mpq ccc\\x.bin >cc.txt', '@echo end>>cc.txt'): b.type(l + '\n', 0.03); time.sleep(0.4)
        b.key('F6', delay=0.3); b.key('Enter', delay=1.0)
    for l in ('deltree /y ccc', 'md ccc', 'del cc.txt'): b.type(l + '\n', 0.02); time.sleep(5 if 'deltree' in l else 0.7)
    t0 = time.time(); b.type('cc\n', 0.02)
    if KILL:
        time.sleep(1.2); p = ps(); print('  server killed in the middle of the copy, disk', b.stat() if p else '?', flush=True); [os.kill(int(q[0]), signal.SIGKILL) for q in p]; time.sleep(3)
        subprocess.Popen(json.load(open('server_args.json')), cwd=labpath.W, stdin=subprocess.DEVNULL, stdout=open('server_run.log', 'a'), stderr=subprocess.STDOUT, start_new_session=True)
    t = ''
    while time.time() - t0 < 300:
        time.sleep(3)
        try: t = Guest().read('CC.TXT').decode('latin1')
        except Exception: continue
        if 'end' in t: break
    dt = time.time() - t0; fc = 'no differences' in t; time.sleep(3); g = Guest(); c = Guest(part=32256); x, y = g.read('BW/BROODAT.MPQ'), g.read('CCC/X.BIN'); same = x == y; A = {n: (p, s) for n, p, s in tree(c, 'WINDOWS/HELP')}; C = {n: (p, s) for n, p, s in tree(g, 'CCC/HELP')}
    wrong = [n for n in A if not n.endswith('.GID') and (n not in C or c.read(A[n][0]) != g.read(C[n][0]))];                # (.GID: hidden, not copied by XCOPY)
    ok = fc and same and not wrong and len(A) > 50; bad += not ok
    print(f'round {r}: {dt:.0f} s; the PC compares {len(x) / 1e6:.1f} MB: {"no differences" if fc else "DIFFERENT " + t[-200:]!r}; the host: {"equal" if same else "DIFFERENT"} ({hashlib.md5(y).hexdigest()[:8]}); {len(A)} small files, {len(wrong)} wrong {wrong[:4]}; sent again by the FPGA {json.loads(urllib.request.urlopen(b.u + "/state", timeout=5).read()).get("again")}', flush=True)
b.type('deltree /y ccc\ndel cc.txt\n', 0.02); print('copycheck: ' + ('FAILED' if bad else 'PASS')); sys.exit(bad > 0)
