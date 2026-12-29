"""fsckimg.py <image>...: checks both FAT file systems of disk images (fsck_msdos -n: nothing is changed, nothing is mounted); an image that is running has to be given as a clone.
Exit code 0 only if both partitions of every image were found and checked and are in order"""
import re, subprocess, sys
def run(*a):
    try: r = subprocess.run(a, capture_output=True, text=True, errors='replace'); return r.returncode, r.stdout + r.stderr
    except OSError as e: return 127, str(e)
if not sys.argv[1:]: sys.exit(__doc__)
bad = 0
for f in sys.argv[1:]:
    c, o = run('hdiutil', 'attach', '-nomount', '-readonly', '-imagekey', 'diskimage-class=CRawDiskImage', f); D = re.findall(r'^(/dev/disk\d+)(s\d+)?', o, re.M); n = f.split('/')[-1]; miss = {'s1', 's2'}
    if c or not D: print(f, 'not attached:', o[:200].strip(), f'(exit code {c})'); bad += 1
    if not D: continue
    try:
        for d, s in D:
            if s:
                c, t = run('fsck_msdos', '-n', d.replace('/dev/', '/dev/r') + s); L = [l for l in t.split('\n') if l and not l.startswith('**')]; ok = c == 0 and not re.search(r'(?i)error|cross|lost|bad|incorrect|differ|truncat|free space|invalid|inconsist|fix', '\n'.join(L))
                print(n, d[-2:] + s, 'clean' if ok else 'NOT CLEAN', '|', ' / '.join(L)[:600] + (f' (exit code {c})' if c else '')); bad += not ok; miss.discard(s)
        for s in sorted(miss): print(n, s, 'NOT CHECKED: there is no such partition'); bad += 1
    finally:
        c, o = run('hdiutil', 'detach', D[0][0])
        if c: c, o = run('hdiutil', 'detach', '-force', D[0][0])          # (busy for a moment; nothing is mounted, nothing is written)
        if c: print(n, 'NOT DETACHED:', D[0][0], o.strip()); bad += 1
sys.exit(bad != 0)
