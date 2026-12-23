"""violpc.py <build> <scene> <insns>: which loads cause the order violations (from the trace of flushes, if the build prints them)"""
import subprocess, sys
from ku import *
b, sc, n = sys.argv[1:4]; C = S + '/ck'; print(sh(f'{C}/{b}/tb_ckpt', '--help')[-1800:])
