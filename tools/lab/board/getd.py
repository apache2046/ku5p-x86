"""getd.py <file on D:> <local file>: copy a file of the running guest (through the server, only the blocks that are needed)"""
import labpath
import sys; sys.path.insert(0, (labpath.LAB + '/board/'))
from gfile import Guest
d = Guest().read(sys.argv[1]); open(sys.argv[2], 'wb').write(d); print(sys.argv[1], len(d), 'bytes'); print(d.decode('latin1').replace('\r', '')[-3000:] if d.count(b'\0') < 4 else '(binary)')
