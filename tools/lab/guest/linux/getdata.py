"""getdata.py : the shareware data that is already in the lab (disk image lab.img, read only) and the graphics of OpenTTD -> share/data"""
import os, shutil, subprocess
B = os.path.abspath(os.path.dirname(os.path.abspath(__file__)) + '/../../../..') + '/.build/lab'; I = B + '/board/img/lab.img@@314572800'; D = B + '/linux/share/data'; os.makedirs(D, exist_ok=True)
for p, n in [('ERAG/DOOM/DOOM1.WAD', 'doom1.wad'), ('ERAG/DOOM/LICENSE.DOC', 'doom-license.txt'), ('ERAG/HERETIC/HERETIC1.WAD', 'heretic1.wad'), ('ERAG/HERETIC/LICENSE.DOC', 'heretic-license.txt'), ('ERAG/HEXEN/HEXEN.WAD', 'hexen.wad'),
             ('ERAG/STRIFE/STRIFE0.WAD', 'strife0.wad'), ('ERAG/QUAKE/ID1/PAK0.PAK', 'quake-pak0.pak'), ('ERAG/QUAKE/SLICNSE.TXT', 'quake-license.txt')]:
    if not os.path.exists(f'{D}/{n}'): r = subprocess.run(['mcopy', '-n', '-i', I, '::' + p, f'{D}/{n}'], capture_output=True, text=True); print(n, r.returncode, r.stderr[:200])
shutil.copy(B + '/dl_games/openttd/opengfx-0.4.7-all.zip', D)
for n in sorted(os.listdir(D)): print(os.path.getsize(f'{D}/{n}'), subprocess.run(['md5', '-q', f'{D}/{n}'], capture_output=True, text=True).stdout.strip(), n)
