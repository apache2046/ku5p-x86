"""gtrace_png.py OUT.png WIDTH FILE...: pictures side by side (each scaled to WIDTH), for looking at"""
import sys
from PIL import Image
P = [Image.open(f).convert('RGB') for f in sys.argv[3:]]; w = int(sys.argv[2]); P = [p.resize((w, p.height * w // p.width), Image.BILINEAR if w < p.width else Image.NEAREST) for p in P]
c = 3 if len(P) > 4 else 2 if len(P) > 1 else 1; h = max(p.height for p in P); S = Image.new('RGB', (c * w, -(-len(P) // c) * h))
for i, p in enumerate(P): S.paste(p, (i % c * w, i // c * h))
S.save(sys.argv[1]); print(sys.argv[1], S.size)
