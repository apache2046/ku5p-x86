"""refmem.py <name> <MB> <slice ms> [smartdrv KB]: Doom's demo in a plain DOS guest of QEMU with another memory size, every distinct picture recorded (larger slices than the reference: a picture stays for 28 ms), then the frames with only a few different pixels (dots.py) against the reference"""
import labpath
import os, subprocess, sys, time
S = labpath.LAB; sys.path.insert(0, S + '/qemu'); from qctl import Q
n, mb, sl = sys.argv[1:4]; sd = sys.argv[4] if len(sys.argv) > 4 else '1024'; sock = f'/tmp/q_{n}.sock'
if os.path.exists(sock): os.remove(sock)
p = subprocess.Popen(['nice', '-n', '5', 'qemu-system-i386', '-name', n, '-cpu', 'pentium2,-apic', '-m', mb, '-drive', f'file={S}/fpbug/gd.img,format=raw,if=ide', '-snapshot', '-vga', 'std', '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220', '-nic', 'none', '-display', 'none', '-qmp', f'unix:{sock},server,nowait'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    time.sleep(28); q = Q(sock)
    for c in ('c:\\windows\\smartdrv ' + sd, 'mem', 'd:', 'cd \\era\\doom'): q.type(c + '\n'); time.sleep(2)
    q.q('screendump', filename=f'{S}/vid/{n}_mem.png', format='png'); q.type('doom -playdemo demo1 -nosound\n'); q.s.close(); del q
    r = subprocess.run([S + '/venv/bin/python', '-B', S + '/vid/qstep.py', sock, f'{S}/vid/ref/{n}.npy', sl, '1500', '2', '2', '640x400'], capture_output=True, text=True); print(r.stdout[-300:], r.stderr[-300:])
finally: p.kill()
print(subprocess.run([S + '/venv/bin/python', '-B', S + '/vid/dots.py', S + '/vid/ref/doom1.npy', f'{S}/vid/ref/{n}.npy'], capture_output=True, text=True).stdout)
