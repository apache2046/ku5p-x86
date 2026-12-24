"""ovlhd.py [hold ms] [again]: DDPROBE (YUY2 overlays of DirectDraw, unscaled and stretched, in every mode that allows one) with every HDMI picture recorded; a sheet of the pictures that stood still"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time, numpy as np
from PIL import Image, ImageDraw
O = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/lab/hdmi/ovl.rgb'; U = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/bin/uvcrgb'; hold = next((x for x in sys.argv[1:] if x.isdigit()), '250')
if 'again' not in sys.argv:
    from bd import B
    b = B(); b.click(400, 250); p = subprocess.Popen([U, 'rec', O, '58']); time.sleep(0.6); b.type(f'd:\\ddprobe {hold} d:\\probe.txt\n', 0.02); p.wait(); time.sleep(3); print(b.snap('q5.png')); subprocess.run([sys.executable, '-B', 'gfile.py', 'PROBE.TXT', '--to', 'resapps'], capture_output=True)
print('\n'.join(l[:170] for l in open('resapps/PROBE.TXT', errors='replace').read().split('\n') if 'OVERLAY' in l or 'overlay' in l.lower())[:5000])
T = [l.split() for l in open(O + '.txt')][1:]; n = len(T); a = np.memmap(O, np.uint8, 'r', shape=(n, 720, 1280, 3)); k = [int(x[1]) for x in T] + [int(T[-1][1]) + 1]
R = [i for i in range(n) if k[i + 1] - k[i] >= 10 and np.asarray(a[i, ::8, ::8]).any()]; print(n, 'pictures,', len(R), 'stood for 10 frames or more'); R = R[:60]; c = 6; S = Image.new('RGB', (320 * c, 180 * ((len(R) + c - 1) // c))); D = ImageDraw.Draw(S)
for q, i in enumerate(R): S.paste(Image.fromarray(np.asarray(a[i])).resize((320, 180), Image.BOX), (q % c * 320, q // c * 180)); D.text((q % c * 320 + 2, q // c * 180 + 1), f'{i}: {float(T[i][0]):.2f}', fill=(255, 255, 0))
S.save('ovl.png')
