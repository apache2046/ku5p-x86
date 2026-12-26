"""glidetests.py: the test programs of the open Glide source (test00..test29) as programs for Windows 98 that use 3dfx's own glide2x.dll (names _grGlideInit@0); .build/lab/voodoo/gtests/*.EXE and their textures; options of the tests: -n <frames>, -d <file> (frame buffer into a file)"""
import glob, os, re, shutil, subprocess
import labpath
B = labpath.LAB + '/voodoo/glide_build'; T = B + '/glide2x/sst1/glide/tests'; O = labpath.LAB + '/voodoo/gtests'; KIT = labpath.LAB + '/dl_3dfx/a/kit/glide2x.dll'; G = labpath.W + '/tools/lab/guest'
shutil.rmtree(O, ignore_errors=True); os.makedirs(O)
d = subprocess.run(['i686-w64-mingw32-objdump', '-p', KIT], capture_output=True, text=True).stdout; X = sorted(set(re.findall(r'\b_((?:gr|gu|Conv)\w+@\d+)', d))); print(len(X), 'functions of the DLL')
open(O + '/glide2x.def', 'w').write('LIBRARY glide2x.dll\nEXPORTS\n' + ''.join(f'{x} == _{x}\n' for x in X)); r = subprocess.run(['i686-w64-mingw32-dlltool', '-d', O + '/glide2x.def', '-l', O + '/libglide2x.a'], capture_output=True, text=True); print('import library', r.returncode, r.stderr[:300])
C = ['i686-w64-mingw32-gcc', '-O2', '-march=i586', '-mno-mmx', '-mno-sse', '-mfpmath=387', '-std=gnu89', '-fcommon', '-mcrtdll=msvcrt-os', '-D__USE_MINGW_ANSI_STDIO=0', '-fno-asynchronous-unwind-tables', '-fno-stack-protector', '-w', '-D__WIN32__', '-UWINNT', '-DSST1', '-D__MSC__=1', '-DNDEBUG_', '-I' + B + '/glide2x/sst1/glide/src', '-I' + B + '/glide2x/sst1/incsrc', '-I' + B + '/glide2x/sst1/init', '-I' + B + '/swlibs/fxmisc']
L = ['-static', '-nostartfiles', '-Wl,-e,_start98', '-Wl,--subsystem,console:4.0', '-Wl,--major-os-version,4,--minor-os-version,0', '-Wl,--disable-dynamicbase,--disable-nxcompat,--disable-reloc-section', '-Wl,-s', '-L' + O, '-lglide2x', '-lgdi32', '-luser32']
ok = 0
for f in sorted(glob.glob(T + '/test[0-9][0-9].c')):
    n = os.path.basename(f)[:-2]; e = f'{O}/{n.upper()}.EXE'; r = subprocess.run(C + ['-o', e, G + '/crt98.c', T + '/tlib.c', f] + L, capture_output=True, text=True)
    if r.returncode: print(n, 'FAILED', '\n'.join(l[:200] for l in r.stderr.split('\n') if 'rror' in l or 'undefined' in l)[:700]); continue
    ok += 1
    if n == 'test05': t = subprocess.run(['i686-w64-mingw32-objdump', '-p', e], capture_output=True, text=True).stdout; print(re.findall(r'DLL Name: (\S+)', t), re.findall(r'_gr\w+@\d+', t)[:4])
for f in glob.glob(T + '/*.3df'): shutil.copy(f, O + '/' + os.path.basename(f).upper())
print(ok, 'programs', len(glob.glob(O + '/*.3DF')), 'textures')
