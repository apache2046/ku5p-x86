"""hdgame.py: StarCraft to its main menu; different pictures a second there: capture card (every HDMI picture) and the hardware counter (JTAG) at the same time"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time
import run
from bd import B
b = B(); U = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/bin/uvcrgb'; P = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py'; run.start('d:\\bwstart.exe', b); time.sleep(16)
for _ in range(8): b.key('Space', delay=1.5)
p = subprocess.Popen(['python3', '-B', P, '--fps', '10'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True); r = subprocess.run([U, 'stat', '10', '320', '120', '640', '480'], capture_output=True, text=True); print('HDMI:', r.stdout.strip(), r.stderr.strip()); print('JTAG:', [l[:230] for l in p.communicate()[0].split('\n') if 'avg_uniq' in l][-1:])
subprocess.run([sys.executable, '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/hdmicap/rgbpng.py', 'hd.png']); print(b.snap('x0.png'))
