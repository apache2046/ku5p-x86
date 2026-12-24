"""refmem4.py: only the first part of Strife's demo (reference picture 995) in QEMU with other memory sizes / disk cache sizes / command line options: value at (186..190,113)"""
import labpath
import os, subprocess, sys, time, numpy as np
S = labpath.LAB; sys.path.insert(0, S + '/qemu'); from qctl import Q
R = []
for n, mb, sd, opt in (('sq9', '9', '512', ''), ('sq10', '10', '256', ''), ('sq64', '64', '16384', ''), ('sq20x', '20', '2048', ' -skill 4'), ('sq32m', '32', '4096', ' -nomusic'), ('sq14', '14', '4096', '')):
    sock = f'/tmp/q_{n}.sock'
    if os.path.exists(sock): os.remove(sock)
    R.append((n, sock, sd, opt, subprocess.Popen(['nice', '-n', '5', 'qemu-system-i386', '-name', n, '-cpu', 'pentium2,-apic', '-m', mb, '-drive', f'file={S}/fpbug/gd.img,format=raw,if=ide', '-snapshot', '-vga', 'std', '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220', '-nic', 'none', '-display', 'none', '-qmp', f'unix:{sock},server,nowait'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)))
try:
    time.sleep(35); J = []
    for n, sock, sd, opt, p in R:
        q = Q(sock)
        for c in ('c:\\windows\\smartdrv ' + sd, 'd:', 'cd \\era\\strife'): q.type(c + '\n'); time.sleep(1.5)
        q.type(f'strife -playdemo demo1 -nosound{opt}\n'); q.s.close(); del q
        J.append((n, subprocess.Popen([S + '/venv/bin/python', '-B', S + '/vid/qstep.py', sock, f'{S}/vid/ref/{n}.npy', '6', '90', '2', '2', '640x400'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)))
    for n, j in J: print(n, j.communicate()[0].strip()[-120:], flush=True)
finally:
    for r in R: r[4].kill()
r = np.load(S + '/vid/ref/strife1.npy', mmap_mode='r')[995]; print('reference', [hex(int(v)) for v in r[113, 185:192]])
for n, *_ in R:
    a = np.load(f'{S}/vid/ref/{n}.npy', mmap_mode='r'); d = [(int((np.asarray(a[k]) != r).sum()), k) for k in range(len(a))]; m, k = min(d) if d else (None, 0); print(n, len(a), 'pictures; closest to 995:', k, 'with', m, 'pixels different; values', [hex(int(v)) for v in a[k][113, 185:192]])
