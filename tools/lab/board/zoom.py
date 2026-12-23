"""zoom.py <in.png> <x> <y> <w> <h> <scale> <out.png>"""
import sys
from PIL import Image
f, x, y, w, h, s, o = sys.argv[1], *map(int, sys.argv[2:7]), sys.argv[7]
Image.open(f).convert('RGB').crop((x, y, x + w, y + h)).resize((w * s, h * s), Image.NEAREST).save(o)
