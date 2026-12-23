"""nettry.py <gateway>...: host route of the board's address with each of the given gateways: is the address asked for on the cable (ARP entry on en13)?"""
import re, subprocess, sys, time
SVC, IF, BOARD = 'USB 10/100/1000 LAN', 'en13', '10.10.23.246'
def run(*a): r = subprocess.run(a, capture_output=True, text=True); return (r.stdout + r.stderr).strip()
for g in sys.argv[1:]:
    print('gateway', repr(g), '|', run('networksetup', '-setadditionalroutes', SVC, BOARD, '255.255.255.255', g)); time.sleep(3)
    print('  kept as:', run('networksetup', '-getadditionalroutes', SVC).replace('\n', ' '))
    print('  route  :', ' / '.join(' '.join(l.split()) for l in run('netstat', '-rn', '-f', 'inet').split('\n') if l.startswith(BOARD)) or 'none'); run('ping', '-c', '2', '-t', '2', BOARD)
    a = [l for l in run('arp', '-an').split('\n') if BOARD in l]; print('  arp    :', a or 'nothing'); r = run('route', '-n', 'get', BOARD); print('  goes to:', re.findall(r'(?:gateway|interface|flags): .*', r))
    if a and 'incomplete' not in a[0] and IF in a[0]: print('works'); break
