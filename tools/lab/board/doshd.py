"""doshd.py <name> <directory on D:> <command> <wait> <seconds> [keys to leave]: a DOS game from a DOS box, every HDMI picture recorded; both frame counters (HDMI, JTAG), flashes, tears"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time
name, d, cmd, wait, sec = sys.argv[1:4] + [float(sys.argv[4]), float(sys.argv[5])]; print(subprocess.run([sys.executable, '-B', 'opendos.py'], capture_output=True, text=True).stdout.strip())
from bd import B
W = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/'; b = B(); b.type(f'd:\ncd {d}\n{cmd}\n', 0.02); time.sleep(wait); s = b.snap(f'{name}.png'); O = f'{W}.build/lab/hdmi/{name}.rgb'; p = subprocess.Popen(['python3', '-B', W + 'tools/ku5_jtag_probe.py', '--fps', str(int(sec) - 1)], stdout=subprocess.PIPE, text=True)
subprocess.run([W + '.build/bin/uvcrgb', 'rec', O, str(sec), '320', '120', '640', '480'], capture_output=True); j = [l for l in p.communicate()[0].split('\n') if 'SUMMARY' in l]; T = [l.split() for l in open(O + '.txt')][1:]; k = [int(x[1]) for x in T]
from collections import Counter
print(name, s, f'HDMI {len(T) / sec:.1f} different pictures a second, frames each {dict(sorted(Counter(y - x for x, y in zip(k, k[1:])).items())[:7])}; JTAG', j[0][20:75] if j else '-')
for t in ('flash.py', 'tears.py'): print(subprocess.run([sys.executable, '-B', W + 'tools/hdmicap/' + t, O, f'{t[:-3]}_{name}.png'], capture_output=True, text=True).stdout.strip())
for x in sys.argv[6:]: b.key(x, delay=1.2)
print('afterwards', b.snap('q5.png'))
