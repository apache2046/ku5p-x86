"""getfile.py <local dir> <dos path on D:> [...]: read the board's disk (image + overlay) through my server and copy files out of drive D:"""
import sys, os
from ku import *
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
img = S + '/board/img/pull_tmp.img'
print(sh(PY, '-B', S + '/board/pull.py', img, env={'P': '8650'}, cwd=S + '/board').strip().split('\n')[-1])
for p in sys.argv[2:]:
    p = p.replace('\\', '/').lstrip('/'); f = os.path.join(out, os.path.basename(p))
    print(p, sh('mcopy', '-n', '-o', '-i', f'{img}@@{DOFF}', '::/' + p, f).strip() or os.path.getsize(f))
os.unlink(img)
