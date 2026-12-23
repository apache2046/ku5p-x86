"""getd.py <file on D:> <local file>: read the board's disk through my server (image + overlay) and copy one file out"""
import os, subprocess, sys
env = dict(os.environ, P='8650', MTOOLS_SKIP_CHECK='1'); subprocess.run([sys.executable, '-B', 'pull.py', 'img/peek.img'], env=env, capture_output=True)
subprocess.run(['mcopy', '-n', '-o', '-i', 'img/peek.img@@314572800', '::/' + sys.argv[1], sys.argv[2]], env=env); os.remove('img/peek.img'); print(open(sys.argv[2], errors='replace').read())
