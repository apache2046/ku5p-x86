"""gtrace_ref.py FILE.vdt ...: replays every file in the software Voodoo (trace/vdtdraw), pictures and numbers -> trace/ref/<name>_<frame>.png, .raw and <name>.txt, and one sheet trace/ref/sheet.png"""
import glob, os, subprocess, sys
from PIL import Image
import labpath
O = labpath.LAB + '/voodoo/trace'; R = O + '/ref'; os.makedirs(R, exist_ok=True); P = []
subprocess.run(['clang', '-O2', '-fno-strict-aliasing', '-w', '-o', O + '/vdtdraw', O + '/vdtdraw.c', '-lm'], check=True)
for f in sys.argv[1:]:
    n = os.path.basename(f)[:-4]; [os.remove(x) for x in glob.glob(f'{R}/{n}_*')]; r = subprocess.run([O + '/vdtdraw', f, f'{R}/{n}'], capture_output=True, text=True); print(n, r.returncode, r.stderr.strip()); print(r.stdout.strip()); open(f'{R}/{n}.txt', 'w').write(r.stdout + r.stderr)
    for x in sorted(glob.glob(f'{R}/{n}_*.ppm')): Image.open(x).save(x[:-4] + '.png'); os.remove(x); P.append(x[:-4] + '.png')
if P: subprocess.run([sys.executable, '-B', labpath.LAB + '/t/gtrace_png.py', R + '/sheet.png', '640' if len(P) < 5 else '480', *P])
