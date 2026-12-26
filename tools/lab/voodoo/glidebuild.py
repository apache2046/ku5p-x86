"""glidebuild.py: glide2x.dll and glide3x.dll for the Voodoo 1 (sst1) and Windows 98 from the open Glide source (sezero/glide, 3DFX GLIDE Source Code General Public License) in a copy, sources unchanged.
fxinline.h is written here: the build computes it on this computer, where unsigned long has 64 bits, and would get 0x80 instead of 0x40 entries of the fog table. (fxgasm.h is only for the assembler version, not used.)
Linked twice: the second time with the names of 3dfx's own DLLs, _grGlideInit@0."""
import os, re, shutil, subprocess
import labpath
S = labpath.LAB + '/dl_3dfx/glide_src'; B = labpath.LAB + '/voodoo/glide_build'
cpu = '-O2 -ffast-math -march=pentium -std=gnu89 -fcommon -fno-strict-aliasing -fno-stack-protector -mcrtdll=msvcrt-os -D__USE_MINGW_ANSI_STDIO=0 -w'
ld = '-mcrtdll=msvcrt-os -static-libgcc -Wl,--major-os-version,4,--minor-os-version,0,--major-subsystem-version,4,--minor-subsystem-version,0 -Wl,--disable-dynamicbase,--disable-nxcompat -luser32 -lkernel32'
def exports(f): d = subprocess.run(['i686-w64-mingw32-objdump', '-p', f], capture_output=True, text=True).stdout; return d, re.findall(r'^\s*\[\s*\d+\]\s+\+base\[\s*\d+\]\s+(?:[0-9a-f]+\s+)?(\S+)$', d, re.M)
def make(D, n, t, l):
    r = subprocess.run(['make', '-f', 'Makefile.mingw', '-j', '8', '-o', 'fxinline.h', '-o', 'fxgasm.h', 'CROSS=i686-w64-mingw32-', 'FX_GLIDE_HW=sst1', 'CPU=' + cpu, 'OPTFLAGS=' + cpu, 'LDLIBS=' + l, t], cwd=D, capture_output=True, text=True); o = r.stdout + r.stderr
    open(f'{B}/make{n}.log', 'a').write(o); print(t, 'make', r.returncode)
    if r.returncode: print('\n'.join(x[:240] for x in o.split('\n') if re.search(r'\berror:|undefined|No rule|fatal', x))[:2500])
    return r.returncode == 0
shutil.rmtree(B, ignore_errors=True); shutil.copytree(S, B, ignore=shutil.ignore_patterns('.git'))
for n, src in ((2, 'glide'), (3, 'glide3')):
    D = f'{B}/glide{n}x/sst1/{src}/src'; L = f'{B}/glide{n}x/sst1/lib/sst1'; os.makedirs(L, exist_ok=True); f = f'{L}/glide{n}x.dll'
    if not os.path.exists(f'{B}/glide{n}x/swlibs'): os.symlink('../swlibs', f'{B}/glide{n}x/swlibs')
    open(D + '/fxinline.h', 'w').write('#ifndef __FX_INLINE_H__\n#define __FX_INLINE_H__\n#define kInternalFogTableEntryCount 0x40\n#endif\n'); open(D + '/fxgasm.h', 'w').write('; not used\n')
    subprocess.run(['find', f'{B}/swlibs', '-name', '*.o', '-delete'], check=True)              # (the PCI library is compiled for each of the two)
    if not make(D, n, f'glide{n}x', ld) or not os.path.exists(f): continue
    X = [x for x in exports(f)[1] if re.search(r'@\d+$', x)]; open(f'{D}/names.def', 'w').write('EXPORTS\n' + ''.join(f'"_{x}" = "{x}"\n' for x in X)); os.remove(f)
    if not make(D, n, f'glide{n}x', 'names.def ' + ld) or not os.path.exists(f): continue
    d, X = exports(f); open(f'{B}/dll{n}.txt', 'w').write(d); subprocess.run(['i686-w64-mingw32-strip', f], check=True)
    print(f, os.path.getsize(f), 'bytes', re.findall(r'DLL Name: (\S+)', d), len(X), 'exports', [x for x in X if x.startswith('_')][:3], 'suspicious:', [x for x in ('api-ms', 'InitOnce', 'SRW', 'VectoredException', 'EncodePointer', '__acrt', '_o_') if x in d])
