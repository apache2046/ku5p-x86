"""cardcheck.py <image of the card> [disk]: is the disk that the PC got from the card the one of the image? Reads it back out of the DDR4 of the running board (GET /look of a server without a disk, which is started here if none runs; the FPGA is not
configured, the PC goes on) and compares every sector. What Windows has written since the start differs, of course: the places are listed with the kind of the file system area. The disk must be complete in the memory (ku5_jtag_probe.py --card)"""
import os, labpath; labpath.cd('board')
import re, struct, subprocess, sys, time, urllib.request
sys.path[:0] = [labpath.W + '/tools/lab/board', labpath.W + '/tools']; from hostip import hostip
import ku5_card as K
W = labpath.W; f = open(labpath.arg(sys.argv[1]), 'rb'); n = int(sys.argv[2]) if len(sys.argv) > 2 else 1; head = f.read(1024)[512:]; name, first, count = K.disks(head)[2][n - 1]; BASE = 0x800000 if len(sys.argv) < 4 else int(sys.argv[3], 0)
p = subprocess.run(['python3', '-B', W + '/tools/ku5_jtag_probe.py', '--card'], capture_output=True, text=True).stdout; print(p.strip()); assert f'disk {n}' in p and 'all of the disk' in p, 'not this disk, or not complete'
if not subprocess.run(['pgrep', '-f', 'ku5_server.py --no-disk'], capture_output=True).stdout: subprocess.Popen([sys.executable, '-B', '-u', W + '/tools/ku5_server.py', '--no-disk', '--bind', hostip()], stdout=open('server_run.log', 'w'), stderr=subprocess.STDOUT, start_new_session=True); time.sleep(6)
def look(line, k):
    for i in range(5):
        try:
            d = urllib.request.urlopen(f'http://127.0.0.1:8652/look?line={line}&n={k}', timeout=60).read()
            if len(d) == k * 512: return d
        except OSError as e: err = e
        time.sleep(1)
    raise SystemExit(f'no answer: {err}')
t = time.time(); bad = []; S = 4096; f.seek(first * 512)
for a in range(0, count, S):
    k = min(S, count - a); x = f.read(k * 512); y = look(BASE + a * 16, k)
    if x != y: bad += [a + i for i in range(k) if x[i * 512:i * 512 + 512] != y[i * 512:i * 512 + 512]]
    if a == 0: print('first 2 MB:', len(bad), 'sectors differ', flush=True)
    if a == 0 and len(bad) > 2000: raise SystemExit('this is not where the disk lies')
print(f'{name}: {count / 2048:.0f} MB compared in {time.time() - t:.0f} s, {len(bad)} sectors differ'); R = []
for s in bad:
    if R and s <= R[-1][1] + 8: R[-1][1] = s
    else: R.append([s, s])
f.seek(first * 512); m = f.read(512); P = [struct.unpack_from('<II', m, 446 + 16 * i + 8) for i in range(4)]
def where(s):
    for i, (b, c) in enumerate(P):
        if c and b <= s < b + c: f.seek((first + b) * 512); q = f.read(512); r = struct.unpack_from('<H', q, 14)[0]; fs = struct.unpack_from('<H', q, 22)[0] or struct.unpack_from('<I', q, 36)[0]; o = s - b; return f'partition {i + 1} ' + ('boot area' if o < r else 'FAT' if o < r + q[16] * fs else 'data')
    return 'outside of the partitions'
for a, b in R[:60]: print(f'  {a}..{b} {where(a)}')
