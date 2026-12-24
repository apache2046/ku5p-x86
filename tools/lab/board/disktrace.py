"""disktrace.py <name> <bitstream> [scenario,...]: boots a fresh image with the disk server's trace, runs the scenarios (boot is always the first), shuts Windows down; .build/lab/board/trace/<name>.bin and .json (marks: name, seconds)"""
import os, labpath; labpath.cd('board')
import json, subprocess, sys, time
name, bit = sys.argv[1], os.path.abspath(sys.argv[2]); what = sys.argv[3].split(',') if len(sys.argv) > 3 else ['sc', 'ra', 'quake2', 'doom', 'copy', 'apps']; os.makedirs('trace', exist_ok=True); F = f'trace/{name}.bin'; M = []; PY = [sys.executable, '-B']
def mark(s): M.append((s, time.monotonic())); print(s, flush=True); json.dump(M, open(f'trace/{name}.json', 'w'))
def go(*a, n=2): r = subprocess.run(PY + list(a), capture_output=True, text=True); print('  ' + '\n  '.join((r.stdout or r.stderr[-400:]).strip().split('\n')[-n:]), flush=True)
mark('boot'); go('start.py', bit, '--image', 'img/lab.img', '--fresh', '--trace', F); time.sleep(8); mark('idle'); time.sleep(5)
import run
from bd import B
b = B()
def dos(cmd, sec, keys=()):
    go('opendos.py', n=1); b.type('d:\ncd \\\n' + cmd + '\n', 0.02); time.sleep(sec)
    for k in keys: b.key(k, delay=1.2)
    time.sleep(1.5); b.type('exit\n', 0.02); time.sleep(2)
if 'sc' in what:
    mark('StarCraft: start'); import sc; run.start('d:\\bwstart.exe', b); time.sleep(12)
    for _ in range(14):
        b.key('Space', delay=1.2)
        if sc.state() != 'other': break
    b.key('KeyS', delay=3); b.key('KeyE', delay=3); b.key('KeyO', delay=3); mark('StarCraft: load a replay'); print(' ', sc.load(0)); time.sleep(20); b.snap('trace/sc.png'); mark('StarCraft: leave'); go('scleave.py', n=1)
    b.snap('trace/sc2.png')
if 'ra' in what: mark('Red Alert: battle'); go('../t/ra95b.py', 'trace', '15', n=2); b.key('Escape', delay=2); b.snap('trace/ra.png')
if 'quake2' in what: mark('Quake II: demo'); run.start('d:\\grun 45 d:\\erag\\quake2\\quake2.exe +set vid_ref soft +set sw_mode 3 +set vid_fullscreen 1 +set s_initsound 0 +map demo1.dm2', b); time.sleep(52); b.snap('trace/q2.png')
if 'apps' in what:
    mark('Paint, Wordpad, Explorer'); run.start('mspaint', b); time.sleep(5); run.start('wordpad', b); time.sleep(5); run.start('explorer c:\\windows', b); time.sleep(5); b.snap('trace/apps.png')
    for _ in range(3): b.key('AltLeft', 'F4', delay=2)
if 'copy' in what: mark('copy 20 MB in a DOS box'); dos('md \\t1\ncopy /b d:\\bw\\*.mpq d:\\t1' if False else 'copy /b \\erag\\quake2\\baseq2\\pak0.pak \\t1.bin', 30)
if 'doom' in what: mark('Doom'); dos('cd \\erag\\doom\ndoom -timedemo demo1', 60, ('Enter',))
mark('shut down'); go('down.py', 'noexit', n=2)
mark('end')
