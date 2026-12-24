"""linkwatch.py <seconds>: state of the USB network port, of the start script and of the server, once a second when it changes"""
import labpath
import subprocess, sys, time
last = None; t0 = time.time()
while time.time() - t0 < float(sys.argv[1]):
    o = subprocess.run(['ifconfig', 'en13'], capture_output=True, text=True).stdout; st = ('active' if 'status: active' in o else 'inactive', 'inet ' in o, next((l.split('media:')[1].strip() for l in o.split('\n') if 'media:' in l), '-'))
    p = subprocess.run(['pgrep', '-fl', 'openFPGALoader|start.py|deskwait'], capture_output=True, text=True).stdout; k = (st, 'openFPGALoader' in p, 'deskwait' in p, 'start.py' in p)
    if k != last: print(f'{time.time() - t0:5.1f}', 'link', *st, '| loader', k[1], 'waiting for the desktop', k[2], 'start.py', k[3], flush=True)
    last = k; time.sleep(1)
print(open((labpath.LAB + '/board/server_run.log')).read().strip().split('\n')[-1][:150])
