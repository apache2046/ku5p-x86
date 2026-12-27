"""nt5.py: Windows 2000 / XP from the user's own discs, installed in QEMU on a machine close to the board (440FX, PIIX3 with IDE, no ACPI, 128 MB, the CPUID of our core), then moved to the board. Files in .build/lab/nt5
  nt5.py make NAME w2k|xp [MB]              a new disk NAME.img (one FAT32 partition, so that mtools can read and write it) and the floppy NAME.vfd with the answer file WINNT.SIF; no product key is in it: setup asks the user
  nt5.py start NAME [w2k|xp] [hd] [window] [-- more QEMU options]     runs until QEMU ends (in the background); with a disc: the first start is from the CD-ROM (hd: it only lies in the drive); window: a window for the user
  nt5.py heads NAME                         the number of heads in the boot sector as the BIOS translates the disk (LBA translation, ours and SeaBIOS): 'Disk error' at the start otherwise
  nt5.py mon NAME 'command' ...             monitor commands
  nt5.py keys NAME STEP ...                 a key (ret, up, shift-a), key*N, ~SECONDS, @picture.png, =text to type, !x,y a click there (0..32767)
"""
import glob, os, re, socket, struct, subprocess, sys, time
import labpath
L = labpath.LAB; D = L + '/nt5'; os.makedirs(D, exist_ok=True); os.chdir(D)
CPU = 'base,vendor=GenuineIntel,family=5,model=8,stepping=12,level=1,fpu=on,pse=on,tsc=on,cx8=on,pge=on,cmov=on,mmx=on'
def disc(k): return glob.glob(f'{L}/dl_ms/{k}/*.iso')[0]
SIF = '''[Data]
AutoPartition=1
MsDosInitiated="0"
UnattendedInstall="Yes"

[Unattended]
UnattendMode={mode}
OemSkipEula=Yes
OemPreinstall=No
TargetPath={target}
FileSystem=LeaveAlone
Repartition=No
UnattendSwitch=Yes
WaitForReboot=No
DriverSigningPolicy=Ignore

[GuiUnattended]
AdminPassword=*
AutoLogon=Yes
AutoLogonCount=99
OEMSkipRegional=1
OemSkipWelcome=1
TimeZone=210

[UserData]
FullName="ku5"
OrgName="ku5"
ComputerName=KU5

[Display]
BitsPerPel=16
Xresolution=800
YResolution=600
Vrefresh=60
AutoConfirm=1

[Identification]
JoinWorkgroup=WORKGROUP

[Networking]
InstallDefaultComponents=No

[Components]
msmsgs=Off
msnexplr=Off
'''
E = dict(os.environ, MTOOLS_SKIP_CHECK='1')
def nheads(size):
    """heads of the BIOS for a disk with 16 heads and 63 sectors of its own: LBA translation"""
    k = size // 512 // 63 // 1024; return next((h for h in (16, 32, 64, 128) if k < h), 255)
def heads(n):
    h = nheads(os.path.getsize(n + '.img'))
    with open(n + '.img', 'r+b') as f:
        f.seek(446 + 8); a = struct.unpack('<I', f.read(4))[0]
        for q in (a, a + 6):
            f.seek(q * 512); b = f.read(512)
            if b[510:] == b'\x55\xaa': old = struct.unpack('<H', b[0x1A:0x1C])[0]; f.seek(q * 512 + 0x1A); f.write(struct.pack('<H', h)); print('sector', q, 'heads', old, '->', h)
def make(n, k, mb):
    img = n + '.img'; assert not os.path.exists(img), img + ' exists'; tot = mb * 2048; first = 63; cyl = tot // (255 * 63); num = cyl * 255 * 63 - first
    open(img, 'wb').truncate(tot * 512); code = open(L + '/board/img/lab.img', 'rb').read(440)             # the boot code of our own Windows 98 disk
    chs = lambda s: bytes((s // 63 % 255, (s % 63 + 1) | (min(s // (255 * 63), 1023) >> 8) << 6, min(s // (255 * 63), 1023) & 255))
    pt = b'\x80' + chs(first) + b'\x0c' + chs(first + num - 1) + struct.pack('<II', first, num)
    with open(img, 'r+b') as f: f.write(code + struct.pack('<I', 0x4B553530 + (k == 'xp')) + b'\0\0' + pt + bytes(48) + b'\x55\xaa')
    subprocess.run(['mformat', '-i', f'{img}@@{first * 512}', '-F', '-T', str(num), '-h', '255', '-s', '63', '-H', str(first), '-c', '8', '::'], env=E, check=True)
    heads(n); fl = n + '.vfd'; open(fl, 'wb').truncate(1474560); subprocess.run(['mformat', '-i', fl, '-f', '1440', '::'], env=E, check=True)
    s = SIF.format(mode='DefaultHide' if k == 'w2k' else 'DefaultHide', target='\\WINNT' if k == 'w2k' else '\\WINDOWS'); open(n + '.sif', 'w', newline='').write(s.replace('\n', '\r\n')); subprocess.run(['mcopy', '-i', fl, n + '.sif', '::/WINNT.SIF'], env=E, check=True)
    print(img, f'{num / 2048:.0f} MB FAT32;', fl)
def mon(n, *cmds):
    s = socket.socket(socket.AF_UNIX); s.settimeout(30); s.connect(n + '.mon'); o = b''
    def rd():
        b = b''
        while not b.endswith(b'(qemu) '):
            x = s.recv(65536)
            if not x: break
            b += x
        return b
    rd()
    for c in cmds: s.sendall(c.encode() + b'\n'); o += rd().partition(b'\n')[2].replace(b'(qemu) ', b'')
    s.close(); return re.sub(rb'\x1b\[[0-9;]*[A-Za-z]', b'', o).decode(errors='replace')
def shot(n, p):
    from PIL import Image
    t = os.path.abspath(p)[:-4] + '.ppm'; mon(n, f'screendump {t}'); time.sleep(0.7); Image.open(t).save(p); os.unlink(t); print(os.path.abspath(p), Image.open(p).size)
KEYS = {' ': 'spc', '\\': 'backslash', '/': 'slash', '.': 'dot', ',': 'comma', '-': 'minus', '=': 'equal', ':': 'shift-semicolon', ';': 'semicolon', '_': 'shift-minus', '"': 'shift-apostrophe', "'": 'apostrophe', '>': 'shift-dot', '|': 'shift-backslash', '&': 'shift-7', '*': 'shift-8', '\n': 'ret'}
def keys(n, S):
    for st in S:
        if st[0] == '~': time.sleep(float(st[1:]))
        elif st[0] == '@': shot(n, st[1:])
        elif st[0] == '!': x, y = st[1:].split(','); mon(n, 'mouse_move -2000 -2000'); time.sleep(0.2); mon(n, f'mouse_move {x} {y}', 'mouse_button 1', 'mouse_button 0')
        elif st[0] == '=':
            for ch in st[1:]: mon(n, 'sendkey ' + (KEYS.get(ch) or ('shift-' + ch.lower() if ch.isupper() else ch))); time.sleep(0.12)
        else:
            k, _, c = st.partition('*')
            for _ in range(int(c or 1)): mon(n, 'sendkey ' + k); time.sleep(0.35)
def start(n, A):
    more = A[A.index('--') + 1:] if '--' in A else []; A = A[:A.index('--')] if '--' in A else A; cd = next((a for a in A if a in ('w2k', 'xp')), None)
    if os.path.exists(n + '.mon'): os.unlink(n + '.mon')
    c = ['nice', '-n', '5', 'qemu-system-i386', '-name', n, '-M', 'pc-i440fx-9.0,acpi=off,hpet=off', '-cpu', CPU, '-m', '128', '-smp', '1', '-accel', 'tcg,thread=single,tb-size=256', '-nic', 'none', '-vga', 'cirrus',
         '-display', 'cocoa' if 'window' in A else 'none', '-monitor', f'unix:{n}.mon,server=on,wait=off', '-serial', f'file:{n}.com1.txt', '-rtc', 'base=localtime',
         '-drive', f'file={n}.img,format=raw,if=none,id=hd', '-device', 'ide-hd,drive=hd,bus=ide.0,unit=0,win2k-install-hack=on']
    if cd: c += ['-drive', f'file={disc(cd)},format=raw,if=none,id=cd,media=cdrom,readonly=on', '-device', 'ide-cd,drive=cd,bus=ide.0,unit=1', '-drive', f'file={n}.vfd,format=raw,if=floppy', '-boot', 'order=c' if 'hd' in A else 'order=c,once=d']
    print(' '.join(c + more), flush=True); sys.exit(subprocess.run(c + more).returncode)
if __name__ == '__main__':
    a = sys.argv[1:] or ['']
    if a[0] == 'make': make(a[1], a[2], int(a[3]) if len(a) > 3 else 2048)
    elif a[0] == 'heads': heads(a[1])
    elif a[0] == 'start': start(a[1], a[2:])
    elif a[0] == 'mon': print(mon(a[1], *a[2:]))
    elif a[0] == 'keys': keys(a[1], a[2:])
    else: print(__doc__)
