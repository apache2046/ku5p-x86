#!/usr/bin/env python3
"""pictures.py <directory with the captures>: makes docs/img/*.webp, the pictures of the page, from captures of the HDMI output of the board (PNG, not in the repository).
Captures of the whole 1280 x 720 picture are cut to what the PC shows. Needs Pillow."""
import os, sys
from PIL import Image
H = os.path.dirname(os.path.abspath(__file__)); OUT = H + '/../img/'
P = {'win98': 'frames/fb_6_end.png', 'win2000': 'frames/fb_2_end.png', 'winxp': 'frames/xps_035.png', 'linux': 'frames/fb_4_end.png', 'starcraft': 'mass_vd15c_1.png', 'redalert': 'ra_vd15_end.png',
     'unreal': 'page/unreal.png', 'ut': 'page/ut.png', 'halflife': 'page/halflife.png', 'diablo2': 'page/diablo2.png'}
os.makedirs(OUT, exist_ok=True)
for n, f in P.items():
    im = Image.open(os.path.join(sys.argv[1], f)).convert('RGB')
    if im.size == (1280, 720): im = im.crop((240, 60, 1040, 660))
    im.save(OUT + n + '.webp', quality=88, method=6); t = im.copy(); t.thumbnail((192, 144), Image.LANCZOS); t.save(OUT + n + '_s.webp', quality=82, method=6); print(n, im.size, os.path.getsize(OUT + n + '.webp') // 1024, 'KB +', os.path.getsize(OUT + n + '_s.webp') // 1024)
