"""freshboot.py <bitstream> <n> [image]: n first starts from a fresh clone of the image (as the board tests do): is the desktop there within 60 s? The picture of a failed one stays (deskwait.py)"""
import labpath; labpath.cd('board')
import json, re, subprocess, sys, time
bit, n = sys.argv[1], int(sys.argv[2]); img = sys.argv[3] if len(sys.argv) > 3 else 'img/lab.img'; bad = 0
for i in range(n):
    t = time.time(); p = subprocess.Popen([sys.executable, '-B', 'start.py', bit, '--image', img, '--fresh'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True); o = ''
    for l in p.stdout:
        o += l
        if 'no desktop' in l: p.kill(); break                 # (it would configure the FPGA again)
        if 'desktop after' in l: break
    p.wait() if 'desktop after' in o else None; ok = 'desktop after' in o; bad += not ok; print(time.strftime('%H:%M:%S'), i, 'ok' if ok else 'NOT', o.strip().split('\n')[-1], f'({time.time() - t:.0f} s)', flush=True)
    if not ok and '--go-on' not in sys.argv: break
print(f'{bad} of {i + 1} failed')
