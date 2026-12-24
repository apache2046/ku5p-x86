; repio.asm - processor clocks for each element of REP INS / REP OUTS at the data port of the disk controller (1F0h), and whether the data are right.
;   nasm -f bin repio.asm -o REPIO.COM             for DOS without a memory manager (in a window of Windows the ports are not the real ones)
;   nasm -f bin -DROM repio.asm -o repio.rom       in place of the BIOS of the SoC simulator (sim/soc_rep_io.py), output on port E9h
; Uses the sectors 8 to 15, which lie between the partition table and the first partition: writes them inverted, reads them again, writes them back.
; own code
BITS 16
CPU 686
%ifdef ROM
ORG 0
%else
ORG 0x100
%endif
A   equ 0x4000                          ; what is in the sectors
B   equ 0x6000                          ; the same inverted
C   equ 0x8000                          ; what is read
V   equ 0x3000                          ; variables
t0  equ V
own equ V + 4                           ; clocks of the measurement itself
res equ V + 8
bad equ V + 12
main:
%ifdef ROM
    cli
    mov ax, 0x1000
    mov ss, ax
    mov sp, 0x2FF0
%else
    mov ax, cs
%endif
    mov ds, ax
    mov es, ax
    cld
    mov byte [bad], 0
    mov dx, 0x3F6                       ; no interrupts from the disk
    mov al, 2
    out dx, al
    call stamp
    call clocks
    mov [own], eax
    ; the sectors, a word at a time; inverted copy
    mov di, A
    mov bl, 0xC4
    call command
    mov cx, 2048
.i: call ready
    in ax, dx
    stosw
    loop .i
    mov si, A
    mov di, B
    mov cx, 1024
.v: lodsd
    not eax
    stosd
    loop .v
    mov si, cases
.next:
    cs lodsw                            ; the loop, 0: end
    test ax, ax
    jz .end
    mov bp, ax
    call puts
    cs lodsw                            ; command and direction
    mov bx, ax
    cs lodsw                            ; address in memory
    mov di, ax
    cs lodsw                            ; elements for all 8 sectors
    push si
    push ax
    mov cx, 2                           ; the second round counts (the first one brings the code into the caches)
.r: push cx
    push di
    mov dword [res], 0
    call command
    mov ax, 8
.s: push ax                             ; sector by sector, without the time until the next one is there
    call ready
    call stamp
    mov cx, [cs:bp + 2]
    mov dx, 0x1F0
    call [cs:bp]
    call clocks
    sub eax, [own]
    add [res], eax
    pop ax
    dec ax
    jnz .s
    call idle
    pop di
    pop cx
    loop .r
    mov eax, [res]
    pop cx
    movzx ecx, cx
    imul eax, eax, 100
    xor edx, edx
    div ecx
    push bx
    call putn
    pop bx
    ; reads: compare with the sectors; writes: read them again
    cmp bl, 0xC5
    jne .c
    mov di, C
    mov bl, 0xC4
    call command
    mov cx, 2048
.w: call ready
    in ax, dx
    stosw
    loop .w
    mov si, B
    mov di, C
    jmp .d
.c: mov si, A
.d: mov cx, 1024
    repe cmpsd
    je .g
    mov byte [bad], 1
    push si
    mov si, t_bad
    call puts
    pop si
.g: mov al, 10
    call putc
    ; the old contents back
    mov bl, 0xC5
    call command
    mov si, A
    mov cx, 2048
.o: call ready
    outsw
    loop .o
    call idle
    pop si
    jmp .next
.end:
    mov dx, 0x3F6
    xor al, al
    out dx, al
%ifdef ROM
    ; the other devices get their elements without a gap, too: palette with REP OUTSB and REP INSB, registers of the CRT controller with REP OUTSW
    mov dx, 0x3C2
    mov al, 0x67
    out dx, al
    mov dx, 0x3C3
    mov al, 1
    out dx, al
    mov dx, 0x3C6
    mov al, 0xFF
    out dx, al
    mov di, A
    mov cx, 768
    xor ax, ax
.p1: add al, 37
    adc al, 0
    mov [di], al
    and byte [di], 0x3F
    inc di
    loop .p1
    mov dx, 0x3C8
    xor al, al
    out dx, al
    inc dx
    mov si, A
    mov cx, 768
    rep outsb
    mov dx, 0x3C7                       ; read one at a time
    xor al, al
    out dx, al
    mov dx, 0x3C9
    mov di, C
    mov cx, 768
.p2: in al, dx
    stosb
    loop .p2
    mov dx, 0x3C7                       ; and in one piece
    xor al, al
    out dx, al
    mov dx, 0x3C9
    mov di, C + 768
    mov cx, 768
    rep insb
    mov si, A
    mov di, C
    mov cx, 768
    repe cmpsb
    jne .p3
    mov si, A
    mov cx, 768
    repe cmpsb
    jne .p3
    mov dx, 0x3D4                       ; index and value: start address and cursor
    mov si, crtc
    mov cx, 4
    push ds
    push cs
    pop ds
    rep outsw
    pop ds
    mov si, crtc
    mov cx, 4
.p4: cs lodsw
    out dx, al
    inc dx
    in al, dx
    dec dx
    cmp al, ah
    jne .p3
    loop .p4
    jmp .p5
.p3: mov byte [bad], 1
    mov si, t_vga
    call puts
.p5:
%endif
    mov si, t_ok
    cmp byte [bad], 0
    je .q
    mov si, t_wrong
.q: call puts
    mov al, 10
    call putc
%ifdef ROM
    mov al, '#'                         ; (the simulator stops at this line)
    call putc
    mov al, 10
    call putc
    jmp $
%else
    mov ax, 0x4C00
    int 0x21
%endif

; ---- the loops: CX elements, one sector
f_in:   in ax, dx
        mov [di], ax
        add di, 2
        dec cx
        jnz f_in
        ret
f_insw: rep insw
        ret
f_insd: rep insd
        ret
f_outsw: xchg si, di
        rep outsw
        xchg si, di
        ret
f_outsd: xchg si, di
        rep outsd
        xchg si, di
        ret

%macro CASE 6                           ; text, loop, elements of a sector, command, address
    dw %%l
    db %1, 0
    dw %4, %5, %6
    %%l equ $
%endmacro
c_in:    dw f_in, 256
c_insw:  dw f_insw, 256
c_insd:  dw f_insd, 128
c_outsw: dw f_outsw, 256
c_outsd: dw f_outsd, 128

; BL = command (C4h read, C5h write multiple) for the 8 sectors, one interrupt block
command:
    push cx
    push dx
    call idle
    mov dx, 0x1F2
    mov al, 8
    out dx, al
    inc dx                              ; sectors 8 to 15
    out dx, al
    inc dx
    xor al, al
    out dx, al
    inc dx
    out dx, al
    inc dx
    mov al, 0xE0
    out dx, al
    inc dx
    mov al, bl
    out dx, al
    pop dx
    pop cx
    ret
ready:                                  ; until there is a sector (or room for one); DX = data port
    push ax
    mov dx, 0x3F6
.w: in al, dx
    test al, 0x80
    jnz .w
    test al, 8
    jz .w
    mov dx, 0x1F0
    pop ax
    ret
idle:
    push ax
    push dx
    mov dx, 0x3F6
.w: in al, dx
    test al, 0x80
    jnz .w
    mov dx, 0x1F7
    in al, dx
    pop dx
    pop ax
    ret
stamp:
    pushad
    xor eax, eax
    cpuid
    rdtsc
    mov [t0], eax
    xor eax, eax
    cpuid
    popad
    ret
clocks:                                 ; EAX = clocks since the stamp
    push ebx
    push ecx
    push edx
    xor eax, eax
    cpuid
    rdtsc
    sub eax, [t0]
    pop edx
    pop ecx
    pop ebx
    ret
putn:                                   ; EAX in hundredths
    xor edx, edx
    mov ecx, 100
    div ecx
    push dx
    call dec_
    mov al, '.'
    call putc
    pop ax
    aam
    push ax
    mov al, ah
    add al, '0'
    call putc
    pop ax
    add al, '0'
    jmp putc
dec_:
    movzx eax, ax
    xor cx, cx
    mov ebx, 10
.a: xor edx, edx
    div ebx
    push dx
    inc cx
    test eax, eax
    jnz .a
.b: pop ax
    add al, '0'
    call putc
    loop .b
    ret
puts:                                   ; CS:SI, SI behind the 0
    cs lodsb
    test al, al
    jz .e
    call putc
    jmp puts
.e: ret
putc:
%ifdef ROM
    out 0xE9, al
%else
    push ax
    push dx
    mov dl, al
    cmp al, 10
    jne .c
    mov dl, 13
    mov ah, 2
    int 0x21
    mov dl, 10
.c: mov ah, 2
    int 0x21
    pop dx
    pop ax
%endif
    ret

; loop, text, command, address, elements of 8 sectors
cases:
    dw c_in
    db "IN AX, MOV, one at a time    ", 0
    dw 0xC4, C, 2048
    dw c_insw
    db "REP INSW                     ", 0
    dw 0xC4, C, 2048
    dw c_insd
    db "REP INSD                     ", 0
    dw 0xC4, C, 1024
    dw c_insd
    db "REP INSD to a word address   ", 0
    dw 0xC4, C + 2, 1024
    dw c_outsw
    db "REP OUTSW                    ", 0
    dw 0xC5, B, 2048
    dw c_outsd
    db "REP OUTSD                    ", 0
    dw 0xC5, B, 1024
    dw 0
t_bad:   db "   WRONG DATA", 0
t_ok:    db "data right", 0
t_wrong: db "DATA WRONG", 0
%ifdef ROM
t_vga:   db "palette or CRT controller: ", 0
align 2
crtc:    db 0x0C, 0x12, 0x0D, 0x34, 0x0E, 0x05, 0x0F, 0x67
    times 0xFFF0-($-$$) db 0xCC
    jmp 0xF000:main
    times 0x10000-($-$$) db 0
%endif
