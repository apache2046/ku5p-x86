"""flashboot.py [disk,...]: the board without the computer: the FPGA loads itself from its configuration flash (openFPGALoader -r, as after power on), the PC starts from the card in the slot, no server runs. JTAG only gives the order and chooses the disk
(the menu starts disk 1 by itself after 10 s; the others: --card N). Pictures from the HDMI capture: frames/fb_<disk>_*.png, one sheet flashboot.png; the picture counts as the end when it has not changed much for 25 s"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
import numpy as np
from PIL import Image, ImageDraw
W = labpath.W; PY = labpath.LAB + '/venv/bin/python'; PROBE = W + '/tools/ku5_jtag_probe.py'; D = [int(x) for x in sys.argv[1].split(',')] if len(sys.argv) > 1 else [1, 2, 3, 4, 5, 6, 7, 8]; P = []
def run(*a, t=120): r = subprocess.run(a, capture_output=True, text=True, timeout=t); return (r.stdout + r.stderr).strip()
if run('pgrep', '-f', 'ku5_server.py'): sys.exit('a server runs: ./ku5 stop')
def shot(f): run(PY, '-B', W + '/tools/hdmicap/rgbpng.py', os.path.abspath(f)); return np.asarray(Image.open(f).convert('RGB')).astype(int) if os.path.exists(f) else None
for d in D:
    print(time.strftime('%H:%M:%S'), 'disk', d, run('openFPGALoader', '-c', 'digilent_hs2', '--fpga-part', 'xcku5p-ffvb676', '-r').replace('\n', ' ')[-60:], flush=True); t0 = tq = time.time(); last = None; k = 0; menu = False
    while time.time() - t0 < 180:
        f = f'frames/fb_{d}_{k:02d}.png'; a = shot(f)
        if a is None: time.sleep(1); continue
        s = np.asarray(Image.fromarray(a.astype(np.uint8)).resize((160, 90))).astype(int)
        if a.max() > 60 and not menu and 'comes from the card' in run('python3', '-B', PROBE, '--card'): menu = True;          # (without a signal the capture has a picture of its own)
        if menu and f not in P and k <= 1 and len(P) % 2 == 0: print(f'   first picture after {time.time() - t0:.1f} s', flush=True); P.append(f); d != 1 and print('   ', run('python3', '-B', PROBE, '--card', str(d)).split('\n')[0][:120], flush=True)
        if last is None or (np.abs(s - last).max(2) > 40).mean() > 0.02: tq = time.time(); k += 1
        last = s
        if time.time() - tq > 25 and time.time() - t0 > 40: break
        time.sleep(1.5)
    f = f'frames/fb_{d}_end.png'; shot(f); P.append(f); print(f'   quiet since {tq - t0:.0f} s after the order;', run('python3', '-B', PROBE, '--card').replace('\n', ' | ')[:330], flush=True)
C = 4; O = Image.new('RGB', (C * 480, -(-len(P) // C) * 285)); G = ImageDraw.Draw(O)
for i, f in enumerate(P): O.paste(Image.open(f).convert('RGB').resize((478, 269)), (i % C * 480, i // C * 285 + 14)); G.text((i % C * 480 + 3, i // C * 285 + 1), os.path.basename(f), fill=(255, 255, 0))
O.save('flashboot.png'); print('board/flashboot.png')
