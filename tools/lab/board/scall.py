"""scall.py <tag> [x16,fight,mass,prof]: all StarCraft measurements exactly as for v6.4, starting from the desktop: replays BOTA and LONG at x16, the BOTA fight at 1x (60 s), the 200 v 200 battle
three times (8 windows of 5 s); pictures of every step; a profile (addresses) in the fight"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
import run, sc
b = sc.b; tag = sys.argv[1]; what = sys.argv[2].split(',') if len(sys.argv) > 2 else ['x16', 'fight', 'mass']; PY = [sys.executable, '-B']
def go(*a, n=12):
    r = subprocess.run(PY + list(a), capture_output=True, text=True); print('\n'.join((r.stdout or r.stderr[-800:]).strip().split('\n')[-n:]), flush=True)
t0 = time.time()
def green(a, x0, y0, x1, y1): r = a[y0:y1, x0:x1]; return float(((r[..., 1] > 130) & (r[..., 1] > r[..., 0] + 60) & (r[..., 1] > r[..., 2] + 60)).mean())
def mainmenu():
    """is the main menu there? (Escape skips the intro, but in the menu it means Exit)"""
    a = sc.im(f'suite_{tag}_0.png'); return a.shape[:2] == (480, 640) and min(green(a, 150, 110, 286, 130), green(a, 488, 320, 530, 338), green(a, 77, 190, 192, 208)) > 0.08
for attempt in range(3):
    if sc.state() != 'other': break
    b.key('Escape', delay=1); b.key('Escape', delay=1); run.start('d:\\bwstart.exe', b); time.sleep(12); t1 = time.time(); ok = False
    while time.time() - t1 < 60:
        ok = mainmenu()
        if ok: break
        b.key('Space', delay=1.5)                      # (skips the intro as well, and does nothing in the menu or on the desktop)
    print('main menu' if ok else 'no main menu', f'{time.time() - t1 + 12:.0f} s after the start', flush=True)
    if not ok: b.key('Enter', delay=1); continue
    b.snap(f'suite_{tag}_menu.png'); b.key('KeyS', delay=3); b.key('KeyE', delay=3); b.key('KeyO', delay=3); b.snap(f'suite_{tag}_ep.png')
if sc.state() == 'other': sys.exit('StarCraft does not run')
if 'x16' in what:
    for i in (0, 1): go('screplay.py', str(i), tag, n=1); go('ana.py', f'res_{tag}_{i}.json'); time.sleep(3)
if 'fight' in what: go('sc1x.py', '0', tag, '0.68', '66', '437', '60')
if 'prof' in what: go('prof.py', '20', f'prof_{tag}_fight.npy', n=14)
if 'mass' in what:
    s = sc.state()
    if s == 'game':
        for _ in range(6): b.key('KeyD', delay=0.15)
        time.sleep(1); b.key('F10', delay=1.5); b.key('KeyE', delay=1.5); b.key('KeyE', delay=1.5); b.key('KeyE', delay=5)
    elif s == 'finished': b.key('KeyX', delay=4)
    b.snap(f'suite_{tag}_before_mass.png')
    if sc.state() == 'list': b.key('KeyC', delay=3)
    b.snap(f'suite_{tag}_before_mass2.png'); go('mass.py', tag, '8', '--nav'); go('mass.py', tag + 'b', '8', '--restart'); go('mass.py', tag + 'c', '8', '--restart')
print(f'{time.time() - t0:.0f} s in all')
