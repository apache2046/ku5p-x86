"""bldclean.py <tag>...: an old build keeps its bitstream, reports, REV.txt and logs (.build/archive/builds/<tag>), checkpoints and copies of the sources go (the sources are the commit in REV.txt)"""
import glob, os, shutil, sys, labpath
for t in sys.argv[1:]:
    B = f'{labpath.W}/.build/{t}'; A = f'{labpath.W}/.build/archive/builds/{t}'
    if not os.path.isdir(B): print(t, 'not there'); continue
    os.makedirs(A, exist_ok=True); n = 0
    for f in [B + '/REV.txt'] + glob.glob(B + '/*.log') + glob.glob(B + '/fpga/out*/*.rpt') + glob.glob(B + '/fpga/out*/*.bit') + glob.glob(B + '/fpga/out*/*.txt'):
        if os.path.exists(f): shutil.copy2(f, A); n += 1
    s = sum(os.lstat(os.path.join(r, x)).st_blocks * 512 for r, _, f in os.walk(B) for x in f); shutil.rmtree(B); print(f'{t}: {n} files kept, {s / 1e9:.2f} GB removed')
