"""scsnap.py <name> [count] [seconds between]: snapshots of the BOTA battle for the RTL simulator (SNAP.EXE must be resident, StarCraft's replay list or the finished replay on the screen, as after scall.py <tag> fight):
fast forward to 68 % of the replay, 1x, camera on the fight, then <count> times snap.py take <name><n> --key; pictures frames/<name><n>.png"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
import sc
n, count, gap = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 3, float(sys.argv[3]) if len(sys.argv) > 3 else 12; b = sc.b; PY = [sys.executable, '-B']
print(subprocess.run(PY + ['sc1x.py', '0', n, '0.68', '66', '437', '5'], capture_output=True, text=True).stdout.strip()[-200:], flush=True)
for i in range(1, count + 1):
    b.snap(f'frames/{n}{i}.png'); t = time.time(); r = subprocess.run(PY + ['snap.py', 'take', f'{n}{i}', '--key'], capture_output=True, text=True); print('\n'.join((r.stdout + r.stderr).strip().split('\n')[-3:]), f'({time.time() - t:.0f} s)', flush=True); time.sleep(gap)
