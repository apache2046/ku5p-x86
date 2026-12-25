"""dosref.py [doom,heretic,hexen,strife] [step=3] [shift=5]: the reference pictures for board/dospix.py: every distinct picture of the first demo of the DOS games in QEMU (a clone of lab.img for each game that stops at the DOS prompt: BootGUI=0;
all at the same time, nice 19; standard VGA: with the Cirrus card only the first rows of Heretic and Hexen are up to date when the guest is stopped), taken in steps of 3 ms (step=) with 31 MIPS (qstep.py; Heretic needs 1 ms: with 3 ms on a busy computer a third of its 2,760 pictures was missing) -> vid/ref/<game>1.npy"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)) + '/../board')
import labpath
import re, subprocess, time
from concurrent.futures import ThreadPoolExecutor
import qbd
L = labpath.LAB; PY = L + '/venv/bin/python'; Q = [PY, '-B', labpath.W + '/tools/lab/board/qbd.py']; os.makedirs(L + '/vid/ref', exist_ok=True); os.makedirs(L + '/vid/brd', exist_ok=True); E = dict(os.environ, MTOOLS_SKIP_CHECK='1', QEMU_MORE='-icount shift=%s,sleep=on' % next((a[6:] for a in sys.argv[1:] if a.startswith('shift=')), '5'))          # (31 million instructions a second whatever else the computer does: no picture is missed)
C = {'doom': 'doom -timedemo demo1 -nosound > t1.txt', 'heretic': 'heretic -timedemo demo1 -nosound > t1.txt', 'hexen': 'hexen -timedemo demo1 -nosound < key.txt > t1.txt', 'strife': 'strife -timedemo demo1 -nosound > t1.txt'}
STEP = next((a[5:] for a in sys.argv[1:] if a.startswith('step=')), '3')
def run(*a): r = subprocess.run(a, capture_output=True, text=True, env=E); return (r.stdout + r.stderr).strip()
def rec(g):
    n = 'dr_' + g; t0 = time.time(); img = f'{L}/games_vm/{n}.img'; print(g, run(*Q, 'new', n, L + '/board/img/lab.img')[-200:], flush=True); c = img + '@@32256'; f = f'{L}/games_vm/{n}.msdos'
    run('mattrib', '-r', '-h', '-s', '-i', c, '::/MSDOS.SYS'); run('mcopy', '-n', '-i', c, '::/MSDOS.SYS', f); t = open(f, newline='', encoding='latin1').read(); t = re.sub(r'(?im)^(BootGUI|BootMenu|BootDelay|Logo)=.*\r?\n', '', t).replace('[Options]\r\n', '[Options]\r\nBootGUI=0\r\nBootDelay=0\r\nLogo=0\r\n'); assert 'BootGUI=0' in t, t[:300]
    open(f, 'w', newline='', encoding='latin1').write(t); e = run('mcopy', '-D', 'o', '-i', c, f, '::/MSDOS.SYS'); assert not e, e; print(g, run(*Q, 'start', n, '--vga', 'std')[-200:], flush=True)
    b = qbd.B(n)
    try:
        time.sleep(40); b.still(10, 200, 2); b.type(f'c:\\windows\\smartdrv 16384\nd:\ncd \\erag\\{g}\n', 0.05); time.sleep(3); b.snap(f'{L}/vid/ref/{g}_prompt.png'); b.type(C[g] + '\n', 0.05)
        r = run('nice', '-n', '10', PY, '-B', L + '/vid/qstep.py', f'{L}/games_vm/{n}.qmp2', f'{L}/vid/ref/{g}1.npy', STEP, '5400', '2', '2', '640x400'); return g, r[-500:], round(time.time() - t0)
    finally:
        try: b.q('quit')                                             # (the control socket takes one client: this program)
        except Exception: pass
        time.sleep(2); [os.path.exists(x) and os.remove(x) for x in (img, f, *(f'{L}/games_vm/{n}.{e}' for e in ('log', 'pid', 'qmp', 'qmp2', 'tmp1.ppm')))]
W = next((a.split(',') for a in sys.argv[1:] if '=' not in a), list(C))
with ThreadPoolExecutor(4) as ex:
    for r in ex.map(rec, W): print(*r, flush=True)
