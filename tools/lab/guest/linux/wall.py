"""wall.py OUT.jpg : the wallpaper, calculated (no foreign material): a dark gradient with conductors like those of a chip"""
import sys, random
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageFilter
W, H = 1024, 768; S = 2; random.seed(7)
y, x = np.mgrid[0:H * S, 0:W * S].astype(np.float32); r = np.hypot((x / S - 700) / 900, (y / S - 250) / 700)
a = np.stack([24 + 22 * (1 - r), 44 + 48 * (1 - r), 70 + 74 * (1 - r)], -1).clip(0, 255).astype(np.uint8)
i = Image.fromarray(a); g = Image.new('RGB', i.size); d = ImageDraw.Draw(g)
for k in range(90):                                          # conductors: right angles and 45 degrees
    px, py = random.randrange(0, W, 16), random.randrange(0, H, 16); dx, dy = random.choice([(1, 0), (0, 1), (-1, 0), (0, -1)]); c = random.choice([(30, 60, 84), (36, 74, 96), (28, 56, 90)]); p = [(px, py)]
    for n in range(random.randrange(2, 6)):
        l = random.randrange(2, 12) * 16; px += dx * l; py += dy * l; p.append((px, py)); q = random.choice([-1, 1]); l = 16; px += dx * l + (q * l if dx == 0 else 0); py += dy * l + (q * l if dy == 0 else 0); p.append((px, py))
    d.line([(u * S, v * S) for u, v in p], fill=c, width=3)
    for u, v in (p[0], p[-1]): d.ellipse([(u - 4) * S, (v - 4) * S, (u + 4) * S, (v + 4) * S], outline=c, width=3)
b = np.asarray(i).astype(int) + np.asarray(g) // 2; i = Image.fromarray(b.clip(0, 255).astype(np.uint8)); d = ImageDraw.Draw(i)
def f(n, s):
    for p in ('/System/Library/Fonts/Supplemental/Arial Bold.ttf' if n else '/System/Library/Fonts/Supplemental/Arial.ttf', '/System/Library/Fonts/Helvetica.ttc'):
        try: return ImageFont.truetype(p, s * S)
        except OSError: pass
    return ImageFont.load_default()
d.text((W * S - 40 * S, H * S - 130 * S), 'Linux', font=f(1, 54), fill=(150, 184, 214), anchor='rs'); d.text((W * S - 42 * S, H * S - 100 * S), 'x86 on Kintex UltraScale+', font=f(0, 19), fill=(110, 146, 178), anchor='rs')
i.resize((W, H), Image.LANCZOS).save(sys.argv[1], quality=90)
