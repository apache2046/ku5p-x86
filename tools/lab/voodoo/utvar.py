"""utvar.py <tag> <batch>[,<batch>...] [profile seconds]: the demo of Unreal Tournament with each batch file: profile, counters, picture (board/vd_<tag>_<batch>.png), result of the game"""
import re, subprocess, sys, time
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
import run
from bd import B
from gfile import Guest
tag = sys.argv[1]; T = sys.argv[3] if len(sys.argv) > 3 else '10'; b = B(); PY = labpath.LAB + '/venv/bin/python'; X = labpath.W + '/tools/lab/board/'; res = lambda: re.findall(r'(\d+) frames rendered in ([\d.]+) seconds\. Min ([\d.]+) Max ([\d.]+) Avg ([\d.]+)', Guest().read('UT/SYSTEM/UNREALTOURNAMENT.LOG').decode('latin1'))
for n in sys.argv[2].split(','):
    run.start(f'command /c d:\\{n}.bat 400', b); time.sleep(26); s = None
    for i in range(40):
        s = b.snap(f'vd_{tag}_{n}.png'); time.sleep(0.8)
        if s and s[0] in ('640', '512'): break
    p = subprocess.run([PY, '-B', X + 'prof.py', T, f'{labpath.LAB}/voodoo/{tag}_{n}.npy', '12'], capture_output=True, text=True).stdout.split('\n'); s = b.snap(f'vd_{tag}_{n}.png')
    q = subprocess.run([PY, '-B', labpath.W + '/tools/ku5_jtag_probe.py', '--pmu', '4'], capture_output=True, text=True).stdout.split('\n'); time.sleep(24); b.key('Tab'); time.sleep(0.6); b.type('exit\n', 0.03); time.sleep(9)
    print(f'== {n} {s}', [x for x in res() if int(x[0]) > 200] or 'NO RESULT'); print('  ', p[0]); print('  ', p[1][:170]); print('  ', q[1].strip() if len(q) > 1 else ''); sys.stdout.flush()
    for i in range(20):
        if b.snap('vd_x.png') == ('800', '600'): break
        time.sleep(1.5)
