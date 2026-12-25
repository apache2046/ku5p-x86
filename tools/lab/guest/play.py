"""play.py <image>...: puts D:\\PLAY.BAT on disk images (not on one that is running): "play" lists what is there, "play <name>" starts it. The list is made from the programs that are on the image"""
import os, subprocess, sys, tempfile
sys.path[:0] = [os.path.dirname(os.path.abspath(__file__)) + '/../board', os.path.dirname(os.path.abspath(__file__)) + '/..']
from gfile import Guest
# name, directory, program to look for, commands, what it is
G = [('starcraft', 'BW', 'STARCR~1.EXE', 'cd \\\nbwstart.exe', 'StarCraft Brood War 1.16.1'), ('redalert', 'RA95', 'RA95.EXE', 'ra95.exe', 'Red Alert (freeware)'), ('diablo', 'DIABLO', 'DEVILU~1.EXE', 'devilu~1.exe', 'Diablo (shareware data)'),
     ('warcraft', 'WAR1', 'WAR.EXE', 'war.exe', 'WarCraft'), ('warcraft2', 'WAR2', 'RUN.BAT', 'call run.bat', 'WarCraft II'), ('pal', 'PAL', 'PLAY.BAT', 'call play.bat', 'Chinese Paladin (PAL)'),
     ('aoe1', 'AOE1', 'EMPIRES.EXE', 'cd \\\ncall aoe1.bat', 'Age of Empires (trial)'), ('aoe2', 'AOE2', 'EMPIRES2.EXE', 'cd \\\ncall aoe2.bat', 'Age of Empires II (trial)'), ('diablo2', 'D2DEMO', 'DIABLO~1.EXE', 'cd \\\ncall d2demo.bat', 'Diablo II (demo)'),
     ('worms2', 'WORMS2', 'WORMS2~1.EXE', 'cd \\\ncall worms2.bat', 'Worms 2 (demo)'), ('alpha', 'SMAC', 'TERRAN.EXE', 'cd \\\ncall smac.bat', 'Alpha Centauri (demo)'), ('unreal', 'UNREAL', '', 'cd \\\ncall unreal.bat', 'Unreal Gold (demo)'),
     ('fallout', 'FALLOUT', 'FALLDEMO.EXE', 'falldemo.exe', 'Fallout (demo)'), ('tombraider', 'TR2', 'TOMB2.EXE', 'tomb2.exe', 'Tomb Raider II (demo)'), ('tombraider2', 'TR2B', 'TOMB2.EXE', 'tomb2.exe', 'Tomb Raider II (demo 2)'),
     ('tiberian', 'TSDEMO', 'SUN.EXE', 'sun.exe', 'C&C Tiberian Sun (demo)'), ('tiberian', 'TS', 'GAME.EXE', 'cd \\\ncall tsfull.bat', 'C&C Tiberian Sun (full)'), ('ut', 'UT', '', 'cd \\\ncall ut.bat', 'Unreal Tournament (full)'), ('mdk', 'MDK', 'MDKDEM95.EXE', 'mdkdem95.exe', 'MDK (demo)'), ('baldur', 'BGDEMO', 'BALDUR.EXE', 'baldur.exe', "Baldur's Gate (demo)"),
     ('tribes', 'TRIBES', 'TRIBES.EXE', 'tribes.exe -host raindance', 'Starsiege Tribes (freeware)'), ('heroes3', 'HEROES3', 'H3DEMO.EXE', 'h3demo.exe', 'Heroes III (demo)'), ('caesar3', 'CAESAR3', 'C3.EXE', 'c3.exe', 'Caesar III (demo)'),
     ('hospital', 'THOSP', 'HOSP95.EXE', 'hosp95.exe', 'Theme Hospital (demo)'), ('outpost2', 'OUTPOST2', 'OUTPOST2.EXE', 'outpost2.exe', 'Outpost 2 (demo)'), ('halflife', 'UPLINK', 'HLDEMO.EXE', 'hldemo.exe -nosierra -console -vid_mode 3', 'Half-Life Uplink (demo)'),
     ('nfs', 'NFS1', 'RUNSB16.BAT', 'call runsb16.bat', 'Need for Speed (DOS demo)'), ('trucks', 'MTM', 'MONSTERX.EXE', 'monsterx.exe', 'Monster Truck Madness'), ('gta', 'GTA', 'GTADEMO.BAT', 'call gtademo.bat', 'GTA (DOS demo)'),
     ('duke3d', 'DUKE3D', 'DUKE640.BAT', 'call duke640.bat', 'Duke Nukem 3D (shareware)'), ('shadow', 'SWSW', 'SW640.BAT', 'call sw640.bat', 'Shadow Warrior (shareware)'), ('derby', 'DDEMO', 'DEMO.EXE', 'demo.exe', 'Destruction Derby (demo)'),
     ('war2demo', 'WAR2DEMO', 'PLAY.BAT', 'call play.bat', 'WarCraft II (demo)'), ('doom', 'ERAG\\DOOM', 'DOOM.EXE', 'doom.exe', 'Doom (shareware)'), ('heretic', 'ERAG\\HERETIC', 'HERETIC.EXE', 'heretic.exe', 'Heretic (shareware)'), ('hexen', 'ERAG\\HEXEN', 'HEXEN.EXE', 'hexen.exe', 'Hexen (demo)'), ('strife', 'ERAG\\STRIFE', 'STRIFE.EXE', 'strife.exe', 'Strife (demo)'), ('quake', 'ERAG\\QUAKE', 'QUAKE.EXE', 'quake.exe', 'Quake (shareware)'), ('quake2', 'ERAG\\QUAKE2', 'QUAKE2.EXE', 'quake2.exe', 'Quake II (demo)'),
     ('zsnes', 'ZSNES', 'GAME.BAT', 'call game.bat', 'ZSNES with a free game'), ('winamp', 'WINAMP', 'WINAMP.EXE', 'winamp.exe', 'Winamp'), ('vdub', 'VDUB', 'VIRTDUB.EXE', 'virtdub.exe', 'VirtualDub'), ('second', 'SECOND', 'SECOND.EXE', 'second.exe', 'Second Reality (DOS demo)')]
class Img(Guest):
    def __init__(g, f): g.f = open(f, 'rb'); Guest.__init__(g)
    def blocks(g, L):
        for b in dict.fromkeys(L):
            if b not in g.c: g.f.seek(b * 4096); g.c[b] = g.f.read(4096)
def there(g, d, p):
    try: E = {e[0].upper() for e in g.ls(d.replace('\\', '/'))}
    except Exception: return False
    return not p or p.upper() in E
if __name__ == '__main__':
    for f in sys.argv[1:]:
        r = subprocess.run(['pgrep', '-f', 'ku5_server.py --disk ' + os.path.abspath(f)], capture_output=True, text=True)
        if r.stdout.strip(): print(f, 'is in use, left alone'); continue
        g = Img(f); H = [x for x in G if there(g, x[1], x[2]) and not (x[0] == 'aoe2' and 'games_a' in f)];         # (no DirectPlay on that image: Age of Empires II does not start)
        T = ['@echo off', 'd:', 'cd \\', 'if "%1"=="" goto list'] + [f'if "%1"=="{x[0]}" goto g{i}' for i, x in enumerate(H)] + [':list', 'echo.', 'echo   d:\\play NAME starts:', 'echo.'] + ['echo ' + ''.join(f'{n:11s} {w[:26]:27s}' for n, _, _, _, w in H[i:i + 2]).rstrip() for i in range(0, len(H), 2)] + ['echo.', 'goto end']
        for i, (n, d, _, c, _) in enumerate(H): T += [f':g{i}', f'cd \\{d}', *c.split('\n'), 'goto end']
        T += [':end', 'd:', 'cd \\', '']; t = tempfile.NamedTemporaryFile('w', suffix='.BAT', delete=False, newline=''); t.write('\r\n'.join(T).replace('&', 'and')); t.close()
        r = subprocess.run(['mcopy', '-D', 'o', '-i', f + '@@314572800', t.name, '::/PLAY.BAT'], env=dict(os.environ, MTOOLS_SKIP_CHECK='1'), capture_output=True, text=True); os.unlink(t.name); print(os.path.basename(f), r.stderr.strip() or 'ok:', ' '.join(n for n, *_ in H))
