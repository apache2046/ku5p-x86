"""fullboard.py <bit> <tag> [parts]: the whole set of board tests for a bitstream, unattended. Every part starts Windows from a fresh copy of its image. Log: res64/<tag>_full.txt (one block per part, with
the number of late answers of the disk server: figures of a part with late answers do not count). Pictures of every step must be looked at before the figures are used.
parts (default: all): check = desktop, GDI pixel checks, VGA window speed | kern = Windows kernels (Quake, Quake II, 7-Zip, nbench, Super PI) | dos = DOS games | sc = StarCraft replays and battles
ra = Red Alert battle | diablo = Diablo timedemo | era = SPEC95-like programs | win = Windows games; not in the default: colors,kern2,scroll,copy,apps"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
PY = '../venv/bin/python'; bit, tag = sys.argv[1:3]; bit = labpath.arg(bit); want = sys.argv[3].split(',') if len(sys.argv) > 3 else ['check', 'win', 'cpu', 'sc', 'kern', 'dos', 'ra', 'era', 'diablo']; T0 = time.time()
LOG = open(f'res64/{tag}_full.txt', 'a', buffering=1)
def out(*a): s = ' '.join(map(str, a)); print(s, flush=True); LOG.write(s + '\n')
def run(*a, to=40000):
    t = time.time()
    try: r = subprocess.run([PY, '-B', *a], capture_output=True, text=True, timeout=to); o, c = (r.stdout + r.stderr).strip(), r.returncode
    except subprocess.TimeoutExpired as e: o, c = f'TIMEOUT after {to} s: ' + str(e.stdout or '')[-600:], 99
    out(f'  {os.path.basename(a[0])} {" ".join(a[1:])[:60]} ({time.time() - t:.0f} s, exit {c})\n' + o[-6000:]); return c
def boot(img, *put):
    p = [x for s, d in put for x in ('--put', s, d)]
    for i in range(3):
        if run('start.py', bit, '--image', 'img/' + (os.environ.get('DISKS', '') if os.path.exists(f"img/{os.environ.get('DISKS', '')}{img}.img") else '') + img + '.img', '--fresh', *p) == 0: return True
    return False
GU = labpath.W + '/tools/lab/guest/'; EX = labpath.LAB + '/guest/'              # batch files; programs made by tools/lab/guest/build.py
# part: image (board/img), files that are copied to D: first, scripts. lab = StarCraft, Red Alert, ERA, ERAG, test programs; apps = applications, the demo of Diablo; games_c = the Windows games of wingames.py and newgames.py
P = {
 'check':  ('lab', [(EX + x, x) for x in ('GDICHK.EXE', 'VGAWR.COM') if os.path.exists(EX + x)], [('firstcheck.py', tag)]),
 'colors': ('lab', [], [('colorshd.py', 'hold=3000')]),
 'kern':   ('lab', [(GU + 'RUNS.BAT', 'ERAG/RUNS.BAT')], [('rung.py', tag, 'erag', 'runs', 'allres.txt', '3600', '900')]),
 'kern2':  ('lab', [(GU + 'RUNN.BAT', 'ERAG/RUNN.BAT')], [('rung.py', tag, 'erag', 'runn', 'allres.txt', '3600', '1500')]),
 'dos':    ('lab', [], [('opendos.py',), ('dosgames.py', tag)]),
 'sc':     ('lab', [], [('scall.py', tag)]),
 'ra':     ('lab', [], [('../t/ra95b.py', tag, '40')]),
 'diablo': ('apps', [], [('suite.py', tag, 'diablo'), ('gfile.py', 'DIABLO/STDERR.TXT')]),
 'era':    ('lab', [], [('era_run.py', tag, '1500')]),
 'soak':   ('lab', [], [('soak.py', tag, os.environ.get('SOAK', '120'))]),
 'dospix': ('lab', [], [('opendos.py',), ('dospix.py', tag)]),
 'copy':   ('lab', [], [('copycheck.py', '2')]),
 'apps':   ('apps', [(GU + 'APPS.BAT', 'APPS.BAT')], [('apps2.py', tag)]),
 'cpu':    ('games_c', [], [('cpugames.py', tag)]),
 'win':    ('games_c', [], [('wingames.py', tag)]),
 'scroll': ('games_c', [], [('scrollspd.py', tag)]),
}
if 'dos' in want and 'dospix' not in want: want.insert(want.index('dos') + 1, 'dospix')
out(f'##### {tag} {bit} {time.strftime("%d.%m. %H:%M")} parts {want}')
for w in want:
    img, put, jobs = P[w]; out(f'=== {w} at {time.time() - T0:.0f} s ({time.strftime("%H:%M")}, load {os.getloadavg()[0]:.0f})')
    if not boot(img, *put): out('  NOT STARTED'); continue
    from bd import B
    out('  desktop picture', B().snap(f'full_{tag}_{w}_desk.png'))
    for j in jobs: run(*j)
    out('  late answers of the disk server:', open('server_run.log').read().count('[LATE]'))
out(f'##### finished after {time.time() - T0:.0f} s')
