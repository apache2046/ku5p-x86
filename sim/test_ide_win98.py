#!/usr/bin/env python3
"""What Windows 98's own disk driver needs from the board (whole PC, tb_pc_soc): the IDE controller as PCI function 0:1.1, its bus master registers,
the interrupt of a command whose status was read before interrupts were enabled, no interrupt of the command before, an empty second channel."""
import os, subprocess, sys, tempfile, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); TB = os.path.join(ROOT, 'soc', 'sim', 'tb_pc_soc')
MBR = r"""
BITS 16
ORG 0x7C00
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    sti
    mov ax, 0x0208
    mov cx, 0x0002
    mov dx, 0x0080
    mov bx, 0x7E00
    int 0x13
    jmp 0:0x7E00
times 510 - ($ - $$) db 0
dw 0xAA55
"""
S2 = r"""
BITS 16
ORG 0x7E00
%macro CHECK 2              ; name, wanted value of eax
    mov dword [want], %2
    mov si, %%n
    call check
    jmp %%o
%%n: db %1, 0
%%o:
%endmacro
%macro CFG 2                ; function, register -> eax
    mov eax, 0x80000800 | (%1 << 8) | %2
    mov dx, 0xCF8
    out dx, eax
    mov dx, 0xCFC
    in eax, dx
%endmacro
%macro CFGW 3
    mov eax, 0x80000800 | (%1 << 8) | %2
    mov dx, 0xCF8
    out dx, eax
    mov dx, 0xCFC
    mov eax, %3
    out dx, eax
%endmacro
%macro INB 1
    mov dx, %1
    xor eax, eax
    in al, dx
%endmacro
%macro OUTB 2
    mov dx, %1
    mov al, %2
    out dx, al
%endmacro

    CFG 1, 0x00
    CHECK 'id', 0x70108086
    CFG 1, 0x08
    CHECK 'class', 0x01018000
    CFG 1, 0x2C
    CHECK 'subsystem', 0x11001AF4
    CFG 0, 0x0C
    and eax, 0x00800000
    CHECK 'function 0 says there are more', 0x00800000
    CFG 2, 0x00
    CHECK 'function 2 is empty', 0xFFFFFFFF
    CFG 1, 0x40
    CHECK 'channels are on', 0x80008000
    CFG 1, 0x20
    CHECK 'bus master base', 0x0000C001
    INB 0xC002
    CHECK 'status there', 0x00
    CFGW 1, 0x20, 0xFFFFFFFF
    CFG 1, 0x20
    CHECK 'size of the base', 0x0000FFF1
    CFGW 1, 0x20, 0x0000D001
    CFG 1, 0x20
    CHECK 'moved', 0x0000D001
    INB 0xC002
    CHECK 'nothing at the old place', 0xFF
    INB 0xD00A
    CHECK 'status of the second channel', 0x00
    mov eax, 0x12345678
    mov dx, 0xD004
    out dx, eax
    mov eax, 0x9ABCDEF4
    mov dx, 0xD00C
    out dx, eax
    mov dx, 0xD004
    in eax, dx
    CHECK 'table address', 0x12345678
    mov dx, 0xD00C
    in eax, dx
    CHECK 'table address 2', 0x9ABCDEF4
    OUTB 0xD000, 0x08
    INB 0xD000
    CHECK 'command', 0x08
    CFGW 1, 0x04, 0x00000004
    INB 0xD000
    CHECK 'I/O space off', 0xFF
    CFGW 1, 0x04, 0x00000005
    CFG 1, 0x04
    CHECK 'command register', 0x02800005
    INB 0x177
    CHECK 'second channel empty', 0x00
    INB 0x376
    CHECK 'second channel empty (alternate)', 0x00

    ; ---- interrupts ----
    cli
    mov word [0x76*4], isr
    mov word [0x76*4 + 2], 0
    in al, 0xA1
    and al, 0xBF
    out 0xA1, al
    in al, 0x21
    and al, 0xFB
    out 0x21, al
    OUTB 0x3F6, 0x08
    INB 0x1F7
    sti
    mov cx, 200
    loop $
    mov word [cnt], 0
    mov word [stale], 0
    OUTB 0xD002, 0x66
    INB 0xD002
    CHECK 'interrupt bit cleared, drives remembered', 0x60
    ; a sector is asked for with interrupts off, the status is polled until the data is there: the interrupt must come when they are enabled
    mov bp, 24
.poll:
    cli
    call rdcmd
.w: in al, dx
    and al, 0x88
    cmp al, 0x08
    jne .w
    in al, dx
    in al, dx
    sti
    mov cx, 300
    loop $
    call drain
    dec bp
    jnz .poll
    movzx eax, word [cnt]
    CHECK 'one interrupt for every command that was polled', 24
    INB 0xD002
    CHECK 'interrupt bit of the bus master status', 0x64
    OUTB 0xD002, 0x64
    INB 0xD002
    CHECK 'interrupt bit cleared', 0x60
    ; the request of a command that is over must not come during the next one: SET MULTIPLE ends at once, its status is read, then a sector is asked for and
    ; interrupts are enabled while the drive is busy
    mov word [cnt], 0
    mov bp, 24
.next:
    cli
    OUTB 0x1F2, 16
    OUTB 0x1F7, 0xC6
    in al, dx
    in al, dx
    call rdcmd
    sti
    mov cx, 2000
    loop $
    cli
    call drain
    sti
    dec bp
    jnz .next
    movzx eax, word [stale]
    CHECK 'no interrupt while the drive is busy', 0
    movzx eax, word [cnt]
    CHECK 'one interrupt for every sector', 24
    ; the usual way: the handler reads the status
    mov word [cnt], 0
    mov word [mode], 1
    mov bp, 24
.usual:
    mov ax, [cnt]
    inc ax
    mov [goal], ax
    call rdcmd
.i: mov ax, [cnt]
    cmp ax, [goal]
    jne .i
    call drain
    dec bp
    jnz .usual
    movzx eax, word [cnt]
    CHECK 'one interrupt for every command that was waited for', 24
    mov si, m_end
    call puts
    cli
    hlt

rdcmd:                      ; one sector, its number changes; dx = 1F7h
    OUTB 0x1F6, 0xE0
    OUTB 0x1F2, 1
    mov dx, 0x1F3
    mov ax, bp
    out dx, al
    OUTB 0x1F4, 0
    OUTB 0x1F5, 0
    OUTB 0x1F7, 0x20
    ret
drain:
    mov di, 0x5000
    mov cx, 256
    mov dx, 0x1F0
    cld
    rep insw
    ret
isr:
    push ax
    push dx
    inc word [cnt]
    mov dx, 0x3F6
    in al, dx
    test al, 0x80
    jz .n
    inc word [stale]
.n: cmp word [mode], 0
    je .e
    mov dx, 0x1F7
    in al, dx
.e: mov al, 0x20
    out 0xA0, al
    out 0x20, al
    pop dx
    pop ax
    iret
check:
    mov [got], eax
    cmp eax, [want]
    mov di, m_ok
    je .p
    mov di, m_bad
.p: push si
    mov si, di
    call puts
    pop si
    call puts
    mov eax, [got]
    cmp eax, [want]
    je .l
    mov al, ' '
    out 0xE9, al
    mov eax, [got]
    call hex
.l: mov al, 10
    out 0xE9, al
    ret
hex:
    mov cx, 8
.h: rol eax, 4
    push eax
    and al, 15
    cmp al, 10
    jb .d
    add al, 7
.d: add al, '0'
    out 0xE9, al
    pop eax
    loop .h
    ret
puts:
    lodsb
    test al, al
    jz .r
    out 0xE9, al
    jmp puts
.r: ret
want: dd 0
got: dd 0
cnt: dw 0
stale: dw 0
mode: dw 0
goal: dw 0
m_ok: db 'ok   ', 0
m_bad: db 'BAD  ', 0
m_end: db 'IDE TEST FINISHED', 10, 0
times 4096 - ($ - $$) db 0
"""
def asm(d, n, s):
    open(f'{d}/{n}.asm', 'w').write(s); r = subprocess.run(['nasm', '-f', 'bin', f'{d}/{n}.asm', '-o', f'{d}/{n}.bin'], capture_output=True, text=True); assert r.returncode == 0, r.stderr
    return open(f'{d}/{n}.bin', 'rb').read()
def main():
    if not os.path.exists(TB): subprocess.run(['make', '-C', ROOT, 'soc-build'], check=True, stdout=subprocess.DEVNULL)
    with tempfile.TemporaryDirectory() as d:
        img = f'{d}/ide.img'; open(img, 'wb').write(asm(d, 'm', MBR) + asm(d, 's', S2) + bytes(512 * 4000)); t0 = time.time()
        r = subprocess.run([TB, '--disk', img, '--max-cycles', '30000000', '--no-post'], cwd=ROOT, capture_output=True, text=True)
    L = [l.split('[CON]')[-1].strip() for l in (r.stdout + r.stderr).split('\n') if ' ok  ' in ' ' + l or 'BAD' in l or 'IDE TEST' in l]; bad = [l for l in L if 'BAD' in l]; n = sum('ok ' in l for l in L)
    for l in L if '-v' in sys.argv else bad: print('  ' + l)
    if bad or n < 26 or not any('IDE TEST FINISHED' in l for l in L): print(f'!!! test_ide_win98: {n} checks right, {len(bad)} wrong'); print((r.stdout + r.stderr)[-1500:] if not bad else ''); sys.exit(1)
    print(f'+++ PASSED test_ide_win98: {n} checks ({time.time() - t0:.0f} s)')
if __name__ == '__main__': main()
