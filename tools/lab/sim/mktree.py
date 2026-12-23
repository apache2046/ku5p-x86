"""mktree.py <new dir> <git tree> <rev> [script ...]: export a revision into a new directory and replay edit scripts (S/t/<name>.py <dir>) on it"""
import os, shutil, subprocess, sys
from ku import *
D, G, rev = sys.argv[1:4]; shutil.rmtree(D, ignore_errors=True); os.makedirs(D)
a = subprocess.run(['git', '-C', G, 'archive', rev, 'rtl', 'sim', 'soc'], capture_output=True).stdout; subprocess.run(['tar', 'x', '-C', D], input=a, check=True)
for s in sys.argv[4:]: print(s, sh('python3', '-B', f'{S}/t/{s}.py', D).strip().split('\n')[-1])
