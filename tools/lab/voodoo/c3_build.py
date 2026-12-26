"""c3_build.py: a glide2x.dll (open Glide source, own copy in cpu3d/glide) for scenes of 3D games on the core's simulator: as gtrace_build.py, but nothing is logged: a write to the chip is the plain store of the original macros.
The "card" is 16 MB of memory at 60000000h (its page table entries are changed to the card's place E4000000h in the scene afterwards, c3_scene.py). Changed files carry a note, as the licence asks for."""
import os, re, shutil, subprocess
import labpath
t = open(labpath.LAB + '/t/gtrace_build.py').read()
def sub(a, b, n=1):
    global t; assert t.count(a) == n, (t.count(a), a[:80]); t = t.replace(a, b)
sub("B = labpath.LAB + '/voodoo/glide_trace'", "B = labpath.LAB + '/cpu3d/glide'")
sub("no board, all writes to the chip are logged (gtrace)", "no board, 16 MB of memory in its place, nothing is logged (c3)")
i = t.index("edit(G + '/incsrc/sst.h'"); j = t.index("edit(G + '/init/initvg/util.c', ('    P6FENCE")
t = t[:i] + "edit(G + '/incsrc/sst.h', ('#define GET(s) s\\n', 'extern unsigned long gtrace_r32(void *);\\n#define GET(s) gtrace_r32((void *)&(s))\\n'))\n" + t[j:]
sub("shutil.copy(T + '/gtrace_src.c'", "shutil.copy(T + '/c3_card.c'")
sub("O = labpath.LAB + '/voodoo/trace'", "O = labpath.LAB + '/cpu3d'"); sub("glide2x_trace.dll", "glide2x_plain.dll", 3 if t.count("glide2x_trace.dll") == 3 else t.count("glide2x_trace.dll"))
os.makedirs(labpath.LAB + '/cpu3d', exist_ok=True)
exec(compile(t, 'c3_build', 'exec'))
