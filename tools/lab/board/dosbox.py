"""dosbox.py <png>: close the window in front (Alt+F4), start a DOS box by Start / Run, photograph"""
import os; os.chdir('/tmp/ku5/board/')
import sys, time
import run
from bd import B
b = B(); run.start('command', b); time.sleep(3); b.type('d:\n', 0.03); time.sleep(1); print(b.snap(sys.argv[1]))
