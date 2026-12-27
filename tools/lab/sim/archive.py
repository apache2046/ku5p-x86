"""archive.py <tag>...: a build that is not needed any more: logs, reports and REV.txt go to .build/archive/<tag>, the rest of .build/<tag> is deleted. Refuses a build that has a release or whose synthesis or routing runs"""
import os, shutil, subprocess, sys, labpath
B = labpath.W + '/.build/'; run = subprocess.run(['ps', '-axww', '-o', 'command'], capture_output=True, text=True).stdout
for t in sys.argv[1:]:
    s, d = B + t, f'{B}archive/{t}'
    if not os.path.isfile(s + '/REV.txt') or os.path.exists(f'{labpath.W}/release/{t}') or f'.build/{t}/' in run or os.path.exists(d): print(t, 'left alone'); continue
    n = 0; size = 0
    for r, _, F in os.walk(s):
        for f in F:
            p = f'{r}/{f}'; size += 0 if os.path.islink(p) else os.stat(p).st_blocks * 512
            if f.endswith(('.log', '.rpt')) and os.path.getsize(p) < 30e6 and '/ip/' not in p and '.gen/' not in p or f == 'REV.txt': o = d + p[len(s):]; os.makedirs(os.path.dirname(o), exist_ok=True); shutil.copy2(p, o); n += 1
    shutil.rmtree(s); print(f'{t}: {n} logs and reports kept, {size / 1e9:.1f} GB deleted')
