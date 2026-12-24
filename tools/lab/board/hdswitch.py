"""hdswitch.py: StarCraft is quit, started again up to its main menu: every HDMI picture that differs from the one before is recorded (.build/lab/hdmi/switch.rgb)"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, time
import run, sc
b = sc.b; O = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/lab/hdmi'; os.makedirs(O, exist_ok=True); st = sc.state(); print(st)
if st == 'finished': b.key('KeyX', delay=3)
elif st == 'game': b.key('F10', delay=1.5); b.key('KeyE', delay=1.5); b.key('KeyQ', delay=4)
b.snap('x1.png'); p = subprocess.Popen(['/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/.build/bin/uvcrgb', 'rec', O + '/switch.rgb', '55']); t0 = time.time()
for _ in range(4): b.key('Escape', delay=1.5)
b.key('KeyX', delay=5); b.snap('x2.png'); print('desktop?', b.snap('x2.png'), f'{time.time() - t0:.1f}'); run.start('d:\\bwstart.exe', b); print(f'started {time.time() - t0:.1f}'); time.sleep(14)
for _ in range(6): b.key('Space', delay=1.5)
p.wait(); print(b.snap('x3.png'), sc.state())
