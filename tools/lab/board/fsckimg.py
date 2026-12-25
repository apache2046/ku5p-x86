"""fsckimg.py <image>...: checks both FAT file systems of disk images (fsck_msdos -n: nothing is changed, nothing is mounted); an image that is running has to be given as a clone"""
import re, subprocess, sys
def run(*a): r = subprocess.run(a, capture_output=True, text=True); return r.stdout + r.stderr
for f in sys.argv[1:]:
    o = run('hdiutil', 'attach', '-nomount', '-readonly', '-imagekey', 'diskimage-class=CRawDiskImage', f); D = re.findall(r'^(/dev/disk\d+)(s\d+)?', o, re.M)
    if not D: print(f, 'not attached:', o[:200]); continue
    try:
        for d, s in D:
            if s: t = run('fsck_msdos', '-n', d.replace('/dev/', '/dev/r') + s); L = [l for l in t.split('\n') if l and not l.startswith('**')]; print(f.split('/')[-1], d[-2:] + s, 'clean' if not re.search(r'(?i)error|cross|lost|bad|incorrect|differ|truncat|free space|invalid|inconsist|fix', '\n'.join(L)) else 'NOT CLEAN', '|', ' / '.join(L)[:600])
    finally: run('hdiutil', 'detach', D[0][0])
