"""deskicons.py list <image>                 what gets an icon on the desktop of that image (lab, games_a, games_c, games_d, apps; vd_<name>: the same with the driver of the 3D card)
deskicons.py make <bitstream> <image>...      board: a copy of the image, Windows makes the shortcuts itself (MKLNK.EXE), shut down, the changes are written into the copy: img/desk_<image>.img; a picture of the desktop: desk_<image>.png
deskicons.py try <bitstream> <image> [names]  board: starts every shortcut of img/desk_<image>.img the way a double click does, a picture after a while (frames/icon_<image>_<name>.png and one sheet); GRUN, started before it, ends it
The test programs use the images without icons (more icons = other places on the desktop); ./ku5 start makes the user's own disk from img/desk_<image>.img.
Icons of DOS games are made from our own pictures of the games: .build/lab/desktop/<name>.png -> 32x32, 256 colours"""
import os, labpath; labpath.cd('board')
import glob, struct, subprocess, sys, time
import numpy as np
from PIL import Image
sys.path[:0] = ['.', labpath.W + '/tools/lab/guest']
from play import Img
PY = labpath.LAB + '/venv/bin/python'; PIX = labpath.LAB + '/desktop'; os.makedirs(PIX, exist_ok=True); E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); WAIT = 'start /m d:\\grun %d -'
# name (also of the icon's picture), title on the desktop, directory on D:, program that has to be there, how it starts: a Windows program with arguments, or 'dos <command>'; seconds until something is to be seen; registry file
T = [('starcraft', 'StarCraft Brood War', 'BW', 'BWSTART.EXE', '\\bwstart.exe', 22, ''), ('redalert', 'Red Alert', 'RA95', 'RA95.EXE', 'ra95.exe', 25, ''), ('diablo', 'Diablo', 'DIABLO', 'DEVILU~1.EXE', 'devilu~1.exe', 22, ''),
     ('warcraft', 'WarCraft', 'WAR1', 'WAR.EXE', 'dos war.exe', 20, ''), ('war2', 'WarCraft II', 'WAR2', 'RUN.BAT', 'dos run.bat', 25, ''),
     ('aoe1', 'Age of Empires', 'AOE1', 'EMPIRES.EXE', 'empires.exe nostartup', 22, 'AOE1'), ('aoe2', 'Age of Empires II', 'AOE2', 'EMPIRES2.EXE', 'empires2.exe nostartup', 25, 'AOE2'), ('diablo2', 'Diablo II', 'D2DEMO', 'DIABLO~1.EXE', 'diablo~1.exe', 30, 'D2DEMO'),
     ('worms2', 'Worms 2', 'WORMS2', 'WORMS2~1.EXE', 'worms2~1.exe', 25, 'WORMS2'), ('alpha', 'Alpha Centauri', 'SMAC', 'TERRAN.EXE', 'terran.exe', 25, ''), ('unreal', 'Unreal', 'UNREAL\\SYSTEM', 'UNREAL.EXE', 'unreal.exe', 40, ''),
     ('fallout', 'Fallout', 'FALLOUT', 'FALLDEMO.EXE', 'falldemo.exe', 25, ''), ('tombraider', 'Tomb Raider II', 'TR2', 'TOMB2.EXE', 'tomb2.exe', 25, ''), ('tombraider2', 'Tomb Raider II Venice', 'TR2B', 'TOMB2.EXE', 'tomb2.exe', 25, ''),
     ('tiberian', 'Tiberian Sun Demo', 'TSDEMO', 'SUN.EXE', 'sun.exe', 30, ''), ('tsfull', 'Tiberian Sun', 'TS', 'GAME.EXE', 'game.exe', 35, 'TSFULL'), ('ut', 'Unreal Tournament', 'UT\\SYSTEM', 'UNREAL~1.EXE', 'unreal~1.exe', 45, 'UT'),
     ('mdk', 'MDK', 'MDK', 'MDKDEM95.EXE', 'mdkdem95.exe', 22, ''), ('baldur', "Baldur's Gate", 'BGDEMO', 'BALDUR.EXE', 'baldur.exe', 25, ''), ('tribes', 'Starsiege Tribes', 'TRIBES', 'TRIBES.EXE', 'tribes.exe -host raindance', 55, ''),
     ('heroes3', 'Heroes III', 'HEROES3', 'H3DEMO.EXE', 'h3demo.exe', 30, ''), ('caesar3', 'Caesar III', 'CAESAR3', 'C3.EXE', 'c3.exe', 30, ''), ('hospital', 'Theme Hospital', 'THOSP', 'HOSP95.EXE', 'hosp95.exe', 25, ''), ('outpost2', 'Outpost 2', 'OUTPOST2', 'OUTPOST2.EXE', 'outpost2.exe', 22, ''),
     ('halflife', 'Half-Life Uplink', 'UPLINK', 'HLDEMO.EXE', 'hldemo.exe -nosierra -vid_mode 3', 40, ''), ('nfs', 'Need for Speed', 'NFS1', 'RUNSB16.BAT', 'dos runsb16.bat', 30, ''), ('trucks', 'Monster Truck Madness', 'MTM', 'MONSTERX.EXE', 'monsterx.exe', 30, ''),
     ('gta', 'GTA', 'GTA', 'GTADEMO.BAT', 'dos gtademo.bat', 25, ''), ('duke3d', 'Duke Nukem 3D', 'DUKE3D', 'DUKE640.BAT', 'dos duke640.bat', 25, ''), ('shadow', 'Shadow Warrior', 'SWSW', 'SW640.BAT', 'dos sw640.bat', 25, ''), ('derby', 'Destruction Derby', 'DDEMO', 'DEMO.EXE', 'dos demo.exe', 25, ''),
     ('doom', 'Doom', 'ERAG\\DOOM', 'DOOM.EXE', 'dos doom.exe', 18, ''), ('heretic', 'Heretic', 'ERAG\\HERETIC', 'HERETIC.EXE', 'dos heretic.exe', 18, ''), ('hexen', 'Hexen', 'ERAG\\HEXEN', 'HEXEN.EXE', 'dos hexen.exe', 22, ''),
     ('strife', 'Strife', 'ERAG\\STRIFE', 'STRIFE.EXE', 'dos strife.exe', 20, ''), ('quake', 'Quake', 'ERAG\\QUAKE', 'QUAKE.EXE', 'dos quake.exe', 20, ''), ('quake2', 'Quake II', 'ERAG\\QUAKE2', 'QUAKE2.EXE', 'quake2.exe', 25, ''), ('zsnes', 'ZSNES', 'ZSNES', 'GAME.BAT', 'dos game.bat', 18, ''),
     ('winamp', 'Winamp', 'WINAMP', 'WINAMP.EXE', 'winamp.exe', 12, ''), ('vdub', 'VirtualDub', 'VDUB', 'VIRTDUB.EXE', 'virtdub.exe', 10, '')]
SETUP = {'tombraider': 'd:\\tr2\\tomb2.exe -setup', 'tombraider2': 'd:\\tr2b\\tomb2.exe -setup'}          # these ask for their settings at the first start, or fail with those of the other one: make opens the window once and says OK (Enter), the last window is closed, too
OUT = {('games_a', 'aoe2'), ('vd_games_a', 'aoe2'), ('vd_games_c', 'halflife')}                                                    # DirectPlay is not on that image: the game does not start there


def games(im, f=None):
    g = Img(f or f'img/{im}.img'); R = []
    for t in T:
        n, title, d, p, cmd, sec, reg = t
        try: L = {e[0].upper() for e in g.ls(d.replace('\\', '/'))} | ({e[0].upper() for e in g.ls('')} if p == 'BWSTART.EXE' else set())
        except Exception: continue
        if p in L and (im, n) not in OUT: R.append(t)
    return R


def ico(png, out):
    """a 32x32 icon with 256 colours (the format of Windows 95: palette, picture from below, mask) from the middle of a picture"""
    a = Image.open(png).convert('RGB'); w, h = a.size; s = min(w, h); a = a.crop(((w - s) // 2, (h - s) // 2, (w + s) // 2, (h + s) // 2)).resize((32, 32), Image.LANCZOS).quantize(256); p = (a.getpalette() + [0] * 768)[:768]; x = np.asarray(a)[::-1]
    d = struct.pack('<IiiHHIIiiII', 40, 32, 64, 1, 8, 0, 1024 + 128, 0, 0, 256, 0) + b''.join(bytes((p[3 * i + 2], p[3 * i + 1], p[3 * i], 0)) for i in range(256)) + x.tobytes() + bytes(128)
    open(out, 'wb').write(struct.pack('<HHHBBBBHHII', 0, 1, 1, 32, 32, 0, 0, 1, 8, len(d), 22) + d)


def lst(im):
    """the list for MKLNK.EXE, the icon files that belong to it"""
    L = []; I = []; H = games(im)
    for n, title, d, p, cmd, sec, reg in H:
        if reg: L.append(f'!regedit /s d:\\reg\\{reg}.reg')
    for n, title, d, p, cmd, sec, reg in H:
        own = f'{PIX}/{n}.png'; dos = cmd.startswith('dos ')
        if os.path.exists(own): ico(own, f'{PIX}/{n.upper()[:8]}.ICO'); I.append(n.upper()[:8]); icon = f'D:\\ICONS\\{n.upper()[:8]}.ICO'
        else: icon = 'C:\\WINDOWS\\SYSTEM\\PIFMGR.DLL' if dos else ''
        if n == 'starcraft': icon = 'D:\\BW\\STARCR~1.EXE'
        if dos: L.append(f'{title}|D:\\ICONS\\RUNDOS.EXE|D:\\{d} {cmd[4:]}|D:\\{d}|{icon}|0|1')
        else: x, _, a = cmd.partition(' '); x = 'D:' + x if x[0] == '\\' else f'D:\\{d}\\{x}'; L.append(f'{title}|{x}|{a}|D:\\{d}|{icon}|0|1')
    return L, I


def start(bit, img, *more):
    r = subprocess.run([PY, '-B', 'start.py', bit, '--image', img, *more], capture_output=True, text=True); assert r.returncode == 0, r.stdout[-400:] + r.stderr[-300:]
    from bd import B
    return B()


def merge(img):
    """the changes (<img>.cow: sector number, 512 bytes; later ones count) are written into the image"""
    a = np.fromfile(img[:-4] + '.cow', np.uint8); a = a[:len(a) // 516 * 516].reshape(-1, 516)
    with open(img, 'r+b') as f:
        for s, d in zip(a[:, :4].copy().view('<u4').ravel().tolist(), a[:, 4:]): f.seek(s * 512); f.write(d.tobytes())
    for x in glob.glob(img[:-4] + '.cow*'): os.remove(x)
    return len(a)


def make(bit, im):
    import run
    out = f'img/desk_{im}.img'; tmp = f'img/n_desk_{im}.img'; L, I = lst(im); subprocess.run(['cp', '-c', f'img/{im}.img', tmp], check=True); [os.remove(x) for x in glob.glob(tmp[:-4] + '.cow*')]
    open('ICONS.LST', 'w', newline='').write('\r\n'.join(L) + '\r\n'); c = lambda *a: subprocess.run(a, env=E, capture_output=True, text=True); c('mmd', '-i', tmp + '@@314572800', '::/ICONS')
    for f in ['ICONS.LST', labpath.LAB + '/guest/MKLNK.EXE', labpath.LAB + '/guest/RUNDOS.EXE'] + [f'{PIX}/{i}.ICO' for i in I]: r = c('mcopy', '-D', 'o', '-i', tmp + '@@314572800', f, '::/ICONS/' + os.path.basename(f)); assert r.returncode == 0, r.stderr
    b = start(bit, tmp); run.start('d:\\icons\\mklnk.exe', b); time.sleep(12); b.key('Escape', delay=0.5)
    for g in games(im):
        if g[0] in SETUP: run.start(SETUP[g[0]], b); time.sleep(10); b.key('Enter'); time.sleep(6); b.key('Enter'); time.sleep(4); print('   settings of', g[1])
    r = subprocess.run([PY, '-B', 'down.py', 'noexit'], capture_output=True, text=True).stdout; assert 'safe to turn off' in r, r
    subprocess.run([PY, '-B', labpath.W + '/tools/ku5_jtag_probe.py', '--ctrl', '1'], capture_output=True); time.sleep(1)
    for l in subprocess.run(['pgrep', '-f', 'ku5_server.py --disk ' + os.path.abspath(tmp)], capture_output=True, text=True).stdout.split(): subprocess.run(['kill', l])
    time.sleep(2); n = merge(tmp); g = Img(tmp); log = g.read('ICONS/ICONS.LOG').decode('latin1').replace('\r', ''); print(log)
    q = subprocess.run(['python3', '-B', 'fsckimg.py', tmp], capture_output=True, text=True).stdout; print(q.strip()); assert q.count('clean') == 2 and ' 0 problems' in log, 'not put in place: ' + tmp
    os.replace(tmp, out); print(out, n, 'sectors written,', log.count('\nok '), 'icons')


def attempt(bit, im, only):
    import dosbox, run
    from bd import B
    src = f'img/desk_{im}.img'; b = start(bit, src, '--fresh'); b.snap(f'desk_{im}.png'); H = [t for t in games(im, src) if not only or t[0] in only]; F = []
    for n, title, d, p, cmd, sec, reg in H:
        t0 = time.time(); most = sec + 17; run.start(WAIT % most, b); time.sleep(2.5); run.start(f'"C:\\WINDOWS\\Desktop\\{title}.lnk"', b); time.sleep(sec); f = f'frames/icon_{im}_{n}.png'; s = b.snap(f); a = np.asarray(Image.open(f).convert('RGB')).astype(int) if s else None; still = s and dosbox.desktop(a); F.append((n, f, s)); print(f'{n:12s} {s} {"DESKTOP: nothing to be seen of it" if still else ""}', flush=True)
        while time.time() - t0 < most + 40:
            time.sleep(2)
            if time.time() - t0 > most + 5 and dosbox.desktop(dosbox.pic(b)): break
        else: print('   the desktop does not come back: started again'); b = start(bit, src, '--fresh')
    subprocess.run([PY, '-B', '../t/sheet.py', f'icons_{im}.png', '5', *[f for _, f, s in F if s]]); print(f'icons_{im}.png')


if __name__ == '__main__':
    c, *a = sys.argv[1:] or ['']
    if c == 'list': L, I = lst(a[0]); print('\n'.join(L)); print(len(L), 'lines, own icons:', I)
    elif c == 'make': [make(os.path.abspath(a[0]), im) for im in a[1:]]
    elif c == 'try': attempt(os.path.abspath(a[0]), a[1], a[2].split(',') if len(a) > 2 else None)
    else: print(__doc__)
