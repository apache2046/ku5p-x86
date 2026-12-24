"""refbench.py <tag> <bitstream> [image] [skip=SUPERPI,QUAKE]: the benchmarks that have published results of processors of 1997 to 2001 (docs/research/cpu2000.md, section 6): Roy Longbottom's DOS programs, Super PI 1M,
Quake 640x480, Doom, 7-Zip with a 4 MB dictionary. The batch files come from .build/lab/dl_bench/board. Result: res64/<tag>_runl.txt; what to read there is in the report."""
import os, labpath; labpath.cd('board')
import subprocess, sys
skip = [x.split('=')[1] for x in sys.argv if x.startswith('skip=')]; A = [x for x in sys.argv[1:] if not x.startswith('skip=')]; tag, bit = A[0], os.path.abspath(A[1]); img = A[2] if len(A) > 2 else 'img/lab.img'; D = labpath.LAB + '/dl_bench/board'; PY = [sys.executable, '-B']; put = []
for s, d in (('RUNL.BAT', 'ERAG/RUNL.BAT'), ('SUPERPI/RUN1M.BAT',) * 2, ('QUAKE/RUNREF.BAT',) * 2, ('QUAKE/ID1/B640.CFG',) * 2, ('DOOM/RUNREF.BAT',) * 2, ('DOOM/MAX.CFG',) * 2, ('SEVENZIP/RUNREF.BAT',) * 2):
    put += ['--put', f'{D}/{s}', d if d.startswith('ERAG') else 'ERAG/' + d]
if skip:                                                      # (without some of the programs)
    L = [l for l in open(D + '/RUNL.BAT', newline='').read().split('\r\n') if not any(s.upper() in l.upper() for s in skip[0].split(','))]; open(labpath.LAB + '/guest/RUNL.BAT', 'w', newline='').write('\r\n'.join(L)); put[1] = labpath.LAB + '/guest/RUNL.BAT'
print(subprocess.run(PY + ['start.py', bit, '--image', img] + put, capture_output=True, text=True).stdout.strip().split('\n')[-1], flush=True)
r = subprocess.run(PY + ['rung.py', tag, 'erag', 'runl', 'allres.txt', '7200', '900'], capture_output=True, text=True); print((r.stdout + r.stderr)[-6000:])
