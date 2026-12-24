; dsk.asm - time of disk accesses through INT 13h, 8 sectors (4 KB) at a time: the same block again and again (no network, only the controller and the processor), then blocks in turn, then far apart.
; Nothing is written. Prints the ticks (55 ms) for 2048 blocks each.   (own code; nasm -f bin -o DSK.COM dsk.asm)
        org 100h
        bits 16
        mov ax, cs
        mov [dap + 6], ax
        mov dx, m0
        mov ah, 9
        int 21h
        mov dword [step], 0
        call run
        mov dx, m1
        mov ah, 9
        int 21h
        mov dword [step], 8
        call run
        mov dx, m2
        mov ah, 9
        int 21h
        mov dword [step], 8 * 97
        call run
        mov ax, 4c00h
        int 21h
run:    mov dword [lba], 80000 * 8
        mov cx, 2048
        push es
        xor ax, ax
        mov es, ax
        mov bx, [es:46ch]
.t:     cmp bx, [es:46ch]
        je .t
        mov bx, [es:46ch]
        pop es
.l:     push bx
        push cx
        mov si, dap
        mov word [dap + 2], 8
        mov word [dap + 4], buf
        mov eax, [lba]
        mov [dap + 8], eax
        mov dword [dap + 12], 0
        mov ah, 42h
        mov dl, 80h
        int 13h
        pop cx
        pop bx
        jc .err
        mov eax, [step]
        add [lba], eax
        loop .l
        push es
        xor ax, ax
        mov es, ax
        mov ax, [es:46ch]
        pop es
        sub ax, bx
        call num
        ret
.err:   mov dx, me
        mov ah, 9
        int 21h
        ret
num:    mov bx, 10
        xor cx, cx
.d:     xor dx, dx
        div bx
        push dx
        inc cx
        test ax, ax
        jnz .d
.p:     pop dx
        add dl, '0'
        mov ah, 2
        int 21h
        loop .p
        ret
m0:     db 'same block, in turn, far apart (ticks for 2048 x 4 KB): $'
m1:     db ' $'
m2:     db ' $'
me:     db 'error$'
step:   dd 0
lba:    dd 0
dap:    db 16, 0
        dw 8, buf, 0
        dd 0, 0
        align 16
buf:
