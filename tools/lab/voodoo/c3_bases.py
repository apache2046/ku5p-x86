"""c3_bases.py: preferred addresses of the games' modules (PE headers of the files on the guests' disks) -> cpu3d/bases.json"""
import glob, json, os, struct, subprocess
import labpath
V = labpath.LAB + '/cpu3d'; J = {}
for n, d in (('ut', 'UT/SYSTEM'), ('un', 'UNREAL/SYSTEM')):
    O = f'{V}/bin_{n}'; os.makedirs(O, exist_ok=True); E = dict(os.environ, MTOOLS_SKIP_CHECK='1')
    for p in ('*.DLL', '*.EXE'): subprocess.run(['mcopy', '-o', '-n', '-i', f'{V}/vm/{n}.img@@314572800', f'::/{d}/{p}', O], env=E, capture_output=True)
    L = []
    for f in sorted(glob.glob(O + '/*')):
        h = open(f, 'rb').read(1024)
        if h[:2] != b'MZ': continue
        o = struct.unpack_from('<I', h, 0x3C)[0]
        if h[o:o + 4] == b'PE\0\0': L.append((struct.unpack_from('<I', h, o + 0x34)[0], struct.unpack_from('<I', h, o + 0x50)[0], os.path.basename(f)))
        os.remove(f)
    J[n] = sorted(L); print(n, *[f'{a:08x}+{s:x} {x}' for a, s, x in J[n]], sep='\n  ')
json.dump(J, open(V + '/bases.json', 'w'))
