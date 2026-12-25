; ============================================================================
; cardmenu.asm - the menu of a card made by tools/mkcard.py: boot sector (sector 0), header (sector 1, made by mkcard.py), this program (from sector 2 on).
; The FPGA gives these sectors to the PC as its disk (soc/net/ku5_card.sv); the BIOS starts them as it starts any disk. The list of the disks comes from the header.
; The choice goes to port EAh: the PC is reset and starts from the disk that was chosen. The port exists only as long as the menu is the disk.
;   Port EAh  read: 01000rnk  r last choice refused, n KEY1 pressed, k KEY0 pressed    written: A0h + number: start this disk, 0 + number: it is marked (LED1 flashes),
;             C0h: somebody has pressed a key (from then on no host with a disk takes the PC over)
;   Keys      KEY1 or arrow keys: next one; KEY0 or Enter: start; 1 .. 9: start this one. Nothing for some seconds: the marked one starts
; nasm -f bin cardmenu.asm -o cardmenu.bin     (sim/test_mkcard.py compares the binary in the repository with this source)
; ============================================================================
cpu 386
bits 16
org 0x7C00
HEAD    equ 0x7E00                      ; the header: see ku5_card.sv
PORT    equ 0xEA
TICKS   equ 0x046C                      ; BIOS: 18.2 a second
TOP     equ 5                           ; row of the first disk

start:
        cli
        xor     ax, ax
        mov     ds, ax
        mov     es, ax
        mov     ss, ax
        mov     sp, 0x7C00
        sti
        cld
        jmp     0:.here
.here:  mov     si, packet
        mov     ah, 0x42
        mov     dl, 0x80
        int     0x13
        jnc     menu
        mov     si, t_read
.print: lodsb
        test    al, al
        jz      .stop
        mov     ah, 0x0E
        mov     bx, 7
        int     0x10
        jmp     .print
.stop:  hlt
        jmp     .stop
packet: db      16, 0
        dw      16, HEAD, 0             ; the header and 15 sectors of program
        dd      1, 0
t_read: db      'The menu of the card cannot be read.', 0
        times   446 - ($ - $$) db 0     ; the partition table: mkcard.py (one entry of type DAh over the whole card, so that other systems leave it alone)
        times   510 - ($ - $$) db 0
        dw      0xAA55
        times   512 db 0                ; the header

; ---------------------------------------------------------------------------- the program, at 8000h
menu:
        mov     ax, 3                   ; 80 x 25, empty
        int     0x10
        mov     ah, 1                   ; no cursor
        mov     cx, 0x2000
        int     0x10
        mov     si, t_title
        mov     dx, 0x0104
        mov     bl, 0x0B
        call    text
        cmp     dword [HEAD], 'KU5C'
        jne     no_head
        in      al, PORT
        and     al, 0xF8
        cmp     al, 0x40
        jne     no_port
        mov     si, t_help
        mov     dx, 0x1804
        mov     bl, 0x07
        call    text
        mov     al, [HEAD + 10]         ; number of disks
        mov     [count], al
        mov     al, [HEAD + 12]         ; the one that starts by itself
        cmp     al, [count]
        jb      .def
        xor     al, al
.def:   mov     [mark], al
        mov     al, [HEAD + 13]
        test    al, al
        jnz     .sec
        mov     al, 10                  ; (the menu was asked for with the key)
.sec:   mov     [wait_s], al
        call    list                    ; to the debug port, for the console of the host
        in      al, PORT
        and     al, 3
        mov     [held], al              ; a key that is held since power on is no choice
        mov     [raw], al
again:  mov     al, [wait_s]            ; the time begins again with every key
        mov     [left], al
        mov     byte [part], 0
        call    draw
        call    left_out
loop1:  in      al, PORT                ; the keys of the board: they count when they have been still for 10 ms
        and     al, 3
        mov     bl, al
        call    timer
        mov     cx, [last]
        mov     [last], ax
        sub     cx, ax                  ; the time since the last look
        cmp     bl, [raw]
        je      .still
        mov     [raw], bl
        mov     word [quiet], 0
        jmp     .keys
.still: add     [quiet], cx
        jnc     .long
        mov     word [quiet], 0xFFFF
.long:  cmp     word [quiet], 24000
        jb      .keys
        mov     ah, [held]
        not     ah
        and     ah, bl                  ; new ones
        mov     [held], bl
        test    ah, 3
        jz      .keys
        call    person
        test    ah, 1
        jnz     go
        jmp     next
.keys:  mov     ah, 1
        int     0x16
        jnz     keyboard
        mov     eax, [TICKS]
        cmp     eax, [tick]
        je      loop1
        mov     [tick], eax
        add     byte [part], 10         ; a tick: 55 ms
        cmp     byte [part], 182
        jb      loop1
        sub     byte [part], 182
        dec     byte [left]
        call    left_out
        cmp     byte [left], 0
        jne     loop1
go:     mov     al, [mark]              ; start the marked one
        mov     ah, al
        or      al, 0xA0
        push    ax
        mov     si, t_start
        call    console
        mov     al, [mark]
        call    name
        call    console
        mov     al, 10
        out     0xE9, al
        pop     ax
        out     PORT, al
        mov     cx, 1000                ; (the answer to the last choice may still be there)
        loop    $
        mov     eax, [TICKS]            ; the PC is reset now, usually within some milliseconds
        mov     [tick], eax
.wait:  in      al, PORT
        and     al, 0xFC
        cmp     al, 0x44
        je      .no
        mov     eax, [TICKS]
        sub     eax, [tick]
        cmp     eax, 90                 ; 5 s: the card may be out
        jb      .wait
.no:    mov     si, t_no
        mov     dx, 0x1704
        mov     bl, 0x0C
        call    text
        jmp     again
next:   mov     al, [mark]
        inc     al
        cmp     al, [count]
        jb      set
        xor     al, al
set:    mov     [mark], al
        jmp     again
keyboard:
        xor     ah, ah
        int     0x16
        call    person
        cmp     ah, 0x50                ; down
        je      next
        cmp     ah, 0x48                ; up
        je      .up
        cmp     al, 13
        je      go
        cmp     al, 9
        je      next
        sub     al, '1'
        cmp     al, [count]
        jae     again
        cmp     al, 9
        jae     again
        mov     [mark], al
        call    draw
        jmp     go
.up:    mov     al, [mark]
        sub     al, 1
        jnc     set
        mov     al, [count]
        dec     al
        jmp     set
no_port:
        mov     si, t_port
        jmp     tell
no_head:
        mov     si, t_head
tell:   mov     dx, 0x0504
        mov     bl, 0x0C
        call    text
.stop:  hlt
        jmp     .stop

; ---- tells the FPGA that somebody is here
person: push    ax
        mov     al, 0xC0
        out     PORT, al
        pop     ax
        ret
; ---- ax: the timer's counter. It falls by 2 every 838 ns (as the BIOS sets it; by 1 in the other mode: then the keys need 20 ms)
timer:  cli
        xor     al, al
        out     0x43, al
        in      al, 0x40
        mov     ah, al
        in      al, 0x40
        xchg    al, ah
        sti
        ret
; ---- all disks, the marked one bright; tells the FPGA which one it is
draw:   xor     cx, cx
.disk:  mov     al, cl
        mov     bl, 0x07
        cmp     al, [mark]
        jne     .plain
        mov     bl, 0x1F
        out     PORT, al
.plain: mov     dh, TOP
        add     dh, cl
        mov     dl, 4
        call    row
        mov     si, line
        call    text
        inc     cl
        cmp     cl, [count]
        jb      .disk
        ret
; ---- the list for the console
list:   mov     si, t_title
        call    console
        mov     al, 10
        out     0xE9, al
        xor     cx, cx
.disk:  mov     al, cl
        call    row
        mov     si, line
        call    console
        mov     al, 10
        out     0xE9, al
        inc     cl
        cmp     cl, [count]
        jb      .disk
        ret
; ---- "  1   Windows 98          1792 MB  " for disk cl into line
row:    pusha
        mov     di, line
        mov     al, ' '
        push    cx
        mov     cx, 40
        rep     stosb
        pop     cx
        mov     byte [di], 0
        mov     al, cl
        inc     al
        aam                             ; tens in ah, ones in al
        test    ah, ah
        jz      .ones
        add     ah, '0'
        mov     [line + 1], ah
.ones:  add     al, '0'
        mov     [line + 2], al
        mov     al, cl
        call    name
        mov     di, line + 6
.char:  lodsb
        test    al, al
        jz      .size
        stosb
        jmp     .char
.size:  mov     al, cl
        call    entry
        mov     eax, [bx + 20]          ; sectors
        shr     eax, 11
        mov     di, line + 33
        mov     ebx, 10
.digit: xor     edx, edx
        div     ebx
        add     dl, '0'
        mov     [di], dl
        dec     di
        test    eax, eax
        jnz     .digit
        mov     word [line + 35], 'MB'
        popa
        ret
; ---- bx: the entry of disk al in the header
entry:  mov     ah, 28
        mul     ah
        mov     bx, ax
        add     bx, HEAD + 32
        ret
; ---- si: name of disk al (16 characters at most, the end is marked)
name:   push    cx
        push    di
        call    entry
        mov     si, bx
        mov     di, label_
        mov     cx, 16
        rep     movsb
        mov     byte [di], 0
        mov     si, label_
        pop     di
        pop     cx
        ret
; ---- "starts in 9 s"
left_out:
        mov     al, [left]
        aam
        add     ax, '00'
        cmp     ah, '0'
        jne     .two
        mov     ah, ' '
.two:   mov     [t_left + 28], ah
        mov     [t_left + 29], al
        mov     si, t_left
        mov     dx, 0x1604
        mov     bl, 0x0E
        ; falls into text
; ---- string si at row dh, column dl, colour bl
text:   pusha
        push    es
        mov     ax, 0xB800
        mov     es, ax
        mov     al, 80
        mul     dh
        xor     dh, dh
        add     ax, dx
        shl     ax, 1
        mov     di, ax
        mov     ah, bl
.char:  lodsb
        test    al, al
        jz      .end
        stosw
        jmp     .char
.end:   pop     es
        popa
        ret
; ---- string si to the debug port
console:
        push    ax
.char:  lodsb
        test    al, al
        jz      .end
        out     0xE9, al
        jmp     .char
.end:   pop     ax
        ret

t_title: db     'KU5P-X86   the disks on this card', 0
t_help: db      'KEY1 or arrow keys: next     KEY0 or Enter: start     1 .. 9: start this one    ', 0
t_left: db      'The marked disk starts in      s ', 0
t_no:   db      'This disk cannot be started: it is larger than 1792 MB, damaged, or the card is out.', 0
t_start: db     'Starting ', 0
t_port: db      'This is the menu for the card slot of the FPGA board. It can do nothing here.', 0
t_head: db      'There is no list of disks on this card. It has to be made by tools/mkcard.py.', 0
count:  db      0
mark:   db      0
wait_s: db      0
left:   db      0
part:   db      0
held:   db      0
raw:    db      0                       ; the keys as they are, for how long, the counter at the last look
quiet:  dw      0
last:   dw      0
tick:   dd      0
label_: times   17 db 0
line:   times   41 db 0
        times   17 * 512 - ($ - $$) db 0
