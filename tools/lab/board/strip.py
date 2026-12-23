"""strip.py [n]: put pictures next to each other: strip.py out.png a.png b.png ..."""
import sys
from PIL import Image
o, F = sys.argv[1], sys.argv[2:]; w = 640; W = Image.new('RGB', (w * min(3, len(F)), 484 * ((len(F) + 2) // 3)), (60, 0, 60))
for k, f in enumerate(F): im = Image.open(f).convert('RGB'); print(f, im.size); im.thumbnail((w - 4, 480)); W.paste(im, (k % 3 * w, k // 3 * 484))
W.save(o)
