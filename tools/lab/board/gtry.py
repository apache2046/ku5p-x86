"""gtry.py <image tag> <bitstream> <image> <NAME>[:seconds[:step;step...]] ...: does a game start at all? For each: D:\\NAME.BAT <seconds> (GRUN ends it after the time), the steps (as in gkey.py: seconds, @x,y click, keys),
nine pictures meanwhile on one sheet gtry_<tag>_<NAME>.png with the time and the size, the rate of different pictures and the counters at the end. If the desktop does not come back, the PC is started again (fresh clone)"""
import os, labpath; labpath.cd('board')
import subprocess, sys, threading, time
sys.path.insert(0, '.')
from PIL import Image, ImageDraw
from bd import B
import run
b = B(); tag, bit, img = sys.argv[1:4]; PY = [sys.executable, '-B']
def desk():
    if b.snap('gt.png') != ('800', '600'): return False
    p = Image.open('gt.png').convert('RGB'); return sum(p.getpixel((x, y)) == (0, 128, 128) for x in range(200, 780, 20) for y in range(20, 560, 20)) > 500
def boot(): r = subprocess.run(PY + ['start.py', bit, '--image', img, '--fresh'], capture_output=True, text=True); print('   started again:', r.stdout.strip().split('\n')[-1], flush=True)
if not desk(): boot()
for a in sys.argv[4:]:
    n, t, st = (a.split(':', 2) + ['', ''])[:3]; t = float(t or 70); run.start(f'd:\\{n}.bat {t:.0f}', b); t0 = time.time(); W = Image.new('RGB', (1200, 900)); D = ImageDraw.Draw(W); L = []
    if st: threading.Thread(target=lambda: subprocess.run(PY + ['gkey.py', *st.split(';')], capture_output=True), daemon=True).start()
    for i in range(9):
        time.sleep(max(0, t0 + (i + 1) * (t - 4) / 9 - time.time())); s = b.snap('gt.png'); L.append(s)
        try: W.paste(Image.open('gt.png').convert('RGB').resize((400, 300)), (i % 3 * 400, i // 3 * 300))
        except Exception as e: D.text((i % 3 * 400 + 20, i // 3 * 300 + 60), str(e)[:60], fill=(255, 0, 0))
        D.text((i % 3 * 400 + 4, i // 3 * 300 + 2), f'{time.time() - t0:.0f} s {s}', fill=(255, 255, 0))
    r = subprocess.run(PY + ['fpsq.py', '2', n], capture_output=True, text=True).stdout.strip().split('\n')[-1]; W.save(f'gtry_{tag}_{n}.png'); print(n, L[-1], r[:160], flush=True); t1 = time.time(); ok = False
    while time.time() - t1 < 25 and not ok: time.sleep(3); ok = desk()
    print(f'   desktop again after {time.time() - t0:.0f} s' if ok else '   NOT back at the desktop', flush=True)
    if not ok and a != sys.argv[-1]: boot()
