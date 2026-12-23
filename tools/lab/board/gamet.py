"""gamet.py <name> <start wait s> <fps seconds> <shots> <command> [keys before measuring ...]: start a program from the DOS box, press keys (kk syntax), measure unique frames, take pictures -> S/apps/_shots/<name>_<i>.png and a sheet with the reference"""
import os; os.chdir('/tmp/ku5/board/')
import glob, subprocess, sys, time
from bd import B
from PIL import Image
n, w, fs, sh, cmd = sys.argv[1], float(sys.argv[2]), sys.argv[3], int(sys.argv[4]), sys.argv[5]; b = B(); O = '../apps/_shots'; os.makedirs(O, exist_ok=True)
if cmd != '-': b.type('cls\n', 0.03); time.sleep(0.4); [(b.type(c + '\n', 0.03), time.sleep(0.7)) for c in cmd.split(' && ')]
time.sleep(w)
for k in sys.argv[6:]:
    if k.replace('.', '').isdigit(): time.sleep(float(k))
    elif k.startswith('='): b.type(k[1:].replace('\\n', '\n'), 0.03)
    else: b.key(*k.split('+'), delay=0.4)
o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--fps', fs], capture_output=True, text=True).stdout; print('\n'.join(l[:230] for l in o.split('\n') if 'SUMMARY' in l or 'PMU' in l or 'FLUSH' in l))
P = []
for i in range(sh): f = f'{O}/{n}_{i}.png'; b.snap(f); P.append(f); time.sleep(2.5)
R = sorted(glob.glob(f'../apps/{n.split("-")[0]}/ref/*.png'))[:4]; im = Image.new('RGB', (4 * 400, 600))
for j, L in enumerate((P[:4], R)):
    for i, f in enumerate(L): im.paste(Image.open(f).convert('RGB').resize((400, 300)), (400 * i, 300 * j))
im.save('gsheet.png'); print('board:', len(P), 'reference:', [os.path.basename(r) for r in R]); print(open('server_run.log').read().count('[LATE]'), 'late')
