"""cleanclones.py [delete]: the clones of disk images that start.py makes for every test (img/n<day><time>.img with .cow, .cow.id): lists, or deletes, those older than an hour that no server uses. Images with names of their own are never touched"""
import os, sys, labpath; labpath.cd('board')
import re, subprocess, time
use = subprocess.run(['ps', '-axww', '-o', 'command'], capture_output=True, text=True).stdout; n = size = kept = 0
for f in sorted(os.listdir('img')):
    if not re.fullmatch(r'n\d{8}\.(img|cow|cow\.id|hot)', f): continue
    p = 'img/' + f
    if f.split('.')[0] in use or time.time() - max(os.path.getmtime(p), os.path.getctime(p)) < 3600: kept += 1; continue
    n += 1; size += os.stat(p).st_blocks * 512
    if 'delete' in sys.argv: os.remove(p)
print(n, 'files', 'deleted' if 'delete' in sys.argv else 'could go', f'({size / 1e9:.0f} GB as counted; clones share most of it)', kept, 'kept')
