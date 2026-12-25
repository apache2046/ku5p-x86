"""swapdrive.py <image>...: the swap file of Windows 98 goes to D: (SYSTEM.INI, [386Enh] PagingDrive=D:): C: of our images has only some 25 MB free, and after a few large games in a row Windows said "Hard Disk is Full".
Images that are not running; changed as a copy, checked, put in place at once. The old C:\\WINDOWS\\WIN386.SWP is removed"""
import os, re, subprocess, sys, tempfile
import labpath
E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); FS = labpath.W + '/tools/lab/board/fsckimg.py'
def run(*a, ok=True): r = subprocess.run(a, env=E, capture_output=True, text=True); assert r.returncode == 0 or not ok, (a, r.stderr); return r.stdout
for f in sys.argv[1:]:
    f = os.path.abspath(f)
    if subprocess.run(['pgrep', '-f', 'ku5_server.py --disk ' + f], capture_output=True).stdout: print(f, 'is in use, left alone'); continue
    t = f + '.tmp'; ini = tempfile.mktemp(); run('cp', '-c', f, t); c = t + '@@32256'; run('mcopy', '-n', '-i', c, '::/WINDOWS/SYSTEM.INI', ini); s = open(ini, newline='', encoding='latin1').read()
    free = int(re.search(r'(\d+) KiB free', run('python3', '-B', FS, t, ok=False).split('11s2')[-1].split('\n')[-1] if False else [l for l in run('python3', '-B', FS, t, ok=False).split('\n') if 'KiB free' in l][-1])[1])
    if re.search(r'(?im)^PagingDrive=', s): print(os.path.basename(f), 'has it already'); os.remove(t); continue
    if free < 150000: print(os.path.basename(f), f'D: has only {free} KiB free: left as it is'); os.remove(t); continue
    s, k = re.subn(r'(?i)(\[386Enh\]\r\n)', r'\1PagingDrive=D:\r\n', s, count=1); assert k == 1
    open(ini, 'w', newline='', encoding='latin1').write(s); run('mattrib', '-r', '-h', '-s', '-i', c, '::/WINDOWS/SYSTEM.INI', ok=False); run('mcopy', '-D', 'o', '-i', c, ini, '::/WINDOWS/SYSTEM.INI')
    run('mattrib', '-r', '-h', '-s', '-i', c, '::/WINDOWS/WIN386.SWP', ok=False); run('mdel', '-i', c, '::/WINDOWS/WIN386.SWP', ok=False)
    q = run('python3', '-B', FS, t, ok=False); assert q.count('clean') == 2, q
    os.replace(t, f); print(os.path.basename(f), 'swap file on D:;', ' | '.join(re.findall(r'\d+ KiB free', q)))
