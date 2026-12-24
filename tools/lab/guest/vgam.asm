; vgam.asm - VGA BIOS modes one after another, each with a picture that shows its whole width: a frame of the brightest colour around the picture, colour bars, a diagonal.
; (own code; nasm -f bin -o VGAM.COM vgam.asm). Two seconds a mode; the mode number is written with the BIOS at the top left
        org 100h
        bits 16
start:  mov si, modes
.next:  lodsb
        cmp al, 0ffh
        je .end
        mov [mode], al
        lodsw
        mov [wid], ax
        lodsw
        mov [hei], ax
        lodsb
        mov [col], al
        mov al, [mode]
        mov ah, 0
        int 10h
        cmp byte [col], 0
        je .text
        ; graphics: every dot by the BIOS would be slow: rows of the frame, columns, bars and the diagonal
        mov dx, 0
        call hline
        mov dx, [hei]
        dec dx
        call hline
        mov cx, 0
        call vline
        mov cx, [wid]
        dec cx
        call vline
        mov dx, 0
.diag:  mov ax, dx
        mul word [wid]
        div word [hei]
        mov cx, ax
        mov dx, [row]
        call dot
        inc word [row]
        mov dx, [row]
        cmp dx, [hei]
        jb .diag
        mov word [row], 0
        jmp .hold
.text:  ; text: the first and the last column and row full of letters
        mov cx, [wid]
        mov ax, 0b800h
        mov es, ax
        xor di, di
        mov ax, 0f41h
        mov cx, [wid]
        rep stosw
        mov ax, [hei]
        dec ax
        mul word [wid]
        shl ax, 1
        mov di, ax
        mov cx, [wid]
        mov ax, 0a5ah
        rep stosw
.hold:  mov ax, 0
        mov es, ax
        mov bx, [es:46ch]
.w:     mov ax, [es:46ch]
        sub ax, bx
        cmp ax, 36
        jb .w
        jmp .next
.end:   mov ax, 3
        int 10h
        mov ax, 4c00h
        int 21h
hline:  mov cx, 0
.l:     call dot
        inc cx
        cmp cx, [wid]
        jb .l
        ret
vline:  mov dx, 0
.l:     call dot
        inc dx
        cmp dx, [hei]
        jb .l
        ret
dot:    push ax
        push bx
        push cx
        push dx
        mov ah, 0ch
        mov al, [col]
        mov bh, 0
        int 10h
        pop dx
        pop cx
        pop bx
        pop ax
        ret
row     dw 0
mode    db 0
wid     dw 0
hei     dw 0
col     db 0
modes:  db 0
        dw 40, 25
        db 0
        db 3
        dw 80, 25
        db 0
        db 4
        dw 320, 200
        db 3
        db 6
        dw 640, 200
        db 1
        db 0dh
        dw 320, 200
        db 15
        db 0eh
        dw 640, 200
        db 15
        db 10h
        dw 640, 350
        db 15
        db 12h
        dw 640, 480
        db 15
        db 13h
        dw 320, 200
        db 15
        db 0ffh
