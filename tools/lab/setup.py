"""setup.py: makes the directory of the experiments (.build/lab or $KU5_LAB) ready: directories, links to the scripts of tools/lab (they call each other by name in the working directory), python environment.
Can be started again at any time; a file that is not a link and differs from the one in tools/lab is not touched but reported"""
import filecmp, glob, os, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from labpath import LAB, W
n = 0
for src, dst in (('board', 'board'), ('sim', 't'), ('voodoo', 't'), ('vid', 'vid')):
    os.makedirs(f'{LAB}/{dst}', exist_ok=True)
    for f in sorted(glob.glob(f'{W}/tools/lab/{src}/*')):
        b = os.path.basename(f); o = f'{LAB}/{dst}/{b}'
        if b == '__pycache__': continue
        if os.path.islink(o) and os.path.realpath(o) == os.path.realpath(f): continue
        if os.path.lexists(o) and not os.path.islink(o) and 'replace' not in sys.argv and not filecmp.cmp(f, o, False): print('differs, left as it is:', o); continue
        if os.path.lexists(o): os.remove(o)
        os.symlink(os.path.relpath(f, f'{LAB}/{dst}'), o); n += 1
for d in ('board/img', 'board/res64', 'board/resapps', 'guest', 'hdmi', 'ck', 'qemu'): os.makedirs(f'{LAB}/{d}', exist_ok=True)
print(n, 'links made in', LAB)
if not os.path.exists(LAB + '/venv/bin/python'): subprocess.run([sys.executable, '-m', 'venv', LAB + '/venv'], check=True)
need = [p for m, p in (('numpy', 'numpy'), ('PIL', 'pillow'), ('unicorn', 'unicorn')) if subprocess.run([LAB + '/venv/bin/python', '-c', 'import ' + m], capture_output=True).returncode]
if need: subprocess.run([LAB + '/venv/bin/python', '-m', 'pip', 'install', '--index-url', 'https://pypi.org/simple', *need], check=True)
print('python environment:', LAB + '/venv/bin/python', 'installed ' + ' '.join(need) if need else 'complete')
if not glob.glob(LAB + '/board/img/*.img'): print('no disk image in board/img: see docs/WIN98-NOTES.md, section 6')
