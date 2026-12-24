"""fbcmp.py [times]: the picture in the frame buffer (network screenshot, port 8652) against the HDMI output (uvcrgb), pixel by pixel; the scaler: 1:1 centred, 2x up to 640x360, 3x up to 426x240. HDMI before and after the screenshot must be equal (nothing moved)"""
import io, os, subprocess, sys, time, urllib.request, numpy as np
from PIL import Image
D = os.path.dirname(os.path.abspath(__file__)); U = D + '/../../.build/bin/uvcrgb'; T = '/tmp/fbcmp.raw'
def hd(): subprocess.run([U, 'raw', T], check=True); return np.fromfile(T, np.uint8).reshape(720, 1280, 3)
def fb(): return np.asarray(Image.open(io.BytesIO(urllib.request.urlopen('http://127.0.0.1:8652/screenshot.png', timeout=15).read())).convert('RGB'))
for _ in range(int(sys.argv[1]) if len(sys.argv) > 1 else 3):
    for k in range(8):
        a = hd(); f = fb(); b = hd()
        if np.array_equal(a, b): break
        time.sleep(0.3)
    h, w = f.shape[:2]; g, z = f, 1
    if h % 2 == 0 and h <= 480 and np.array_equal(f[0::2], f[1::2]) and w % 2 == 0 and np.array_equal(f[:, 0::2], f[:, 1::2]): g = f[0::2, 0::2]
    z = 3 if g.shape[1] <= 426 and g.shape[0] <= 240 else 2 if g.shape[1] <= 640 and g.shape[0] <= 360 else 1; e = g.repeat(z, 0).repeat(z, 1); H, W = e.shape[:2]; y, x = (720 - H) // 2, (1280 - W) // 2; c = a[y:y + H, x:x + W]
    q = lambda p: np.stack([p[..., 0] >> 3, p[..., 1] >> 2, p[..., 2] >> 3], -1); d = (q(c) != q(e)).any(2); m = np.ones((720, 1280), bool); m[y:y + H, x:x + W] = False
    print(f'frame buffer {w}x{h}, shown {W}x{H} (x{z}) at {x},{y}: {int(d.sum())} of {d.size} pixels different (RGB565), 24-bit values equal {100 * (c == e).all(2).mean():.2f} %, border black: {not a[m].any()}, HDMI steady: {np.array_equal(a, b)}'); time.sleep(0.5)
