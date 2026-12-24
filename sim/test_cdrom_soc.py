#!/usr/bin/env python3
"""
test_cdrom_soc.py — the CD-ROM drive in the simulated PC, with the host program tools/ku5_atapi.py, which puts in other discs while the PC runs.
  BIOS     the real BIOS lists the drive; a program on the hard disk reads the disc through INT 13h (DL = E0h), in turn with the hard disk
  driver   the same program with IRQ14, the way Windows 98's own driver works (ESDI_506.PDR): the status port is read back to back with interrupts off,
           then the interrupt is waited for. IDENTIFY PACKET DEVICE; packets with REP OUTSW; READ(10) with 2048 bytes a block and one interrupt for every block
           and one for the end; TEST UNIT READY while the disc is changed; the disk selected in between while a request is pending; requests that polled
           commands of the disk have left in the interrupt controller. The blocks are read with REP INSW and REP INSD in turn: the processor then asks for the next
           element right after the last one, also over the end of a sector in the middle of a block (measured with the words of IDENTIFY: fewer than 4 clocks each)
About four minutes.
"""
import os, random, re, struct, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB = os.path.join(ROOT, 'soc', 'sim', 'tb_pc_soc')
BLOCKS = 15                                                               # read in one go from block 20 on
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
%%define BLOCKS %d
%%macro OUTB 2
    mov dx, %%1
    mov al, %%2
    out dx, al
%%endmacro
%%macro TEXT 1
    mov si, %%%%t
    call puts
    jmp %%%%o
%%%%t: db %%1, 0
%%%%o:
%%endmacro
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

; ---------------------------------------------------------------- through the BIOS
    mov ah, 0x41                ; INT 13h extensions for the first CD-ROM drive
    mov bx, 0x55AA
    mov dl, 0xE0
    int 0x13
    jc fail
    call show                   ; the first disc
    jc fail
    TEXT 'NEXT DISC'
    xor bp, bp                  ; commands that failed
again:
    mov dl, 0x80                ; the hard disk in between
    mov eax, 16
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

; ---------------------------------------------------------------- with interrupts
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
    mov dx, 0x1F7
    in al, dx
    sti
    mov cx, 200
    loop $
    mov word [cnt], 0
    mov word [stale], 0

    mov si, tries               ; IDENTIFY PACKET DEVICE, with another number of status reads every time
.id:
    lodsw
    cmp ax, -1
    je .idx
    push si
    mov [reads], ax
    call disk_polled
    call select
    OUTB 0x1F7, 0xA1
    call phase
    mov dx, 0x1F7
    in al, dx
    xor di, di
    mov cx, 256
    cli                         ; (settle enables interrupts again)
    rdtsc
    mov [t0], eax
    mov dx, 0x1F0
    rep insw
    rdtsc
    sub eax, [t0]
    cmp eax, [slowest]
    jbe .fast
    mov [slowest], eax
.fast:
    call settle
    pop si
    cmp word [es:0], 0x85C0
    jne fail
    jmp .id
.idx:
    TEXT 'IDENTIFY: interrupts, stale ones'
    call counts
    TEXT 'IDENTIFY: clocks for 256 words'
    mov ebx, [slowest]
    call hex

    mov si, tries               ; READ(10): 1, 2, 3 ... blocks from block 20 on
    mov word [n], 1
    mov dword [sum], 0
.rd:
    lodsw
    cmp ax, -1
    je .rdx
    push si
    mov [reads], ax
    mov ax, [n]
    mov [c_read + 8], al
    mov si, c_read
    mov bx, 2048
    test al, 1
    jz .lim
    mov bx, 0xFFFE
.lim:
    call packet
    call settle
    test byte [status], 1
    jnz fail
    mov ax, [n]
    cmp [blocks], ax
    jne fail
    mov cx, ax
    shl cx, 9
    call addup
    test word [n], 1            ; a sector of the disk in between, once polled, once with its interrupt
    jz .int
    call disk_polled
    jmp .nx
.int:
    call disk_irq
.nx:
    inc word [n]
    pop si
    jmp .rd
.rdx:
    TEXT 'READ: sum, interrupts, stale ones'
    mov ebx, [sum]
    call hex
    call counts

    TEXT 'THIRD DISC'           ; TEST UNIT READY until the new disc is ready: the sense keys
    mov word [reads], 3
    mov bp, 10
.tur:
    mov si, c_tur
    xor bx, bx
    call packet
    call settle
    movzx ebx, byte [error]
    call hex
    dec bp
    jz fail
    test byte [status], 1
    jnz .tur
    call disk_irq
    TEXT 'READY: interrupts, stale ones'
    call counts

    mov word [way], 1           ; the disk is selected while the drive's request is pending: its status not read before (1), read before (2)
.sw:
    mov word [n], 4
.sw1:
    mov si, c_inq
    mov bx, 36
    call packet
    call settle
    cmp word [blocks], 1
    jne fail
    cmp dword [es:8], 'KU5P'
    jne fail
    dec word [n]
    jnz .sw1
    inc word [way]
    cmp word [way], 3
    jb .sw
    mov word [way], 0
    TEXT 'OTHER DEVICE SELECTED: interrupts, stale ones'
    call counts
    call show                   ; the third disc, once more through the BIOS
    jc fail
    TEXT 'CD PASS'
stop:
    cli
    hlt
    jmp stop
fail:
    TEXT 'CD FAIL'
    call counts
    jmp stop

; ---------------------------------------------------------------- the driver
select:                         ; the drive; waits until it is idle
    OUTB 0x1F6, 0xB0
    mov dx, 0x1F7
.w: in al, dx
    test al, 0x88
    jnz .w
    ret

phase:                          ; one interrupt: status port back to back, interrupts off, then they are enabled
    mov ax, [cnt]
    inc ax
    mov [goal], ax
    cli
    cmp word [way], 0
    je .poll
    mov dx, 0x3F6               ; until the phase is over; this port leaves the interrupt alone
.b: in al, dx
    test al, 0x80
    jnz .b
    cmp word [way], 2
    jne .sel
    mov dx, 0x1F7
    in al, dx
.sel:
    OUTB 0x1F6, 0xA0
    mov dx, 0x1F7
    in al, dx
    cmp al, 0x50
    jne fail
    OUTB 0x1F6, 0xB0
    jmp .on
.poll:
    mov cx, [reads]
    jcxz .on
    mov dx, 0x1F7
.r: in al, dx
    loop .r
.on:
    sti
    mov ecx, 300000
.w: mov ax, [cnt]
    cmp ax, [goal]
    je .ok
    a32 loop .w
    TEXT 'NO INTERRUPT'
    jmp fail
.ok:
    ret

packet:                         ; si: 12 bytes, bx: byte count limit; data to 1000:0; -> status, error, blocks
    call select
    OUTB 0x1F1, 0
    mov dx, 0x1F4
    mov ax, bx
    out dx, al
    inc dx
    mov al, ah
    out dx, al
    OUTB 0x1F7, 0xA0
    sti                         ; (a request that is left from before must not come any more)
    nop
.drq:
    in al, dx
    and al, 0x88
    cmp al, 0x08
    jne .drq
    cli
    mov cx, 6
    mov dx, 0x1F0
    rep outsw
    mov word [blocks], 0
    xor di, di
.next:
    call phase
    mov dx, 0x1F7
    in al, dx
    mov [status], al
    test al, 8
    jz .end
    mov dx, 0x1F5
    in al, dx
    mov ah, al
    dec dx
    in al, dx
    mov cx, ax
    shr cx, 1
    mov dx, 0x1F0
    cli
    test byte [blocks], 1       ; words and doublewords in turn
    jnz .dw
    rep insw
    jmp .got
.dw:
    shr cx, 1
    rep insd
.got:
    inc word [blocks]
    jmp .next
.end:
    mov dx, 0x1F1
    in al, dx
    mov [error], al
    ret

disk_cmd:                       ; one sector
    OUTB 0x1F6, 0xE0
    mov dx, 0x1F7
.w: in al, dx
    test al, 0x88
    jnz .w
    OUTB 0x1F2, 1
    OUTB 0x1F3, 16
    OUTB 0x1F4, 0
    OUTB 0x1F5, 0
    OUTB 0x1F7, 0x20
    ret
disk_data:
    push es
    push ds
    pop es
    mov di, 0x5000
    mov cx, 256
    mov dx, 0x1F0
    rep insw
    pop es
    cmp dword [0x5000], 0x4B534944
    jne fail
    ret
disk_polled:                    ; without the interrupt: its request stays in the interrupt controller. The next command follows with interrupts off
    cli
    call disk_cmd
.w: in al, dx
    and al, 0x88
    cmp al, 0x08
    jne .w
    call disk_data
    ret
disk_irq:
    cli
    call disk_cmd
    push word [way]
    mov word [way], 0
    call phase
    pop word [way]
    mov dx, 0x1F7
    in al, dx
    call disk_data
    inc word [others]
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
.n: mov al, 0x20
    out 0xA0, al
    out 0x20, al
    pop dx
    pop ax
    iret

settle:                         ; time for an interrupt too many
    sti
    mov cx, 400
    loop $
    ret
counts:                         ; interrupts of the drive, those that came while it was busy
    movzx ebx, word [cnt]
    sub bx, [others]
    call hex
    movzx ebx, word [stale]
    call hex
    mov word [cnt], 0
    mov word [others], 0
    mov word [stale], 0
    ret

; ---------------------------------------------------------------- the rest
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
    mov cx, BLOCKS
    call read
    jc .end
    mov dword [sum], 0
    mov cx, BLOCKS * 512
    call addup
    mov ebx, [sum]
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

addup:                          ; cx doublewords at 1000:0
    mov ebx, [sum]
    xor si, si
.s: es lodsd
    rol ebx, 1
    add ebx, eax
    loop .s
    mov [sum], ebx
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

tries:  dw 0, 1, 2, 5, 40, 300, -1
c_read: db 0x28, 0, 0, 0, 0, 20, 0, 0, 1, 0, 0, 0
c_tur:  times 12 db 0
c_inq:  db 0x12, 0, 0, 0, 36, 0, 0, 0, 0, 0, 0, 0
align 4
dap:    db 16, 0
        dw 0, 0, 0x1000
        dd 0, 0
sum:    dd 0
t0:     dd 0
slowest: dd 0
cnt:    dw 0
stale:  dw 0
others: dw 0
goal:   dw 0
reads:  dw 0
way:    dw 0
n:      dw 0
blocks: dw 0
status: db 0
error:  db 0
first:  db 0
times 4096 - ($ - $$) db 0
""" % BLOCKS
TRIES = 6                                                                 # numbers of status reads in "tries"


def total(d, blocks, s=0):
    for x in struct.unpack(f'<{blocks * 512}I', d[20 * 2048:(20 + blocks) * 2048]): s = (s << 1 | s >> 31) + x & 0xFFFFFFFF
    return s


def disc(path, name, blocks, seed):
    r = random.Random(seed); d = bytearray(r.randbytes(blocks * 2048)); d[16 * 2048:16 * 2048 + 8] = b'\1CD001\1\0'; d[16 * 2048 + 40:16 * 2048 + 72] = name.ljust(32).encode(); open(path, 'wb').write(d); return bytes(d)


def assemble(d, name, text):
    open(f'{d}/{name}.asm', 'w').write(text); r = subprocess.run(['nasm', '-f', 'bin', f'{d}/{name}.asm', '-o', f'{d}/{name}.bin'], capture_output=True, text=True); assert r.returncode == 0, r.stderr
    return open(f'{d}/{name}.bin', 'rb').read()


def test_cdrom_soc():
    if not os.path.exists(TB): subprocess.run(['make', 'soc-build'], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix='ku5cd_soc_') as td:
        p = lambda n: os.path.join(td, n); m, s = assemble(td, 'mbr', MBR), assemble(td, 's2', S2); assert len(m) == 512 and len(s) == 4096
        with open(p('disk.img'), 'wb') as f: f.write((m + s).ljust(16 * 512, b'\0') + b'DISK' * 128 + bytes(512 * 2031))
        N = ('FIRST DISC', 'SECOND DISC', 'THIRD ONE'); D = [disc(p(f'{i}.iso'), n, 60 + 30 * i, i + 1) for i, n in enumerate(N)]
        r = subprocess.run([TB, '--disk', p('disk.img'), '--cd', p('0.iso'), '--cd-on', 'NEXT DISC:' + p('1.iso'), '--cd-on', 'THIRD DISC:' + p('2.iso'), '--stop-on', 'CD PASS', '--max-cycles', '60000000', '--no-post', *sys.argv[1:]],
                           cwd=ROOT, capture_output=True, text=True)
    con = [x[6:].rstrip() for x in r.stdout.splitlines() if x.startswith('[CON] ')]; print('\n'.join('  ' + x for x in con if x)); print(*[x for x in r.stderr.splitlines() if '[DONE]' in x or '[STALL]' in x], sep='\n')
    if not any(re.fullmatch(r'IDE0 +slave: CD-ROM KU5P-X86 CD-ROM DRIVE', x.strip()) for x in con): print('!!! the BIOS does not list the CD-ROM drive'); print(r.stderr[-3000:]); sys.exit(1)
    k = con.index('IDENTIFY: clocks for 256 words') if 'IDENTIFY: clocks for 256 words' in con else -1; clocks = int(con[k + 1], 16) if k >= 0 else 0       # (one at a time they would need 18 each)
    if not 256 <= clocks <= 4 * 256: print(f'!!! REP INSW: {clocks} clocks for the 256 words of IDENTIFY, wanted: 256 to {4 * 256}'); sys.exit(1)
    del con[k:k + 2]
    h = lambda x: f'{x:08X}'; all_ = 0
    for n in range(1, TRIES + 1): all_ = total(D[1], n, all_)
    reads = sum(n + 1 for n in range(1, TRIES + 1))
    want = [N[0], h(total(D[0], BLOCKS)), 'NEXT DISC', N[1], h(total(D[1], BLOCKS)), h(2),                                        # two failures: no disc, another one
            'IDENTIFY: interrupts, stale ones', h(TRIES), h(0),
            'READ: sum, interrupts, stale ones', h(all_), h(reads), h(0),                                                         # one for every block and one for the end
            'THIRD DISC', h(0x20), h(0x60), h(0), 'READY: interrupts, stale ones', h(3), h(0),
            'OTHER DEVICE SELECTED: interrupts, stale ones', h(2 * 4 * 2), h(0), N[2], h(total(D[2], BLOCKS)), 'CD PASS']
    at = con.index(N[0]) if N[0] in con else len(con)
    if con[at:at + len(want)] != want:
        print('!!! line by line, wanted and got:'); [print(f'  {"  " if a == b else "->"} {a:50s} {b}') for a, b in zip(want, con[at:] + [''] * len(want))]; print(r.stderr[-1500:]); sys.exit(1)
    print(f'+++ PASSED test_cdrom_soc: BIOS and INT 13h, a driver with IRQ14, discs changed while the PC runs; REP INSW from the drive: {clocks / 256:.2f} clocks a word')


if __name__ == '__main__': test_cdrom_soc()
