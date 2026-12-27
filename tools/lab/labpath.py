"""labpath.py: where things are, for all scripts of tools/lab (each directory has a link to this file).
W     the repository (no / at the end)          LAB   data of the experiments: disk images, recordings, results, python environment; .build/lab or $KU5_LAB, not in git
PY    the python of the environment             cd(d) makes LAB/d the working directory; arg(p): a path of the command line, relative to where the command was given (before cd)
"tools/lab/setup.py" makes LAB on a new machine; the scripts are links there, so that they can call each other by name"""
import os
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
LAB = os.environ.get('KU5_LAB', W + '/.build/lab').rstrip('/')
PY = LAB + '/venv/bin/python'
HERE = os.getcwd()


def arg(p): return os.path.normpath(os.path.join(HERE, p))


def cd(d):
    os.makedirs(f'{LAB}/{d}', exist_ok=True); os.chdir(f'{LAB}/{d}')
