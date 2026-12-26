"""c3_run.py <build> <warm> <insns> <jobs> <scene>... [-- more options]: scenes of ck/v3c with the card (--vd); output in ck/h/c3_<build>_<scene>.txt; one line each: IPC, frames, shares"""
import concurrent.futures as cf, re, subprocess, sys
import labpath
C = labpath.LAB + '/ck'; a = sys.argv[1:]; x = a[a.index('--') + 1:] if '--' in a else []; a = a[:a.index('--')] if '--' in a else a; b, w, n, j = a[0], a[1], a[2], int(a[3])
g = lambda p, o, d='nan': float((re.search(p, o) or [0, d])[1])
def run(s):
    o = subprocess.run(['nice', '-n', '8', f'{C}/{b}/tb_ckpt', '--ram', f'{C}/v3c/{s}.ram', '--regs', f'{C}/v3c/{s}.regs', '--warm', w, '--insns', n, '--mhz', '164.384', '--vd', '--prof', f'{C}/h/c3_{b}_{s}.prof', *x], capture_output=True, text=True); o = o.stdout + o.stderr
    open(f'{C}/h/c3_{b}_{s}.txt', 'w').write(o); return s, o
with cf.ThreadPoolExecutor(j) as ex:
    for s, o in ex.map(run, a[4:]):
        F = [(int(x), int(y), int(z)) for x, y, z in re.findall(r'frame: (\d+) kclk, (\d+) k instructions, (\d+) writes', o)]; t = o[o.find('TOPDOWN'):]
        print(f'{s:7s} {(re.search("CKPT (\\w+)", o) or [0, "?"])[1]} IPC {g(r"IPC=([0-9.]+)", o):.3f} upi {g(r"upi=([0-9.]+)", o):.2f} user {g(r"user=([0-9.]+)", o):.0f}% halt {g(r"halt=([0-9.]+)", o):.0f}% | retire {g(r"retire=([0-9.]+)", t):.1f} wrong {g(r"wrongpath=([0-9.]+)", t):.1f} refill {g(r"flush_refill=([0-9.]+)", t):.1f} sys {g(r"sysfreeze=([0-9.]+)", t):.1f} front {g(r"frontend=([0-9.]+)", t):.1f} back {g(r"backend=([0-9.]+)", t):.1f} | card {g(r"card: writes=(\d+)", o):.0f} writes, no room {100 * g(r"without room=(\d+)", o) / g(r" cyc=(\d+)", o):.1f}% reads {g(r"reads=(\d+)", o):.0f} | frames {len(F)}:', *[f'{c / 164.384:.1f}ms/{i}k/{k}w' for c, i, k in F[:6]], flush=True)
