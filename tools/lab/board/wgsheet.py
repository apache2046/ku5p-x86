"""wgsheet.py <tag a> <tag b> [n]: picture n (default 2) of every Windows game of two versions side by side -> wg_cmp.png"""
import os, labpath; labpath.cd('board')
import glob, sys
from PIL import Image, ImageDraw
T = sys.argv[1:3]; n = int(sys.argv[3]) if len(sys.argv) > 3 else 2; G = ['tribes', 'heroes3', 'caesar3', 'thosp', 'outpost2', 'uplink', 'nfs1', 'mtm']; W, H = 480, 360; o = Image.new('RGB', (W * 4, H * 4)); d = ImageDraw.Draw(o); i = 0
for g in G:
    for t in T:
        L = sorted(glob.glob(f'frames/wg_{t}_{g}_*.png')); f = L[min(n, len(L) - 1)] if L else None
        if f: a = Image.open(f).convert('RGB'); o.paste(a.resize((W, H)), (W * (i % 4), H * (i // 4))); d.rectangle((W * (i % 4), H * (i // 4), W * (i % 4) + 150, H * (i // 4) + 12), fill=(0, 0, 0)); d.text((W * (i % 4) + 3, H * (i // 4) + 1), f'{t} {g} {a.size}', fill=(255, 255, 0))
        i += 1
o.save('wg_cmp.png')
