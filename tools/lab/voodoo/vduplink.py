"""vduplink.py <tag> [seconds of the first start] [options of the game]: the timedemo of Half-Life Uplink (ku1, three times; option sw: the game's own renderer; vsync: every swap waits for the retrace as the driver does by itself, a frame then takes a multiple of 8.4 ms: all results before 27 December 19:30 were measured so) with the renderer chosen in its own menu (OpenGL, "3Dfx Mini Driver"); board: Windows shows the desktop, disk vd_games_c or desk_vd_games_c. D:\\REG\\HL3D.REG (vdicons.py) chooses the 3D card; without it the game draws by itself: big square texels, half the width, and by chance the same frame rate (seen with vd13).
Pictures frames/ulgl_<tag>_*.png and one sheet; the game's own results from its console log"""
import os, sys, labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
import re, subprocess, time
import dosbox, gfile
from bd import B
from PIL import Image
tag = sys.argv[1]; first = int(sys.argv[2]) if len(sys.argv) > 2 else 45; opt = ' '.join(sys.argv[3:]); b = B(); F = []
def shot(w): f = f'frames/ulgl_{tag}_{w}.png'; s = b.snap(f); F.append(f); print(w, s, flush=True)
if not dosbox.open_box(b): sys.exit('no DOS box')
T = first + 3 * 32 + 20; A = sys.argv[3:]; SW = 'sw' in A; VS = 'vsync' in A; opt = ' '.join(a for a in A if a not in ('sw', 'vsync')); b.type(f'set FX_GLIDE_SWAPINTERVAL={int(VS)}\nd:\n' + ('' if SW else 'regedit /s d:\\reg\\hl3d.reg\n') + 'cd \\uplink\ndel qconsole.log\ndel valve\\qconsole.log\ncls\n', 0.03); time.sleep(1); t0 = time.time()
b.type(f'\\grun {T} hldemo.exe -nosierra -console -condebug {opt} +map hldemo3 +timedemo ku1\n', 0.03); time.sleep(first - 8); shot('a')
for i in range(3):
    b.type('timedemo ku1\n', 0.03)
    for k in range(12): time.sleep(1); shot(f'{i}{k:02d}') if i == 0 or k in (3, 6) else None
    time.sleep(10)
b.type('quit\n', 0.05); time.sleep(8)                    # (ended by GRUN the game cannot give the card back: its last picture stays on the screen, as with a real Voodoo)
time.sleep(5); shot('end'); g = gfile.Guest(); t = ''
for d in ('UPLINK', 'UPLINK/VALVE'):
    try: t += g.read(d + '/QCONSOLE.LOG').decode('latin1')
    except (FileNotFoundError, KeyError, OSError): pass
print('\n'.join(l for l in t.replace('\r', '').split('\n') if re.search(r'GL_|frames .*fps|3dfx|glide|error|fail', l, re.I))[:1500]); print(re.findall(r'(\d+) frames\s+([\d.]+) seconds\s+([\d.]+) fps', t))
sizes = {Image.open(f).size for f in F[1:-1]}; print('pictures', sizes, '' if SW or sizes == {(640, 480)} else '!!! NOT the picture of the 3D card (640 x 480): these numbers do not count')
subprocess.run([sys.executable, '-B', '../t/sheet.py', f'ulgl_{tag}.png', '4', *F])
