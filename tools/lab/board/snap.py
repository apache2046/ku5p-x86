"""snap.py <png>: photograph the board's screen"""
import os; os.chdir('/tmp/ku5/board/')
import sys
from bd import B
print(B().snap(sys.argv[1]))
