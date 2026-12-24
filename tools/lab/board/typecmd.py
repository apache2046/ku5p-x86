"""typecmd.py <seconds> <command line>: type a command into the open DOS box, wait, photograph (now.png)"""
import os, labpath; labpath.cd('board')
import sys, time
from bd import B
b = B(); b.type('cls\n', 0.03); time.sleep(0.4); b.type(sys.argv[2] + '\n', 0.03); time.sleep(float(sys.argv[1])); print(b.snap('now.png'))
