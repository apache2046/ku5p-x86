"""netup.py check|on|off: direct cable to the board on the USB network port, without touching any other network.
The host gets an address in a small range of its own (192.168.246.1/30). The board's address is fixed in its bitstream (10.10.23.246, which may lie inside a network of the site);
it is entered as the "router" of this service: being outside of the service's range it gets a direct host route, and nothing else does. (networksetup's additional routes always go
through a gateway, which is no use here.) The service stays last in the order, so the way to everything else does not change: this is checked, and undone otherwise.
Whether packets arrive is read from the board (JTAG): Python programs get an empty neighbour table from arp (privacy setting of macOS), in the shell it works.
check: compares the range with every interface, every network service (also those that are not plugged in) and every route"""
import ipaddress as ip, re, subprocess, sys, time
SVC, IF, HOST, MASK, BOARD = 'USB 10/100/1000 LAN', 'en13', '192.168.246.1', '255.255.255.252', '10.10.23.246'
def run(*a): r = subprocess.run(a, capture_output=True, text=True); return (r.stdout + r.stderr).strip()
def way(d): return (re.search(r'interface: (\S+)', run('route', '-n', 'get', d)) or [0, '?'])[1]
NET = ip.ip_network(f'{HOST}/{MASK}', strict=False)
def used():
    U = []
    for b in re.split(r'\n(?=\S)', run('ifconfig')):
        n = b.split(':')[0]
        for a, m in re.findall(r'inet ([\d.]+)(?: --> [\d.]+)? netmask (0x[0-9a-f]+)', b):
            if n != IF: U.append((ip.ip_network(f'{a}/{bin(int(m, 16)).count("1")}', strict=False), f'interface {n}'))
    for s in run('networksetup', '-listallnetworkservices').split('\n')[1:]:
        s = s.lstrip('*'); t = run('networksetup', '-getinfo', s); a = re.search(r'^IP address: ([\d.]+)', t, re.M); m = re.search(r'^Subnet mask: ([\d.]+)', t, re.M)
        if a and m and s != SVC: U.append((ip.ip_network(f'{a[1]}/{m[1]}', strict=False), f'service {s}'))
    for l in run('netstat', '-rn', '-f', 'inet').split('\n'):
        p = l.split()
        if len(p) > 3 and re.match(r'\d', p[0]) and p[3] != IF:
            d, _, n = p[0].partition('/'); o = d.split('.'); n = int(n) if n else 8 * len(o); U.append((ip.ip_network('.'.join(o + ['0'] * (4 - len(o))) + f'/{n}', strict=False), f'route {p[0]} on {p[3]}'))
    return U
def linked():
    m = re.search(r'speed=(\w+) link=(\d).*?udp_rx=(\d+)', run('python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--xray')); return bool(m) and m[1] == '1000M' and m[2] == '1' and int(m[3]) > 0
if __name__ == '__main__':
    U = used(); bad = [(str(n), w) for n, w in U if n.overlaps(NET)]
    print('range for the cable:', NET, '| in use elsewhere:', ', '.join(sorted({str(n) for n, w in U if n.prefixlen < 32}))); print('overlaps:', bad or 'none')
    if sys.argv[1] == 'on':
        if bad: sys.exit('not set')
        T = ['1.1.1.1', '223.5.5.5', '10.10.23.245', '10.10.23.247']; w0 = {d: way(d) for d in T}
        for a in (('-setadditionalroutes', SVC), ('-setmanual', SVC, HOST, MASK, BOARD), ('-setnetworkserviceenabled', SVC, 'on')): run('networksetup', *a)
        for _ in range(40):
            time.sleep(0.5)
            if f'inet {HOST} ' in run('ifconfig', IF): break
        time.sleep(3); w1 = {d: way(d) for d in T}
        if w0 != w1: run('networksetup', '-setnetworkserviceenabled', SVC, 'off'); sys.exit(f'the ways to other networks changed, switched off again: {w0} -> {w1}')
        print('ways to other networks unchanged:', w1); print('board', BOARD, 'on', way(BOARD), '- answers' if linked() else '- no answer')
    if sys.argv[1] == 'off': print(run('networksetup', '-setnetworkserviceenabled', SVC, 'off') or 'off')
