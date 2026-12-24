"""ovl60.py [hold ms]: DDPROBE.EXE (overlays) from the open DOS prompt; screenshots all the time (frames/ovl60), log resapps/PROBE.TXT"""
import os, labpath; labpath.cd('board')
import glob, subprocess, sys, time
import numpy as np
from PIL import Image
from bd import B
hold = int(sys.argv[1]) if len(sys.argv) > 1 else 250; D = 'frames/ovl60'; os.makedirs(D, exist_ok=True); [os.remove(f) for f in glob.glob(D + '/*')]
b = B(); b.click(400, 250); b.type(f'd:\\ddprobe {hold} d:\\probe.txt\n', 0.02); t0 = time.time(); n = 0; desk = 0; time.sleep(1.0)
while time.time() - t0 < 60 and desk < 7:
    f = f'{D}/f{n:03d}.png'
    try:
        if not b.snap(f): continue
    except Exception as e: time.sleep(0.2); continue
    n += 1; im = Image.open(f)
    if im.size == (800, 600) and time.time() - t0 > 12: a = np.asarray(im.convert('RGB')).astype(int); desk = desk + 1 if abs(a[300:500, 500:760].reshape(-1, 3).mean(0) - (0, 128, 128)).max() < 6 else 0
print(n, 'screenshots in %.0f s' % (time.time() - t0)); subprocess.run([sys.executable, '-B', 'peek.py', 'PROBE.TXT'], capture_output=True)
print('\n'.join(l[:250] for l in open('resapps/PROBE.TXT', errors='replace').read().split('\n') if not l.startswith(('mode', '  picture')))[:4500])
