"""qualify.py <bitstream> <tag> [first step]: everything a new bitstream goes through, one after the other (about 3.5 hours): checksums of the FPU and MMX units against the RTL, ReactOS, fullboard.py, CD-ROM, disk,
mouse, reference benchmarks, the newer games, the 3D card (Unreal Tournament, Unreal, Half-Life). Log res64/<tag>_qual.txt; a step that fails does not stop the others.
DISKS=vd_ in the environment: the disks with the driver of the 3D card (img/vd_<name>.img; without it Windows looks for a driver some seconds after the start and may lose movements of the mouse)"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
bit, tag = labpath.arg(sys.argv[1]), sys.argv[2]; first = int(sys.argv[3]) if len(sys.argv) > 3 else 0; PY = labpath.LAB + '/venv/bin/python'; G = labpath.LAB + '/guest/'; I = labpath.LAB + '/board/img/'; F = open(f'res64/{tag}_qual.txt', 'a')
S = labpath.W + '/tools/lab/sim/'; T3 = labpath.W + '/tools/lab/voodoo/'
V = os.environ.get('DISKS', ''); disk = lambda img: I + (V if os.path.exists(I + V + img) else '') + img; start = lambda img, *a: ('start.py', bit, '--image', disk(img), '--fresh', *a)
Q = [('checksums', [start('lab.img', '--put', G + 'X87SUM.COM', 'X87SUM.COM'), (S + 'x87sum.py', 'n=3000', 'board')]),
     ('first part', [('fullboard.py', bit, tag, 'check,colors,sc,cpu,win')]),
     ('ReactOS', [start('reactos.img', '--no-desktop'), ('rosstage.py', 'server_run.log', '--wait', '400')]),
     ('CD-ROM', [('cdcheck.py', bit, disk('lab.img'))]),
     ('second part', [('fullboard.py', bit, tag + 'b', 'dos,ra,era,kern,kern2,diablo,scroll,copy,apps')]),
     ('disk', [('diskab.py', bit, disk('lab.img'))]),
     ('mouse', [start('lab.img'), ('mousechk.py', '200')]),                                 # (the test of the disk shuts Windows down)
     ('newer games', [start('games_c.img'), ('newgames.py', tag, 'aoe2,d2demo,mdk,bgdemo')]),
     ('newer games, second image', [start('games_a.img'), ('newgames.py', tag + 'a', 'tr2,tr2b,worms2,smac')]),
     ('Unreal', [start('games_a.img'), ('unreal.py', tag)]),
     ('reference benchmarks', [('refbench.py', tag, bit, disk('lab.img'))]),
     ('3D card', [(T3 + 'vdall.py', bit, tag, 'ut,gdi,unreal'), start('games_c.img'), (T3 + 'vduplink.py', tag)])]                    # (vd16 was accepted without it: Unreal was 4 % slower, and nobody saw it)
def out(*a): s = ' '.join(map(str, a)); print(s, flush=True); F.write(s + '\n'); F.flush()
out(f'##### {tag} {bit} {time.strftime("%d.%m. %H:%M")}')
for n, (what, J) in enumerate(Q):
    if n < first: continue
    out(f'=== {n} {what} ({time.strftime("%H:%M")}, load {os.getloadavg()[0]:.0f})')
    for j in J:
        t = time.time(); r = subprocess.run([PY, '-B', *j], capture_output=True, text=True); o = (r.stdout + r.stderr).strip().split('\n'); out(f'--- {os.path.basename(j[0])} {" ".join(map(str, j[1:4]))[-80:]}: exit {r.returncode}, {time.time() - t:.0f} s'); out('\n'.join('    ' + l[:220] for l in o[-(40 if j[0] not in ('fullboard.py',) else 6):]))
        if r.returncode and j[0] == 'start.py': out('    not started, step left out'); break
out(f'##### finished {time.strftime("%H:%M")}')
