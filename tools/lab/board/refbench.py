"""refbench.py <tag> <bitstream> [image]: the benchmarks that have published results of processors of 1997 to 2001 (docs/research/cpu2000.md, section 6): Roy Longbottom's DOS programs, Super PI 1M,
Quake 640x480, Doom, 7-Zip with a 4 MB dictionary. The batch files come from .build/lab/dl_bench/board. Result: res64/<tag>_runl.txt; what to read there is in the report."""
import os, labpath; labpath.cd('board')
import subprocess, sys
tag, bit = sys.argv[1], os.path.abspath(sys.argv[2]); img = sys.argv[3] if len(sys.argv) > 3 else 'img/lab.img'; D = labpath.LAB + '/dl_bench/board'; PY = [sys.executable, '-B']; put = []
for s, d in (('RUNL.BAT', 'ERAG/RUNL.BAT'), ('SUPERPI/RUN1M.BAT',) * 2, ('QUAKE/RUNREF.BAT',) * 2, ('QUAKE/ID1/B640.CFG',) * 2, ('DOOM/RUNREF.BAT',) * 2, ('DOOM/MAX.CFG',) * 2, ('SEVENZIP/RUNREF.BAT',) * 2):
    put += ['--put', f'{D}/{s}', d if d.startswith('ERAG') else 'ERAG/' + d]
print(subprocess.run(PY + ['start.py', bit, '--image', img] + put, capture_output=True, text=True).stdout.strip().split('\n')[-1], flush=True)
r = subprocess.run(PY + ['rung.py', tag, 'erag', 'runl', 'allres.txt', '7200', '900'], capture_output=True, text=True); print((r.stdout + r.stderr)[-6000:])
