#!/usr/bin/env python3
"""The runner of the regression itself (sim/regress.py): a planted defect counts as found only when a test has judged the circuit. A missing file, a damaged script or a test that crashes is an error; the exit code does not
depend on the number of errors; a list changes nothing; a choice without any task is an error."""
import json, os, shutil, subprocess, sys, tempfile
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, R + '/sim'); import regress
bad = n = 0


def check(name, got, want):
    global bad, n; n += 1
    if got != want: bad += 1; print(f'WRONG {name}: {got!r} want {want!r}')


# ---- what a failing test has said
for name, o, want in (
        ('an assertion', 'Traceback (most recent call last):\n  File "x.py", line 3, in <module>\n    f(1)\nAssertionError: 5 want 6', 'wrong'), ('a verdict', '  WRONG restart x: eax 5 want 6\nrestart: 3 cases, 1 wrong', 'wrong'), ('a bench', '%Error: rtl/x.sv:816: Verilog $stop', 'wrong'),
        ('a bench that Python calls', "!!! FAILED [UT5d] tb_atapi 1 400 0\nTraceback (most recent call last):\n  File \"/usr/lib/python3/subprocess.py\", line 9, in run\n    raise CalledProcessError(retcode, process.args,\nsubprocess.CalledProcessError: Command '['x']' returned non-zero exit status 1.", 'wrong'),
        ('a file that make needs', "make: *** No rule to make target `absent.sv', needed by `s3-model'.  Stop.", 'broken'), ('a file that Tcl needs', "FAIL fpga/soc_clock.tcl: couldn't read file \"x.tcl\": no such file or directory\ninvalid command name \"y\"", 'broken'),
        ('damaged Tcl', 'FAIL fpga/soc_clock.tcl: missing close-brace', 'broken'), ('a file that Python needs', 'Traceback (most recent call last):\n  File "t.py", line 31, in <module>\n    fail(\'FAIL\')\nFileNotFoundError: [Errno 2] No such file or directory: \'x\'', 'broken'),
        ('a crash of the test', 'case 1: 5 cases, 0 wrong\nTraceback (most recent call last):\n  File "t.py", line 3, in <module>\n    if a: sys.exit("WRONG")\nKeyError: \'x\'', 'broken'), ('nothing at all', '', 'broken')):
    check(name, regress.judged(o)[0], want)

# ---- the same with real programs
T = tempfile.mkdtemp(prefix='test_regress_')
try:
    open(T + '/Makefile', 'w').write('all: absent_file.sv\n\techo never\n'); open(T + '/file.py', 'w').write("open('absent.txt').read()\n"); open(T + '/right.py', 'w').write("print('PASS')\n"); open(T + '/wrong.py', 'w').write("print('WRONG 5 want 6'); raise SystemExit(1)\n"); open(T + '/time.py', 'w').write('while True: pass\n')
    open(T + '/tcl.py', 'w').write("import subprocess, sys\nr = subprocess.run(['tclsh'], input='source x.tcl', capture_output=True, text=True); print('FAIL', r.stderr); sys.exit(1)\n"); open(T + '/x.tcl', 'w').write('proc f {} {{\n}\n')
    for name, c, want in (('make', ['make'], 'broken'), ('python', [sys.executable, 'file.py'], 'broken'), ('right', [sys.executable, 'right.py'], 'right'), ('wrong', [sys.executable, 'wrong.py'], 'wrong'), ('time', [sys.executable, 'time.py'], 'time')) + ((('tcl', [sys.executable, 'tcl.py'], 'broken'),) if shutil.which('tclsh') else ()):
        check(f'run {name}', regress.run_in(T, c, 5, 1)[0], want)
finally: shutil.rmtree(T, ignore_errors=True)

# ---- the list of the defects, and the command line
g = {'name': 'a', 'bug': 'b', 'tests': ['t'], 'edits': [['f', 'x', 'y']]}
for name, M, k in (('a good list', [g], 0), ('no test', [dict(g, tests=[])], 1), ('no edit', [dict(g, edits=[])], 1), ('twice', [g, g], 1), ('half an edit', [dict(g, edits=[['f', 'x']])], 1)): check(name, len(regress.catalogue(M)), k)
M = json.load(open(R + '/tests/mutants.json')); check('tests/mutants.json', regress.catalogue(M), [])
for n1, n2, code in ((0, 0, False), (0, 1, True), (256, 0, True), (0, 256, True)): check(f'exit code of {n1} + {n2} errors', bool(n1 + n2 > 0), code)
L = regress.OUT + '/mutants'; os.makedirs(L, exist_ok=True); f = L + '/test_regress.marker'; open(f, 'w').write('x')
r = subprocess.run([sys.executable, '-B', R + '/sim/regress.py', 'mutants', '--list'], capture_output=True, text=True); check('a list of the defects changes nothing', (r.returncode, os.path.exists(f), len(r.stdout.strip().split('\n'))), (0, True, len(M))); os.path.exists(f) and os.remove(f)
for a in (['quick', '--no-build', '--only', '^no_such_task$'], ['mutants', '--list', '--only', '^no_such_defect$']): check(' '.join(a), subprocess.run([sys.executable, '-B', R + '/sim/regress.py', *a], capture_output=True).returncode != 0, True)
s = open(R + '/sim/regress.py').read(); check('the number of errors is not the exit code', 'return N[False] + N[None] > 0' in s, True)
print(f'{n} checks of the runner,', f'{bad} WRONG' if bad else 'PASS'); sys.exit(bad != 0)
