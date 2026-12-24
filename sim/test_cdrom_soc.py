#!/usr/bin/env python3
"""
test_cdrom_soc.py — the CD-ROM drive in the simulated PC: the real BIOS finds it, and a boot sector on the hard disk reads the disc through the BIOS
(INT 13h, DL = E0h), in turn with the hard disk, while the host program (tools/ku5_atapi.py) puts in another disc. About three minutes.
"""
import os, random, re, struct, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, 'soc', 'sim', 'tb_pc_soc')
BLOCKS = 15                                                               # read in one go from block 20 on
ASM = r"""
BITS 16
ORG 0x7C00
    cli
    xor ax, ax
    mov ds, ax
    mov ss, ax
    mov sp, 0x7000
    sti
    cld
    mov ax, 0xB800              ; what the BIOS has written on the screen
    mov es, ax
    xor si, si
    mov dx, 25
.row:
    mov cx, 80
.col:
    es lodsb
    out 0xE9, al
    inc si
    loop .col
    call newline
    dec dx
    jnz .row
    mov ax, 0x1000
    mov es, ax

    mov ah, 0x41                ; INT 13h extensions for the first CD-ROM drive
    mov bx, 0x55AA
    mov dl, 0xE0
    int 0x13
    jc fail
    call show                   ; the first disc
    jc fail
    mov si, t_next
    call puts
    xor bp, bp                  ; commands that failed
again:
    mov dl, 0x80                ; the hard disk in between: sector 1 has its own number everywhere
    mov eax, 1
    mov cx, 1
    call read
    jc fail
    cmp dword [es:508], 0x4B534944
    jne fail
    mov dl, 0xE0
    mov eax, 16
    mov cx, 1
    call read
    jnc .good
    inc bp
    jmp again
.good:
    mov al, [es:40]
    cmp al, [first]
    je again
    call show                   ; the second one
    jc fail
    mov ebx, ebp
    call hex
    mov si, t_pass
    call puts
stop:
    cli
    hlt
    jmp stop
fail:
    mov si, t_fail
    call puts
    jmp stop

show:                           ; name of the volume, sum of some blocks; carry: error
    mov dl, 0xE0
    mov eax, 16
    mov cx, 1
    call read
    jc .end
    mov al, [es:40]
    mov [first], al
    mov si, 40
    mov cx, 32
.name:
    es lodsb
    out 0xE9, al
    loop .name
    call newline
    mov eax, 20
    mov cx, %d
    call read
    jc .end
    xor si, si
    xor ebx, ebx
    mov cx, %d
.sum:
    es lodsd
    rol ebx, 1
    add ebx, eax
    loop .sum
    call hex
    clc
.end:
    ret

read:                           ; cx sectors or blocks of drive dl from eax to 1000:0
    mov [dap + 2], cx
    mov [dap + 8], eax
    mov ah, 0x42
    mov si, dap
    int 0x13
    ret

hex:                            ; ebx
    mov cx, 8
.h:
    rol ebx, 4
    mov al, bl
    and al, 15
    cmp al, 10
    sbb al, 0x69
    das
    out 0xE9, al
    loop .h
newline:
    mov al, 10
    out 0xE9, al
    ret
puts:
    lodsb
    test al, al
    jz newline
    out 0xE9, al
    jmp puts

t_next: db "NEXT DISC", 0
t_pass: db "CD PASS", 0
t_fail: db "CD FAIL", 0
first:  db 0
align 4
dap:    db 16, 0
        dw 0, 0, 0x1000
        dd 0, 0
times 510 - ($ - $$) db 0
dw 0xAA55
""" % (BLOCKS, BLOCKS * 512)


def disc(path, name, blocks, seed):
    r = random.Random(seed); d = bytearray(r.randbytes(blocks * 2048)); d[16 * 2048:16 * 2048 + 8] = b'\1CD001\1\0'; d[16 * 2048 + 40:16 * 2048 + 72] = name.ljust(32).encode()
    open(path, 'wb').write(d); s = 0
    for x in struct.unpack(f'<{BLOCKS * 512}I', d[20 * 2048:(20 + BLOCKS) * 2048]): s = (s << 1 | s >> 31) + x & 0xFFFFFFFF
    return name, f'{s:08X}'


def test_cdrom_soc():
    if not os.path.exists(TB): subprocess.run(['make', 'soc-build'], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix='ku5cd_soc_') as td:
        p = lambda n: os.path.join(td, n)
        open(p('mbr.asm'), 'w').write(ASM); subprocess.run(['nasm', '-f', 'bin', p('mbr.asm'), '-o', p('mbr.bin')], check=True); mbr = open(p('mbr.bin'), 'rb').read(); assert len(mbr) == 512
        with open(p('disk.img'), 'wb') as f: f.write(mbr + b'DISK' * 128 + bytes(512 * 2046))
        a, b = disc(p('a.iso'), 'FIRST DISC', 60, 1), disc(p('b.iso'), 'SECOND DISC', 90, 2)
        r = subprocess.run([TB, '--disk', p('disk.img'), '--cd', p('a.iso'), '--cd-on', 'NEXT DISC:' + p('b.iso'), '--stop-on', 'CD PASS', '--max-cycles', '60000000', '--no-post', *sys.argv[1:]], cwd=ROOT, capture_output=True, text=True)
    con = [x[6:].rstrip() for x in r.stdout.splitlines() if x.startswith('[CON] ')]; print('\n'.join('  ' + x for x in con if x)); end = [x for x in r.stderr.splitlines() if '[DONE]' in x or '[STALL]' in x]; print(*end, sep='\n')
    found = [x for x in con if re.fullmatch(r'IDE0 +slave: CD-ROM KU5P-X86 CD-ROM DRIVE', x.strip())]
    if not found: print('!!! the BIOS does not list the CD-ROM drive'); print(r.stderr[-3000:]); sys.exit(1)
    want = [*a, 'NEXT DISC', *b, '00000002', 'CD PASS']                   # (two failures: no disc, then another one; or one if the BIOS was in the middle of nothing)
    at = con.index(a[0]) if a[0] in con else len(con)
    if con[at:at + len(want)] != want: print('!!! wanted', want, 'got', con[at:]); print(r.stderr[-3000:]); sys.exit(1)
    print('+++ PASSED: the BIOS finds the CD-ROM drive, INT 13h reads it in turn with the hard disk, the disc is changed while the PC runs')


if __name__ == '__main__': test_cdrom_soc()
