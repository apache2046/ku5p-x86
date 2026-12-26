"""vdunreal.py: the Glide driver of Unreal (from its own disc) onto img/vd_games_a.img; the batch file waits for no refresh, as in the test of Unreal Tournament"""
import sys
import labpath
sys.argv = ['vdprep.py']; sys.path.insert(0, labpath.LAB + '/t')
import vdprep as v
o = labpath.LAB + '/board/img/vd_games_a.img'; v.clean(o)
for f in ('GlideDrv.dll', 'GlideDrv.int'): v.put(o, v.D, 'UNREAL/SYSTEM/' + f, open(f'{labpath.LAB}/voodoo/unreal/{f}', 'rb').read())
v.put(o, v.D, 'UNREALGL.BAT', b'@echo off\r\nset FX_GLIDE_NO_SPLASH=1\r\nset FX_GLIDE_SWAPINTERVAL=0\r\nd:\r\ncd \\UNREAL\\SYSTEM\r\n\\grun %1 unreal.exe ini=unrealgl.ini\r\ncd \\\r\n')
