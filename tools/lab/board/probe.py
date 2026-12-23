"""probe.py <seconds>: run DDPROBE.EXE on the board, wait for the desktop, fetch its log"""
import subprocess, sys, time
import numpy as np
from PIL import Image
import run, sc
b = sc.b; time.sleep(12); run.start('d:\\era\\ddprobe.exe 700 d:\\PROBE.TXT', b); t0 = time.time(); same = 0
while time.time() - t0 < float(sys.argv[1]):
    time.sleep(3)
    if not b.snap('pr.png'): continue
    a = np.asarray(Image.open('pr.png').convert('RGB')).astype(int); desk = a.shape[:2] == (600, 800) and abs(a[300:500, 300:700].reshape(-1, 3).mean(0) - (0, 128, 128)).max() < 6
    same = same + 1 if desk and time.time() - t0 > 30 else 0
    if same >= 3: break
print(f'{time.time() - t0:.0f} s'); time.sleep(3); subprocess.run([sys.executable, '-B', 'getd.py', 'PROBE.TXT', 'frames/probe.txt'], capture_output=True); print(open('frames/probe.txt', errors='replace').read()[:200])
