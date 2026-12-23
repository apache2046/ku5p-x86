"""srvrestart.py: restart my disk server with the same image and overlay (the guest keeps retrying meanwhile)"""
import sys; sys.path.insert(0, '/tmp/ku5/board/'); from hostip import hostip
import os; os.chdir('/tmp/ku5/board/')
import re, subprocess, sys, time
W = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude'; B = os.getcwd()
L = [l.split(None, 1) for l in subprocess.run(['pgrep', '-fl', f'ku5_udp_server.py --disk {B}/img/'], capture_output=True, text=True).stdout.strip().split('\n') if l]; assert len(L) == 1, L
img = re.search(r'--disk (\S+)', L[0][1])[1]; p = int(L[0][0]); os.kill(p, 15); t = time.time()
while subprocess.run(['kill', '-0', str(p)], capture_output=True).returncode == 0 and time.time() - t < 60: time.sleep(0.05)
log = open('server_run.log', 'a'); subprocess.Popen(['/opt/homebrew/bin/python3', '-B', '-u', 'tools/ku5_udp_server.py', '--disk', img, '--cow', img[:-4] + '.cow', '--bind', hostip(), '--fpga-ip', '10.10.23.246', '--hid-web', '--no-browser', '--web-port', '8652', '--logo-off'], cwd=W, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
print('gap %.1f s' % (time.time() - t)); time.sleep(4); print(open('server_run.log').read()[-600:])
