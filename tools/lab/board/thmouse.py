"""thmouse.py <game of wingames.py> <y>: where the pointer of a game ends after the same movement sent at different speeds; strips of the pictures with a red cross at the place meant"""
import os, labpath; labpath.cd('board')
import json, sys, time, urllib.request
from PIL import Image, ImageDraw
A = sys.argv[1:]; sys.argv = [sys.argv[0], 'thm', '-']
exec(compile(open('wingames.py').read().split('\nfor cur in what:')[0], 'wingames.py', 'exec'))
cur = A[0]; Y = int(A[1]); d, cmd, wait, steps, sec, during = G[cur]
if not box(): sys.exit('no DOS box')
def hid(dx, dy): urllib.request.urlopen(urllib.request.Request(b.u + '/hid', data=json.dumps(dict(t='m', dx=dx, dy=-dy)).encode(), headers={'Content-Type': 'application/json'}), timeout=5).read()
def glide(dx, dy, v, dt=0.005):
    T = time.time(); n = 0
    while dx or dy: a, c = max(-v, min(v, dx)), max(-v, min(v, dy)); hid(a, c); dx -= a; dy -= c; n += 1; time.sleep(max(0, T + dt * n - time.time()))
    return time.time() - T
busy = int(wait + sum(x for x in steps if isinstance(x, (int, float))) + 60); O = []
b.type('cd \\' + d + '\n', 0.03); time.sleep(0.5); t1 = time.time(); b.type(f'\\grun {busy} {cmd}\n', 0.03); time.sleep(wait); act(steps)
for v in (255, 120, 60, 30, 15):
    for xe in (420, 560):
        glide(-900, -900, 20); time.sleep(0.1); glide(100, Y, 10); time.sleep(0.2); t = glide(xe - 100, 0, v); time.sleep(0.35)
        f = f'th_{v}_{xe}.png'; b.snap(f); im = Image.open(f).convert('RGB'); D = ImageDraw.Draw(im); D.line((xe - 12, Y, xe + 12, Y), fill=(255, 0, 0)); D.line((xe, Y - 12, xe, Y + 12), fill=(255, 0, 0)); im.crop((0, Y - 50, 640, Y + 50)).save(f); O.append(f); print(v, xe, f'{1000 * t:.0f} ms', flush=True)
time.sleep(max(0, busy + 3 - (time.time() - t1)))
S = Image.new('RGB', (1290, 5 * 104)); [S.paste(Image.open(f), (645 * (i % 2), 104 * (i // 2))) for i, f in enumerate(O)]; S.save('th_all.png')
