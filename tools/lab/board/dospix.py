"""dospix.py <tag>: the demos of Doom, Heretic, Hexen and Strife are recorded on the board and every distinct picture is compared pixel by pixel with the complete recording from QEMU (vid/explain.py):
identical / rows or pixels of neighbouring pictures (tearing: these games draw into the visible memory) / new picture with the old palette / left over (these must be looked at). A DOS box is open"""
import os, labpath; labpath.cd('board')
import subprocess, sys
PY = '../venv/bin/python'; tag = sys.argv[1]; S = labpath.LAB; os.makedirs(S + '/vid/brd', exist_ok=True)
if not os.path.exists(S + '/vid/ref/doom1.npy'): sys.exit('no reference pictures: python3 tools/lab/vid/dosref.py makes them (QEMU, about 20 minutes)')
r = subprocess.run([PY, '-B', 'demover.py', tag], capture_output=True, text=True); print('\n'.join(l[:200] for l in (r.stdout + r.stderr[-500:]).split('\n') if 'captures' in l or 'rror' in l), flush=True)
for g, w, R in (('doom', 10, ('doom1', 'doom2')), ('heretic', 14, ('heretic1', 'heretic2')), ('hexen', 14, ('hexen1', 'hexen2')), ('strife', 10, ('strife1', 'strife2'))):
    b = f'{S}/vid/brd/{g}_{tag}.npy'
    if not os.path.exists(b): print(g, 'no recording'); continue
    r = subprocess.run([PY, '-B', S + '/vid/explain.py', b, str(w), *[f'{S}/vid/ref/{x}.npy' for x in R if os.path.exists(f'{S}/vid/ref/{x}.npy')]], capture_output=True, text=True); print(g + ':', '\n   '.join((r.stdout or r.stderr[-300:]).strip().split('\n')[:7]), flush=True)
