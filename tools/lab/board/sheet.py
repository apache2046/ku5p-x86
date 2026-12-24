"""sheet.py <out.png> <png>...: contact sheet, 3 per row"""
import os, labpath; labpath.cd('board')
import sys
from PIL import Image
P = sys.argv[2:]; n = len(P); w, h = 530, 398; im = Image.new('RGB', (3 * w, h * ((n + 2) // 3)))
for i, f in enumerate(P): im.paste(Image.open(f).convert('RGB').resize((w, h)), (w * (i % 3), h * (i // 3)))
im.save(sys.argv[1])
