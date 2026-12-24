"""unreal.py <tag> [laps] [switch...]: Unreal Gold (D:\\UNREAL of games_a.img, software renderer 640x480x16): the castle flyby as a time demo (timedemo 1 1 <laps>), from the desktop; switches of the game, e.g. -nommx.
A picture in the middle, the counters (JTAG) every 10 s; the game's own result from UNREAL.LOG; res64/<tag>_unreal.txt"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
sys.path.insert(0, '.')
from bd import B
from gfile import Guest
import run
tag = sys.argv[1]; A = sys.argv[2:]; laps = int(A.pop(0)) if A and A[0].isdigit() else 2; b = B(); PY = [sys.executable, '-B']; L = 'UNREAL/SYSTEM/UNREAL.LOG'
def log():
    try: return Guest().read(L).decode('latin1').replace('\r', '')
    except Exception: return ''
old = log(); run.start('d:\\unreal\\system\\unreal.exe unreal.unr ' + ' '.join(A), b); t0 = time.time()
while time.time() - t0 < 60 and b.snap('ur.png') != ('640', '480'): time.sleep(1)
time.sleep(14); b.key('Tab', delay=0.6); b.type(f'timedemo 1 1 {laps}\n', 0.04); t1 = time.time(); C = []; n = 0
while time.time() - t1 < 80 * laps + 60:
    time.sleep(6)
    if b.snap('ur.png') != ('640', '480'): break
    if n == 1: b.snap(f'frames/unreal_{tag}.png')
    n += 1; C.append(subprocess.run(PY + ['fpsq.py', '4', f'{time.time() - t1:4.0f}s'], capture_output=True, text=True).stdout.strip().split('\n')[-1][:150])
time.sleep(3); t = log(); out = [f'{tag} {" ".join(A)}'] + ([] if t != old else ['OLD LOG']) + [l for l in t.split('\n') if 'Cycle' in l or 'CPU Features' in l] + C
s = '\n'.join(out); print(s); open(f'res64/{tag}_unreal.txt', 'a').write(s + '\n')
