"""appsrun.py: open a DOS box and start all applications that write checksums, one after another"""
import os, labpath; labpath.cd('board')
import time, run
from bd import B
b = B(); run.start('command', b); time.sleep(3)
b.type('d:\n', 0.03); time.sleep(0.6)
b.type('for %a in (winamp\\wadec mpeg2dec\\run xvid\\run vdub\\run lame\\run crafty\\run prime95\\run mplayer\\md5 mplayer\\bench dosbench\\mmx) do call d:\\%a.bat\n', 0.03)
time.sleep(8); print(b.snap('now.png'))
