#!/usr/bin/env python3
"""vdref.py [tree]: the frames that the RTL drew from the recorded commands (vdtrace.py) against those of the software renderer (trace/vdtdraw.c, written on its own): colour and depth; a sheet with both and the difference x 8"""
import labpath
import glob, os, re, sys
import numpy as np
from PIL import Image
L = labpath.LAB + '/voodoo/'; t = sys.argv[1] if len(sys.argv) > 1 else 'vd'; rows = []
def rd(f): b = np.fromfile(f, '<u2'); return b[:307200].reshape(480, 640), b[307200:].reshape(480, 640)
def rgb(c): return np.stack([(c >> 11) * 255 // 31, (c >> 5 & 63) * 255 // 63, (c & 31) * 255 // 31], -1).astype(np.int16)
for w in ['ut_begin', 'ut_middle', 'ut_end', 'unreal_begin', 'unreal_middle', 'unreal_end']:
    R = sorted(glob.glob(f'{L}trace/ref/{w}_*.raw'), key=lambda f: int(re.findall(r'\d+', f)[-1]))
    for i, f in enumerate(R):
        (c, z), (rc, rz) = rd(f'{L}replay/{t}/{w}_{i}.raw'), rd(f); a, b = rgb(c), rgb(rc); d = np.abs(a - b).max(-1); dz = np.abs(z.astype(int) - rz.astype(int))
        print(f'{w} {i}: colour equal {100 * (c == rc).mean():6.2f} %, within one step (8) {100 * (d <= 9).mean():6.2f} %, more than 32: {100 * (d > 32).mean():5.2f} %, mean {d.mean():.2f}; depth equal {100 * (z == rz).mean():6.2f} %, within 2 {100 * (dz <= 2).mean():6.2f} %, more than 64: {100 * (dz > 64).mean():.3f} %')
        if i == 0: rows.append(np.concatenate([a, b, np.minimum(np.abs(a - b) * 8, 255)], 1))
Image.fromarray(np.concatenate(rows, 0).astype(np.uint8)).resize((1440, 360 * len(rows))).save(f'{L}replay/{t}_ref.png'); print(f'{L}replay/{t}_ref.png')
