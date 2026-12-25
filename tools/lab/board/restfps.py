"""restfps.py <tag> <game>[,...]: like wingames.py, but the pointer rests at a border of the picture while the pictures are counted (the map scrolls): movements of the pointer make pictures of their own,
and how many depends on the way the mouse reaches the PC. Counted twice: by the hardware counter (JTAG) and by the capture card"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
sys.argv, A = [sys.argv[0], sys.argv[1], '-'], sys.argv[1:]
src = open('wingames.py').read().split('\nfor cur in what:')[0]; exec(compile(src, 'wingames.py', 'exec'))
E = {'thosp': [(1, 200), (638, 200)], 'outpost2': [(1, 240), (798, 240)], 'heroes3': [(2, 300), (798, 300)], 'caesar3': [(2, 300), (798, 300)]}; UVC = labpath.W + '/.build/bin/uvcrgb'
for cur in A[1].split(','):
    d, cmd, wait, steps, sec, during = G[cur]; k = 0
    if not box(): print(cur, 'no DOS box'); break
    busy = int(wait + sum(x for x in steps if isinstance(x, (int, float))) + 0.6 * sum(isinstance(x, str) for x in steps) + 22)
    b.type('cd \\' + d + '\n', 0.03); t1 = time.time(); b.type(f'\\grun {busy} {cmd}\n', 0.03); time.sleep(wait); act(steps)
    for x, y in E[cur]:
        b.move(x, y); time.sleep(0.8); p = subprocess.Popen(['python3', '-B', PROBE, '--fps', '3'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True); o = p.communicate()[0]; m = re.search(r'avg_uniq_fps=([\d.]+)', o); i = re.search(r'IPC=([\d.]+)', o)
        print(cur, 'pointer at', (x, y), 'hardware counter', m and m[1], 'fps, IPC', i and i[1], flush=True); shot()
    time.sleep(max(0, busy + 3 - (time.time() - t1)))
