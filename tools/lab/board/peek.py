"""peek.py <file on D: | C:/...> ...: copy files from the board's disk (read through my server) to resapps/ and show their end"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys
env = dict(os.environ, P='8650', MTOOLS_SKIP_CHECK='1'); subprocess.run([sys.executable, '-B', 'pull.py', 'img/peek.img'], env=env, capture_output=True)
for f in sys.argv[1:]:
    off, p = ('32256', f[3:]) if f[:2].upper() == 'C:' else ('314572800', f); o = 'resapps/' + p.replace('/', '_')
    r = subprocess.run(['mcopy', '-n', '-o', '-i', 'img/peek.img@@' + off, '::/' + p, o], env=env, capture_output=True, text=True); print('=====', f, r.stderr.strip()[:100], os.path.getsize(o) if os.path.exists(o) else ''); print(open(o, errors='replace').read()[-1500:] if os.path.exists(o) else '')
os.remove('img/peek.img')
