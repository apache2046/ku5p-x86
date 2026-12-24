"""pcx2.py <dir a> <dir b>: the three sets of Quake screenshots of two runs against each other"""
import os, labpath; labpath.cd('board')
import subprocess, sys
for d in ('SHOTD', 'SHOTF', 'SHOTW'): print(subprocess.run(['../venv/bin/python', '-I', 'pcxcmp.py', f'pcx/{sys.argv[1]}/{d}', f'pcx/{sys.argv[2]}/{d}'], capture_output=True, text=True).stdout.strip())
