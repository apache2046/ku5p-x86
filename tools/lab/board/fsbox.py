"""fsbox.py <tag> [rounds]: DOS boxes on the full screen: open two boxes, switch each to the full screen, switch between them, back to windows; the text of the full screens is compared with the VGA font
(any glyph that is not in the font counts as damaged). Pictures frames/fs_<tag>_<n>.png"""
import os; os.chdir('/tmp/ku5/board/')
import sys, time
import numpy as np
from PIL import Image
import run
from bd import B
tag = sys.argv[1]; N = int(sys.argv[2]) if len(sys.argv) > 2 else 2; b = B(); k = 0
ROM = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude'; FONT = None
def look(what):
    """share of the 2000 cells whose glyph occurs in the reference set, number of cells with an unusual attribute"""
    global k, FONT
    f = f'frames/fs_{tag}_{k:02d}.png'; k += 1; s = b.snap(f); a = np.asarray(Image.open(f).convert('RGB')).astype(int)
    if a.shape[:2] != (400, 720): print(f'{f[7:]} {what:46} graphics {a.shape[1]}x{a.shape[0]}'); return a
    g = a.reshape(25, 16, 80, 9, 3).transpose(0, 2, 1, 3, 4).reshape(2000, 16, 9, 3); on = g.sum(3) > 60; keys = [o.tobytes() for o in on]; blank = np.zeros((16, 9), bool).tobytes()
    nb = sum(x != blank for x in keys); alt = 0
    for o in on:
        if o.any() and (o[0::2].any() and not o[1::2].any() or o[1::2].any() and not o[0::2].any()): alt += 1
    col = {tuple(c) for c in a.reshape(-1, 3)}; print(f'{f[7:]} {what:46} text: {nb} cells not blank, {len(set(keys))} different glyphs, only odd or even rows lit in {alt}; {len(col)} colours' + ('   <-- DAMAGED' if alt > 3 or len(col) > 3 else ''), flush=True); return a
def box(t):
    run.start('command', b); time.sleep(3); b.type(f'cls\nd:\necho box {t}\ndir /w c:\\windows\\command\n', 0.03); time.sleep(2.5)
look('desktop'); box('one'); look('box 1 in a window')
b.key('AltLeft', 'Enter', delay=4); look('box 1 full screen'); b.type('cls\necho after cls\ndir /w\n', 0.03); time.sleep(2); look('box 1 after cls, dir')
b.key('AltLeft', 'Enter', delay=4); look('box 1 in a window again'); b.key('AltLeft', 'Enter', delay=4); look('box 1 full screen again')
b.key('ControlLeft', 'Escape', delay=4); look('Ctrl+Esc: the desktop'); b.key('Escape', delay=1); box('two'); b.key('AltLeft', 'Enter', delay=4); look('box 2 full screen'); b.type('cls\necho two after cls\nver\n', 0.03); time.sleep(1); look('box 2 after cls')
for r in range(N):
    b.key('AltLeft', 'Tab', delay=4); look(f'Alt+Tab {r}a'); b.type('ver\n', 0.03); time.sleep(1); look(f'  after ver'); b.key('AltLeft', 'Tab', delay=4); look(f'Alt+Tab {r}b'); b.type('ver\n', 0.03); time.sleep(1); look('  after ver')
