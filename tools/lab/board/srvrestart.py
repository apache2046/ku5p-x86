"""srvrestart.py [kill]: restart my disk server with the same command line (server_args.json from start.py), the PC goes on meanwhile; kill: end it with -9"""
import os, sys, labpath; labpath.cd('board'); 
import json, subprocess, sys, time
W = labpath.W; B = os.getcwd()
L = [l.split(None, 1) for l in subprocess.run(['pgrep', '-fl', f'ku5_server.py --disk {B}/img/'], capture_output=True, text=True).stdout.strip().split('\n') if l]; assert len(L) == 1, L
c = json.load(open('server_args.json')); assert c[c.index('--disk') + 1] in L[0][1], (c, L); p = int(L[0][0]); os.kill(p, 9 if 'kill' in sys.argv else 15); t = time.time()
while subprocess.run(['kill', '-0', str(p)], capture_output=True).returncode == 0 and time.time() - t < 60: time.sleep(0.05)
log = open('server_run.log', 'a'); subprocess.Popen(c, cwd=W, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
print('gap %.1f s' % (time.time() - t)); time.sleep(4); print(open('server_run.log').read()[-600:])
