; vgawr.asm - processor clocks for each write into the window at A0000h (what every DOS game does), by display mode and kind of write.
;   nasm -f bin -DDOS  vgawr.asm -o VGAWR.COM      for DOS (writes the numbers to the screen; VGAWR > file works)
;   nasm -f bin -DBOOT vgawr.asm -o vgawr.img      boot sector for the SoC simulator (sim/soc_vgawr.py), output on port E9h (-DONLY=n: one mode)
; own code
BITS 16
CPU 686
%ifdef BOOT
ORG 0x7C00
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    sti
    mov si, dap
    mov ah, 0x42
    mov dl, 0x80
    int 0x13
    jmp main
align 4
dap: dw 16, 8, 0x7E00, 0
    dq 1
times 510-($-$$) db 0
dw 0xAA55
%else
ORG 0x100
%endif
%ifdef BOOT
N   equ 1000
%else
N   equ 8000
%endif
main:
    cld
    mov si, tests
.next:
    lodsw                               ; the mode's setup, or 0
    test ax, ax
    jz .end
    push si
    call ax
    pop si
    mov [cs:okay], al
.case:
    lodsw                               ; the loop, or 0: next mode
    test ax, ax
    jz .next
    mov bx, ax
    lodsw                               ; its name
    push si
    push ax
    cmp byte [cs:okay], 0
    je .skip
    push es
    push ds
    mov ax, 0xA000
    mov es, ax
    mov di, 0
    mov cx, N
    mov eax, 0x01020304
    call bx                             ; once to warm up the caches
    mov di, 0
    mov cx, N
    mov eax, 0x11223344
    call flush
    push eax
    rdtsc
    mov [cs:t0], eax
    pop eax
    call bx
    call flush                          ; (a read of the window: all writes have to be there)
    rdtsc
    sub eax, [cs:t0]
    pop ds
    pop es
    mov ebx, 100
    mul ebx
    mov ebx, N
    div ebx
    mov [cs:res], eax
    jmp .show
.skip:
    mov dword [cs:res], 0
.show:
    pop ax
    mov bx, [cs:nres]
    shl bx, 1
    shl bx, 1
    mov [cs:names + bx], ax
    mov ax, [cs:res]
    mov [cs:names + bx + 2], ax
    inc word [cs:nres]
    pop si
    jmp .case
.end:
    mov ax, 3                           ; text again, then the table
    int 0x10
    mov si, title
    call puts
    xor bx, bx
.p: mov si, [cs:names + bx]
    push bx
    call puts
    pop bx
    mov ax, [cs:names + bx + 2]
    push bx
    call putn
    pop bx
    add bx, 4
    dec word [cs:nres]
    jnz .p
%ifdef BOOT
    mov al, '#'
    call putc
    mov al, 10
    call putc
    cli
    hlt
%else
    mov ax, 0x4C00
    int 0x21
%endif

flush:
    push ax
    mov al, [es:0]
    pop ax
    ret

; ---- the kinds of writes
sd: rep stosd
    ret
sw: rep stosw
    ret
sb: rep stosb
    ret
ld1: mov [es:di], eax
    add di, 4
    dec cx
    jnz ld1
    ret
lw: mov [es:di], ax
    add di, 2
    dec cx
    jnz lw
    ret
lb: mov [es:di], al
    inc di
    dec cx
    jnz lb
    ret
col80:                                  ; a column of pixels, 80 bytes a line (mode X)
    mov bp, 200
.c: mov [es:di], al
    add di, 80
    dec bp
    jz .n
    dec cx
    jnz .c
    ret
.n: sub di, 15999
    mov bp, 200
    dec cx
    jnz .c
    ret
col320:                                 ; the same with 320 bytes a line (mode 13h)
    mov bp, 200
.c: mov [es:di], al
    add di, 320
    dec bp
    jz .n
    dec cx
    jnz .c
    ret
.n: sub di, 63999
    mov bp, 200
    dec cx
    jnz .c
    ret

; ---- the modes: AL = 1: set
m13:
    mov ax, 0x13
    int 0x10
    mov al, 1
    ret
mx: mov ax, 0x13                        ; mode X: chain 4 off
    int 0x10
    mov dx, 0x3C4
    mov ax, 0x0604
    out dx, ax
    mov ax, 0x0F02
    out dx, ax
    mov dx, 0x3D4
    mov ax, 0x0014
    out dx, ax
    mov ax, 0xE317
    out dx, ax
    mov al, 1
    ret
mx1:
    call mx                             ; (one plane: Doom's columns)
    mov dx, 0x3C4
    mov ax, 0x0202
    out dx, ax
    mov al, 1
    ret
m12:
    mov ax, 0x12
    int 0x10
    mov al, 1
    ret
v101:
    mov bx, 0x101
    jmp vesa
v111:
    mov bx, 0x111
vesa:
    mov ax, 0x4F02
    int 0x10
    cmp ax, 0x4F
    sete al
    ret

putc:
%ifdef BOOT
    out 0xE9, al
%else
    push dx
    mov dl, al
    mov ah, 2
    int 0x21
    pop dx
%endif
    ret
puts:
    mov al, [cs:si]
    inc si
    test al, al
    jz .e
    call putc
    jmp puts
.e: ret
putn:                                   ; AX / 100 with two digits, end of the line
    xor dx, dx
    mov cx, 100
    div cx
    push dx
    call dec3
    mov al, '.'
    call putc
    pop ax
    mov cl, 10
    xor ah, ah
    div cl
    push ax
    add al, '0'
    call putc
    pop ax
    mov al, ah
    add al, '0'
    call putc
%ifndef BOOT
    mov al, 13
    call putc
%endif
    mov al, 10
    jmp putc
dec3:
    mov cl, 100
    xor ah, ah
    div cl
    push ax
    add al, '0'
    call putc
    pop ax
    mov al, ah
    xor ah, ah
    mov cl, 10
    div cl
    push ax
    add al, '0'
    call putc
    pop ax
    mov al, ah
    add al, '0'
    jmp putc

tests:
%ifndef ONLY
    dw m13,  sd, n1, sw, n2, sb, n3, lw, n4, lb, n5, col320, n6, 0
%elif ONLY == 0
    dw m13,  sd, n1, sw, n2, sb, n3, lw, n4, lb, n5, col320, n6, 0
%endif
%ifndef ONLY
    dw mx,   sd, n7, sb, n8, 0
%elif ONLY == 1
    dw mx,   sd, n7, sb, n8, 0
%endif
%ifndef ONLY
    dw mx1,  col80, n9, lb, n10, 0
%elif ONLY == 2
    dw mx1,  col80, n9, lb, n10, 0
%endif
%ifndef ONLY
    dw m12,  sb, n11, sd, n12, 0
%elif ONLY == 3
    dw m12,  sb, n11, sd, n12, 0
%endif
%ifndef ONLY
    dw v101, sd, n13, ld1, n14, lb, n15, 0
%elif ONLY == 4
    dw v101, sd, n13, ld1, n14, lb, n15, 0
%endif
%ifndef ONLY
    dw v111, sd, n16, ld1, n17, lw, n18, 0
%elif ONLY == 5
    dw v111, sd, n16, ld1, n17, lw, n18, 0
%endif
    dw 0
title: db 'VGAWR: clocks for each write to A0000h', 13, 10, 0
n1:  db '13h    rep stosd        ', 0
n2:  db '13h    rep stosw        ', 0
n3:  db '13h    rep stosb        ', 0
n4:  db '13h    mov word         ', 0
n5:  db '13h    mov byte         ', 0
n6:  db '13h    byte columns     ', 0
n7:  db 'X      rep stosd        ', 0
n8:  db 'X      rep stosb        ', 0
n9:  db 'X      byte columns, 1 plane ', 0
n10: db 'X      mov byte, 1 plane ', 0
n11: db '12h    rep stosb        ', 0
n12: db '12h    rep stosd        ', 0
n13: db '101h   rep stosd        ', 0
n14: db '101h   mov dword        ', 0
n15: db '101h   mov byte         ', 0
n16: db '111h   rep stosd        ', 0
n17: db '111h   mov dword        ', 0
n18: db '111h   mov word         ', 0
okay: db 0
nres: dw 0
t0:  dd 0
res: dd 0
names: times 64 dd 0
%ifdef BOOT
times 512*9-($-$$) db 0
%endif
