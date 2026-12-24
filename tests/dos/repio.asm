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
P   equ 0xA000                          ; palette (ROM only)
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
    mov di, P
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
    mov si, P
    mov cx, 768
    rep outsb
    mov dx, 0x3C7                       ; read one at a time
    xor al, al
    out dx, al
    mov dx, 0x3C9
    mov di, P + 1024
    mov cx, 768
.p2: in al, dx
    stosb
    loop .p2
    mov dx, 0x3C7                       ; and in one piece
    xor al, al
    out dx, al
    mov dx, 0x3C9
    mov di, P + 2048
    mov cx, 768
    rep insb
    mov si, P
    mov di, P + 1024
    mov cx, 768
    repe cmpsb
    jne .p3
    mov si, P
    mov di, P + 2048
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
%ifdef ROM
    jmp protected
%else
    mov si, t_ok
    cmp byte [bad], 0
    je .q
    mov si, t_wrong
.q: call puts
    mov al, 10
    call putc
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

%ifdef ROM
; ---- the same in the way of the disk driver of Windows 98: ring 0, flat 32-bit addresses, paging. The buffer is in the kernel's half, its pages lie in reverse
;      order in the memory, the first one ends in the middle of a sector, the second one is read-only (CR0.WP = 0). First the clocks, with interrupts off; then
;      with the timer's interrupts every 1,400 clocks and a page that is missing: in every interrupt ECX and the address must agree, and the data at the end.
LIN  equ 0xF0000                        ; where this code is (the base of CS, too)
SA   equ 0x10000 + A                    ; the sectors, inverted, read again
SB   equ 0x10000 + B
SC   equ 0x10000 + C
BUF  equ 0xC0000F40
PTE  equ 0x22000                        ; page table of the buffer
sum  equ 0x10000 + V + 16
rip_ equ 0x10000 + V + 20               ; the string instruction that runs, its elements, its address at the beginning, bytes of an element
cnt0 equ 0x10000 + V + 24
ptr0 equ 0x10000 + V + 28
wid0 equ 0x10000 + V + 32
hits equ 0x10000 + V + 36               ; interrupts in the middle of it, page faults
flts equ 0x10000 + V + 40
own3 equ 0x10000 + V + 44
t03  equ 0x10000 + V + 48
bad3 equ 0x10000 + bad
protected:
    cli
    in al, 0x92
    or al, 2
    out 0x92, al
    mov ax, 0x2000
    mov es, ax
    xor di, di
    xor eax, eax
    mov cx, 0x1000
    rep stosd
    mov dword [es:0], 0x21007
    mov dword [es:0xC00], 0x22007
    mov di, 0x1000
    mov eax, 7
.t: stosd
    add eax, 0x1000
    cmp eax, 0x400007
    jb .t
    mov di, 0x2000
    mov eax, 0x10F007
.w: stosd
    sub eax, 0x1000
    cmp di, 0x2040
    jb .w
    and byte [es:0x2004], 0xFD
    mov word [es:0x3000 + 14*8], pf32
    mov dword [es:0x3000 + 14*8 + 2], 0x8E000008
    mov word [es:0x3000 + 0x50*8], timer32
    mov dword [es:0x3000 + 0x50*8 + 2], 0x8E000008
    mov word [es:0x3000 + 0x57*8], none32                  ; (the timer's line falls before the acknowledge: IRQ7, as with every 8259)
    mov dword [es:0x3000 + 0x57*8 + 2], 0x8E000008
    mov si, pictab                      ; interrupt controllers: vectors 50h and 58h, only the timer
.i: cs lodsw
    test ax, ax
    jz .j
    movzx dx, al
    mov al, ah
    out dx, al
    jmp .i
.j: o32 lgdt [cs:gdtr]
    o32 lidt [cs:idtr]
    mov eax, 0x20000
    mov cr3, eax
    mov eax, cr0
    or eax, 0x80000001
    mov cr0, eax
    jmp dword 8:pm32
align 2
pictab: db 0x20, 0x11, 0x21, 0x50, 0x21, 4, 0x21, 1, 0xA0, 0x11, 0xA1, 0x58, 0xA1, 2, 0xA1, 1, 0x21, 0xFE, 0xA1, 0xFF
        db 0x43, 0x34, 0x40, 10, 0x40, 0, 0, 0
align 8
gdt:    dq 0, 0x00CF9A0F0000FFFF, 0x00CF92000000FFFF
gdtr:   dw 23
        dd LIN + gdt
idtr:   dw 0x7FF
        dd 0x23000
BITS 32
pm32:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov fs, ax
    mov esp, 0x1FFF0
    cld
    call stamp3
    call clocks3
    mov [own3], eax
; text, instruction, register of the address, elements of a sector, bytes of an element, command
%macro DISK 6
    mov esi, LIN + %%text
    call puts3
    mov ecx, 2                          ; the second round counts
%%round:
    push ecx
    mov dword [sum], 0
    mov al, %6
    call command3
    mov %3, BUF
    mov ebx, 8
%%sector:
    call ready3
    mov dword [cnt0], %4
    mov dword [wid0], %5
    mov [ptr0], %3
    mov dword [rip_], %%rep
    call stamp3
    mov ecx, %4
%%rep: rep %2
    call clocks3
    mov dword [rip_], 0
    sub eax, [own3]
    add [sum], eax
    dec ebx
    jnz %%sector
    cmp %3, BUF + 4096
    je %%right
    mov byte [bad3], 1
%%right:
    call idle3
    pop ecx
    dec ecx
    jnz near %%round
    mov eax, [sum]
    mov ecx, %4 * 8
    call putn3
    jmp %%over
%%text: db %1, 0
%%over:
%endmacro
%macro SAME 2                           ; 4 KB
    mov esi, %1
    mov edi, %2
    mov ecx, 1024
    repe cmpsd
    je %%x
    mov byte [bad3], 1
    mov esi, LIN + t_bad
    call puts3
%%x:
%endmacro
%macro LINE 0
    mov al, 10
    out 0xE9, al
%endmacro
%macro WRITTEN 0                        ; are the inverted sectors on the disk? then the old contents back
    mov al, 0xC4
    call command3
    mov edi, SC
    mov ecx, 2048
%%a: call ready3
    in ax, dx
    stosw
    dec ecx
    jnz %%a
    SAME SB, SC
    mov al, 0xC5
    call command3
    mov esi, SA
    mov ecx, 2048
%%b: call ready3
    outsw
    dec ecx
    jnz %%b
    call idle3
%endmacro
%macro ALL 1
    mov edi, BUF
    mov ecx, 1024
    xor eax, eax
    rep stosd
    DISK {"ring 0, paging", %1, ": REP INSD       "}, insd, edi, 128, 4, 0xC4
    SAME SA, BUF
    LINE
    mov edi, BUF
    mov ecx, 1024
    xor eax, eax
    rep stosd
    DISK {"ring 0, paging", %1, ": REP INSW       "}, insw, edi, 256, 2, 0xC4
    SAME SA, BUF
    LINE
    mov esi, SB
    mov edi, BUF
    mov ecx, 1024
    rep movsd
    DISK {"ring 0, paging", %1, ": REP OUTSD FS:  "}, {fs outsd}, esi, 128, 4, 0xC5
    WRITTEN
    LINE
    DISK {"ring 0, paging", %1, ": REP OUTSW      "}, outsw, esi, 256, 2, 0xC5
    WRITTEN
    LINE
%endmacro
    ALL ""
    ; and with interrupts; the third page of the buffer is missing
    mov dword [hits], 0
    mov dword [flts], 0
    sti
    ALL ", timer"
    and byte [PTE + 4], 0xFE            ; the page in the middle of the first sector: missing, still read-only
    invlpg [BUF + 0x1000]
    ALL ", fault"
    cli
    cmp dword [flts], 1
    jne .wrong
    cmp dword [hits], 20
    jae .end
.wrong:
    mov byte [bad3], 1
.end:
    mov esi, LIN + t_ok
    cmp byte [bad3], 0
    je .q
    mov esi, LIN + t_wrong
.q: call puts3
    LINE
    mov al, '#'                         ; (the simulator stops at this line)
    out 0xE9, al
    LINE
    jmp $

timer32:                                ; what ECX says is done and what the address says
    push eax
    push edx
    mov eax, [esp + 8]
    cmp eax, [rip_]
    jne .e
    inc dword [hits]
    mov eax, [cnt0]
    sub eax, ecx
    imul eax, [wid0]
    add eax, [ptr0]
    cmp eax, edi
    je .e
    cmp eax, esi
    je .e
    mov byte [bad3], 1
.e: mov al, 0x20
    out 0x20, al
    pop edx
    pop eax
none32:
    iretd
pf32:
    push eax
    inc dword [flts]
    mov eax, cr2
    shr eax, 12
    and eax, 0x3FF
    or byte [PTE + eax*4], 1
    mov eax, cr2
    invlpg [eax]
    pop eax
    add esp, 4
    iretd
command3:                               ; AL for the sectors 8 to 15
    push edx
    push eax
    call idle3
    mov dx, 0x1F2
    mov al, 8
    out dx, al
    inc edx
    out dx, al
    inc edx
    xor al, al
    out dx, al
    inc edx
    out dx, al
    inc edx
    mov al, 0xE0
    out dx, al
    inc edx
    pop eax
    out dx, al
    pop edx
    ret
ready3:
    push eax
    mov edx, 0x3F6
.w: in al, dx
    test al, 0x80
    jnz .w
    test al, 8
    jz .w
    mov edx, 0x1F0
    pop eax
    ret
idle3:
    push eax
    push edx
    mov edx, 0x3F6
.w: in al, dx
    test al, 0x80
    jnz .w
    mov edx, 0x1F7
    in al, dx
    pop edx
    pop eax
    ret
stamp3:
    pushad
    xor eax, eax
    cpuid
    rdtsc
    mov [t03], eax
    xor eax, eax
    cpuid
    popad
    ret
clocks3:
    push ebx
    push ecx
    push edx
    xor eax, eax
    cpuid
    rdtsc
    sub eax, [t03]
    pop edx
    pop ecx
    pop ebx
    ret
puts3:
    lodsb
    test al, al
    jz .r
    out 0xE9, al
    jmp puts3
.r: ret
putn3:                                  ; EAX / ECX with two digits behind the point
    imul eax, eax, 100
    xor edx, edx
    div ecx
    xor edx, edx
    mov ecx, 100
    div ecx
    push edx
    mov ecx, 10
    xor ebx, ebx
.d: xor edx, edx
    div ecx
    push edx
    inc ebx
    test eax, eax
    jnz .d
.o: pop eax
    add al, '0'
    out 0xE9, al
    dec ebx
    jnz .o
    mov al, '.'
    out 0xE9, al
    pop eax
    aam
    push eax
    mov al, ah
    add al, '0'
    out 0xE9, al
    pop eax
    add al, '0'
    out 0xE9, al
    ret
BITS 16
%endif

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
