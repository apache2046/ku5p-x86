"""vdicons.py: start files on the desktop for the games that use the 3D card, on the disks with its driver (img/vd_<name>.img, made by vdprep.py): Unreal Tournament (games_d), Unreal (games_a), Half-Life Uplink and Diablo II (games_c).
C: of all these disks is that of games_d: what belongs to another disk is taken away. Afterwards deskicons.py make <bitstream> vd_<name>... adds the icons of the other games -> img/desk_vd_<name>.img, which ./ku5 start uses"""
import os, subprocess, sys
import labpath
sys.argv = ['vdprep.py']; sys.path.insert(0, labpath.LAB + '/t')
import vdprep as v
I = labpath.LAB + '/board/img/'; bat = lambda *l: ('@echo off\r\n' + '\r\n'.join(l) + '\r\nexit\r\n').encode()
HL = '''REGEDIT4

[HKEY_CURRENT_USER\\Software\\Valve\\HLDemo\\Settings]
"EngineGLDriver"="3dfxgl.dll"
"EngineType"=dword:00000002
"EngineMode"=dword:00000003
"EngineModeW"=dword:00000280
"EngineModeH"=dword:000001e0
"EngineModeBPP"=dword:00000010
"EngineModeWindowed"=dword:00000000
"EngineModeCaptured"=dword:00000001
"3DWarning"=dword:00000001
'''                          # what the game itself writes for OpenGL, "3Dfx Mini Driver", 640x480 (-vid_mode counts differently with this renderer: 3 = 512x384)
G = {'games_d': {'Unreal Tournament 3D': bat('regedit /s d:\\reg\\UT.reg', 'd:', 'cd \\UT\\SYSTEM', 'start unrealtournament.exe ini=utgl.ini')},
     'games_a': {'Unreal 3D': bat('d:', 'cd \\UNREAL\\SYSTEM', 'start unreal.exe unreal.unr ini=unrealgl.ini')},
     'games_c': {'Half-Life Uplink 3D': bat('regedit /s d:\\reg\\HL3D.reg', 'd:', 'cd \\UPLINK', 'start hldemo.exe -nosierra'), 'Diablo II 3D': bat('regedit /s d:\\reg\\D2DEMO.reg', 'd:', 'cd \\D2DEMO', 'start diablo~1.exe -3dfx')}, 'lab': {}, 'apps': {}}
for n, g in G.items():
    f = f'{I}vd_{n}.img'
    if not os.path.exists(f): print('no', f); continue
    for o in (t for h in G.values() for t in h if t not in g): subprocess.run(['mdel', '-i', f'{f}@@{v.C}', f'::/WINDOWS/Desktop/{o}.bat'], env=v.E, capture_output=True)
    if n == 'games_c': v.put(f, v.D, 'REG/HL3D.REG', HL.replace('\n', '\r\n').encode())
    for t, d in g.items(): v.put(f, v.C, f'WINDOWS/Desktop/{t}.bat', d)
