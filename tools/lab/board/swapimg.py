"""swapimg.py <image> <bitstream> [nodown]: shut Windows down, let my disk server serve another image (with its own overlay), program the board, wait for the desktop"""
import sys; sys.path.insert(0, '/tmp/ku5/board/'); from hostip import hostip
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time
PY = '../venv/bin/python'; W = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude'; B = os.getcwd(); img, bit = os.path.abspath(sys.argv[1]), sys.argv[2]; assert os.path.exists(img) and os.path.exists(bit)
if 'nodown' not in sys.argv:
    o = subprocess.run([PY, '-B', 'down.py'], capture_output=True, text=True).stdout; print(o.strip())
    if 'safe to turn off' not in o: sys.exit('Windows is not down: nothing changed')
L = [l.split(None, 1) for l in subprocess.run(['pgrep', '-fl', f'ku5_udp_server.py --disk {B}/img/'], capture_output=True, text=True).stdout.strip().split('\n') if l]
for p, c in L: print('stop my server', p, c[-150:]); subprocess.run(['kill', p])
time.sleep(2); log = open('server_run.log', 'w')
subprocess.Popen(['/opt/homebrew/bin/python3', '-B', '-u', 'tools/ku5_udp_server.py', '--disk', img, '--cow', img[:-4] + '.cow', '--bind', hostip(), '--fpga-ip', '10.10.23.246', '--hid-web', '--no-browser', '--web-port', '8652', '--logo-off'], cwd=W, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
time.sleep(3); print(open('server_run.log').read()[:200]); print(subprocess.run(['sh', 'boot.sh', bit], capture_output=True, text=True).stdout[-700:])
from bd import B as Bd
print(Bd().snap('bk0.png'))
