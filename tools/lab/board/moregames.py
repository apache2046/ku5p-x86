"""moregames.py <bit> <tag> [game,...]: the other games, each from a fresh start of Windows: Shadow Warrior and Destruction Derby (need the single-step trap), Duke Nukem 3D, GTA, WarCraft II demo, ZSNES (MMX).
Pictures frames/mg_<tag>_<game>_<n>.png and one sheet mg_<tag>.png, frame rate and IPC by JTAG, instructions retired at the end (is the machine alive?): res64/<tag>_mg.txt"""
import os; os.chdir('/tmp/ku5/board/')
import re, subprocess, sys, time
from PIL import Image, ImageDraw
PY = '../venv/bin/python'; PROBE = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py'; bit, tag = sys.argv[1:3]
G = {
 'swsw':     ('swsw', 'sw640', [14, 'Escape', 1, 'Escape', 25, 'snap', 8, 'snap'], ['hold:ArrowUp:3', 'hold:ArrowLeft:2'], ['snap', 20, 'snap']),
 'ddemo':    ('ddemo', 'demo', [16, 'snap', 'Enter', 12, 'snap'], [], ['snap', 25, 'snap', 25, 'snap', 25, 'snap']),
 'duke3d':   ('duke3d', 'duke640', [35, 'snap', 15, 'snap'], [], ['snap', 15, 'snap']),
 'gta':      ('gta', 'gtademo', [24, 'snap', 'Enter', 9, 'snap', 'Enter', 3, 'Enter', 9, 'snap'], ['hold:ArrowUp:3', 'hold:ArrowDown:3', 'hold:ArrowUp:2'], ['snap', 3, 'snap']),
 'war2demo': ('war2demo', 'play', [12, 'snap', 'Escape', 5, 'snap', 'Enter', 1.5, 'Enter', 8, 'snap'], ['hold:ArrowDown:1.5', 'hold:ArrowRight:1.7', 'hold:ArrowUp:1.7', 'hold:ArrowLeft:1.7'], ['snap']),
 'zsnes':    ('zsnes', 'game', [22, 'snap', 6, 'snap'], [], ['snap']),
}
what = sys.argv[3].split(',') if len(sys.argv) > 3 else list(G); OUT = open(f'res64/{tag}_mg.txt', 'a', buffering=1); P = []
def say(*a): s = ' '.join(map(str, a)); print(s, flush=True); OUT.write(s + '\n')
for g in what:
    d, cmd, before, during, after = G[g]; r = subprocess.run([PY, '-B', 'start.py', bit, '--image', 'img/n23181726.img', '--fresh'], capture_output=True, text=True)
    if r.returncode: say(g, 'NOT STARTED', r.stdout[-200:]); continue
    import dosbox
    from bd import B
    b = B(); n = 0
    def act(A):
        global n
        for a in A:
            if isinstance(a, (int, float)): time.sleep(a)
            elif a == 'snap':
                f = f'frames/mg_{tag}_{g}_{n}.png'; n += 1; s = b.snap(f); P.append((f, g, s))
            elif a.startswith('hold:'): b.key(*a.split(':')[1].split('+'), hold=float(a.split(':')[2]))
            else: b.key(*a.split('+'), delay=0.4)
    if not dosbox.open_box(b): say(g, 'no DOS box'); continue
    b.type(f'cd \\{d}\n{cmd}\n', 0.03); act(before); p = subprocess.Popen(['python3', '-B', PROBE, '--fps', '9'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True); act(during); o = p.communicate()[0]; act(after)
    f = re.search(r'avg_uniq_fps=([\d.]+)', o); i = re.search(r'IPC=([\d.]+)', o); q = [re.search(r'ret_insns=([\d,]+)', subprocess.run(['python3', '-B', PROBE, '--dump'], capture_output=True, text=True).stdout) for _ in range(2)]
    say(f'{g:9} {f[1] if f else None} fps  IPC {i[1] if i else None}  sizes {sorted(set(map(str, (x[2] for x in P if x[1] == g))))}  alive {bool(q[0] and q[1] and q[0][1] != q[1][1])}')
W, H = 400, 300; c = 5; o = Image.new('RGB', (W * c, H * ((len(P) + c - 1) // c))); D = ImageDraw.Draw(o)
for k, (f, g, s) in enumerate(P):
    try: a = Image.open(f).convert('RGB')
    except OSError: continue
    x, y = W * (k % c), H * (k // c); o.paste(a.resize((W, H)), (x, y)); D.rectangle((x, y, x + 150, y + 12), fill=(0, 0, 0)); D.text((x + 2, y), f'{g} {f[-5]} {a.size}', fill=(255, 255, 0))
o.save(f'mg_{tag}.png'); say(len(P), f'pictures in mg_{tag}.png')
