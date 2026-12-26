"""synthrev.py <tag> <commit> <vm> [threads] [prog=SYNTH_AREA] [KEY=VALUE...]: build of a commit (rtl/, soc/ and fpga/ from git, the IP from the main tree) without touching the work tree"""
import io, os, shutil, subprocess, sys, tarfile
import labpath
W = labpath.W; tag, rev, vm, *A = sys.argv[1:]; B = f'{W}/.build/{tag}'
v = subprocess.run(['vm_stat'], capture_output=True, text=True).stdout; g = lambda k: int(next(l for l in v.split('\n') if l.startswith(k)).split()[-1].strip('.')) * 16384 / 2**30
print('memory: free %.0f, inactive %.0f, compressed %.0f GB' % (g('Pages free'), g('Pages inactive'), g('Pages occupied by compressor')))
if os.path.exists(B): sys.exit('exists: ' + B)
os.makedirs(B); tarfile.open(fileobj=io.BytesIO(subprocess.run(['git', '-C', W, 'archive', rev, 'rtl', 'soc'], capture_output=True, check=True).stdout)).extractall(B, filter='data')
subprocess.run(['rsync', '-a', '--exclude', 'out*', '--exclude', 'reports', '--exclude', '.Xil', W + '/fpga/', B + '/fpga/'], check=True)
tarfile.open(fileobj=io.BytesIO(subprocess.run(['git', '-C', W, 'archive', rev, 'fpga'], capture_output=True, check=True).stdout)).extractall(B, filter='data')          # (the build scripts belong to the commit)
open(B + '/REV.txt', 'w').write(subprocess.run(['git', '-C', W, 'rev-parse', rev], capture_output=True, text=True, check=True).stdout)
print(subprocess.run([labpath.LAB + '/venv/bin/python', '-B', labpath.LAB + '/t/build.py', tag, vm, *A, 'nosnap'], capture_output=True, text=True).stdout)
