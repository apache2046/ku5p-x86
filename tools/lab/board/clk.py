"""clk.py <png> <x> <y> [double]: click at a screen position, photograph"""
import os, labpath; labpath.cd('board')
import sys, time
from bd import B
b = B(); b.click(int(sys.argv[2]), int(sys.argv[3])) if len(sys.argv) < 5 else b.click(int(sys.argv[2]), int(sys.argv[3]), double=True); time.sleep(1.5); print(b.snap(sys.argv[1]))
