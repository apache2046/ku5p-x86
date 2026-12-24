"""mousechk.py [n]: the virtual mouse on the board (link version 2): n moves to random places, is the hardware cursor there? time for a move; then relative movements that must add up; text typed at full speed into a DOS box is read back from a file"""
import os, labpath; labpath.cd('board')
import json, random, subprocess, sys, time, urllib.request
sys.path.insert(0, '.')
from bd import B
from gfile import Guest
b = B(); N = int(sys.argv[1]) if len(sys.argv) > 1 else 200; r = random.Random(1); st = lambda: json.loads(urllib.request.urlopen(b.u + '/state', timeout=5).read()); s = st(); W, H = s['w'], s['h']
b.move(W // 2, H // 2); time.sleep(0.3); c = st(); ox, oy = c['cx'] - W // 2, c['cy'] - H // 2; bad = []; T = []
for i in range(N):
    x, y = r.randrange(4, W - 20), r.randrange(4, H - 20); t0 = time.time(); b.move(x, y)
    while time.time() - t0 < 1:
        c = st()
        if (c['cx'] - ox, c['cy'] - oy) == (x, y): break
    T.append(time.time() - t0)
    if (c['cx'] - ox, c['cy'] - oy) != (x, y): bad.append(((x, y), (c['cx'] - ox, c['cy'] - oy)))
T.sort(); print(f'{N} moves to a place: {len(bad)} wrong {bad[:3]}; time until the cursor is there: median {1000 * T[N // 2]:.1f} ms, 95 % {1000 * T[int(N * 0.95)]:.1f} ms, worst {1000 * T[-1]:.1f} ms')
b.move(W // 2, H // 2); time.sleep(0.3); sx = sy = 0
for i in range(400):
    dx, dy = r.randrange(-3, 4), r.randrange(-3, 4)
    if abs(sx + dx) < 150 and abs(sy + dy) < 150: b.post('/mouse', dict(dx=dx, dy=dy)); sx += dx; sy += dy
time.sleep(0.5); c = st(); print('400 small movements add up:', 'right' if (c['cx'] - ox - W // 2, c['cy'] - oy - H // 2) == (sx, sy) else f'WRONG {(c["cx"] - ox - W // 2, c["cy"] - oy - H // 2)} instead of {(sx, sy)}')
subprocess.run([sys.executable, '-B', 'opendos.py'], capture_output=True); t = ''.join(r.choice('abcdefghijklmnopqrstuvwxyz0123456789 ') if i % 60 else '\n' for i in range(1, 1200)) + '\n'
b.type('d:\ncd \\\ndel kb.txt\ncopy con kb.txt\n', 0.02); time.sleep(1); t0 = time.time(); b.type(t, 0.004); dt = time.time() - t0; time.sleep(1.5); b.key('F6', delay=0.2); b.key('Enter', delay=2.5)
q = Guest().read('KB.TXT').decode('latin1').replace('\r\n', '\n'); print(f'{len(t)} characters typed in {dt:.1f} s ({len(t) / dt:.0f} a second):', 'all right' if q.rstrip() == t.rstrip() else f'DIFFERENT: {len(q)} characters arrived'); b.type('del kb.txt\nexit\n', 0.02)
