"""wgaudio.py <tag> [game,...]: sound of the Windows games: level of the samples that go to HDMI at the title and in the game (idle: a constant). Uses the steps of wingames.py"""
import os, labpath; labpath.cd('board')
import json, re, subprocess, sys, time, urllib.request
import numpy as np
from PIL import Image
from bd import B
src = open('wingames.py').read(); G = {}; exec(src[src.index('G = {'):src.index("what = sys.argv[2]")]); PY = '../venv/bin/python'; tag = sys.argv[1]; b = B(); what = sys.argv[2].split(',') if len(sys.argv) > 2 else list(G); R = {}
def level(T):
    P = []; t0 = time.time()
    while time.time() - t0 < T:
        try: o = json.loads(urllib.request.urlopen('http://127.0.0.1:8652/audio', timeout=5).read()); P.append(o['aud_peak'])
        except Exception: time.sleep(0.2)
        time.sleep(0.04)
    d = sum(x != y for x, y in zip(P, P[1:])); return dict(n=len(P), lo=min(P), med=sorted(P)[len(P) // 2], hi=max(P), changes=d, sound=d > len(P) * 0.3 and max(P) - min(P) > 60)
def act(A):
    for a in A:
        if isinstance(a, (int, float)): time.sleep(a)
        elif a[0] == '=': b.type(a[1:], 0.03)
        elif a[0] == '@': b.click(*map(int, a[1:].split(',')))
        elif a[0] == '!': b.move(*map(int, a[1:].split(',')))
        elif a.startswith('hold:'): b.key(*a.split(':')[1].split('+'), hold=float(a.split(':')[2]))
        else: b.key(*a.split('+'), delay=0.4)
print('idle', level(2), flush=True)
for g in what:
    d, cmd, wait, steps, sec, during = G[g]; subprocess.run([PY, '-B', 'opendos.py'], capture_output=True); b.click(400, 250); time.sleep(0.4)
    busy = int(wait + 7 + sum(x for x in steps if isinstance(x, (int, float))) + 0.6 * len(steps) + 9 + 14); b.type(f'\nd:\ncd \\{d}\n', 0.03); t0 = time.time(); b.type((cmd[4:] if cmd.startswith('dos ') else f'\\grun {busy} {cmd}') + '\n', 0.03)
    time.sleep(wait * 0.6); a1 = level(6); time.sleep(max(0, t0 + wait + 1 - time.time())); act(steps); a2 = level(9); b.snap(f'frames/wa_{tag}_{g}.png')
    R[g] = dict(title=a1, game=a2); print(f"{g:9} title {'SOUND ' if a1['sound'] else 'silent'} {a1['lo']}..{a1['hi']} ({a1['changes']}/{a1['n']} changes)   game {'SOUND ' if a2['sound'] else 'silent'} {a2['lo']}..{a2['hi']} ({a2['changes']}/{a2['n']})", flush=True)
    act(['Escape', 2, 'Escape', 2, 'Escape', 2, 'Escape', 4]) if cmd.startswith('dos ') else time.sleep(max(0, t0 + busy + 8 - time.time())); json.dump(R, open(f'res64/{tag}_wa.json', 'w'), indent=1)
