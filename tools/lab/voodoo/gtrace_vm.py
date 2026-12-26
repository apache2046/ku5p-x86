"""gtrace_vm.py prep ut|un | run ut|un SECONDS 'command line' [picture interval] | get ut|un FILE OUT | dir ut|un DIR : the QEMU guests of the trace (images in voodoo/trace/vm; own clones).
prep: C: with the Cirrus driver (games_vm/ga.img), D: of vd_games_d (Unreal Tournament) or vd_games_a (Unreal) without the big other games, the logging glide2x.dll next to the program and in GTESTS.
run: starts, waits for the desktop, types the command, pictures to trace/vm/<name>_NN.png; ends when D:\\GDONE.TXT shows up on the screen? no: after SECONDS or when the picture shows the desktop again (after 30 s)"""
import os, subprocess, sys, time
import labpath
sys.path.insert(0, labpath.W + '/tools/lab/board'); import qbd
L = labpath.LAB; O = L + '/voodoo/trace'; V = qbd.V = O + '/vm'; os.makedirs(V, exist_ok=True); D = 314572800; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); I = L + '/board/img/'
SRC = {'ut': ('vd_games_d.img', ['TS', 'BENCH', 'ERA'], 'UT/SYSTEM'), 'un': ('vd_games_a.img', ['TSDEMO', 'SMAC', 'AOE2', 'D2DEMO', 'AOE1', 'MDK', 'BGDEMO', 'WORMS2', 'FALLOUT', 'TR2', 'TR2B'], 'UNREAL/SYSTEM')}
def m(*a, ok=False): r = subprocess.run(a, env=E, capture_output=True, text=True, errors='replace'); assert ok or r.returncode == 0, (a, r.stderr[-300:]); return r.stdout
def put(n, data, to):
    p = f'{V}/{n}.put'; open(p, 'wb').write(data); m('mcopy', '-D', 'o', '-i', f'{V}/{n}.img@@{D}', p, '::/' + to); os.remove(p)
def prep(n):
    src, dele, sysd = SRC[n]; f = f'{V}/{n}.img'; os.path.exists(f) and os.remove(f); m('cp', '-c', I + src, f); g = L + '/games_vm/ga.img'
    assert open(g, 'rb').read(512)[446:510] == open(f, 'rb').read(512)[446:510], 'other partitions'
    with open(g, 'rb') as s, open(f, 'r+b') as h:
        left = D
        while left: x = s.read(min(left, 1 << 22)); h.write(x); left -= len(x)
    for d in dele: m('mdeltree', '-i', f'{f}@@{D}', '::/' + d, ok=True)
    dll = open(O + '/glide2x_trace.dll', 'rb').read()
    for d in (sysd, *(['GTESTS'] if n == 'ut' else [])): put(n, dll, d + '/GLIDE2X.DLL')
    print(n, 'ready;', [x.strip() for x in m('mdir', '-i', f'{f}@@{D}', '::/').split('\n') if 'free' in x])
def run(n, sec, cmd, every=20):
    b = qbd.start(n); t0 = time.time(); print('desktop after', b.desktop(240), 's', flush=True); b.snap(f'{V}/{n}_desk.png'); b.key('Escape'); b.key('MetaLeft', 'KeyR', delay=3); b.type(cmd + '\n'); t = time.time(); k = 0; quiet = 0
    while time.time() - t < sec:
        time.sleep(every); s = b.snap(f'{V}/{n}_{k:02d}.png'); d = b.desk(); print(round(time.time() - t), 's', *s, 'desktop' if d else '', flush=True); k = (k + 1) % 60; quiet = quiet + 1 if d else 0
        if quiet >= 3 and time.time() - t > 45: break
    time.sleep(8); b.q('quit'); time.sleep(2); print('ended after', round(time.time() - t0), 's')
if __name__ == '__main__':
    a = sys.argv[1:]
    if a[0] == 'prep': prep(a[1])
    if a[0] == 'run': run(a[1], int(a[2]), a[3], int(a[4]) if len(a) > 4 else 20)
    if a[0] == 'get': m('mcopy', '-o', '-n', '-i', f'{V}/{a[1]}.img@@{D}', '::/' + a[2], a[3]); print(a[3], os.path.getsize(a[3]))
    if a[0] == 'dir': print(m('mdir', '-i', f'{V}/{a[1]}.img@@{D}', '::/' + a[2]))
