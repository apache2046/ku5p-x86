"""diskab.py <bitstream> <image>...: times of file operations in a DOS box of Windows for each image (DT.BAT: read a big file, copy, many small files, directory of C:, delete)"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
sys.path.insert(0, '.'); PY = [sys.executable, '-B']; bit = sys.argv[1]; R = {}
def go(*a): r = subprocess.run(PY + list(a), capture_output=True, text=True); return (r.stdout or r.stderr).strip().split('\n')
for img in sys.argv[2:]:
    n = os.path.basename(img); print(n, go('start.py', bit, '--image', img, '--put', '../guest/DT.BAT', 'DT.BAT', '--trace', f'trace/ab_{n[:-4]}.bin')[-1], flush=True); time.sleep(6)
    go('opendos.py'); from bd import B; from gfile import Guest; b = B(); b.type('dt\n', 0.03); t0 = time.time(); t = ''
    while time.time() - t0 < 400:
        time.sleep(4)
        try: t = Guest().read('DT.TXT').decode('latin1')
        except Exception: continue
        if '\nend' in t: break
    b.snap(f'ab_{n[:-4]}.png'); L = [l.strip() for l in t.split('\r\n') if l.strip() and 'Enter' not in l]; T = []; k = None
    for l in L:
        m = re.search(r'(\d+):(\d+):(\d+)\.(\d+)([ap]?)', l)
        if m: T.append((k, int(m[1]) * 3600 + int(m[2]) * 60 + int(m[3]) + int(m[4]) / 100))
        else: k = l
    R[n] = {k: round((x - y) % 43200, 2) for (k, x), (_, y) in zip(T[1:], T)}; print('  ', R[n], flush=True); print('  ', go('down.py')[-2:], flush=True)
K = list(dict.fromkeys(k for r in R.values() for k in r))
for k in K: print(f'{k:22s}', *(f'{n}: {r.get(k)} s' for n, r in R.items()))
