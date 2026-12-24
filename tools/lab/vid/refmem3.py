"""refmem3.py: Strife's demo in QEMU with three other memory sizes: which pixels change against the reference? (the same places as on the board = Strife reads behind the end of a sprite)"""
import labpath
import os, subprocess, sys, time
S = labpath.LAB; sys.path.insert(0, S + '/qemu'); from qctl import Q
R = []
for n, mb in (('sm12', '12'), ('sm16', '16'), ('sm24', '24')):
    sock = f'/tmp/q_{n}.sock'
    if os.path.exists(sock): os.remove(sock)
    R.append((n, sock, subprocess.Popen(['nice', '-n', '5', 'qemu-system-i386', '-name', n, '-cpu', 'pentium2,-apic', '-m', mb, '-drive', f'file={S}/fpbug/gd.img,format=raw,if=ide', '-snapshot', '-vga', 'std', '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220', '-nic', 'none', '-display', 'none', '-qmp', f'unix:{sock},server,nowait'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)))
try:
    time.sleep(32); J = []
    for n, sock, p in R:
        q = Q(sock)
        for c in ('c:\\windows\\smartdrv 1024', 'd:', 'cd \\era\\strife'): q.type(c + '\n'); time.sleep(2)
        q.type('strife -playdemo demo1 -nosound\n'); q.s.close(); del q
        J.append((n, subprocess.Popen([S + '/venv/bin/python', '-B', S + '/vid/qstep.py', sock, f'{S}/vid/ref/{n}.npy', '5', '1500', '2', '2', '640x400'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)))
    for n, j in J: print(n, j.communicate()[0][-300:], flush=True)
finally:
    for n, sock, p in R: p.kill()
for n, sock, p in R: print(subprocess.run([S + '/venv/bin/python', '-B', S + '/vid/dots.py', S + '/vid/ref/strife1.npy', f'{S}/vid/ref/{n}.npy'], capture_output=True, text=True).stdout, flush=True)
