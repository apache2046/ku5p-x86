"""nettry2.py: the board's address as the router of the cable's service (it is outside of the service's range: the system makes a direct host route for it). Undone at once if the way to everything else changes"""
import re, subprocess, sys, time
SVC, IF, HOST, MASK, BOARD = 'USB 10/100/1000 LAN', 'en13', '192.168.246.1', '255.255.255.252', '10.10.23.246'
def run(*a): r = subprocess.run(a, capture_output=True, text=True); return (r.stdout + r.stderr).strip()
def way(d): r = run('route', '-n', 'get', d); return (re.search(r'interface: (\S+)', r) or [0, '?'])[1]
T = ['default', '192.0.2.1', '192.0.2.1', '10.10.23.245', '10.10.23.247', '192.0.2.1', '192.0.2.1', '223.5.5.5', '1.1.1.1']; w0 = {d: way(d) for d in T}; n0 = run('scutil', '--nwi').split('\n')[-1]
print(run('networksetup', '-setadditionalroutes', SVC)); print(run('networksetup', '-setmanual', SVC, HOST, MASK, BOARD)); time.sleep(5)
w1 = {d: way(d) for d in T}; n1 = run('scutil', '--nwi').split('\n')[-1]; print('ways before:', w0); print('ways after :', w1); print(n0, '->', n1)
print('\n'.join(l for l in run('netstat', '-rn', '-f', 'inet').split('\n') if IF in l or l.startswith('default')))
if w0 != w1 or n0 != n1: print('CHANGED: undone', run('networksetup', '-setmanual', SVC, HOST, MASK)); sys.exit(1)
run('ping', '-c', '2', '-t', '2', BOARD); print('arp:', [l for l in run('arp', '-an').split('\n') if BOARD in l] or 'nothing'); print('board goes to:', re.findall(r'(?:gateway|interface|flags): .*', run('route', '-n', 'get', BOARD)))
