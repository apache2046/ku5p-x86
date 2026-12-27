"""watch.py NAME SECONDS [every=5]: a picture whenever the screen of the QEMU guest NAME changes much (NAME_w_<n>.png, one sheet NAME_w.png); stops when the text screen of the BIOS appears (a restart) or QEMU is gone"""
import os, sys, time
import numpy as np
from PIL import Image
sys.argv, A = sys.argv[:1], sys.argv[1:]
import nt5
n, T = A[0], float(A[1]); ev = next((float(a[6:]) for a in A if a.startswith('every=')), 5); last = None; k = 0; P = []; t0 = time.time()
while time.time() - t0 < T:
    f = os.path.abspath(f'{n}_t.ppm')
    try: nt5.mon(n, f'screendump {f}')
    except OSError as e: print('QEMU is gone:', e); break
    time.sleep(0.4); a = np.asarray(Image.open(f).convert('RGB')).astype(int)
    if last is None or a.shape != last.shape or (np.abs(a - last).max(-1) > 40).mean() > 0.002:
        p = f'{n}_w_{k:02d}.png'; Image.fromarray(a.astype(np.uint8)).save(p); P.append((p, time.time() - t0)); k += 1; print(time.strftime('%H:%M:%S'), p, a.shape[1], a.shape[0], flush=True)
        if a.shape[:2] == (400, 720) and k > 1: print('text screen: a restart'); break
    last = a; time.sleep(ev)
P = P[-12:]; s = Image.new('RGB', (480 * 4, 360 * ((len(P) + 3) // 4)))
for i, (p, t) in enumerate(P): s.paste(Image.open(p).convert('RGB').resize((480, 360)), (i % 4 * 480, i // 4 * 360))
s.save(f'{n}_w.png'); print(os.path.abspath(f'{n}_w.png'), [f'{t:.0f}' for _, t in P])
