"""sdboot.py <bitstream> [net]: the PC starts from the card in the slot (docs/research/tf-disk.md, section 9), pictures from the HDMI capture (frames/sd_*.png, one sheet sdboot.png):
1 no server: load the bitstream, menu, the default disk after the countdown, desktop: times; the state of the card (jtag probe --card) until all of the disk is in the memory
2 ku5_server.py --no-disk for keyboard and mouse: Windows writes a file, is shut down and started again (reset only): the file is there; bitstream loaded again: the file is gone
3 the menu from outside (--card menu), the other disks (--card 2, 3, 4)
With 'net' only: start.py with an image of the computer although the card is in the slot"""
import os, labpath; labpath.cd('board')
import signal, subprocess, sys, time
sys.path.insert(0, '.')
import numpy as np
from PIL import Image
from hostip import hostip
W = labpath.W; PY = labpath.LAB + '/venv/bin/python'; PROBE = W + '/tools/ku5_jtag_probe.py'; bit = os.path.abspath(sys.argv[1]); P = []; T0 = time.time(); os.makedirs('frames', exist_ok=True)
def say(*a): print(f'{time.strftime("%H:%M:%S")} +{time.time() - T0:5.1f}', *a, flush=True)
def run(*a, t=120): return subprocess.run(a, capture_output=True, text=True, timeout=t)
def shot(n, keep=True):
    f = f'frames/sd_{n}.png'; r = run(PY, '-B', W + '/tools/hdmicap/rgbpng.py', os.path.abspath(f))
    if r.returncode or not os.path.exists(f): say('no picture', r.stderr[-200:]); return None
    if keep: P.append(f)
    return np.asarray(Image.open(f).convert('RGB')).astype(int)
def desktop(a): m = np.abs(a - (0, 128, 128)).max(2) < 14; return m.mean() > 0.20
def card(*w): r = run('python3', '-B', PROBE, '--card', *w); return (r.stdout + r.stderr).strip()
def servers():
    for l in run('pgrep', '-f', 'ku5_server.py').stdout.split(): os.kill(int(l), signal.SIGTERM)
    time.sleep(1.5)
def load():
    global T0
    for _ in range(5):
        r = run('openFPGALoader', '-c', 'digilent_hs2', bit)
        if 'done 1' in r.stdout + r.stderr: T0 = time.time(); say('bitstream loaded'); return
        time.sleep(3)
    sys.exit('the bitstream cannot be loaded')
def until_desktop(tag, most=90):
    k = 0; seen = False; last = 0
    while time.time() - T0 < most:
        a = shot(f'{tag}{k}', keep=False)
        if a is not None and a.max() > 60 and (k == 0 or not seen): seen = True; P.append(f'frames/sd_{tag}{k}.png'); say('first picture')
        if a is not None and desktop(a): time.sleep(4); shot(f'{tag}_desk'); say('DESKTOP'); return True
        if time.time() - last > 5: last = time.time(); say(card().replace('\n', ' | ')[:300]); P.append(f'frames/sd_{tag}{k}.png') if a is not None else None
        k += 1
    shot(f'{tag}_end'); say('NO DESKTOP'); return False
def client():
    c = ['/opt/homebrew/bin/python3', '-B', '-u', 'tools/ku5_server.py', '--no-disk', '--bind', hostip()]; subprocess.Popen(c, cwd=W, stdout=open('server_run.log', 'w'), stderr=subprocess.STDOUT, start_new_session=True); time.sleep(4); from bd import B; return B()
def dos(b, cmd, n): b.key('MetaLeft', 'KeyR', delay=1.5); b.type(cmd + '\n'); time.sleep(5); shot(n)
if 'net' in sys.argv: r = run(PY, '-B', 'start.py', bit, '--image', 'img/desk_lab.img', '--fresh', t=600); say(r.returncode, r.stdout[-400:]); say(card()); shot('net'); sys.exit(r.returncode)
servers(); load(); ok = until_desktop('a')
t = time.time()
while time.time() - t < 200:
    x = card(); say(x.replace('\n', ' | ')[:400])
    if 'all of the disk' in x: break
    time.sleep(8)
if ok:
    b = client(); dos(b, 'command /c echo written in the memory only > c:\\sdtest.txt', 'write'); dos(b, 'command /k type c:\\sdtest.txt', 'there'); b.type('exit\n'); time.sleep(2)
    r = run(PY, '-B', 'down.py', 'noexit', t=200); say('shut down:', r.stdout.strip()[-120:]); run('python3', '-B', PROBE, '--ctrl', '1'); time.sleep(1); run('python3', '-B', PROBE, '--ctrl', '0'); T0 = time.time(); say('reset of the PC only')
    if until_desktop('b'): dos(b, 'command /k type c:\\sdtest.txt', 'after_reset'); b.type('exit\n'); time.sleep(2); r = run(PY, '-B', 'down.py', 'noexit', t=200); say('shut down:', r.stdout.strip()[-120:])
    servers(); load()
    if until_desktop('c'): b = client(); dos(b, 'command /k type c:\\sdtest.txt', 'after_load'); b.type('exit\n'); time.sleep(1); run(PY, '-B', 'down.py', 'noexit', t=200)
for w in ('menu', '2', '3', '4'): say(w, card(w).replace('\n', ' | ')[:200]); time.sleep(7); shot('card_' + w)
say(card()); servers(); print(run(PY, '-B', labpath.LAB + '/t/sheet.py', 'sdboot.png', '5', *dict.fromkeys(P)).stdout, 'sdboot.png'); print('end')
