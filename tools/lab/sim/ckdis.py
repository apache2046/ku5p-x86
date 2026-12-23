"""dis.py <set/scene> <linear hex> [bytes]: disassemble code of a checkpoint (page walk through its CR3)"""
import re, struct, subprocess, sys
from ku import *
sc, a = sys.argv[1], int(sys.argv[2], 16); n = int(sys.argv[3]) if len(sys.argv) > 3 else 64; C = S + '/ck'
f = open(f'{C}/{sc}.ram', 'rb'); reg = open(f'{C}/{sc}.regs').read(); cr3 = int(re.search(r'(?im)^cr3\s+(?:0x)?([0-9a-f]+)', reg)[1], 16)
def rd(p, k): f.seek(p); return f.read(k)
def tr(v):
    d = struct.unpack('<I', rd((cr3 & ~0xfff) + (v >> 22) * 4, 4))[0]
    if not d & 1: return None
    t = struct.unpack('<I', rd((d & ~0xfff) + ((v >> 12) & 1023) * 4, 4))[0]; return (t & ~0xfff) | (v & 0xfff) if t & 1 else None
b = b''.join(rd(tr(a + i), 1) if tr(a + i) is not None else b'\xcc' for i in range(n)); open(S + '/segf/d.bin', 'wb').write(b)
print(f'physical {tr(a):x}'); print(subprocess.run(['ndisasm', '-b', '32', '-o', hex(a), S + '/segf/d.bin'], capture_output=True, text=True).stdout)
