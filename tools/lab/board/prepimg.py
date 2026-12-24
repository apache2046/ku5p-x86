"""prepimg.py <bitstream> <image> [dir to delete on D:]...: settings that unattended runs need, made inside Windows itself and kept in the image: no message about little disk space
(DisableLowDiskSpaceBroadcast), a pointer without acceleration; the image is replaced by the changed one (the old one stays as <image>.old until the new one is written)"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
sys.path.insert(0, '.'); PY = [sys.executable, '-B']; bit, img, *dirs = sys.argv[1:]; img = os.path.abspath(img); R = '../guest/PREP.REG'
open(R, 'w', newline='').write('REGEDIT4\r\n\r\n[HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Control\\FileSystem]\r\n"DisableLowDiskSpaceBroadcast"=dword:0000000c\r\n\r\n'
    '[HKEY_CURRENT_USER\\Control Panel\\Mouse]\r\n"MouseSpeed"="0"\r\n"MouseThreshold1"="0"\r\n"MouseThreshold2"="0"\r\n\r\n')
def go(*a): r = subprocess.run(PY + list(a), capture_output=True, text=True); return (r.stdout + r.stderr).strip().split('\n')[-1]
print(go('start.py', bit, '--image', img, '--put', R, 'PREP.REG')); import run
from bd import B
b = B(); run.start('regedit /s d:\\prep.reg', b); time.sleep(4)
if dirs:
    print(go('opendos.py')); b.type('d:\ncd \\\n' + ''.join(f'deltree /y {d}\n' for d in dirs), 0.03); time.sleep(20 + 10 * len(dirs)); b.snap('prep.png'); b.type('exit\n', 0.03); time.sleep(2)
s = go('down.py', 'noexit'); print(s); assert 'idle' in s, s
os.replace(img, img + '.old'); s = go('keepimg.py', img); print(s)
if os.path.exists(img): os.remove(img + '.old')
else: os.replace(img + '.old', img); sys.exit('not changed')
