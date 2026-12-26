"""utprof.py <name> [seconds]: Unreal Tournament with Glide (UTGLBEN.BAT) from the desktop; when the demo runs: profile by JTAG (prof.py) and counters; then out of the game, the result"""
import subprocess, sys, time
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
import run
from bd import B
n = sys.argv[1]; T = sys.argv[2] if len(sys.argv) > 2 else '14'; b = B(); PY = labpath.LAB + '/venv/bin/python'; X = labpath.W + '/tools/lab/board/'
run.start('command /c d:\\utglben.bat 400', b); time.sleep(24)
for i in range(30):                         # the demo begins: 640x480 and the counter of the game's rate; the picture of the loading is dark
    s = b.snap(f'vd_{n}_a.png'); time.sleep(1.0)
    if s == ('640', '480'): break
print('begins', s); print(subprocess.run([PY, '-B', X + 'prof.py', T, f'{labpath.LAB}/voodoo/{n}.npy', '48'], capture_output=True, text=True).stdout); b.snap(f'vd_{n}_b.png')
print(subprocess.run([PY, '-B', labpath.W + '/tools/ku5_jtag_probe.py', '--pmu', '4'], capture_output=True, text=True).stdout); b.snap(f'vd_{n}_c.png'); time.sleep(20); b.snap(f'vd_{n}_d.png')
b.key('Tab'); time.sleep(0.6); b.type('exit\n', 0.03); time.sleep(8); print(subprocess.run([PY, '-B', labpath.LAB + '/t/utres.py'], capture_output=True, text=True).stdout.split('ScriptLog: 309')[-1][:80])
