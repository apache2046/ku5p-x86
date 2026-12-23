"""gdimode.py: GDICHK.EXE: optional display mode (width height bits) for the test"""
import subprocess, sys
from ku import *
p = S + '/vid/gdichk.c'; t = open(p).read()
def r(a, b):
    global t
    assert t.count(a) == 1, (t.count(a), a[:90]); t = t.replace(a, b)
if 'ChangeDisplaySettings' not in t:
    r("   GDICHK [n] [output file] [seed] */", "   GDICHK [n] [output file] [seed] [width height bits]: the last three choose a display mode for the test (16 or 32 bits a pixel) */")
    r("if (argc > 3) rs = atoi(argv[3]);\n", """if (argc > 3) rs = atoi(argv[3]);
    if (argc > 6) { DEVMODEA dm; LONG c; ZeroMemory(&dm, sizeof dm); dm.dmSize = sizeof dm; dm.dmPelsWidth = atoi(argv[4]); dm.dmPelsHeight = atoi(argv[5]); dm.dmBitsPerPel = atoi(argv[6]); dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL;
        c = ChangeDisplaySettingsA(&dm, CDS_FULLSCREEN); fprintf(f, "mode %s x %s x %s: %ld\\n", argv[4], argv[5], argv[6], c); fflush(f); if (c) { fclose(f); return 1; } Sleep(1500); }
""")
    r("fclose(f); return j != 0;\n}", "fclose(f); if (argc > 6) ChangeDisplaySettingsA(0, 0); return j != 0;\n}")
    open(p, 'w').write(t)
print(sh(PY, '-B', S + '/t/wcc.py', 'gdichk.c')[-300:])
