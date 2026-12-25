"""tidyimg.py [hours=1]: removes the clones start.py makes for single runs (img/nDDHHMMSS.img with .cow, .id, .hot) that are older than so many hours; the one the server uses now stays"""
import os, labpath; labpath.cd('board')
import json, re, sys, time
h = float(next((a[6:] for a in sys.argv[1:] if a.startswith('hours=')), 1)); u = [a for a in json.load(open('server_args.json')) if '/img/' in a]; n = b = 0
for f in sorted(os.listdir('img')):
    if re.fullmatch(r'n\d{8}\.(img|cow|id|hot|cow\.id)', f) and not any(os.path.basename(x)[:9] == f[:9] for x in u) and time.time() - os.path.getmtime('img/' + f) > 3600 * h: b += os.lstat('img/' + f).st_blocks * 512; os.remove('img/' + f); n += 1
print(f'{n} files removed ({b / 1e9:.1f} GB counted fully, clones share blocks); in use: {os.path.basename(u[0]) if u else None}')
