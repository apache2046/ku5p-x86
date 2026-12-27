"""wingames.py <tag> [game,...]: the Windows games one after the other with the same actions every time; frame rate and counters by JTAG, a picture of every step
(res64/<tag>_wg.json, frames/wg_<tag>_<game>_<n>.png). Starts from the desktop; a DOS box is opened and used for all"""
import os, labpath; labpath.cd('board')
import json, re, subprocess, sys, time
import numpy as np
from PIL import Image
from bd import B
PY = '../venv/bin/python'; PROBE = (labpath.W + '/tools/ku5_jtag_probe.py'); tag = sys.argv[1]; b = B(); os.makedirs('frames', exist_ok=True)
# directory, program, seconds before the first key, steps to the busy scene, seconds measured, actions meanwhile. GRUN.EXE ends the program afterwards
G = {
 'tribes':   ('tribes', 'tribes.exe -host raindance', 50, [], 10, []),
 'heroes3':  ('heroes3', 'h3demo.exe', 22, ['Escape', 9, '@644,74', 50, 'Enter', 4], 9, ['!2,300', 2.5, '!798,300', 2.5, '!2,300', 2.5, '!300,598', 2]),
 'caesar3':  ('caesar3', 'c3.exe', 27, ['@400,300', 4, '@400,172', 4, 'Enter', 9, '@610,500', 7], 9, ['!0,300', 1.5, '!799,300', 1.5, '!0,300', 1.5, '!300,0', 1.5]),
 'thosp':    ('thosp', 'hosp95.exe', 20, ['Space', 26, '@409,419', 8, '@409,419', 8, '@409,419', 12], 9, ['!1,240', 1.5, '!638,240', 1.5, '!320,1', 1.5, '!320,478', 1.5]),
 'outpost2': ('outpost2', 'outpost2.exe', 18, ['@250,263', 18], 9, ['!1,240', 1.5, '!798,240', 1.5, '!320,1', 1.5, '!320,598', 1.5]),
 'uplink':   ('uplink', 'hldemo.exe -nosierra -console -vid_mode 3 +map hldemo3 +timedemo ku1', 65, ['=timedemo ku1\n', 8], 8, []),
 'nfs1':     ('nfs1', 'dos runsb16', 40, ['Enter', 9, 'KeyA', 20, 'KeyA', 'hold:ArrowUp:3'], 9, ['hold:ArrowUp:10']),
 # last: ended by GRUN it keeps the Win16 lock and the GUI is stuck (on v6.4 too): restart the board afterwards
 'mtm':      ('mtm', 'monsterx.exe', 25, ['Enter', 10, 'Enter', 5, 'Enter', 6, '@548,355', 20, 'ControlLeft+Digit3', 0.5, 'KeyK', 2], 8, []),
}
# (Half-Life changes the acceleration of the pointer; ended by GRUN it does not put it back, and clicks go astray afterwards: not in the usual list, cpugames.py measures it)
what = sys.argv[2].split(',') if len(sys.argv) > 2 else [g for g in G if g != 'uplink' and not (g == 'tribes' and os.environ.get('DISKS'))]          # (disks with the driver of the 3D card: Tribes uses it, and ended by GRUN it leaves its last picture on the screen; cpugames.py measures it)
R = {}; k = 0; cur = ''
def shot():
    global k
    f = f'frames/wg_{tag}_{cur}_{k}.png'; k += 1; return f, b.snap(f)
def snaps(tag, game):
    """NG_SNAP=<n>: snapshots of the scene for the simulator (SNAP.EXE resident), and all counters"""
    for i in range(int(os.environ.get('NG_SNAP', 0))):
        if not i: open(f'res64/{tag}_{game}_pmu.txt', 'w').write(subprocess.run(['python3', '-B', PROBE, '--pmu', '5'], capture_output=True, text=True).stdout)
        b.snap(f'frames/{tag}_{game}{i + 1}.png'); q = subprocess.run([sys.executable, '-B', 'snap.py', 'take', f'{tag}_{game}{i + 1}', '--key'], capture_output=True, text=True); print('  ', (q.stdout + q.stderr).strip().split('\n')[-1][:150], flush=True); time.sleep(2)
def act(A):
    for a in A:
        if isinstance(a, (int, float)): time.sleep(a)
        elif a == 'snap': shot()
        elif a[0] == '=': b.type(a[1:], 0.03)
        elif a[0] == '@': b.click(*map(int, a[1:].split(',')))
        elif a[0] == '!': b.move(*map(int, a[1:].split(',')))
        elif a.startswith('hold:'): b.key(*a.split(':')[1].split('+'), hold=float(a.split(':')[2]))
        else: b.key(*a.split('+'), delay=0.4)
def box():
    """a DOS box with the focus on D:; True when it is there"""
    for _ in range(5):
        s = b.snap('wg.png'); im = Image.open('wg.png').convert('RGB'); a = np.asarray(im)
        if a.shape[:2] == (600, 800) and 0.15 < (a.sum(2) == 0).mean() < 0.62: b.click(400, 250); time.sleep(0.5); b.type('\nd:\ncd \\\ncls\n', 0.03); time.sleep(0.8); return True
        if a.shape[:2] == (400, 720) and (a.sum(2) == 0).mean() < 0.999: b.key('Escape', delay=0.3); b.type('\nd:\ncd \\\ncls\n', 0.03); return True
        b.mouse(3, 3); subprocess.run([PY, '-B', 'opendos.py'], capture_output=True, text=True); time.sleep(1)
    return False
for cur in what:
    d, cmd, wait, steps, sec, during = G[cur]; k = 0; t0 = time.time(); sl = float(os.environ.get('SLOW', '1'))
    st = [x * sl if isinstance(x, (int, float)) and x >= 3 else x for x in steps]; busy = int(wait * sl + sum(x for x in st if isinstance(x, (int, float))) + 0.6 * sum(isinstance(x, str) for x in st) + sum(float(x.split(':')[2]) for x in st + during if isinstance(x, str) and x.startswith('hold:')) + sec + 16) + 35 * int(os.environ.get('NG_SNAP', 0))
    if not box(): print(cur, 'no DOS box', b.snap('wg.png')); break
    late = open('server_run.log').read().count('[LATE]'); sl = float(os.environ.get('SLOW', '1')); b.type('cd \\' + d + '\n', 0.03); t1 = time.time(); b.type((f'{cmd[4:]}\n' if cmd.startswith('dos ') else f'\\grun {busy} {cmd}\n'), 0.03); time.sleep(wait * sl); shot(); act(st); shot()
    p = subprocess.Popen(['python3', '-B', PROBE, '--fps', str(sec)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True); act(during); o = p.communicate()[0]; f, sz = shot(); snaps(tag, cur); L = [l for l in o.split('\n') if 'SUMMARY' in l or 'PMU' in l or 'FLUSH' in l]
    fps = re.search(r'avg_uniq_fps=([\d.]+)', o); ipc = re.search(r'IPC=([\d.]+)', o); R[cur] = {'fps': float(fps[1]) if fps else None, 'ipc': float(ipc[1]) if ipc else None, 'size': sz, 'late': open('server_run.log').read().count('[LATE]') - late, 'log': L}
    print(f"{cur:9} {R[cur]['fps']} fps  ipc {R[cur]['ipc']}  {sz}  late {R[cur]['late']}  ({time.time() - t0:.0f} s)", flush=True); act(['Escape', 2, 'Escape', 2, 'Escape', 2, 'Escape', 4]) if cmd.startswith('dos ') else time.sleep(max(0, t1 + busy + 9 - time.time())); shot()
    json.dump(R, open(f'res64/{tag}_wg.json', 'w'), indent=1)
