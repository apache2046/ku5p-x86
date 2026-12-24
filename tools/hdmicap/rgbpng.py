"""rgbpng.py <out.png> [raw file]: one picture of the board's HDMI output, exact RGB, as PNG (uvcrgb serve must be running)"""
import os, subprocess, sys, numpy as np
from PIL import Image
b = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../.build/bin/uvcrgb'); r = sys.argv[2] if len(sys.argv) > 2 else sys.argv[1] + '.raw'; subprocess.run([b, 'raw', r], check=True); Image.fromarray(np.fromfile(r, np.uint8).reshape(720, 1280, 3)).save(sys.argv[1])
if len(sys.argv) < 3: os.remove(r)
