"""viotrace.py <dos|win> <image> <directory of Doom> [seconds] [name]: Doom's demo in QEMU (disk writes discarded), trace of the VGA port writes: how long before / after a page flip (CRTC 0Ch) does the game (or Windows) write the palette (3C8h/3C9h)?"""
import os, re, subprocess, sys, threading, time
S = '/tmp/ku5'; sys.path.insert(0, S + '/qemu'); from qctl import Q
mode, img, d = sys.argv[1:4]; T = float(sys.argv[4]) if len(sys.argv) > 4 else 60; nm = sys.argv[5] if len(sys.argv) > 5 else 'vio_' + mode; sock = f'/tmp/q_{nm}.sock'
if os.path.exists(sock): os.remove(sock)
p = subprocess.Popen(['nice', '-n', '5', 'qemu-system-i386', '-name', nm, '-cpu', 'pentium2,-apic', '-m', '128', '-drive', f'file={img},format=raw,if=ide', '-snapshot', '-vga', 'std', '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220',
                      '-nic', 'none', '-display', 'none', '-qmp', f'unix:{sock},server,nowait', '-msg', 'timestamp=on'], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, errors='replace')
E = []; raw = []
def rd():
    for l in p.stderr:
        if len(raw) < 6: raw.append(l.rstrip()[:160])
        m = re.search(r'addr 0x(3c8|3c9|3d4|3d5), val 0x([0-9a-f]+)', l)
        if not m: continue
        t = re.search(r'@(\d+\.\d+):', l) or re.search(r'T\d+:(\d+:\d+\.\d+)', l)
        x = t[1] if t else '0'; x = float(x) if ':' not in x else int(x.split(':')[0]) * 60 + float(x.split(':')[1]); E.append((x, int(m[1], 16), int(m[2], 16)))
threading.Thread(target=rd, daemon=True).start(); time.sleep(3); q = Q(sock); shot = lambda n: q.q('screendump', filename=f'{S}/qemu/{nm}_{n}.png', format='png')
try:
    if mode == 'dos': time.sleep(25)
    else:
        time.sleep(100); shot('desk'); q.key('ctrl', 'esc'); time.sleep(2); q.type('r'); time.sleep(3); q.type('command\n'); time.sleep(8); shot('box')
    for c in ('d:', f'cd {d}', 'doom -playdemo demo1 -nosound'): q.type(c + '\n'); time.sleep(1.5)
    time.sleep(22); shot('game'); q.hmp('trace-event vga_std_write_io on'); t0 = time.time()
    while time.time() - t0 < T: time.sleep(1)
    q.hmp('trace-event vga_std_write_io off'); shot('end')
finally:
    try: q.q('quit')
    except Exception: pass
time.sleep(1); p.kill(); print('first lines of the log:', *raw[:4], sep='\n   '); print(len(E), 'writes to 3C8/3C9/3D4/3D5')
F = []; P = []; idx = None; n9 = 0; t9 = 0                      # flips (time, value), palettes (start, end, number of bytes)
for t, a, v in E:
    if a == 0x3d4: idx = v
    elif a == 0x3d5 and idx == 0x0c: F.append((t, v))
    elif a == 0x3c8: P.append([t, t, 0])
    elif a == 0x3c9 and P: P[-1][1] = t; P[-1][2] += 1
P = [x for x in P if x[2] >= 700]; print(len(F), 'flips,', len(P), 'complete palettes')
import bisect; tf = [t for t, _ in F]; A = []
for s, e, n in P:
    i = bisect.bisect(tf, s)
    if 0 < i < len(tf): A.append((1000 * (s - tf[i - 1]), 1000 * (e - s), 1000 * (tf[i] - e)))
for a in A[:12]: print('   palette %6.2f ms after a flip, takes %5.2f ms, next flip %6.2f ms after it' % a)
if A:
    m = lambda k: sorted(x[k] for x in A)[len(A) // 2]; print(f'{nm}: median of {len(A)}: {m(0):.2f} ms after a flip, {m(1):.2f} ms long, next flip {m(2):.2f} ms after it; flips every {1000 * (tf[-1] - tf[0]) / (len(tf) - 1):.1f} ms')
