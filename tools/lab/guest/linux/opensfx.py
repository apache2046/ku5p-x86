"""opensfx.py ARCHIVE.tar.gz DIRECTORY : packs the sources of OpenSFX (73 WAV files and their list) into the sound set that OpenTTD reads: opensfx.cat (index of offset and size, then name, WAV file, file name each) and opensfx.obs"""
import hashlib, os, re, struct, sys, tarfile
with tarfile.open(sys.argv[1]) as t: f = {m.name.split('/', 1)[1]: t.extractfile(m).read() for m in t if m.isfile() and re.search(r'/(src|docs)/', m.name)}
s = f['src/opensfx.psfo'].decode('utf-8').replace('{{REPO_TITLE}}', 'OpenSFX 0.2.3'); e = re.findall(r'^"src/(wav/osfx_\d\d\.wav)" (.*)$', s, re.M); assert len(e) == 73, len(e)
p = 73 * 8; idx = b''; body = b''
for n, name in e:
    w = f['src/' + n]; assert w[:4] == b'RIFF' and w[8:16] == b'WAVEfmt ', n; k = 20 + struct.unpack('<I', w[16:20])[0]; fmt = struct.unpack('<HHIIHH', w[20:36])
    assert w[k:k + 4] == b'data' and fmt[0] == 1 and fmt[1] in (1, 2) and fmt[5] in (8, 16), (n, w[k:k + 4], fmt); assert k + 8 + struct.unpack('<I', w[k + 4:k + 8])[0] <= len(w), n
    a = name.encode()[:250] + b'\0'; b = os.path.basename(n).encode() + b'\0'; idx += struct.pack('<II', p + len(body) | 1 << 31, len(w)); body += bytes([len(a)]) + a + w + bytes([len(b)]) + b
c = idx + body; d = sys.argv[2]; os.makedirs(d, exist_ok=True); open(d + '/opensfx.cat', 'wb').write(c); open(d + '/license.txt', 'wb').write(f['docs/license.txt']); open(d + '/credits.txt', 'w').write(s)
open(d + '/opensfx.obs', 'w').write(f'''[metadata]
name        = OpenSFX
shortname   = OSFX
version     = 3
description = OpenSFX 0.2.3, sound set for OpenTTD. Creative Commons Sampling Plus 1.0; the authors: credits.txt

[files]
samples     = opensfx.cat

[md5s]
opensfx.cat = {hashlib.md5(c).hexdigest()}

[origin]
default     = https://github.com/OpenTTD/OpenSFX
''')
print(len(e), 'sounds,', len(c), 'bytes')
