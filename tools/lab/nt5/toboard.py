"""toboard.py NAME [IMAGE] [vga] [int10]: the disk NAME.img of nt5.py becomes board/img/IMAGE.img (a clone); boot menu: 3 s, the usual start with the list of drivers (/sos), a second entry with plain VGA (/basevideo /bootlog); vga: only that entry;
int10: boot code of mbr10.asm, for bitstreams up to vd9 that stop with 7Fh (0Dh) at the first call of the video BIOS. QEMU has to be ended"""
import os, re, subprocess, sys
import labpath
A = [a for a in sys.argv[1:] if a not in ('vga', 'int10')]; n = A[0]; o = f"{labpath.LAB}/board/img/{A[1] if len(A) > 1 else n}.img"; s = f'{labpath.LAB}/nt5/{n}.img'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1')
if f'file={n}.img' in subprocess.run(['ps', '-axww', '-o', 'command'], capture_output=True, text=True).stdout: sys.exit('QEMU still has this disk')
if os.path.exists(o): os.remove(o)
subprocess.run(['cp', '-c', s, o], check=True); P = o + '@@32256'; b = subprocess.run(['mtype', '-i', P, '::/BOOT.INI'], env=E, capture_output=True, check=True).stdout.replace(b'\r', b'')
l = [x for x in b.split(b'\n') if re.match(rb'multi\(0\).*="', x)][0]; path = l.split(b'=')[0]; name = re.search(rb'"(.*?)"', l)[1]
t = b'[boot loader]\ntimeout=3\ndefault=' + path + b'\n[operating systems]\n' + (b'' if 'vga' in sys.argv else path + b'="' + name + b'" /fastdetect /sos\n') + path + b'="' + name + b' (VGA)" /fastdetect /sos /basevideo /bootlog\n'
f = o + '.ini'; open(f, 'wb').write(t.replace(b'\n', b'\r\n')); subprocess.run(['mattrib', '-r', '-h', '-s', '-i', P, '::/BOOT.INI'], env=E); subprocess.run(['mcopy', '-o', '-D', 'o', '-i', P, f, '::/BOOT.INI'], env=E, check=True); subprocess.run(['mattrib', '+h', '+s', '-i', P, '::/BOOT.INI'], env=E); os.remove(f); print(o); print(t.decode('gbk', 'replace'))
if 'int10' in sys.argv:
    H = os.path.dirname(os.path.realpath(__file__)); m = f'{labpath.LAB}/nt5/mbr10.bin'; subprocess.run(['nasm', '-f', 'bin', '-o', m, H + '/mbr10.asm'], check=True); c = open(m, 'rb').read(); assert len(c) == 440, len(c)
    with open(o, 'r+b') as f: f.write(c)             # the signature and the partition table behind it stay
    print('boot code with the INT 10h vector in segment 0')
