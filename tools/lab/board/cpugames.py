"""cpugames.py <tag> [tribes]: the Windows games that are limited by the processor, measured so that versions can be compared:
Half-Life Uplink: timedemo ku1 four times, the game's own result from its console log (-condebug); Tribes: the same view, three windows of 10 s. Pictures frames/cg_<tag>_*.png, result res64/<tag>_cg.txt"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
import dosbox, gfile
from bd import B
tag = sys.argv[1]; only = sys.argv[2] if len(sys.argv) > 2 else ''; b = B(); n = 0; PROBE = (labpath.W + '/tools/ku5_jtag_probe.py'); OUT = open(f'res64/{tag}_cg.txt', 'a' if only else 'w', buffering=1); late0 = open('server_run.log').read().count('[LATE]')
def say(*a): s = ' '.join(map(str, a)); print(s, flush=True); OUT.write(s + '\n')
def shot(w):
    global n
    f = f'frames/cg_{tag}_{n}_{w}.png'; n += 1; return b.snap(f)
def logs():
    """all QCONSOLE.LOG files below UPLINK, joined"""
    g = gfile.Guest(); t = b''
    for d in ('UPLINK', 'UPLINK/VALVE'):
        try: t += g.read(d + '/QCONSOLE.LOG')
        except (FileNotFoundError, KeyError, OSError): pass
    return t.decode('latin1')
def results(): return re.findall(r'(\d+) frames\s+([\d.]+) seconds\s+([\d.]+) fps', logs())
if not dosbox.open_box(b): sys.exit('no DOS box')
if only != 'tribes':
    T = 330; b.type('cd \\uplink\ndel qconsole.log\ndel valve\\qconsole.log\ncls\n', 0.03); time.sleep(1); t0 = time.time()
    b.type(f'\\grun {T} hldemo.exe -nosierra -console -condebug -vid_mode 3 +map hldemo3 +timedemo ku1\n', 0.03); time.sleep(70); shot('first')
    for i in range(3): b.type('timedemo ku1\n', 0.03); time.sleep(30); shot(f'run{i}'); time.sleep(16); shot(f'end{i}')
    while time.time() - t0 < T + 12: time.sleep(2)
    time.sleep(8); R = results(); shot('after'); say('uplink timedemo ku1:', '; '.join(f'{a} frames {s} seconds {f} fps' for a, s, f in R) or 'NO RESULT in the log')
if not dosbox.open_box(b, new=True): sys.exit('no DOS box for Tribes')
T = 105; b.type('cd \\tribes\ncls\n', 0.03); time.sleep(0.6); t0 = time.time(); b.type(f'\\grun {T} tribes.exe -host raindance\n', 0.03); time.sleep(50); s = shot('tribes')
for i in range(3):
    o = subprocess.run(['python3', '-B', PROBE, '--fps', '10'], capture_output=True, text=True).stdout; f = re.search(r'avg_uniq_fps=([\d.]+)', o); m = re.search(r'avg_mips=([\d.]+)', o); p = re.search(r'IPC=([\d.]+)', o)
    say(f'tribes window {i}: {f[1] if f else None} fps  {m[1] if m else None} MIPS  IPC {p[1] if p else None}  {s}')
shot('tribes_end')
while time.time() - t0 < T + 10: time.sleep(2)
shot('desk'); say('late answers of the disk server:', open('server_run.log').read().count('[LATE]') - late0)
