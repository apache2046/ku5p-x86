"""c3_scene.py <scene>...: ck/v3/<scene>.ram -> ck/v3c/<scene>.ram: the page table entries of 60000000h..60FFFFFFh (the card of the plain Glide, ordinary memory in QEMU) point to E4000000h.. ; prints which modules' code the stop is in and how much of the region was touched"""
import os, shutil, struct, subprocess, sys
import labpath
C = labpath.LAB + '/ck/'; os.makedirs(C + 'v3c', exist_ok=True)
for s in sys.argv[1:]:
    R = {l.split()[0]: l.split()[1:] for l in open(f'{C}v3/{s}.regs') if l.strip() and l[0] != '#'}; cr3 = int(R['cr3'][0], 16) & ~0xFFF; d = f'{C}v3c/{s}.ram'
    if os.path.exists(d): os.remove(d)
    subprocess.run(['cp', '-c', f'{C}v3/{s}.ram', d], check=True); shutil.copy(f'{C}v3/{s}.regs', f'{C}v3c/{s}.regs')
    with open(d, 'r+b') as f:
        def rd(p): f.seek(p); return struct.unpack('<I', f.read(4))[0]
        n = t = 0; miss = []
        for k in range(4):
            de = rd(cr3 + (0x180 + k) * 4)
            if not de & 1 or de & 0x80: miss.append(f'{de:08x}'); continue
            f.seek(de & ~0xFFF); E = struct.unpack('<1024I', f.read(4096)); t += sum(e & 1 for e in E); f.seek(de & ~0xFFF); f.write(struct.pack('<1024I', *(0xE4000000 + (k << 22) + (i << 12) | 0x67 for i in range(1024)))); n += 1024
    print(s, 'eip', R['eip'][0], 'esp', R['esp'][0], '| pages changed', n, 'present before', t, 'no table', miss, '| pit', R.get('pit'))
