"""vdicons.py: a start file on the desktop of the two disks with the Voodoo driver: Unreal Tournament (img/vd_games_d.img) and Unreal (img/vd_games_a.img) with the 3D card"""
import sys
import labpath
sys.argv = ['vdprep.py']; sys.path.insert(0, labpath.LAB + '/t')
import vdprep as v
I = labpath.LAB + '/board/img/'
v.put(I + 'vd_games_d.img', v.C, 'WINDOWS/Desktop/Unreal Tournament 3D.bat', b'@echo off\r\nregedit /s d:\\reg\\UT.reg\r\nd:\r\ncd \\UT\\SYSTEM\r\nstart unrealtournament.exe ini=utgl.ini\r\nexit\r\n')
v.put(I + 'vd_games_a.img', v.C, 'WINDOWS/Desktop/Unreal 3D.bat', b'@echo off\r\nd:\r\ncd \\UNREAL\\SYSTEM\r\nstart unreal.exe unreal.unr ini=unrealgl.ini\r\nexit\r\n')
