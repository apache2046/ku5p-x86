"""rosshot.py: ReactOS runs: pictures of the desktop after some time, the start menu, a program (screens of the board)"""
import os, labpath; labpath.cd('board')
import time
from bd import B
b = B(); time.sleep(25); print(b.snap('ros_1.png'))
b.key('Escape', delay=1); b.key('Escape', delay=1); print(b.snap('ros_2.png')); b.key('ControlLeft', 'Escape', delay=2); print(b.snap('ros_3.png')); b.key('Escape', delay=1); b.key('MetaLeft', 'KeyR', delay=2); b.type('winver\n', 0.05); time.sleep(4); print(b.snap('ros_4.png'))
b.key('Escape', delay=1); b.key('MetaLeft', 'KeyR', delay=2); b.type('cmd\n', 0.05); time.sleep(4); b.type('ver\ndir c:\\\n', 0.05); time.sleep(3); print(b.snap('ros_5.png'))
