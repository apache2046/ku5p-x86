"""savers.py <name>...: OpenGL screen savers from the DOS prompt in D:\\SAVERS: 14 s each, frame rate over 7 s, two pictures each -> sheet.png"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
import pmu
from bd import B
b = B(); P = []
for n in sys.argv[1:]:
    b.click(400, 250); b.type(f'go k r.txt 14 "C:\\WINDOWS\\SYSTEM\\{n}.scr" /s\n', 0.01); time.sleep(4.5); k = n.replace(' ', '')
    b.snap(f'sv_{k}_0.png'); o = subprocess.run(['python3', '-B', (labpath.W + '/tools/ku5_jtag_probe.py'), '--fps', '6'], capture_output=True, text=True).stdout
    b.snap(f'sv_{k}_1.png'); P += [f'sv_{k}_0.png', f'sv_{k}_1.png']; r = pmu.read(o); print(f'{n:16} {r["fps"]} fps, IPC {r["ipc"]}, L1D misses {r["l1d"]} %', flush=True); time.sleep(4.5)
subprocess.run([sys.executable, '-B', 'sheet.py', 'sheet.png', *P])
