"""peek.py <file on D:> ...: copy files from the running guest's D: (through my server, only the needed blocks) to resapps/ and show their end"""
import os, labpath; labpath.cd('board')
import sys; sys.path.insert(0, '.')
from gfile import Guest
G = Guest()
for f in sys.argv[1:]:
    try: d = G.read(f)
    except FileNotFoundError: print('=====', f, ': not there'); continue
    open('resapps/' + f.replace('\\', '/').replace('/', '_'), 'wb').write(d); print('=====', f, len(d), 'bytes'); print(d.decode('latin1').replace('\r', '')[-3000:] if d.count(b'\0') < 4 else '(binary)')
