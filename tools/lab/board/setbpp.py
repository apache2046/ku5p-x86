"""setbpp.py <bits>: the desktop of Windows with 8, 16 or 32 bits for a dot (SETBPP.EXE has to be on D:). The figures of the Windows games since December 23 are those of a desktop with 256 colours; Outpost 2 and Monster Truck Madness are slower with more"""
import os, labpath; labpath.cd('board')
import sys, time
import run
from bd import B
from gfile import Guest
n = sys.argv[1]; b = B()
for i in range(3):
    run.start('d:\\setbpp.exe ' + n, b); time.sleep(5)
    try: t = Guest().read('BPP.TXT').decode().strip()
    except Exception as e: t = str(e)
    if f'x {n} ' in t: print('desktop', t); break
else: sys.exit('the desktop did not change: ' + t)
b.key('Escape', delay=0.5)
