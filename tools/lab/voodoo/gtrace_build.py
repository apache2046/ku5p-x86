"""gtrace_build.py: the logging glide2x.dll (own copy of the open Glide source in voodoo/glide_trace): like glidebuild.py, but no board is needed and every write to the chip goes into a file (gtrace_src.c).
Changed files carry a note, as the 3DFX GLIDE Source Code General Public License asks for."""
import os, re, shutil, subprocess
import labpath
S = labpath.LAB + '/dl_3dfx/glide_src'; B = labpath.LAB + '/voodoo/glide_trace'; T = labpath.LAB + '/t'; NOTE = '/* MODIFIED 2026-12-26 for the KU5P x86 lab: no board, all writes to the chip are logged (gtrace) */\n'
cpu = '-O2 -ffast-math -march=pentium -std=gnu89 -fcommon -fno-strict-aliasing -fno-stack-protector -mcrtdll=msvcrt-os -D__USE_MINGW_ANSI_STDIO=0 -w'
ld = '-mcrtdll=msvcrt-os -static-libgcc -Wl,--major-os-version,4,--minor-os-version,0,--major-subsystem-version,4,--minor-subsystem-version,0 -Wl,--disable-dynamicbase,--disable-nxcompat -luser32 -lkernel32'
def exports(f): d = subprocess.run(['i686-w64-mingw32-objdump', '-p', f], capture_output=True, text=True).stdout; return d, re.findall(r'^\s*\[\s*\d+\]\s+\+base\[\s*\d+\]\s+(?:[0-9a-f]+\s+)?(\S+)$', d, re.M)
def make(D, l):
    r = subprocess.run(['nice', 'make', '-f', 'Makefile.mingw', '-j', '6', '-o', 'fxinline.h', '-o', 'fxgasm.h', 'CROSS=i686-w64-mingw32-', 'FX_GLIDE_HW=sst1', 'CPU=' + cpu, 'OPTFLAGS=' + cpu, 'LDLIBS=' + l, 'glide2x'], cwd=D, capture_output=True, text=True); o = r.stdout + r.stderr
    open(f'{B}/make.log', 'a').write(o); print('make', r.returncode)
    if r.returncode: print('\n'.join(x[:240] for x in o.split('\n') if re.search(r'\berror:|undefined|No rule|fatal', x))[:2500])
    return r.returncode == 0
def edit(f, *subs):
    t = open(f, encoding='latin1').read()
    for a, b in subs: n = t.count(a); assert n == 1, (f, n, a); t = t.replace(a, b)
    open(f, 'w', encoding='latin1').write(NOTE + t)
shutil.rmtree(B, ignore_errors=True); shutil.copytree(S, B, ignore=shutil.ignore_patterns('.git'))
G = B + '/glide2x/sst1'; D = G + '/glide/src'; os.path.exists(B + '/glide2x/swlibs') or os.symlink('../swlibs', B + '/glide2x/swlibs')
# the macros of all writes and reads
edit(G + '/incsrc/sst.h', ('#define GET(s) s\n#define GET16(s) s\n#define SET(d,s) d = s\n#define SET16(d,s) d = s\n#define SETF(d,s) (*(float *)&(d)) = s\n',
    'extern void gtrace_w32(void *, unsigned long); extern void gtrace_w16(void *, unsigned short); extern void gtrace_wf(void *, float); extern unsigned long gtrace_r32(void *);\n'
    '#define GET(s) gtrace_r32((void *)&(s))\n#define GET16(s) s\n#define SET(d,s) gtrace_w32((void *)&(d), (unsigned long)(s))\n#define SET16(d,s) gtrace_w16((void *)&(d), (unsigned short)(s))\n#define SETF(d,s) gtrace_wf((void *)&(d), (float)(s))\n'))
edit(G + '/init/initvg/util.c', ('    P6FENCE;\n    *addr = data;\n    P6FENCE;\n', '    gtrace_w32(addr, data);\n'), ('    P6FENCE;\n    return(*addr);\n', '    return(gtrace_r32(addr));\n'))
shutil.copy(T + '/gtrace_src.c', G + '/init/initvg/gtrace.inc'); open(G + '/init/initvg/util.c', 'a').write('\n#include "gtrace.inc"\n')
# the board: 3Dfx device 7 on bus 0; nothing asks the real PCI bus
X = 'extern void *gtrace_map(void); extern int gtrace_pci_get(unsigned long, unsigned long, unsigned long, unsigned long *); extern int gtrace_pci_set(unsigned long, unsigned long, unsigned long, unsigned long);\n'
f = B + '/swlibs/newpci/pcilib/fxpci.c'; t = open(f, encoding='latin1').read()
def body(head, code):
    global t
    m = re.search(head + r'[^;{]*\{', t); assert m, head; t = t[:m.end()] + '\n  ' + code + '\n' + t[m.end():]
body(r'\npciOpen\( void \)', 'pciLibraryInitialized = FXTRUE; return FXTRUE;'); body(r'\npciClose\( void \)', 'return FXTRUE;'); body(r'\npciDeviceExists\(', 'return device_number == 7;')
body(r'\npciGetConfigData\(', 'return gtrace_pci_get(reg.regAddress, reg.sizeInBytes, device_bus_func_number, (unsigned long *)data);'); body(r'\npciSetConfigData\(', 'return gtrace_pci_set(reg.regAddress, reg.sizeInBytes, device_bus_func_number, *data);')
body(r'\npciFindCardMulti\(', 'if (vendorID == 0x121A && deviceID == 1 && cardNum == 0) { *devNum = 7; return FXTRUE; } return FXFALSE;'); body(r'\npciMapCardMulti\(', 'if (vendorID == 0x121A && deviceID == 1 && cardNum == 0) { *devNum = 7; return (FxU32 *)gtrace_map(); } return NULL;')
k = t.index('const FxPlatformIOProcs* gCurPlatformIO'); open(f, 'w', encoding='latin1').write(NOTE + t[:k] + X + t[k:])
# what the card on the board reported: fbiRev 2, 4 MB, one TMU of revision 0 with 4 MB; 50 MHz
edit(G + '/init/initvg/info.c', ('        return FXTRUE;  /* if already got it, return */\n', '        return FXTRUE;  /* if already got it, return */\n    info->fbiConfig = 2; info->fbiBoardID = 0; info->fbiMemSpeed = 0; info->sstSliDetect = 0; info->fbiMemSize = 4; info->tmuConfig = 0x10; info->numberTmus = 1; info->tmuRevision = 0; info->tmuMemSize[0] = 4; info->tmuMemSize[1] = info->tmuMemSize[2] = 0;\n    return FXTRUE;\n'))
edit(G + '/init/initvg/sst1init.c', ('  /* Turn on Write combining for wrap 1-n  */\n', '  return;\n  /* Turn on Write combining for wrap 1-n  */\n'))
# locks of the frame buffer, end
edit(D + '/gpci.c', ('    grGlideShutdown();\n    break;', '    grGlideShutdown(); { extern void gtrace_close(void); gtrace_close(); }\n    break;'))
f = D + '/glfb.c'; t = open(f, encoding='latin1').read(); a = t.index('#if ( GLIDE_PLATFORM & GLIDE_HW_SST1 )', t.index('GR_ENTRY(grLfbLock,')); z = t.index('#elif ( GLIDE_PLATFORM & GLIDE_HW_SST96 )', a); q = t[a:z]
p = '            gc->lockPtrs[type] = buffer;\n'; assert q.count(p) == 2, q.count(p); i = q.index(p); j = q.index(p, i + 9)
L = '          if ( rv == FXTRUE ) gtrace_lock(%s);\n'; q = q[:i] + p + L % '0, buffer' + q[i + len(p):j] + p + L % '1, type | buffer << 4 | writeMode << 8 | info->strideInBytes << 16' + q[j + len(p):]; t = t[:a] + q + t[z:]
u = '    /* Restore depth bias level */\n'; assert t.count(u) == 1; t = t.replace(u, '    if ( type == GR_LFB_WRITE_ONLY ) gtrace_unlock();\n' + u)
k = t.index('#include <3dfx.h>'); open(f, 'w', encoding='latin1').write(NOTE + t[:k] + 'extern void gtrace_lock(unsigned long, unsigned long); extern void gtrace_unlock(void);\n' + t[k:])
f = D + '/gsst.c'; t = open(f, encoding='latin1').read(); a = t.index('  BAILOUT:\n', t.index('GR_ENTRY(grSstWinOpen')); t = t[:a] + '  { extern void gtrace_mark(unsigned long, unsigned long); gtrace_mark(4, resolution | nColBuffers << 8 | nAuxBuffers << 12 | (unsigned long)origin << 16); }\n' + t[a:]; open(f, 'w', encoding='latin1').write(NOTE + t)
L = G + '/lib/sst1'; os.makedirs(L, exist_ok=True); f = L + '/glide2x.dll'
open(D + '/fxinline.h', 'w').write('#ifndef __FX_INLINE_H__\n#define __FX_INLINE_H__\n#define kInternalFogTableEntryCount 0x40\n#endif\n'); open(D + '/fxgasm.h', 'w').write('; not used\n'); subprocess.run(['find', B + '/swlibs', '-name', '*.o', '-delete'], check=True)
assert make(D, ld) and os.path.exists(f)
X = [x for x in exports(f)[1] if re.search(r'@\d+$', x)]; open(D + '/names.def', 'w').write('EXPORTS\n' + ''.join(f'"_{x}" = "{x}"\n' for x in X)); os.remove(f); assert make(D, 'names.def ' + ld)
d, X = exports(f); subprocess.run(['i686-w64-mingw32-strip', f], check=True); O = labpath.LAB + '/voodoo/trace'; os.makedirs(O, exist_ok=True); shutil.copy(f, O + '/glide2x_trace.dll')
print(O + '/glide2x_trace.dll', os.path.getsize(f), 'bytes', re.findall(r'DLL Name: (\S+)', d), len(X), 'exports')
