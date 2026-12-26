"""gtget.py <name>: fetches the frame buffers of the Glide tests (D:\\GTESTS\\T*.OUT, GT.LOG) from the running machine into .build/lab/voodoo/<name>/, decodes them (SRLE, 565) into PNG, one sheet of all: board/gt_<name>.png"""
import glob, os, struct, sys
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
import numpy as np
from PIL import Image, ImageDraw
from gfile import Guest
def decode(b):
    sig, w, h, dep, typ = struct.unpack_from('<IHHBB', b, 0); p = 10; o = np.zeros(w * h, np.uint16); i = 0
    while i < w * h and p < len(b):
        c = b[p]; p += 1; n = (c & 127) + 1
        if c & 128: o[i:i + n] = struct.unpack_from('<H', b, p)[0]; p += 2
        else: v = np.frombuffer(b, '<u2', min(n, (len(b) - p) // 2), p); o[i:i + len(v)] = v[:max(0, w * h - i)]; p += 2 * n
        i += n
    return w, h, o.reshape(h, w), i
def rgb(o): return np.stack([((o >> 11) * 527 + 23) >> 6, (((o >> 5) & 63) * 259 + 33) >> 6, ((o & 31) * 527 + 23) >> 6], axis=2).astype(np.uint8)
if __name__ == '__main__':
    D = f'{labpath.LAB}/voodoo/{sys.argv[1]}'; os.makedirs(D, exist_ok=True); g = Guest(); L = []
    for e in g.ls('GTESTS'):
        n = e[0].upper()
        if n.endswith('.OUT') or n == 'GT.LOG': open(f'{D}/{n}', 'wb').write(g.read('GTESTS/' + n))
    for f in sorted(glob.glob(D + '/T*.OUT')):
        b = open(f, 'rb').read(); w, h, o, i = decode(b); Image.fromarray(rgb(o)).save(f[:-4] + '.png'); L.append(f[:-4]); print(os.path.basename(f), w, h, 'dots', i, 'colours', len(np.unique(o)), flush=True)
    W, H, C = 320, 240, 6; S = Image.new('RGB', (W * C, (H + 16) * ((len(L) + C - 1) // C)), (40, 40, 40)); d = ImageDraw.Draw(S)
    for k, f in enumerate(L): x, y = k % C * W, k // C * (H + 16); S.paste(Image.open(f + '.png').resize((W, H), Image.LANCZOS), (x, y + 16)); d.text((x + 4, y + 2), os.path.basename(f), fill=(255, 255, 0))
    S.save(f'gt_{sys.argv[1]}.png'); print(open(D + '/GT.LOG', errors='replace').read()[-1500:])
