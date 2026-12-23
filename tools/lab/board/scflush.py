"""scflush.py <tag> <replay index> <wait s>...: StarCraft replay at x16 from the desktop or the list; after each wait 20 s of the counters: IPC, misses, causes of the flushes"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time
import sc, scstart
b = sc.b; tag, idx = sys.argv[1], int(sys.argv[2])
if sc.state() == 'finished': b.key('KeyX', delay=4)
if not scstart.go(): sys.exit('StarCraft does not run')
if sc.state() == 'game':
    for k in ('F10', 'KeyE', 'KeyE', 'KeyE'): b.key(k, delay=1.5)
    time.sleep(3)
print('state', sc.state()); assert sc.load(idx)
for _ in range(6): b.key('KeyU', delay=0.12)
for i, w in enumerate(sys.argv[3:]):
    time.sleep(float(w)); o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--fps', '20'], capture_output=True, text=True).stdout; b.snap(f'scfl_{tag}_{idx}_{i}.png')
    print(i, '\n'.join(l[:420] for l in o.split('\n') if 'SUMMARY' in l or 'PMU' in l or 'FLUSH' in l), flush=True)
