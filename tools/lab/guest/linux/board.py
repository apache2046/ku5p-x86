"""board.py NAME IMAGE [own|sea] [std|cirrus] [keep] [cd=FILE] [snd] [wait=REGEX,SECONDS] : a guest like the board: its processor (CPUID, no SSE), 128 MB, PIIX3 IDE, Sound Blaster 16, no network
  own: the BIOS of our board (soc/firmware/boot0_pci.rom) with the PCI registers our chipset has after a reset; sea: the BIOS of QEMU.   keep: writes go to the image, otherwise only to a temporary file
  snd: the sound goes to run/NAME.wav"""
import os, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import vm
a = sys.argv[1:]; n, img = a[0], os.path.abspath(a[1]); f = a[2:]; own = 'sea' not in f; card = 'cirrus' if 'cirrus' in f else 'std'
X = ['-drive', f'file={img},format=raw,if=ide,index=0,media=disk' + ('' if 'keep' in f else ',snapshot=on')]
cd = next((x[3:] for x in f if x.startswith('cd=')), None); X += ['-drive', f'file={cd},format=raw,if=ide,index=1,media=cdrom'] if cd else ['-drive', 'if=ide,index=1,media=cdrom']
X += ['-audiodev', f'wav,id=au,path={vm.D}/{n}.wav' if 'snd' in f else 'none,id=au', '-device', 'sb16,audiodev=au', '-device', 'adlib,audiodev=au']
Q = '/opt/homebrew/share/qemu/'


def rom3(f):
    """QEMU's video BIOS leaves mode 3 to the system BIOS; the S3 BIOS of the board sets it itself, and our system BIOS relies on that: a copy with a few more instructions that do the same.
    It also wants the PCI address of the card in AX (0:2.0)"""
    b = bytearray(open(Q + f, 'rb').read()); n = b[2] * 512; b = b[:n]; assert b[3] == 0xE9; old = (6 + int.from_bytes(b[4:6], 'little')) & 0xFFFF
    s = b'\xb8\x10\x00\x0e\xe8' + ((old - (n + 7)) & 0xFFFF).to_bytes(2, 'little') + b'\xb8\x03\x00\xcd\x10\xcb'; b[4:6] = ((n - 6) & 0xFFFF).to_bytes(2, 'little'); b += s.ljust(512, b'\0'); b[2] += 1
    b[-1] = (b[-1] - sum(b)) & 255; o = f'{vm.D}/{f}'; open(o, 'wb').write(b); return o


if own:
    dev, rom = ('VGA,romfile=', 'vgabios-stdvga.bin') if card == 'std' else ('cirrus-vga,romfile=', 'vgabios-cirrus.bin')
    X += ['-S', '-bios', vm.W + '/soc/firmware/boot0_pci.rom', '-vga', 'none', '-device', dev, '-device', f'loader,file={rom3(rom)},addr=0xc0000,force-raw=on']
else: X += ['-vga', card]
r = vm.start(n, 'board', X)
if r: sys.exit(r)
if own:
    IDE, VGA = 0x80000900, 0x80001000
    S = [(IDE | 0x20, 0x0000C001), (IDE | 0x40, 0x80008000), (IDE | 0x04, 0x00000005), (VGA | 0x10, 0xE0000000), (VGA | 0x14, 0xE2000000), (VGA | 0x18, 0xE3000000), (VGA | 0x3C, 0x0000010B), (VGA | 0x04, 0x00000003)]
    c = []
    for p, v in S: c += [f'o/w 0xcf8 {p:#x}', f'o/w 0xcfc {v:#x}']
    vm.mon(n, *c, 'c')
w = next((x[5:] for x in f if x.startswith('wait=')), None)
if w:
    import re
    rx, s = w.rsplit(',', 1); t = time.time()
    while time.time() - t < float(s):
        q = re.search(rx, vm.log(n))
        if q: print(f'{q.group(0)!r} after {time.time() - t:.0f} s'); break
        time.sleep(0.5)
    else: print('not seen'); print(vm.log(n)[-1500:])
