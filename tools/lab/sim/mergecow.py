"""mergecow.py <image> <overlay.cow> <new image>: image with the overlay of ku5_udp_server.py written into it (the two sources are only read)"""
import shutil, struct, sys
a, c, o = sys.argv[1:4]; shutil.copyfile(a, o); n = 0
with open(c, 'rb') as f, open(o, 'r+b') as g:
    while (h := f.read(4)) and len(h) == 4:
        d = f.read(512)
        if len(d) < 512: break
        g.seek(struct.unpack('<I', h)[0] * 512); g.write(d); n += 1
print(n, 'sectors ->', o)
