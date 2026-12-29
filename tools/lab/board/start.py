"""start.py <bitstream> [--image <img>] [--put <src> <dst on D:>]...: configure the board and boot Windows (it must be shut down, or its disk state is given up).
With the direct cable the link goes down when the FPGA is configured: the PC waits in reset until it is back with 1000 Mbit/s (configure again otherwise).
--image: my server serves another image (with a new overlay); --put: files are copied into the image first (a new clone is made of it);
--fresh: a new clone without earlier changes even without --put; --cd <image, folder or ->: a CD-ROM drive (bitstreams from s31 on);
--no-desktop: another system than Windows 98: end after the reset (waiting for the teal desktop would configure the FPGA again after 60 s)"""
import os, labpath; labpath.cd('board')
import json, subprocess, sys, time
sys.path.insert(0, '.'); from hostip import hostip
from netup import BOARD, IF, linked, way
W = labpath.W; PROBE = W + '/tools/ku5_jtag_probe.py'; A = sys.argv[1:]; bit = labpath.arg(A.pop(0)); assert os.path.exists(bit), bit; img = None; put = []; fresh = False; desk = True; more = []
def run(*a): return subprocess.run(a, capture_output=True, text=True)
class Tee:
    def __init__(s, *f): s.f = f
    def write(s, x): [g.write(x) for g in s.f]; [g.flush() for g in s.f]
    def flush(s): [g.flush() for g in s.f]
sys.stdout = Tee(sys.stdout, open('start_log.txt', 'a')); print(time.strftime('--- %d.%m. %H:%M:%S'), bit)
while A:
    k = A.pop(0)
    if k == '--image': img = os.path.abspath(A.pop(0)); assert os.path.exists(img)
    elif k == '--put': put.append((A.pop(0), A.pop(0)))
    elif k == '--fresh': fresh = True
    elif k == '--no-desktop': desk = False
    elif k == '--trace': more += ['--trace', os.path.abspath(A.pop(0))]
    elif k == '--no-preload': more += [k]
    elif k == '--ahead': more += [k, A.pop(0)]
    elif k == '--cd': v = A.pop(0); more += [k, v if v == '-' else os.path.abspath(v)]
    else: sys.exit('? ' + k)
if put or fresh:
    assert img, '--put and --fresh need --image'; n = time.strftime('img/n%d%H%M%S.img'); r = run('cp', '-c', img, n); assert r.returncode == 0, r.stderr; img = os.path.abspath(n); E = dict(os.environ, MTOOLS_SKIP_CHECK='1')
    for s, d in put: r = subprocess.run(['mcopy', '-D', 'o', '-i', img + '@@314572800', s, '::/' + d], env=E, capture_output=True, text=True); assert r.returncode == 0, r.stderr
    print('new image', img)
def serve(img):
    L = [l.split(None, 1) for l in run('pgrep', '-fl', f'ku5_(udp_)?server.py (--disk {os.getcwd()}/img/|--no-disk --bind {hostip()})').stdout.strip().split('\n') if l]
    for p, c in L: subprocess.run(['kill', p]); print('stopped:', c[-90:])          # (one with --no-disk, for KU5View alone, holds the port too: the PC found no disk then)
    time.sleep(1.5); log = open('server_run.log', 'w'); c = ['/opt/homebrew/bin/python3', '-B', '-u', 'tools/ku5_server.py', '--disk', img, '--cow', img[:-4] + '.cow', '--bind', hostip()] + more; json.dump(c, open('server_args.json', 'w')); subprocess.Popen(c, cwd=W, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
# The PC that still runs is stopped before the disk is changed under it: what its Windows had not written yet went into the new image otherwise (directories and registry of another disk: a start with 640 x 480 and a password prompt)
r = run('python3', '-B', PROBE, '--ctrl', '1')
if img: serve(img); time.sleep(2)
for i in range(4):
    r = run('openFPGALoader', '-c', 'digilent_hs2', bit); print('configured' if 'done 1' in r.stdout + r.stderr else (r.stdout + r.stderr)[-300:]); t0 = time.time(); ok = False
    run('python3', '-B', PROBE, '--card', 'nocard')     # (a card in the slot of the board is not the disk here; before the next line, as this one ends the reset. Older bitstreams do not know it)
    run('python3', '-B', PROBE, '--ctrl', '1')          # the PC stays in reset until the disk is there. (It used to be reset once more then: if Windows had already begun to load, the next start was one in safe mode, about one in ten)
    time.sleep(3)                      # (the interface notices the loss a little later)
    while time.time() - t0 < 30:
        o = run('ifconfig', 'en13').stdout
        if '1000baseT' in o and 'inet ' in o:
            if way(BOARD) == IF and linked(): ok = True; break          # (the route comes a little later than the address)
        time.sleep(0.5)
    print(f'link {"1000 Mbit/s" if ok else o.split("media:")[-1].split(chr(10))[0]} after {time.time() - t0:.0f} s')
    if not ok: continue
    time.sleep(1)
    run('python3', '-B', PROBE, '--set-rtc', 'now'); run('python3', '-B', PROBE, '--ctrl', '0'); print('the PC starts')
    if not desk: print('reset; its messages are in server_run.log'); break
    r = run('../venv/bin/python', '-B', 'deskwait.py', '60'); print(r.stdout.strip()[-200:])
    if r.returncode == 0: break
else: sys.exit('not booted')
