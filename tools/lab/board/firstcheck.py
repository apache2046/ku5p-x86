"""firstcheck.py <tag>: the first checks of a new bitstream: GDICHK (random GDI operations against a DIB, pixel by pixel) in several modes, VGAWR (clocks per
write through the window at A0000h). Results: res64/<tag>_gdi*.txt, res64/<tag>_vgawr.txt"""
import os, labpath; labpath.cd('board')
import subprocess, sys, time
from bd import B
tag = sys.argv[1]; b = B(); PY = '../venv/bin/python'
J = [x for x in [('gdi16', '\\gdichk 1500 \\r_gdi16.txt', 26), ('gdi32', '\\gdichk 1200 \\r_gdi32.txt 7 640 480 32', 40), ('gdi6416', '\\gdichk 1200 \\r_gdi64.txt 9 640 480 16', 30), ('gdi1024', '\\gdichk 1200 \\r_gdi10.txt 5 1024 768 16', 40), ('vgawr', '\\vgawr > \\r_vgawr.txt', 30)] if len(sys.argv) < 3 or x[0] in sys.argv[2].split(',')]
for n, c, w in J:
    subprocess.run([PY, '-B', 'opendos.py'], capture_output=True); b.click(400, 250); time.sleep(0.4); b.type('d:\ncls\n' + c + '\n', 0.03); time.sleep(w); b.snap(f'fc_{n}.png')
time.sleep(4); F = [{'gdi16': 'R_GDI16.TXT', 'gdi32': 'R_GDI32.TXT', 'gdi6416': 'R_GDI64.TXT', 'gdi1024': 'R_GDI10.TXT', 'vgawr': 'R_VGAWR.TXT'}[x[0]] for x in J]
print(subprocess.run([PY, '-B', 'gfile.py', *F, '--to', 'resapps'], capture_output=True, text=True).stdout[-6000:])
for (n, _, _), f in zip(J, F):
    if os.path.exists('resapps/' + f): os.replace('resapps/' + f, f'res64/{tag}_{n}.txt')
