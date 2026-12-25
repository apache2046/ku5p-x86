"""swapcheck.py <bitstream> [n=3]: another disk while the PC is still writing: Windows on one image copies a file full of marks without end, then start.py starts another image; no sector with a mark may be in the .cow file
of the new one. Done n times with start.py as it is, and once without the line that holds the old PC in reset (on 25 December this did not write into the new disk either, with gap=2 and gap=12: so the check passes with start.py, but does not prove that the reset is needed)"""
import os, labpath; labpath.cd('board')
import json, subprocess, sys, time
sys.path.insert(0, '.')
import dosbox
from bd import B
bit = os.path.abspath(sys.argv[1]); n = int(next((a[2:] for a in sys.argv if a.startswith('n=')), 3)); MARK = b'KU5 SWAP MARK, ONLY FOR THE OLD DISK\r\n'; b = B(); bad = 0
open('mark.bin', 'wb').write((MARK * 14)[:512] * 16384); open('SWAP.BAT', 'w', newline='').write('@echo off\r\nd:\r\ncd \\\r\n:a\r\ncopy /y mark.bin m1.tmp >nul\r\ncopy /y mark.bin m2.tmp >nul\r\ncopy /y mark.bin m3.tmp >nul\r\ngoto a\r\n')
S = open('start.py').read(); a = "r = run('python3', '-B', PROBE, '--ctrl', '1')\nif img: serve(img)"; assert S.count(a) == 1; gap = float(next((x[4:] for x in sys.argv if x.startswith('gap=')), 2)); g = 'if img: serve(img); time.sleep(2)'; assert S.count(g) == 1; S = S.replace(g, f'if img: serve(img); time.sleep({gap})'); open('start_with.py', 'w').write(S); open('start_without.py', 'w').write(S.replace(a, 'if img: serve(img)'))
def go(*c): r = subprocess.run([sys.executable, '-B', *c], capture_output=True, text=True); return (r.stdout + r.stderr).strip().split('\n')[-1]
for i in range(n + 1):
    s = 'start_with.py' if i < n else 'start_without.py'; print(go('start.py', bit, '--image', 'img/lab.img', '--put', 'mark.bin', 'MARK.BIN', '--put', 'SWAP.BAT', 'SWAP.BAT'), end='; ', flush=True)
    if not dosbox.open_box(b): print('no DOS box'); continue
    b.type('swap\n', 0.03); time.sleep(20 + 1.3 * i)          # (8 MB files, so that they are not only in the cache of Windows)
    old = json.load(open('server_args.json')); old = old[old.index('--cow') + 1]; k0 = open(old, 'rb').read().count(MARK)
    r = go(s, bit, '--image', 'img/apps.img', '--fresh'); new = json.load(open('server_args.json')); new = new[new.index('--cow') + 1]; k = open(new, 'rb').read().count(MARK); ok = (k == 0) == (i < n); bad += not ok or not k0
    print(f'{s}: marks on the old disk {k0}, on the new one {k}; {r}', '' if ok else '<== ' + ('WRONG' if i < n else 'the check does not find it'), flush=True)
os.unlink('start_without.py'); os.unlink('start_with.py'); print('swapcheck:', 'PASS' if not bad else f'FAILED ({bad})'); sys.exit(bad != 0)
