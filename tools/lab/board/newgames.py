"""newgames.py <tag> [game,...]: the games of games_a.img, games_b.img, games_c.img and games_d.img (tsfull, ut, ut512) that have a batch file D:\\NAME.BAT, one after the other from the desktop, with the same actions every time (the older games: wingames.py, moregames.py).
The way to the busy scene goes by what is on the screen, not only by time: 'see:<picture>:<seconds>' waits until the screen looks like the reference picture from QEMU (LAB/games_ref/<game>/<picture>.png), at most so long;
if it never does, the game is left and the result says at which picture it stopped ('try:' goes on all the same, 'gone:' waits until the picture has gone). A fourth part x0,y0,x1,y1 compares only this part of the screen. Frame rate and counters by JTAG, and the game's own number where it has one (log file read from the disk of the running PC).
Results: res64/<tag>_ng.json, frames/ng_<tag>_<game>_<n>.png, and the sheet ng_<tag>.png: the reference on the left, the board on the right. SLOW=n: pauses of 3 s and more, and the longest waits, n times as long"""
import os, labpath; labpath.cd('board')
import json, re, subprocess, sys, time
sys.path.insert(0, '.')
import numpy as np
from PIL import Image, ImageDraw
import dosbox, pmu, run
from bd import B
from gfile import Guest
PROBE = labpath.W + '/tools/ku5_jtag_probe.py'; REF = labpath.LAB + '/games_ref'; SL = float(os.environ.get('SLOW', '1')); tag = sys.argv[1]; b = B(); os.makedirs('frames', exist_ok=True)


def cycles():
    """Unreal: 'Cycle #1: 7.03 FPS (...)' for every lap of the time demo"""
    return re.findall(r'Cycle #\d+: ([\d.]+) FPS', Guest().read('UNREAL/SYSTEM/UNREAL.LOG').decode('latin1'))
def aoe2():
    """Age of Empires II, LOGFPS: a line every 2 s or so in C:\\FPS.TXT, first column the clock in ms, tenth column the mean rate; here the mean and the lowest of the last 40 s before the game was left (the menus are in there, too, but come first)"""
    L = [[float(x) for x in l.split(',')[:10]] for l in Guest(part=32256).read('FPS.TXT').decode('latin1').replace('\r', '').split('\n') if l.count(',') > 20]; Z = [l[9] for l in L if l[0] > L[-1][0] - 40000 and l[9] > 0]; return f'mean {sum(Z) / len(Z):.1f}, lowest {min(Z):.0f} ({len(Z)} lines)'

def ut():
    """Unreal Tournament: the recorded fight, from the log, which is written when the game ends: frames, seconds, lowest, highest and mean rate. (The game also counts its menus: a few frames; FPS.TXT next to the log has the mean, lowest and highest rate of the last count)"""
    L = re.findall(r'(\d+) frames rendered in ([\d.]+) seconds\. Min ([\d.]+) Max ([\d.]+) Avg ([\d.]+)', Guest().read('UT/SYSTEM/UNREALTOURNAMENT.LOG').decode('latin1')); x = max(L, key=lambda x: int(x[0]), default=('0',) * 5); return ('' if int(x[0]) > 200 else 'NOT COMPLETE: ') + '%s frames in %s s, lowest %s, highest %s, mean %s fps' % x


# batch file, longest time in s (GRUN ends the game then), steps to the busy scene, reference picture of the scene, seconds measured, actions meanwhile, steps to leave the game, own number (read after the game has ended)
G = {
 'mdk':    ('mdk95', 200, ['see:menu:60', 1, 'ArrowDown', 'Enter', 2.5, 'ArrowUp', 'ArrowUp', 'ArrowUp', 'see:options:10', 'Enter', 32], 'performance', 6, [], ['Escape', 2, 'Escape', 2, 'ArrowDown', 'Enter', 3], None),       # the number is in the picture: This Machine
 'bgdemo': ('bgdemo', 420, ['see:loading:200', 45], None, 60, [], ['Escape', 4, 'Escape', 4, 'Escape', 8], None),                                 # plays by itself: always the same scenes; no key: an Escape after the films ends the demo
 'd2demo': ('d2demo', 300, ['see:title:60', '@400,207', 'see:heroes:20', '@656,187', 1, '@416,555', 14, 'Enter', '=fps\n', 1.5], 'camp', 14, ['@560,120', 3, '@560,150', 3, '@120,300', 3, '@120,120', 3], ['Escape', 1.5, '@320,200', 'try:title:30', 1, '@400,551', 4, 'click', 4], None),
 'aoe2':   ('aoe2', 300, ['see:menu:60', '@370,105', 'see:single:10:440,90,760,480', '@606,453', 'see:saved:10', '@198,568', 'see:town:40', 3], 'town', 26, [10, '!1022,300', 3, '!2,300', 3, '!512,2', 3, '!512,766', 3, '!512,300', 2], ['F10', 1.5, '@520,260', 2, 'Enter', 5, 'Enter', 4, '@79,569', 4, 'click', 5, 'Escape', 5], aoe2),
 'aoe1':   ('aoe1', 300, ['see:menu:60', '@400,247', 'see:single:10', '@400,423', 'see:saved:10', '@149,569', 'see:battle:40', 1], 'battle', 14, [6, '!0,0', 0.3, '!798,240', 2, '!2,240', 2, '!400,240', 2], ['F10', 1.5, 'Enter', 2, 'Enter', 6, 'Enter', 4, '@700,580', 5, '@400,520', 6] + ['click', 6] * 4, None),
 'tsdemo': ('tsdemo', 260, ['see:menu:60', '@320,256', 'see:load:20', '@385,370', 'see:city:60:480,0,640,480', 3], None, 12, ['!320,478', 2, '!320,1', 2, '!638,240', 2, '!1,240', 2, '!320,240', 1], ['Escape', 1.5, '@320,296', 1.5, '@204,260', 5, '@320,392', 5], None),        # (the camera stands a little differently every time)
 'worms2': ('worms2', 300, ['see:title:60', 2, '@320,240', 'try:game:110', 1], 'game', 10, [], ['Escape', 2, '@169,184', 2, 'click', 9, 'Escape', 5], None),                    # hot seat: after a minute it is the other player's turn and the view moves on
 'tr2':    ('tr2', 150, [9, '@464,459', 'see:lara:60', 2], 'lara', 12, ['hold:ArrowUp:3', 'hold:ArrowLeft:1.5', 'hold:ArrowUp:3', 'hold:ArrowRight:1.5'], ['AltLeft+F4', 4, '@400,478', 4], None),
 'tr2b':   ('tr2b', 150, [9, '@464,459', 'see:venice:60', 2], 'venice', 12, ['hold:ArrowUp:3', 'hold:ArrowLeft:1.5', 'hold:ArrowUp:3', 'hold:ArrowRight:1.5'], ['AltLeft+F4', 4, '@400,478', 4], None),
 'fallout': ('fallout', 260, ['try:register:40:160,186,640,414', '@480,388', 'try:forfeit:20:160,240,640,361', '@490,336', 4, '@20,460', 4, '@20,460', 4, '@20,460', 'see:menu:60', '@438,98', 5, '@89,330', 4, 'Enter', 'see:junktown:60', 2], 'junktown', 12, ['!2,200', 2.5, '!638,200', 2.5, '!320,2', 2.5, '!320,200', 1], ['F10', 1.5, 'KeyY', 6, '@438,221', 4] + ['click', 3] * 4, None),          # the films are skipped by clicks at an empty place: an Escape too many would leave the menu again
 'tsfull': ('tsfull', 420, ['see:choice:120', 1, '@244,300', 'see:menu:60:320,245,480,455', 1, '@400,288', 'see:load:20', '@466,429', 'see:fight:180:0,40,500,480'], 'fight', 10, [], ['Escape', 'try:pause:15:245,185,557,415', '@400,355', 'try:sure:15:208,247,592,352', '@285,320', 'try:skirmish:60', 1, '@646,464', 'try:menu:60:320,245,480,455', 1, '@168,472', 6], None),          # saved game KU3: our infantry goes to the right against the blue walkers and tanks, 800x600x16
 'ut':     ('utbench', 600, ['see:connect:240', 'gone:connect:120', 1], None, 15, [16, 'see:end:480'], ['Tab', 0.6, '=exit\n', 6], ut),                                  # recorded fight of 15 computer players on Deck 16, every recorded step is one picture: always the same pictures; a faster machine is ready earlier
 'ut512':  ('utben512', 600, ['try:connect512:90', 'gone:connect512:120', 1], None, 15, [16, 'try:end512:240'], ['Tab', 0.6, '=exit\n', 6], ut),          # (these two pictures are scaled from 640x480, QEMU's card does not have this mode: if they are not recognised the game is left after the longest time, the result counts all the same)
 'smac':   ('smac', 200, [10, 'Enter', 'see:menu:60', '@608,195', 15, 'Enter', 3, 'Enter', 3, 'Enter', 3], None, 10, ['hold:ArrowRight:2', 'hold:ArrowDown:2', 'hold:ArrowLeft:2'], [], None),                                  # another map every time
 'unreal': ('unreal', 330, [35, 'Tab', 0.6, '=timedemo 1 1 2\n', 40], None, 10, [150], [], cycles),
}
what = sys.argv[2].split(',') if len(sys.argv) > 2 else list(G); R = {}; P = []


def grey(f, box=None): im = Image.open(f).convert('L'); a = np.asarray((im.crop(box) if box else im).resize((80, 60), Image.BOX)).astype(float).ravel(); return im.size, (a - a.mean()) / (a.std() + 1e-9)
def like(f, game, name, box=None):
    """1 = the same picture, 0 = nothing in common; -1 = another size. Grey, reduced to 80x60: moving figures and the bits of the colours do not count"""
    (s, a), (z, r) = grey(f, box), grey(f'{REF}/{game}/{name}.png', box); return round(float((a * r).mean()), 3) if s == z else -1
class Stop(Exception): pass


def go(game, A):
    last = seen = None
    for a in A:
        if isinstance(a, (int, float)): time.sleep(a * SL if a >= 3 else a)
        elif a == 'click': b.mouse(0, 0, click=True)                 # where the pointer is
        elif a[:5] == 'gone:':
            _, name, most = a.split(':'); t = time.time()
            while b.snap('ng.png') and like('ng.png', game, name) > 0.9 and time.time() - t < float(most) * SL: time.sleep(0.3)
        elif a[:4] in ('see:', 'try:'):
            _, name, most, *box = a.split(':'); box = tuple(map(int, box[0].split(','))) if box else None; most = float(most) * SL; t = tc = time.time(); c = best = -1
            while c <= 0.9 and time.time() - t < most:
                time.sleep(0.4); ok = b.snap('ng.png'); c = like('ng.png', game, name, box) if ok else -1
                if c > 0.9 and seen and seen != name and like('ng.png', game, seen, box) > c: c = 0.9          # two similar menus: it is still the one before
                best = max(best, c)
                if c <= 0.9 and ok and last and seen and time.time() - tc > max(4, most / 5) and like('ng.png', game, seen) > 0.9: b.click(*last); tc = time.time()          # still the picture before the click: a menu that has just come up may not take one
            if c <= 0.9 and a[0] == 't': continue
            if c <= 0.9: raise Stop(f'never saw {name} in {most:.0f} s (likeness at most {best})')
            shot(game, name); time.sleep(1); seen, last = name, None
        elif a[0] == '=': b.type(a[1:], 0.03)
        elif a[0] == '@': last = tuple(map(int, a[1:].split(','))); b.click(*last)
        elif a[0] == '!': b.move(*map(int, a[1:].split(',')))
        elif a.startswith('hold:'): b.key(*a.split(':')[1].split('+'), hold=float(a.split(':')[2]))
        else: b.key(*a.split('+'), delay=0.4)


def value(own):
    try: return own()
    except Exception: return None
def shot(game, ref=None):
    n = sum(p[0] == game for p in P); f = f'frames/ng_{tag}_{game}_{n}.png'; s = b.snap(f); c = like(f, game, ref) if ref else None; P.append((game, f, ref, c, s)); return s, c
def desk(): return dosbox.desktop(dosbox.pic(b))


def play(game):
    bat, most, steps, ref, sec, during, leave, own = G[game]; t0 = time.time(); r = R[game] = {}; most = int(most * SL)
    if not desk(): b.key('Escape', delay=1)
    if not desk(): r['stopped'] = 'the desktop is not there'; return
    old = value(own) if own in (cycles, ut) else None; run.start(f'command /c d:\\{bat}.bat {most}', b); time.sleep(2)          # (command /c: started directly, every batch file leaves a DOS window "Finished" on the desktop)
    try:
        go(game, steps); r['size'], r['likeness'] = shot(game, ref); p = subprocess.Popen(['python3', '-B', PROBE, '--fps', str(sec)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        z = (640, 480) if r['size'] and int(r['size'][0]) <= 640 else (800, 600); rec = subprocess.Popen([labpath.W + '/.build/bin/uvcrgb', 'rec', f'{labpath.LAB}/hdmi/ng_{tag}_{game}.rgb', os.environ['NG_REC'], *map(str, ((1280 - z[0]) // 2, (720 - z[1]) // 2, *z))], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) if os.environ.get('NG_REC') else None          # (NG_REC=<seconds>: HDMI is recorded meanwhile, for tools/hdmicap/tears.py)
        go(game, during); o = p.communicate()[0]; rec and rec.wait(); open(f'res64/{tag}_{game}_probe.txt', 'w').write(o)          # (all counters)
        for i in range(int(os.environ.get('NG_SNAP', 0))):          # (NG_SNAP=<n>: snapshots of the scene for the simulator, SNAP.EXE has to be resident: lab/ck/<tag>_<game><n>)
            if not i: open(f'res64/{tag}_{game}_pmu.txt', 'w').write(subprocess.run(['python3', '-B', PROBE, '--pmu', '5'], capture_output=True, text=True).stdout)
            b.snap(f'frames/{tag}_{game}{i + 1}.png'); q = subprocess.run([sys.executable, '-B', 'snap.py', 'take', f'{tag}_{game}{i + 1}', '--key'], capture_output=True, text=True); print('  ', (q.stdout + q.stderr).strip().split('\n')[-1][:150], flush=True); time.sleep(2.5)
        x = pmu.read(o); r.update({k: x[k] for k in ('fps', 'ipc', 'mips')}); r.update({} if x['valid'] else {'counters': 'not valid: ' + x['reason']})          # (all of the whole window)
        shot(game)
    except Stop as e: r['stopped'] = str(e); shot(game)
    try: go(game, leave)
    except Stop: pass
    t = time.time()
    while not desk() and time.time() - t0 < most + 40 * SL: time.sleep(2)
    if not desk(): r['desktop'] = 'not back'; shot(game)
    if own:
        try: r['own'] = own()
        except Exception as e: r['own'] = f'no log ({e})'
        if own in (cycles, ut) and r['own'] == old: r['own'] = f'old log {old}'
    r['seconds'] = round(time.time() - t0)


for g in what:
    try: play(g)
    except Exception as e: R[g]['error'] = repr(e)[:200]
    r = R[g]; print(f"{g:8} " + (f"{r.get('fps')} fps  ipc {r.get('ipc')}  {'x'.join(r['size'] or '?')}  likeness {r['likeness']}" if 'size' in r else 'NOT MEASURED') + ''.join(f'  {k}: {r[k]}' for k in ('own', 'counters', 'stopped', 'desktop', 'error') if r.get(k)) + f"  ({r.get('seconds')} s)", flush=True)
    json.dump({'games': R, 'pictures': P}, open(f'res64/{tag}_ng.json', 'w'), indent=1)
    if r.get('desktop'): print('the desktop did not come back: restart the PC (start.py --fresh) and go on with the rest', flush=True); break
W, H = 320, 240; L = [p for p in P if p[4]]; c = 2; o = Image.new('RGB', (2 * W * c, (H + 14) * max(1, (len(L) + c - 1) // c))); D = ImageDraw.Draw(o)
for k, (g, f, ref, n, s) in enumerate(L):
    x, y = 2 * W * (k % c), (H + 14) * (k // c); D.text((x + 3, y + 1), f"{g}: {ref or 'no reference'}  {'x'.join(s)}  likeness {n}", fill=(255, 255, 0))
    for i, q in enumerate((f'{REF}/{g}/{ref}.png' if ref else None, f)):
        if q and os.path.exists(q): o.paste(Image.open(q).convert('RGB').resize((W, H)), (x + i * W, y + 14))
o.save(f'ng_{tag}.png'); print(len(L), f'pictures in ng_{tag}.png (left QEMU, right this run)')
