"""refs4.py <name> <slice ms> <max s> <command> ...: a fresh DOS guest (QEMU, disk writes discarded), type the commands, record every distinct frame"""
import labpath
import subprocess, sys, time, os
S = labpath.LAB; sys.path.insert(0, S + '/qemu')
from qctl import Q
n, sl, mx = sys.argv[1:4]
try: Q('/tmp/q_slow.sock').q('quit')
except Exception: pass
time.sleep(2); subprocess.Popen([S + '/qemu/start3.sh', S + '/fpbug/gd.img', 'slow'], env={**os.environ, 'VGA': 'std', 'EXTRA': ' '}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True); time.sleep(25)
q = Q('/tmp/q_slow.sock')
for c in ['c:\\windows\\smartdrv 16384', 'd:'] + sys.argv[4:]: q.type(c + '\n'); time.sleep(1.5)
del q
r = subprocess.run([S + '/venv/bin/python', S + '/vid/qstep.py', '/tmp/q_slow.sock', f'{S}/vid/ref/{n}.npy', sl, mx, '2', '2', '640x400'], capture_output=True, text=True); print(r.stdout[-400:], r.stderr[-400:])
try: Q('/tmp/q_slow.sock').q('quit')
except Exception: pass
