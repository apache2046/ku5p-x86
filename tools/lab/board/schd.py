"""schd.py <replay index> <seconds> [x y]: StarCraft: load a replay, play it at x16 for a while (or 1x: 'one'), record every HDMI picture of the game's window; flash.py and tears of the picture"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time, numpy as np
from collections import Counter
import sc
b = sc.b; idx, sec = int(sys.argv[1]), float(sys.argv[2]); W = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/'; O = f'{W}.build/lab/hdmi/sc{idx}.rgb'; print(sc.state()); assert sc.load(idx)
if 'one' not in sys.argv:
    for _ in range(6): b.key('KeyU', delay=0.12)
time.sleep(25); print(subprocess.run([W + '.build/bin/uvcrgb', 'rec', O, str(sec), '320', '120', '640', '480'], capture_output=True, text=True).stderr[-200:]); b.snap('schd.png')
T = [l.split() for l in open(O + '.txt')][1:]; k = [int(x[1]) for x in T]; print(len(T), 'different pictures =', round(len(T) / sec, 1), 'a second; frames each', dict(sorted(Counter(y - x for x, y in zip(k, k[1:])).items())[:8]))
print(subprocess.run([sys.executable, '-B', W + 'tools/hdmicap/flash.py', O, f'flash_sc{idx}.png'], capture_output=True, text=True).stdout)
