#!/usr/bin/env python3
"""
test_mouse_soc.py — INT 15h C201h and C205h reset the mouse, in the simulated PC with the real BIOS (soc/firmware/patch_bios_pci.py, build_mouse_reset).
A program on the hard disk does what Windows 98 leaves behind: wheel on (4 bytes a packet), 20 reports a second, 8 counts a millimetre. Then it calls C205h, the second
time C201h (VMOUSE does this when Windows ends), and checks the registers, the state of the mouse (E9h, INT 15h C204h) and what a driver behind INT 15h C207h gets: three
interrupts a packet, status, x and y. At last a driver for the wheel: C205h with 4 bytes, then the knock. About three minutes.
  python3 sim/test_mouse_soc.py [--firmware DIR]     (DIR: another soc/firmware, to see that the test finds the old BIOS)
"""
import os, re, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_cdrom_soc import MBR, ROOT, TB, assemble                            # the same first sector: it loads the program to 0:7E00

PROGRAM = r"""
BITS 16
ORG 0x7E00
%macro TEXT 1
    mov si, %%t
    call puts
    jmp %%o
%%t: db %1, 0
%%o:
%endmacro
%macro BIOS 2                       ; INT 15h, AX and BH
    mov ax, %1
    mov bx, (%2) << 8
    int 0x15
%endmacro
    cld
    call newline
    cli
    mov eax, [0x74 * 4]
    mov [bios74], eax
    mov word [0x74 * 4], irq12
    mov word [0x74 * 4 + 2], 0
    in al, 0xA1
    and al, 0xEF
    out 0xA1, al
    in al, 0x21
    and al, 0xFB
    out 0x21, al
    sti
    mov ax, 0xC207
    mov bx, driver
    int 0x15
    jc fail

    call windows
    TEXT 'C205'
    BIOS 0xC205, 3
    call after
    TEXT 'MOVE A'
    call event
    TEXT 'MOVE B'
    call event

    call windows
    TEXT 'C201'
    BIOS 0xC201, 0
    call after
    TEXT 'MOVE C'
    call event
    TEXT 'MOVE D'
    call event

    TEXT 'DRIVER FOR THE WHEEL'
    BIOS 0xC205, 4
    call knock
    BIOS 0xC200, 1
    TEXT 'MOVE E'
    call event
    TEXT 'MOUSE PASS'
stop:
    cli
    hlt
    jmp stop
fail:
    TEXT 'MOUSE FAIL'
    jmp stop

knock:                              ; rates 200, 100, 80; then the number of the device
    BIOS 0xC202, 6
    BIOS 0xC202, 5
    BIOS 0xC202, 4
    BIOS 0xC204, 0
    jc fail
    mov al, bh
    call hex
    jmp newline

windows:                            ; the mouse as Windows leaves it; its own interrupt routine reads the bytes
    TEXT 'WINDOWS'
    mov byte [own], 1
    BIOS 0xC205, 3
    call knock
    mov al, 0xE8
    call to_mouse
    mov al, 3
    call to_mouse
    BIOS 0xC202, 1
    call state
    BIOS 0xC200, 1
    TEXT 'WHEEL'
    call event
    mov byte [own], 0
    ret

after:                              ; what the service returns; the mouse behind it; on again
    pushf
    push bx
    mov al, ah
    call hex
    pop bx
    mov al, bh
    call hex
    mov al, bl
    call hex
    pop ax
    and al, 1
    call hex
    call newline
    call state
    BIOS 0xC204, 0
    mov al, bh
    call hex
    call newline
    BIOS 0xC200, 1
    ret

state:                              ; E9h: status, resolution, rate
    mov al, 0xE9
    call to_mouse
    mov cx, 3
.n: call from_mouse
    call hex
    loop .n
    jmp newline

event:                              ; the simulator moves the mouse at the line before: interrupts, calls of the driver, what it got
    mov dx, 700                     ; 10 ms at most until the first byte
.w: cmp word [irqs], 0
    jne .r
    call refresh
    dec dx
    jnz .w
.r: mov dx, 100                     ; 1.5 ms: the rest, and what should not come
.s: call refresh
    dec dx
    jnz .s
    cli
    mov al, [irqs]
    call hex
    mov al, [calls]
    call hex
    mov si, got
    mov cx, 5
.b: lodsb
    call hex
    loop .b
    xor ax, ax
    mov [irqs], ax
    mov [calls], ax
    mov [got], ax
    mov [got + 2], ax
    mov [got + 4], al
    sti
    jmp newline

refresh:                            ; one change of the refresh bit, 15 us
    in al, 0x61
    and al, 0x10
    cmp al, [last]
    je refresh
    mov [last], al
    ret

to_mouse:                           ; al to the mouse, takes the FAh (the interface is closed, no interrupt)
    pushf
    cli
    mov ah, al
    call .free
    mov al, 0xD4
    out 0x64, al
    call .free
    mov al, ah
    out 0x60, al
    call from_mouse
    cmp al, 0xFA
    jne fail
    popf
    ret
.free:
    in al, 0x64
    test al, 2
    jnz .free
    ret
from_mouse:
    in al, 0x64
    and al, 0x21
    cmp al, 0x21
    jne from_mouse
    in al, 0x60
    ret

irq12:
    inc word [cs:irqs]
    cmp byte [cs:own], 0
    jne .own
    jmp far [cs:bios74]
.own:
    push ax
    in al, 0x60
    mov al, 0x20
    out 0xA0, al
    out 0x20, al
    pop ax
    iret

driver:                             ; called by the BIOS with four words: status, x, y, 0; with 4 bytes a packet: status and x in one word, y, wheel, 0
    push bp
    mov bp, sp
    push ax
    inc word [cs:calls]
    mov ax, [bp + 12]
    mov [cs:got], ax
    mov al, [bp + 10]
    mov [cs:got + 2], al
    mov al, [bp + 8]
    mov [cs:got + 3], al
    mov al, [bp + 6]
    mov [cs:got + 4], al
    pop ax
    pop bp
    retf

hex:                                ; al, two digits
    push ax
    shr al, 4
    call .d
    pop ax
    and al, 15
.d: cmp al, 10
    sbb al, 0x69
    das
    out 0xE9, al
    ret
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

bios74: dd 0
irqs:   dw 0
calls:  dw 0
got:    times 5 db 0
own:    db 0
last:   db 0
times 4096 - ($ - $$) db 0
"""
# line on the debug port at which the simulator moves the mouse: x, y (up), wheel, buttons
EVENTS = {'WHEEL': (1, 1, 1, 0), 'MOVE A': (10, -5, 1, 0), 'MOVE B': (-3, 7, 0, 1), 'MOVE C': (100, 20, -1, 0), 'MOVE D': (-1, -1, 0, 2), 'MOVE E': (4, 6, -2, 0)}
WINDOWS = ['WINDOWS', '03', '000314', 'WHEEL', '04000000000000']              # the device is a wheel mouse; status, resolution, rate; four interrupts for a packet
RESET = ['0000AA00', '000264', '00']                                           # AH = 0, BX = 00AAh, no carry; stream mode, off, 4 counts a millimetre, 100 a second; an ordinary mouse


def packet(line, n):
    """what the driver has to get: interrupts, calls, then the words of the BIOS (of the status both bytes)"""
    x, y, z, b = EVENTS[line]; s = 8 | b | (x < 0) << 4 | (y < 0) << 5; return f'{n:02X}01' + bytes([s, x & 255, y & 255, z & 255, 0] if n == 4 else [s, 0, x & 255, y & 255, 0]).hex().upper()


# (the second time the status begins with 04: the left button of MOVE B is still down)
WANT = [*WINDOWS, 'C205', *RESET, 'MOVE A', packet('MOVE A', 3), 'MOVE B', packet('MOVE B', 3), *WINDOWS[:2], '040314', *WINDOWS[3:], 'C201', *RESET, 'MOVE C', packet('MOVE C', 3), 'MOVE D', packet('MOVE D', 3),
        'DRIVER FOR THE WHEEL', '03', 'MOVE E', packet('MOVE E', 4), 'MOUSE PASS']


def test_mouse_soc(firmware=None):
    if not os.path.exists(TB): subprocess.run(['make', 'soc-build'], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix='ku5mouse_soc_') as td:
        m, s = assemble(td, 'mbr', MBR), assemble(td, 'program', PROGRAM); assert len(m) == 512 and len(s) == 4096
        with open(td + '/disk.img', 'wb') as f: f.write((m + s).ljust(2048 * 512, b'\0'))
        cwd = ROOT
        if firmware: cwd = td; os.mkdir(td + '/soc'); os.symlink(os.path.abspath(firmware), td + '/soc/firmware')       # (the simulator reads its ROMs from soc/firmware)
        r = subprocess.run([TB, '--disk', td + '/disk.img', *[a for k, v in EVENTS.items() for a in ('--mouse-on', k + ':' + ','.join(map(str, v)))], '--stop-on', 'MOUSE PASS', '--max-cycles', '60000000', '--no-post'],
                           cwd=cwd, capture_output=True, text=True)
    con = [x[6:].rstrip() for x in r.stdout.splitlines() if x.startswith('[CON] ')]; got = con[con.index('WINDOWS'):] if 'WINDOWS' in con else []
    print(*[x for x in r.stderr.splitlines() if '[DONE]' in x or '[STALL]' in x], sep='\n')
    if got != WANT:
        print('!!! line by line, wanted and got:'); [print(f'  {"  " if a == b else "->"} {a:24s} {b}') for a, b in zip(WANT + [''] * 40, got + [''] * (len(WANT) - len(got)))]
        if not got: print('\n'.join(con[-20:]), r.stderr[-2000:], sep='\n')
        sys.exit(1)
    print('+++ PASSED test_mouse_soc: INT 15h C205h and C201h reset the mouse; packets of 3 bytes behind them, of 4 bytes for a driver that knocks')


if __name__ == '__main__': test_mouse_soc(sys.argv[2] if sys.argv[1:2] == ['--firmware'] else None)
