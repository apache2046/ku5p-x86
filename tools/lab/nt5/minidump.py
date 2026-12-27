"""minidump.py IMAGE [DIR=WINNT]: after a blue screen on the board: the changed sectors (.cow) of the run are put into a clone of the image, the newest small dump (DIR/Minidump/*.dmp) is copied out and read:
stop code, registers, drivers, and every trap frame on the kernel stack (where the processor raised the exception: module + offset). Reads data only, no code. The image and its .cow stay as they are"""
import os, struct, subprocess, sys
import labpath
img = os.path.abspath(sys.argv[1]); d = sys.argv[2] if len(sys.argv) > 2 else 'WINNT'; cow = img[:-4] + '.cow'; O = labpath.LAB + '/nt5/dump'; os.makedirs(O, exist_ok=True); t = O + '/disk.img'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1')
if os.path.exists(t): os.remove(t)
subprocess.run(['cp', '-c', img, t], check=True)
if os.path.exists(cow):
    c = open(cow, 'rb').read(); n = len(c) // 516
    with open(t, 'r+b') as f:
        for i in range(n): r = c[i * 516:i * 516 + 516]; f.seek(struct.unpack('<I', r[:4])[0] * 512); f.write(r[4:])
    print(n, 'changed sectors')
P = t + '@@32256'; r = subprocess.run(['mdir', '-b', '-i', P, f'::/{d}/Minidump'], env=E, capture_output=True, text=True, errors='replace'); F = sorted(x.strip() for x in r.stdout.splitlines() if x.strip().lower().endswith('.dmp')); print('dumps:', F or (r.stdout + r.stderr))
o = f'{O}/{os.path.basename(F[-1]) if F else "pagefile.sys"}'; subprocess.run(['mcopy', '-o', '-i', P, F[-1] if F else '::/pagefile.sys', o], env=E, check=True); b = open(o, 'rb').read(1 << 20)
if b[:8] != b'PAGEDUMP': sys.exit(f'{o}: no dump at the beginning, {b[:16]}')            # before the next start the dump lies at the beginning of the page file
u = lambda a: struct.unpack('<I', b[a:a + 4])[0]
print(o, len(b), 'bytes', b[:8]); print('stop', hex(u(0x28)), [hex(u(0x2C + 4 * i)) for i in range(4)])
T = 0x1000; N = ('ServicePackBuild SizeOfDump ValidOffset ContextOffset ExceptionOffset MmOffset UnloadedDriversOffset PrcbOffset ProcessOffset ThreadOffset CallStackOffset SizeOfCallStack DriverListOffset DriverCount StringPoolOffset StringPoolSize BrokenDriverOffset TriageOptions TopOfStack').split()
h = {k: u(T + 4 * i) for i, k in enumerate(N)}; print({k: hex(v) for k, v in h.items()})
D = []
def drivers(step):                                      # DUMP_DRIVER_ENTRY: offset of the name, then LDR_DATA_TABLE_ENTRY (base +18h, size +20h)
    R = []
    for i in range(h['DriverCount']):
        a = h['DriverListOffset'] + i * step
        if a + step > len(b): return []
        q = u(a); base, size = u(a + 4 + 0x18), u(a + 4 + 0x20)
        if q + 4 > len(b) or base < 0x80000000 or base & 0xFFF or not 0 < size < 0x2000000: return []
        l = u(q); R.append((base, size, b[q + 4:q + 4 + 2 * l].decode('utf-16le', 'replace')))
    return R
for step in range(0x3C, 0x70, 4):
    D = drivers(step)
    if D: break
D.sort(); print(len(D), 'drivers, entries of', step, 'bytes');
def where(x): return next((f'{n}+{x - a:#x}' for a, s, n in D if a <= x < a + s), None)
c = h['ContextOffset']; R = dict(Dr0=4, Dr6=0x14, Dr7=0x18, Gs=0x8C, Fs=0x90, Es=0x94, Ds=0x98, Edi=0x9C, Esi=0xA0, Ebx=0xA4, Edx=0xA8, Ecx=0xAC, Eax=0xB0, Ebp=0xB4, Eip=0xB8, Cs=0xBC, Efl=0xC0, Esp=0xC4, Ss=0xC8)
print('context:', {k: hex(u(c + v)) for k, v in R.items()}, where(u(c + 0xB8)))
s = h['CallStackOffset']; m = h['SizeOfCallStack']; top = h['TopOfStack']; print(f'stack {top:#x}, {m} bytes')
W = [u(s + 4 * i) for i in range(m // 4)]
for i in range(len(W) - 4):                            # hardware frame: [error code] EIP CS EFLAGS, before it the registers KiTrap saves (KTRAP_FRAME: ErrCode at 64h)
    if W[i + 1] in (8, 0x1B) and W[i + 2] & 2 and W[i + 2] < 0x400000 and (where(W[i]) or W[i + 1] == 0x1B):
        g = lambda o: W[i - (0x68 - o) // 4] if i - (0x68 - o) // 4 >= 0 else 0
        print(f'frame at {top + 4 * i:#x}: EIP {W[i]:#x} {where(W[i])} CS {W[i + 1]:#x} EFLAGS {W[i + 2]:#x} error {W[i - 1]:#x} | EAX {g(0x44):#x} ECX {g(0x40):#x} EDX {g(0x3C):#x} EBX {g(0x5C):#x} ESI {g(0x58):#x} EDI {g(0x54):#x} EBP {g(0x60):#x} FS {g(0x50):#x} DS {g(0x38):#x} ES {g(0x34):#x} GS {g(0x30):#x}')
print('return addresses on the stack:'); print('  ' + '\n  '.join(f'{top + 4 * i:#x}: {x:#x} {where(x)}' for i, x in enumerate(W) if where(x)))
print('drivers:', ', '.join(f'{n} {a:#x}' for a, z, n in D))
