"""build.py [name...]: compiles the test programs of this directory for Windows 98 into .build/lab/guest/<NAME>.EXE and lists imports that Windows 98 does not have"""
import glob, os, re, subprocess, sys
D = os.path.dirname(os.path.abspath(__file__)); O = os.path.join(D, '../../../.build/lab/guest'); CC = 'i686-w64-mingw32-gcc'; os.makedirs(O, exist_ok=True)
for f in sorted(glob.glob(D + '/*.c')):
    n = os.path.basename(f)[:-2]
    if n == 'crt98' or len(sys.argv) > 1 and n not in sys.argv[1:]: continue
    e = f'{O}/{n.upper()}.EXE'; r = subprocess.run([CC, '-O2', '-march=i586', '-mno-mmx', '-mno-sse', '-mfpmath=387', '-mcrtdll=msvcrt-os', '-D__USE_MINGW_ANSI_STDIO=0', '-fno-asynchronous-unwind-tables', '-fno-stack-protector', '-w', '-static', '-nostartfiles', '-Wl,-e,_start98', '-Wl,--subsystem,console:4.0', '-Wl,--major-os-version,4,--minor-os-version,0', '-Wl,--disable-dynamicbase,--disable-nxcompat,--disable-reloc-section', '-Wl,-s', '-o', e, D + '/crt98.c', f, '-lgdi32', '-luser32', '-ladvapi32', '-lddraw', '-ldxguid'], capture_output=True, text=True)
    if r.returncode: print(n, 'FAILED', r.stderr[-700:]); continue
    if 'PE subsystem: WINDOWS' in open(f).read():          # no console
        with open(e, 'r+b') as h: h.seek(0x3C); p = int.from_bytes(h.read(4), 'little') + 24 + 68; h.seek(p); assert h.read(2) == b'\3\0'; h.seek(p); h.write(b'\2\0')
    t = subprocess.run(['i686-w64-mingw32-objdump', '-p', e], capture_output=True, text=True).stdout; print(n, os.path.getsize(e), 'bytes, DLLs', re.findall(r'DLL Name: (\S+)', t), 'functions of KERNEL32/MSVCRT:', len(re.findall(r'^\s+[0-9a-f]+\s+(?:<none>\s+)?[0-9a-f]+\s+\w+', t, re.M)), 'suspicious:', [x for x in ('api-ms', 'InitOnce', 'SRW', 'VectoredException', 'EncodePointer', '__acrt', '_o_') if x in t])
for f in sorted(glob.glob(D + '/*.asm') + [D + '/../../../tests/dos/vgawr.asm']):          # DOS programs
    n = os.path.basename(f)[:-4]
    if len(sys.argv) > 1 and n not in sys.argv[1:]: continue
    r = subprocess.run(['nasm', '-f', 'bin', '-I', os.path.dirname(f) + '/', f, '-o', f'{O}/{n.upper()}.COM'], capture_output=True, text=True); print(n, 'FAILED ' + r.stderr[-500:] if r.returncode else f'{os.path.getsize(f"{O}/{n.upper()}.COM")} bytes')
