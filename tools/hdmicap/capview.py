"""capview.py png <raw UYVY> <out.png> [709|601] [limited|full]   a picture of hdmicap as PNG
capview.py check <raw> [yuv|rgb]: a picture of the test design hdmi_probe (probe/hdmi_probe.sv, every pixel known) against what it must be: error for each region; rgb = 24-bit pictures of uvcrgb"""
import sys, numpy as np
W, H = 1280, 720; K = {'709': (0.2126, 0.0722), '601': (0.299, 0.114)}
def yuv(p):
    a = np.fromfile(p, np.uint8)[:W * H * 2].reshape(H, W // 2, 4); y = np.empty((H, W), np.uint8); y[:, 0::2] = a[..., 1]; y[:, 1::2] = a[..., 3]; return y, a[..., 0].repeat(2, 1), a[..., 2].repeat(2, 1)
def rgb(y, u, v, m='709', full=False):
    kr, kb = K[m]; y, u, v = (z.astype(float) for z in (y, u, v)); y = y if full else (y - 16) * 255 / 219; s = 255 / 255 if full else 255 / 224; u = (u - 128) * s; v = (v - 128) * s
    r = y + 2 * (1 - kr) * v; b = y + 2 * (1 - kb) * u; g = (y - kr * r - kb * b) / (1 - kr - kb); return np.clip(np.stack([r, g, b], -1) + 0.5, 0, 255).astype(np.uint8)
def tpat(frame):
    x, y = np.meshgrid(np.arange(W), np.arange(H)); o = np.zeros((H, W, 3), int); r = x // 5; f = lambda m, c: o.__setitem__(m, np.asarray(c)[m] if np.ndim(c) == 3 else c)
    f(y < 32, np.repeat(((frame >> (31 - x // 40)) & 1)[..., None] * 255, 3, 2)); B = np.array([[255] * 3, [255, 255, 0], [0, 255, 255], [0, 255, 0], [255, 0, 255], [255, 0, 0], [0, 0, 255], [0] * 3]); f((y >= 32) & (y < 288), B[x // 160]); z = np.zeros_like(r)
    f((y >= 288) & (y < 352), np.stack([r, r, r], -1)); f((y >= 352) & (y < 416), np.stack([r, z, z], -1)); f((y >= 416) & (y < 480), np.stack([z, r, z], -1)); f((y >= 480) & (y < 544), np.stack([z, z, r], -1)); f((y >= 544) & (y < 608), np.repeat(((x ^ y) & 1)[..., None] * 255, 3, 2))
    b = (frame & 255) * 5; g = np.where((x >= b) & (x < b + 5), 255, np.where(((x >> 4) ^ (y >> 4)) & 1, 0x40, 0x20)); f(y >= 608, np.repeat(g[..., None], 3, 2)); return o
if __name__ == '__main__':
    if sys.argv[1] == 'png':
        from PIL import Image
        Image.fromarray(rgb(*yuv(sys.argv[2]), *(sys.argv[4:5] or ['709']), full='full' in sys.argv)).save(sys.argv[3])
    else:
        kind = sys.argv[3] if len(sys.argv) > 3 else 'yuv'; R = {'frame number': (0, 32), 'colour bars': (32, 288), 'grey ramp': (288, 352), 'red ramp': (352, 416), 'green ramp': (416, 480), 'blue ramp': (480, 544), 'single pixels': (544, 608), 'moving bar': (608, 720)}
        P = {'rgb': np.fromfile(sys.argv[2], np.uint8)[:W * H * 3].reshape(H, W, 3)} if kind == 'rgb' else {f'{m} {"full" if q else "limited"}': rgb(*yuv(sys.argv[2]), m, q) for m in K for q in (False, True)}
        for n, p in P.items():
            fr = int(''.join('1' if p[16, 40 * i + 20].mean() > 127 else '0' for i in range(32)), 2); t = tpat(fr); e = np.abs(p.astype(int) - t); print(f'{n}: picture number {fr}, pixels exactly right {100 * (e.max(2) == 0).mean():.2f} %, mean error {e.mean():.3f}, largest {e.max()}')
            print('   ' + '; '.join(f'{k}: mean {e[a:b].mean():.2f} max {e[a:b].max()}' for k, (a, b) in R.items()))
            if n == list(P)[0] or n == '601 limited': print('   bars (middle):', ' '.join('/'.join(map(str, p[160, 160 * i + 80])) for i in range(8)))
