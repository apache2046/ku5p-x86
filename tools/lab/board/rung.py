"""rung.py <tag> <dir on D:> <batch> <result file> [max_s] [still_s]: run a batch file of D: in a DOS box, wait until the 800x600 screen has not changed
for still_s seconds, fetch the result file (res64/<tag>_<batch>.txt)"""
import subprocess, sys, time
import numpy as np
from PIL import Image
import gfile, run, sc
b = sc.b; tag, d, bat, res = sys.argv[1:5]; mx = float(sys.argv[5]) if len(sys.argv) > 5 else 2400; still = float(sys.argv[6]) if len(sys.argv) > 6 else 150
import dosbox
if not dosbox.open_box(b): sys.exit('no DOS box')
def rdres():
    try: return gfile.Guest().read(d + '/' + res) or b''
    except Exception: return b''
old = rdres()
tok = dosbox.mark(b, d); b.type(f'del {res}\n', 0.03); time.sleep(0.5); b.type('cls\n', 0.03); t0 = tf = time.time(); b.type(bat + '\n', 0.03); last = None; tl = t0; fin = False
while time.time() - t0 < mx:
    time.sleep(6)
    try: b.snap('rg_w.png'); a = np.asarray(Image.open('rg_w.png').convert('L')).astype(int)
    except Exception as e: print('snap', e); continue
    if last is None or a.shape != last.shape or (np.abs(a - last) > 40).sum() > 60 or a.shape != (600, 800): tl = time.time()
    last = a
    if time.time() - tl > 20 and time.time() - tf > 15:            # quiet: does the result file have its last line?
        tf = time.time()
        try:
            x = rdres()
            if b'===== finished' in x and x != old: fin = True; print(f'finished after about {tl - t0:.0f} s'); break
        except Exception as e: print('read', e)
    if time.time() - tl > still: break
print(f'{bat}: last change {tl - t0:.0f} s after the start', flush=True); time.sleep(1); b.type('exit\n', 0.03); time.sleep(4)
if not dosbox.marked(d, tok): sys.exit('OLD RESULT FILE: the commands of this run have not arrived')
if not fin: print('NOT FINISHED: the result file has no last line')
print(subprocess.run([sys.executable, '-B', 'getd.py', d + '/' + res, f'res64/{tag}_{bat}.txt'], capture_output=True, text=True).stdout)
