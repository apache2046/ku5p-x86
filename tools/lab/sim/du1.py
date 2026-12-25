"""du1.py <dir>...: size of every entry one level below (blocks used, clones of APFS counted fully), largest first"""
import os, sys
def size(p):
    if os.path.islink(p): return 0
    if os.path.isfile(p): return os.lstat(p).st_blocks * 512
    s = 0
    for r, d, f in os.walk(p):
        for x in f:
            try: s += os.lstat(os.path.join(r, x)).st_blocks * 512
            except OSError: pass
    return s
for D in sys.argv[1:]:
    L = sorted(((size(os.path.join(D, x)), x) for x in os.listdir(D)), reverse=True); print(f'{D}: {sum(s for s, _ in L) / 1e9:.1f} GB'); [print(f'  {s / 1e9:8.2f} GB  {x}') for s, x in L[:22] if s > 5e7]
s = os.statvfs(sys.argv[1]); print(f'free on the volume: {s.f_bavail * s.f_frsize / 1e9:.0f} GB')
