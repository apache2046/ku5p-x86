"""demover.py <tag> [doom,heretic,hexen,strife]: pictures of the DOS games on the board against the complete reference sequences (QEMU); a DOS box is open"""
import os, labpath; labpath.cd('board')
import os, subprocess, sys, time
import sc
from ku2 import S, PY
b = sc.b; tag = sys.argv[1]; W = sys.argv[2].split(',') if len(sys.argv) > 2 else ['doom', 'heretic', 'hexen', 'strife']
D = {'doom': ('doom -playdemo demo1 -nosound', 165, 10), 'heretic': ('heretic -timedemo demo1 -nosound > t1.txt', 34, 14), 'hexen': ('hexen -timedemo demo1 -nosound < key.txt > t1.txt', 24, 14), 'strife': ('strife -playdemo demo1 -nosound', 215, 10)}
b.type('d:\n', 0.03); time.sleep(1)
for g in W:
    c, T, win = D[g]; b.type(f'cd \\erag\\{g}\n', 0.03); time.sleep(1.5); b.type(c + '\n', 0.03); o = f'{S}/vid/brd/{g}_{tag}.npy'
    print(subprocess.run([PY, '-B', 'bcap.py', o, str(T), '1', '2'], capture_output=True, text=True).stdout.strip(), flush=True)
    time.sleep(6); b.snap(f'frames/{g}_{tag}_end.png')
    print(subprocess.run([PY, '-B', S + '/vid/framematch.py', f'{S}/vid/ref/{g}1.npy', o, str(win)], capture_output=True, text=True).stdout.strip(), flush=True)
