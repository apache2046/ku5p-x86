"""flashinfo.py DUMP.bin [OTHER.bin]: what is in a dump of the configuration flash (openFPGALoader --dump-flash): bitstreams with their IDCODE and options, how much is used, whether the upper half only repeats the lower one; with OTHER: are they the same"""
import hashlib, re, struct, sys
d = open(sys.argv[1], 'rb').read(); F = 65536; print(len(d), 'bytes, SHA-256', hashlib.sha256(d).hexdigest())
used = [i for i in range(len(d) // F) if d[i * F:(i + 1) * F].count(0xFF) != F]; R = []
for i in used:
    if R and R[-1][1] == i: R[-1][1] = i + 1
    else: R.append([i, i + 1])
print('sectors in use:', ', '.join(f'{a * F:#x}..{b * F - 1:#x} ({(b - a) / 16:.1f} MB)' for a, b in R) or 'none'); h = len(d) // 2; print('upper half', 'REPEATS the lower one' if d[:h] == d[h:] and used else 'is not a copy of the lower one')
for m in re.finditer(b'\xaa\x99\x55\x66', d):
    p = m.start(); W = struct.unpack('>64I', d[p:p + 256]); o = {}; k = 1
    while k < 60:
        w = W[k]; k += 1
        if w >> 29 == 1 and w >> 27 & 3 == 2 and w & 0x7FF == 1: o[w >> 13 & 0x1F] = W[k]; k += 1
    if 12 in o or 31 in o: print(f'bitstream, sync word at {p:#x}: ' + ' '.join(f'{n}={o[r]:08x}' for r, n in ((12, 'IDCODE'), (31, 'BSPI'), (9, 'COR0'), (16, 'WBSTAR'), (13, 'USERID')) if r in o) + (' (XCKU5P)' if o.get(12, 0) & 0xFFFFFFF == 0x4A62093 else ''))
if len(sys.argv) > 2: e = open(sys.argv[2], 'rb').read(); print('SAME' if d == e else f'DIFFERENT in {sum(a != b for a, b in zip(d, e))} bytes, {len(d)} and {len(e)} long')
