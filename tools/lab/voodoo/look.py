"""look.py <name> [seconds before] [keys, e.g. Enter or Tab,Enter or 'text:abc' or 'click:400:300' or 'dbl:..' or 'run:command']...: acts on the machine that runs, then one picture board/vd_<name>.png"""
import sys, time
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
from bd import B
b = B(); n = sys.argv[1]; w = float(sys.argv[2]) if len(sys.argv) > 2 else 1
for a in sys.argv[3:]:
    if a.startswith('text:'): b.type(a[5:].replace('\\n', '\n'), 0.03)
    elif a.startswith('click:'): b.click(*map(int, a.split(':')[1:3]))
    elif a.startswith('dbl:'): b.click(*map(int, a.split(':')[1:3]), double=True)
    elif a.startswith('run:'):
        import run; run.start(a[4:], b)
    elif a.startswith('wait:'): time.sleep(float(a[5:]))
    else: b.key(*a.split('+'))
    time.sleep(0.4)
time.sleep(w); print(b.snap(f'vd_{n}.png'), f'board/vd_{n}.png')
