"""refmem5.py: the first part of Strife's demo in QEMU slowed down (-icount: some tics are not drawn, so the graphics are loaded in another order): value at (186..190,113) of reference picture 995"""
import labpath
import os, subprocess, sys, time, numpy as np
S = labpath.LAB; sys.path.insert(0, S + '/qemu'); from qctl import Q
R = []
for n, mb, sd, ic in (('si1', '12', '512', '4'), ('si2', '16', '1024', '4'), ('si3', '24', '4096', '4'), ('si4', '16', '512', '5'), ('si5', '32', '2048', '5'), ('si6', '20', '1024', '3')):
    sock = f'/tmp/q_{n}.sock'
    if os.path.exists(sock): os.remove(sock)
    R.append((n, sock, sd, subprocess.Popen(['nice', '-n', '5', 'qemu-system-i386', '-name', n, '-cpu', 'pentium2,-apic', '-m', mb, '-icount', f'shift={ic},sleep=on', '-drive', f'file={S}/fpbug/gd.img,format=raw,if=ide', '-snapshot', '-vga', 'std', '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220', '-nic', 'none', '-display', 'none', '-qmp', f'unix:{sock},server,nowait'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)))
try:
    time.sleep(60); J = []
    for n, sock, sd, p in R:
        q = Q(sock)
        for c in ('c:\\windows\\smartdrv ' + sd, 'd:', 'cd \\era\\strife'): q.type(c + '\n'); time.sleep(2)
        q.q('screendump', filename=f'{S}/vid/{n}_start.png', format='png'); q.type('strife -playdemo demo1 -nosound\n'); q.s.close(); del q
        J.append((n, subprocess.Popen([S + '/venv/bin/python', '-B', S + '/vid/qstep.py', sock, f'{S}/vid/ref/{n}.npy', '8', '130', '2', '2', '640x400'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)))
    for n, j in J: print(n, j.communicate()[0].strip()[-120:], flush=True)
finally:
    for r in R: r[3].kill()
F = np.load(S + '/vid/ref/strife1.npy', mmap_mode='r'); r = np.asarray(F[995]); print('reference', [hex(int(v)) for v in r[113, 185:192]]); H = {np.asarray(F[k]).tobytes() for k in range(1300)}
for n, *_ in R:
    if not os.path.exists(f'{S}/vid/ref/{n}.npy'): print(n, 'no recording'); continue
    a = np.load(f'{S}/vid/ref/{n}.npy', mmap_mode='r'); d = [(int((np.asarray(a[k]) != r).sum()), k) for k in range(len(a))]; m, k = min(d) if d else (None, 0); print(n, len(a), 'pictures; closest to 995:', k, 'with', m, 'pixels different; values', [hex(int(v)) for v in a[k][113, 185:192]])
