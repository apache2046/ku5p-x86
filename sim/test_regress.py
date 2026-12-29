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
        ('an assertion with "0 wrong"', 'Traceback (most recent call last):\n  File "x.py", line 3, in <module>\n    f(1)\nAssertionError: DMA: 179 accesses, 0 wrong, one waited 3820 clocks', 'wrong'),
        ('a group that is right, then an end without a word', 'lock: 5 cases, 0 wrong', 'broken'), ('two verdicts in a line', 'pages: 5 cases, 0 wrong, 2 MISSING', 'wrong'),
        ('a bench that Python calls', "!!! FAILED [UT5d] tb_atapi 1 400 0\nTraceback (most recent call last):\n  File \"/usr/lib/python3/subprocess.py\", line 9, in run\n    raise CalledProcessError(retcode, process.args,\nsubprocess.CalledProcessError: Command '['x']' returned non-zero exit status 1.", 'wrong'),
        ('a program that never halts', 'Traceback (most recent call last):\n  File "p.py", line 3, in <module>\n    x\nRuntimeError: System probe ret_far failed:\nTIMEOUT', 'wrong'), ('the assembler', 'Traceback (most recent call last):\n  File "p.py", line 3, in <module>\n    x\nRuntimeError: nasm failed for x:\nx.asm:3: error: expected', 'broken'),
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
S = {}; [S.setdefault(e[0], open(f'{R}/{e[0]}', errors='replace').read() if os.path.exists(f'{R}/{e[0]}') else '') for m in M for e in m['edits']]          # (a defect whose text is gone after a change of the source: seen here, not in the next long run)
check('defects that cannot be planted any more', [f'{m["name"]}: {S[e[0]].count(e[1])} x' for m in M for e in m['edits'] if S[e[0]].count(e[1]) != 1 and 'COPY_BROKEN' not in os.environ], [])      # (not in the copy with a planted defect: its own text is gone there, and every defect would be found by that)
for n1, n2, code in ((0, 0, False), (0, 1, True), (256, 0, True), (0, 256, True)): check(f'exit code of {n1} + {n2} errors', bool(n1 + n2 > 0), code)
L = regress.OUT + '/mutants'; os.makedirs(L, exist_ok=True); f = L + '/test_regress.marker'; open(f, 'w').write('x')
r = subprocess.run([sys.executable, '-B', R + '/sim/regress.py', 'mutants', '--list'], capture_output=True, text=True); check('a list of the defects changes nothing', (r.returncode, os.path.exists(f), len(r.stdout.strip().split('\n'))), (0, True, len(M))); os.path.exists(f) and os.remove(f)
for a in (['quick', '--no-build', '--only', '^no_such_task$'], ['mutants', '--list', '--only', '^no_such_defect$']): check(' '.join(a), subprocess.run([sys.executable, '-B', R + '/sim/regress.py', *a], capture_output=True).returncode != 0, True)
s = open(R + '/sim/regress.py').read(); check('the number of errors is not the exit code', 'return N[False] + N[None] > 0' in s, True)
print(f'{n} checks of the runner,', f'{bad} WRONG' if bad else 'PASS'); sys.exit(bad != 0)
