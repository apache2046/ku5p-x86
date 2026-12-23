"""gplay.py <name> <fps seconds> <shots> <action>...: like gkey.py (start command as '=cd \\dir\\nprog\\n'), then measure unique frames and photograph; sheet gsheet.png: board above, reference below"""
import os; os.chdir('/tmp/ku5/board/')
import glob, subprocess, sys, time
from PIL import Image
n, fs, sh = sys.argv[1], sys.argv[2], int(sys.argv[3]); PY = '/tmp/ku5/venv/bin/python'
A = sys.argv[4:]; D = A[A.index('--') + 1:] if '--' in A else []; A = A[:A.index('--')] if '--' in A else A
if A: subprocess.run([PY, '-B', 'gkey.py', *A], check=True)
from bd import B
b = B(); O = '../apps/_shots'
if float(fs) > 0:
    p = subprocess.Popen(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--fps', fs], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if D: subprocess.run([PY, '-B', 'gkey.py', *D], check=True)
    o = p.communicate()[0]; print('\n'.join(l[:230] for l in o.split('\n') if 'SUMMARY' in l or 'PMU' in l or 'FLUSH' in l))
P = []
for i in range(sh): f = f'{O}/{n}_{i}.png'; b.snap(f); P.append(f); time.sleep(1.5)
R = sorted(glob.glob(f'../apps/{n.split("-")[0]}/ref/*.png'))[:4]; im = Image.new('RGB', (4 * 400, 600))
for j, L in enumerate((P[:4], R)):
    for i, f in enumerate(L): im.paste(Image.open(f).convert('RGB').resize((400, 300)), (400 * i, 300 * j))
im.save('gsheet.png'); print('board:', len(P), 'reference:', [os.path.basename(r) for r in R], Image.open(P[0]).size if P else ''); print(open('server_run.log').read().count('[LATE]'), 'late')
