"""keepimg.py <new image>: Windows is shut down: stop my server and write the running clone with all its changes to a new image (the clone stays as it is)"""
import os, labpath; labpath.cd('board')
import re, subprocess, sys, time
new = os.path.abspath(sys.argv[1]); assert not os.path.exists(new), new + ' is there already'
r = subprocess.run(['pgrep', '-fl', f'ku5_server.py --disk {os.getcwd()}/img/'], capture_output=True, text=True).stdout; m = re.search(r'^(\d+) .*--disk (\S+)', r, re.M); assert m, 'no server of mine'; img = m[2]
subprocess.run(['kill', m[1]]); time.sleep(2); cow = img[:-4] + '.cow'; subprocess.run(['cp', '-c', img, new], check=True); d = open(cow, 'rb').read(); n = len(d) // 516
with open(new, 'r+b') as f:
    for k in range(n): f.seek(int.from_bytes(d[516 * k:516 * k + 4], 'little') * 512); f.write(d[516 * k + 4:516 * k + 516])
print(n, 'changed sectors of', os.path.basename(img), 'are in', new)
