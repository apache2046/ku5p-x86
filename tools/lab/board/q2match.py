"""q2match.py <tag> [seconds]: Quake II timedemo at 640x480 on the board: every captured picture against the complete reference sequence from QEMU (vid/ref/q2demo640.npy); a DOS window is open"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
from bd import B
S = labpath.LAB; PY = S + '/venv/bin/python'; tag = sys.argv[1]; T = sys.argv[2] if len(sys.argv) > 2 else '60'; b = B()
b.mouse(5, 5); time.sleep(1.5); print('screen', b.snap('q2m_0.png'))
b.click(400, 250); time.sleep(0.5); b.type('d:\ncd \\erag\\quake2\n', 0.03); time.sleep(1); b.type('run640\n', 0.03); time.sleep(6)
o = f'{S}/vid/brd/q2_{tag}.npy'; os.makedirs(os.path.dirname(o), exist_ok=True)
print(subprocess.run([PY, '-B', 'bcap.py', o, T, '1', '1'], capture_output=True, text=True).stdout.strip(), flush=True)
r = subprocess.run([PY, '-B', S + '/vid/framematch.py', S + '/vid/ref/q2demo640.npy', o, '6'], capture_output=True, text=True); print(r.stdout.strip(), r.stderr[-500:])
