"""regdw.py IMAGE SYSTEM_DIR HIVE NAME=VALUE...: sets values of 4 bytes that are in a registry file already (every key that has a value of that name): e.g. regdw.py w2k.img WINNT system AutoReboot=0
Only the data in the value cells changes, the size of nothing; Windows must be shut down (the log file is not looked at)"""
import os, re, struct, subprocess, sys, tempfile
img, d, hive, S = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); P = img + '@@32256'; p = f'::/{d}/system32/config/{hive}'; t = tempfile.mkdtemp() + '/h'
subprocess.run(['mcopy', '-i', P, p, t], env=E, check=True); b = bytearray(open(t, 'rb').read()); assert b[:4] == b'regf', 'not a registry file'
a, c = struct.unpack('<II', b[4:12]); print('sequence numbers', a, c, 'clean' if a == c else 'NOT CLEAN: Windows was not shut down')
for s in S:
    n, v = s.split('='); n = n.encode(); k = 0
    for m in re.finditer(re.escape(b'vk' + struct.pack('<H', len(n))), b):
        o = m.start(); ln, off, ty, fl = struct.unpack('<IIIH', b[o + 4:o + 18])
        if b[o + 20:o + 20 + len(n)].lower() == n.lower() and fl & 1 and ln == 0x80000004 and ty == 4: old = struct.unpack('<I', b[o + 8:o + 12])[0]; b[o + 8:o + 12] = struct.pack('<I', int(v, 0)); k += 1; print(n.decode(), old, '->', v)
    if not k: print(n.decode(), 'NOT FOUND')
open(t, 'wb').write(b); subprocess.run(['mcopy', '-o', '-D', 'o', '-i', P, t, p], env=E, check=True)
