"""snap.py <png>: photograph the board's screen"""
import os, labpath; labpath.cd('board')
import sys
from bd import B
print(B().snap(sys.argv[1]))
